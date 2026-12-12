//
//  DiagnosticsCollector.swift
//  leanring-buddy
//
//  Gathers the system facts for a `DiagnosticsReport`: bundle and OS
//  versions, hardware model, the allow-listed settings, permission states,
//  CoreAudio devices and this process's recent unified-log entries
//  (`OSLogStore`, current process scope, no extra entitlement needed).
//  Nonisolated so the (slow) log read runs off the main thread.
//

import ApplicationServices
import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation
import OSLog
import Speech

nonisolated enum DiagnosticsCollector {
    /// How far back the log read goes.
    private static let logLookbackInterval: TimeInterval = 30 * 60

    /// Builds the full report. Runs on the main actor only to read the
    /// main-actor configuration (`updatesStatus` from `UpdateController`,
    /// presence of the configuration keys); the probes and the log read run
    /// in a detached task.
    @MainActor
    static func collectReport(updatesStatus: String) async -> DiagnosticsReport {
        let configuredPresenceOnlyKeys = Set(DiagnosticsSettingsSnapshot.presenceOnlyKeys.filter { presenceOnlyKey in
            AppBundleConfiguration.overridableStringValue(forKey: presenceOnlyKey) != nil
        })
        return await Task.detached(priority: .userInitiated) {
            buildReport(updatesStatus: updatesStatus, configuredPresenceOnlyKeys: configuredPresenceOnlyKeys)
        }.value
    }

    private static func buildReport(updatesStatus: String, configuredPresenceOnlyKeys: Set<String>) -> DiagnosticsReport {
        let personalNames = PrivacyRedaction.personalNames(
            accountShortName: NSUserName(),
            fullName: NSFullUserName()
        )
        let userDefaults = UserDefaults.standard
        let settingEntries = DiagnosticsSettingsSnapshot.build(
            readValue: { allowListedKey in userDefaults.object(forKey: allowListedKey) },
            isConfigured: { presenceOnlyKey in configuredPresenceOnlyKeys.contains(presenceOnlyKey) },
            personalNames: personalNames
        )

        let bundleInfo = Bundle.main.infoDictionary ?? [:]
        return DiagnosticsReport(
            generatedAt: Date(),
            appVersion: bundleInfo["CFBundleShortVersionString"] as? String ?? "unknown",
            appBuild: bundleInfo["CFBundleVersion"] as? String ?? "unknown",
            operatingSystemVersion: operatingSystemVersionDescription(),
            hardwareModel: hardwareModelIdentifier(),
            processorArchitecture: processorArchitectureName(),
            localeIdentifier: "\(Locale.current.identifier), languages \(Locale.preferredLanguages.prefix(3).joined(separator: " "))",
            updatesStatus: updatesStatus,
            settingEntries: settingEntries,
            permissionStates: currentPermissionStates(),
            audioDevices: currentAudioDevices(),
            recentLogLines: recentLogLines(),
            personalNames: personalNames
        )
    }

    // MARK: - System facts

    private static func operatingSystemVersionDescription() -> String {
        // "Version 15.2 (Build 24C101)" → "15.2 (Build 24C101)"
        ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")
    }

    private static func hardwareModelIdentifier() -> String {
        var modelStringLength = 0
        guard sysctlbyname("hw.model", nil, &modelStringLength, nil, 0) == 0, modelStringLength > 0 else { return "unknown" }
        var modelCharacters = [CChar](repeating: 0, count: modelStringLength)
        guard sysctlbyname("hw.model", &modelCharacters, &modelStringLength, nil, 0) == 0 else { return "unknown" }
        return String(cString: modelCharacters)
    }

    private static func processorArchitectureName() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    // MARK: - Permissions

    private static func currentPermissionStates() -> [DiagnosticsPermissionState] {
        [
            DiagnosticsPermissionState(permissionName: "Microphone", stateDescription: describe(captureAuthorizationStatus: AVCaptureDevice.authorizationStatus(for: .audio))),
            DiagnosticsPermissionState(permissionName: "Screen Recording", stateDescription: CGPreflightScreenCaptureAccess() ? "granted" : "not granted"),
            DiagnosticsPermissionState(permissionName: "Accessibility", stateDescription: AXIsProcessTrusted() ? "granted" : "not granted"),
            DiagnosticsPermissionState(permissionName: "Speech Recognition", stateDescription: describe(speechAuthorizationStatus: SFSpeechRecognizer.authorizationStatus())),
            DiagnosticsPermissionState(permissionName: "Camera", stateDescription: describe(captureAuthorizationStatus: AVCaptureDevice.authorizationStatus(for: .video))),
        ]
    }

    private static func describe(captureAuthorizationStatus: AVAuthorizationStatus) -> String {
        switch captureAuthorizationStatus {
        case .authorized: return "granted"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }

    private static func describe(speechAuthorizationStatus: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch speechAuthorizationStatus {
        case .authorized: return "granted"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }

    // MARK: - Audio devices (CoreAudio)

    private static func currentAudioDevices() -> [DiagnosticsAudioDevice] {
        let defaultInputDeviceID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        let defaultOutputDeviceID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devicesDataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &devicesDataSize) == noErr else {
            return []
        }
        var audioDeviceIDs = [AudioDeviceID](repeating: 0, count: Int(devicesDataSize) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &devicesDataSize, &audioDeviceIDs) == noErr else {
            return []
        }

        return audioDeviceIDs.map { audioDeviceID in
            DiagnosticsAudioDevice(
                deviceName: deviceName(of: audioDeviceID),
                inputChannelCount: channelCount(of: audioDeviceID, scope: kAudioDevicePropertyScopeInput),
                outputChannelCount: channelCount(of: audioDeviceID, scope: kAudioDevicePropertyScopeOutput),
                isDefaultInput: audioDeviceID == defaultInputDeviceID,
                isDefaultOutput: audioDeviceID == defaultOutputDeviceID
            )
        }
    }

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultAudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, 0, nil, &propertySize, &defaultAudioDeviceID)
        guard status == noErr, defaultAudioDeviceID != kAudioObjectUnknown else { return nil }
        return defaultAudioDeviceID
    }

    private static func deviceName(of audioDeviceID: AudioDeviceID) -> String {
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceNameReference: Unmanaged<CFString>?
        var propertySize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(audioDeviceID, &nameAddress, 0, nil, &propertySize, &deviceNameReference)
        guard status == noErr, let deviceNameReference else { return "Unnamed device" }
        return deviceNameReference.takeRetainedValue() as String
    }

    /// Total channels across the device's stream buffers in one direction.
    private static func channelCount(of audioDeviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var streamConfigurationAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamConfigurationSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(audioDeviceID, &streamConfigurationAddress, 0, nil, &streamConfigurationSize) == noErr,
              streamConfigurationSize > 0 else {
            return 0
        }
        let bufferListPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(streamConfigurationSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListPointer.deallocate() }
        guard AudioObjectGetPropertyData(audioDeviceID, &streamConfigurationAddress, 0, nil, &streamConfigurationSize, bufferListPointer) == noErr else {
            return 0
        }
        let audioBufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer.assumingMemoryBound(to: AudioBufferList.self))
        return audioBufferList.reduce(0) { channelTotal, audioBuffer in channelTotal + Int(audioBuffer.mNumberChannels) }
    }

    // MARK: - Recent log

    /// The newest unified-log entries from this process in the last 30 min.
    /// Entries from the app's own subsystem are preferred; when the app
    /// logged nothing through `Logger`, the process's other entries (system
    /// frameworks running in-process) are used instead. Lines are redacted
    /// by the report when rendered.
    private static func recentLogLines() -> [String] {
        do {
            let currentProcessLogStore = try OSLogStore(scope: .currentProcessIdentifier)
            let startPosition = currentProcessLogStore.position(date: Date().addingTimeInterval(-logLookbackInterval))
            let processLogEntries = try currentProcessLogStore.getEntries(at: startPosition)
                .compactMap { $0 as? OSLogEntryLog }

            let appSubsystem = Bundle.main.bundleIdentifier ?? ""
            let appLogEntries = processLogEntries.filter { $0.subsystem == appSubsystem }
            let chosenLogEntries = appLogEntries.isEmpty ? processLogEntries : appLogEntries

            let timeFormatter = DateFormatter()
            timeFormatter.locale = Locale(identifier: "en_US_POSIX")
            timeFormatter.dateFormat = "HH:mm:ss.SSS"
            return chosenLogEntries.suffix(DiagnosticsReport.maximumLogLineCount).map { logEntry in
                let subsystemAndCategory = logEntry.subsystem.isEmpty ? logEntry.sender : "\(logEntry.subsystem)/\(logEntry.category)"
                return "\(timeFormatter.string(from: logEntry.date)) [\(describe(logLevel: logEntry.level))] \(subsystemAndCategory): \(logEntry.composedMessage)"
            }
        } catch {
            return ["(could not read the log: \(error.localizedDescription))"]
        }
    }

    private static func describe(logLevel: OSLogEntryLog.Level) -> String {
        switch logLevel {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        case .undefined: return "log"
        @unknown default: return "log"
        }
    }
}
