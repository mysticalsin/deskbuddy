//
//  AgentPermissionsInspector.swift
//  leanring-buddy
//
//  Live probes behind "What agents can reach" (spec §4.5). Background jobs
//  are child processes of Deskbuddy, so macOS charges their access to
//  Deskbuddy: these rows show what an agent will be allowed to touch. Every
//  probe only reads a status and never asks for access; the one exception is
//  a folder the user has never checked, which is only listed on request
//  because macOS has no prompt-free way to read the Files & Folders setting.
//

import AppKit
import AVFoundation
import Combine
import Contacts
import CoreLocation
import CoreServices
import EventKit
import Photos

struct AgentPermissionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let caption: String
    var accessState: AgentPermissionAccessState
    let settingsPane: SystemSettingsPrivacyPane
}

@MainActor
final class AgentPermissionsInspector: ObservableObject {
    /// Folders the user already checked once; re-listing them cannot prompt.
    static let checkedFolderIdentifiersUserDefaultsKey = "deskbuddy.agentPermissions.checkedFolders.v1"
    /// A busy or launching app can stall an Apple Event probe.
    private static let automationProbeTimeoutSeconds: Double = 3

    @Published private(set) var folderRows: [AgentPermissionRow] = []
    @Published private(set) var dataAndDeviceRows: [AgentPermissionRow] = []
    @Published private(set) var automationRows: [AgentPermissionRow] = []
    @Published private(set) var isRefreshing = false

    private let userDefaults: UserDefaults
    /// Kept for its `authorizationStatus`; creating it never prompts.
    private let locationManager = CLLocationManager()

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        folderRows = AgentFolderProbeTarget.standardFolders.map { folderTarget in
            AgentPermissionRow(
                id: folderTarget.identifier,
                title: folderTarget.folderName,
                caption: "~/" + folderTarget.homeRelativePath,
                accessState: .notChecked,
                settingsPane: .filesAndFolders
            )
        }
    }

    private var checkedFolderIdentifiers: Set<String> {
        Set(userDefaults.stringArray(forKey: AgentPermissionsInspector.checkedFolderIdentifiersUserDefaultsKey) ?? [])
    }

    // MARK: - Refresh

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        dataAndDeviceRows = currentDataAndDeviceRows()

        let previouslyCheckedFolderIdentifiers = checkedFolderIdentifiers
        for folderTarget in AgentFolderProbeTarget.standardFolders
        where AgentPermissionProbeInterpretation.shouldProbeFolderAutomatically(
            folderIdentifier: folderTarget.identifier,
            previouslyCheckedFolderIdentifiers: previouslyCheckedFolderIdentifiers
        ) {
            await probeFolder(folderTarget)
        }

        automationRows = await currentAutomationRows()
        isRefreshing = false
    }

    /// Explicit "Check" from the user. The first check of a protected folder
    /// may show the macOS prompt; that is the user's choice to make.
    func checkFolder(identifier folderIdentifier: String) async {
        guard let folderTarget = AgentFolderProbeTarget.standardFolders.first(where: { $0.identifier == folderIdentifier }) else { return }
        var updatedCheckedFolderIdentifiers = checkedFolderIdentifiers
        updatedCheckedFolderIdentifiers.insert(folderIdentifier)
        userDefaults.set(Array(updatedCheckedFolderIdentifiers).sorted(), forKey: AgentPermissionsInspector.checkedFolderIdentifiersUserDefaultsKey)
        await probeFolder(folderTarget)
    }

    private func probeFolder(_ folderTarget: AgentFolderProbeTarget) async {
        updateFolderRow(identifier: folderTarget.identifier, accessState: .checking)
        let folderPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(folderTarget.homeRelativePath, isDirectory: true).path
        // opendir blocks while a macOS prompt is on screen, so it never runs
        // on the main thread.
        let folderOpenErrorNumber = await AgentPermissionLiveProbes.runOnBackgroundQueue {
            AgentPermissionLiveProbes.folderOpenErrorNumber(atPath: folderPath)
        }
        updateFolderRow(
            identifier: folderTarget.identifier,
            accessState: AgentPermissionProbeInterpretation.accessState(forFolderOpenErrorNumber: folderOpenErrorNumber)
        )
    }

    private func updateFolderRow(identifier folderIdentifier: String, accessState: AgentPermissionAccessState) {
        guard let rowIndex = folderRows.firstIndex(where: { $0.id == folderIdentifier }) else { return }
        folderRows[rowIndex].accessState = accessState
    }

    // MARK: - Data and devices

    private func currentDataAndDeviceRows() -> [AgentPermissionRow] {
        [
            AgentPermissionRow(id: "camera", title: String(localized: "Camera"), caption: String(localized: "Photos or video from a connected camera"),
                               accessState: Self.accessState(forCaptureDeviceStatus: AVCaptureDevice.authorizationStatus(for: .video)), settingsPane: .camera),
            AgentPermissionRow(id: "microphone", title: String(localized: "Microphone"), caption: String(localized: "Recording audio"),
                               accessState: Self.accessState(forCaptureDeviceStatus: AVCaptureDevice.authorizationStatus(for: .audio)), settingsPane: .microphone),
            AgentPermissionRow(id: "contacts", title: String(localized: "Contacts"), caption: String(localized: "Looking up people and addresses"),
                               accessState: Self.accessState(forContactsStatus: CNContactStore.authorizationStatus(for: .contacts)), settingsPane: .contacts),
            AgentPermissionRow(id: "calendar", title: String(localized: "Calendar"), caption: String(localized: "Reading and adding events"),
                               accessState: Self.accessState(forEventKitStatus: EKEventStore.authorizationStatus(for: .event)), settingsPane: .calendars),
            AgentPermissionRow(id: "reminders", title: String(localized: "Reminders"), caption: String(localized: "Reading and adding reminders"),
                               accessState: Self.accessState(forEventKitStatus: EKEventStore.authorizationStatus(for: .reminder)), settingsPane: .reminders),
            AgentPermissionRow(id: "photos", title: String(localized: "Photos"), caption: String(localized: "Your Photos library"),
                               accessState: Self.accessState(forPhotoLibraryStatus: PHPhotoLibrary.authorizationStatus(for: .readWrite)), settingsPane: .photos),
            AgentPermissionRow(id: "location", title: String(localized: "Location"), caption: String(localized: "Where this Mac is"),
                               accessState: Self.accessState(forLocationStatus: locationManager.authorizationStatus), settingsPane: .locationServices),
        ]
    }

    private static func accessState(forCaptureDeviceStatus captureDeviceStatus: AVAuthorizationStatus) -> AgentPermissionAccessState {
        switch captureDeviceStatus {
        case .authorized: return .allowed
        case .denied: return .notAllowed
        case .restricted: return .restricted
        case .notDetermined: return .notAskedYet
        @unknown default: return .unknown
        }
    }

    private static func accessState(forContactsStatus contactsStatus: CNAuthorizationStatus) -> AgentPermissionAccessState {
        switch contactsStatus {
        case .authorized: return .allowed
        case .denied: return .notAllowed
        case .restricted: return .restricted
        case .notDetermined: return .notAskedYet
        // `.limited` (macOS 15+) lands here: partial access.
        @unknown default: return .partiallyAllowed
        }
    }

    private static func accessState(forEventKitStatus eventKitStatus: EKAuthorizationStatus) -> AgentPermissionAccessState {
        switch eventKitStatus {
        case .fullAccess: return .allowed
        case .writeOnly: return .partiallyAllowed
        case .denied: return .notAllowed
        case .restricted: return .restricted
        case .notDetermined: return .notAskedYet
        @unknown default: return .unknown
        }
    }

    private static func accessState(forPhotoLibraryStatus photoLibraryStatus: PHAuthorizationStatus) -> AgentPermissionAccessState {
        switch photoLibraryStatus {
        case .authorized: return .allowed
        case .limited: return .partiallyAllowed
        case .denied: return .notAllowed
        case .restricted: return .restricted
        case .notDetermined: return .notAskedYet
        @unknown default: return .unknown
        }
    }

    private static func accessState(forLocationStatus locationStatus: CLAuthorizationStatus) -> AgentPermissionAccessState {
        switch locationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return .allowed
        case .denied: return .notAllowed
        case .restricted: return .restricted
        case .notDetermined: return .notAskedYet
        @unknown default: return .unknown
        }
    }

    // MARK: - Automation

    /// Probes installed targets in parallel; each probe has its own timeout.
    private func currentAutomationRows() async -> [AgentPermissionRow] {
        let installedTargets = AgentAutomationTarget.commonTargets.filter { automationTarget in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: automationTarget.bundleIdentifier) != nil
        }

        var resultCodesByBundleIdentifier: [String: Int32?] = [:]
        await withTaskGroup(of: (String, Int32?).self) { probeTaskGroup in
            for automationTarget in installedTargets {
                let bundleIdentifier = automationTarget.bundleIdentifier
                probeTaskGroup.addTask {
                    let automationProbeResultCode = await AgentPermissionLiveProbes.automationProbeResultCode(
                        bundleIdentifier: bundleIdentifier,
                        timeoutSeconds: AgentPermissionsInspector.automationProbeTimeoutSeconds
                    )
                    return (bundleIdentifier, automationProbeResultCode)
                }
            }
            for await (bundleIdentifier, automationProbeResultCode) in probeTaskGroup {
                resultCodesByBundleIdentifier[bundleIdentifier] = automationProbeResultCode
            }
        }

        return installedTargets.map { automationTarget in
            let automationProbeResultCode = resultCodesByBundleIdentifier[automationTarget.bundleIdentifier] ?? nil
            return AgentPermissionRow(
                id: "automation-\(automationTarget.identifier)",
                title: automationTarget.appName,
                caption: String(localized: "Control \(automationTarget.appName) with scripts"),
                accessState: AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: automationProbeResultCode),
                settingsPane: .automation
            )
        }
    }
}

/// Blocking probes, run off the main thread.
nonisolated enum AgentPermissionLiveProbes {
    /// Returns nil when the folder could be opened, else `errno`.
    static func folderOpenErrorNumber(atPath folderPath: String) -> Int32? {
        guard let directoryStream = opendir(folderPath) else {
            return errno
        }
        closedir(directoryStream)
        return nil
    }

    /// `askUserIfNeeded: false` makes macOS answer from its records without
    /// ever showing the Automation prompt. Returns nil on timeout.
    static func automationProbeResultCode(bundleIdentifier: String, timeoutSeconds: Double) async -> Int32? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            let resumeOnceGate = ResumeOnceGate()
            DispatchQueue.global(qos: .userInitiated).async {
                let automationProbeResultCode = determineAutomationPermission(bundleIdentifier: bundleIdentifier)
                if resumeOnceGate.claim() {
                    continuation.resume(returning: automationProbeResultCode)
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                if resumeOnceGate.claim() {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func determineAutomationPermission(bundleIdentifier: String) -> Int32 {
        let targetDescriptor = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        guard let targetAddressDescriptor = targetDescriptor.aeDesc else {
            return AppleEventPermissionResultCode.targetProcessNotFound
        }
        return AEDeterminePermissionToAutomateTarget(
            targetAddressDescriptor,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
    }

    static func runOnBackgroundQueue<ProbeResult: Sendable>(_ blockingWork: @escaping @Sendable () -> ProbeResult) async -> ProbeResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ProbeResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: blockingWork())
            }
        }
    }
}

/// Lets exactly one of two racing callbacks (result vs timeout) resume a
/// continuation.
private nonisolated final class ResumeOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if hasResumed { return false }
        hasResumed = true
        return true
    }
}
