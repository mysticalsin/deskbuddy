//
//  MicrophoneDeviceProvider.swift
//  leanring-buddy
//
//  CoreAudio side of the Microphone page: lists input devices (UID, name,
//  transport, channel count, default flag), follows device plug/unplug and
//  default-input changes while the page is open, and pins an `AVAudioEngine`
//  input to the chosen device. Filtering, ordering and fallback rules are in
//  `MicrophoneDeviceCatalog` (pure, tested).
//

import AVFoundation
import AudioToolbox
import Combine
import CoreAudio
import Foundation

@MainActor
final class MicrophoneDeviceProvider: ObservableObject {
    /// Selectable microphones in display order.
    @Published private(set) var inputDevices: [MicrophoneDeviceDescriptor] = []

    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    var systemDefaultInputDevice: MicrophoneDeviceDescriptor? {
        inputDevices.first { $0.isSystemDefaultInput }
    }

    func refresh() {
        inputDevices = MicrophoneDeviceCatalog.selectableInputDevices(from: Self.readAllAudioDevices())
    }

    /// Re-reads the list when a device is plugged in or removed or the
    /// default input changes. Listeners run on the main queue.
    func startObserving() {
        refresh()
        guard deviceListListenerBlock == nil else { return }

        let refreshOnChange: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        var deviceListAddress = Self.systemPropertyAddress(kAudioHardwarePropertyDevices)
        var defaultInputAddress = Self.systemPropertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, refreshOnChange)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInputAddress, DispatchQueue.main, refreshOnChange)
        deviceListListenerBlock = refreshOnChange
        defaultInputListenerBlock = refreshOnChange
    }

    func stopObserving() {
        if let deviceListListenerBlock {
            var deviceListAddress = Self.systemPropertyAddress(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, deviceListListenerBlock)
        }
        if let defaultInputListenerBlock {
            var defaultInputAddress = Self.systemPropertyAddress(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInputAddress, DispatchQueue.main, defaultInputListenerBlock)
        }
        deviceListListenerBlock = nil
        defaultInputListenerBlock = nil
    }

    // MARK: - Pinning an engine to the chosen device

    /// Points the engine's input at the microphone saved in Settings, when
    /// one is saved and connected. Call before installing taps and starting
    /// the engine. Returns false (engine left on the system default) when
    /// nothing is saved, the device is gone, or CoreAudio refuses.
    @discardableResult
    nonisolated static func pinSavedInputDevice(on audioEngine: AVAudioEngine, userDefaults: UserDefaults = .standard) -> Bool {
        let savedDeviceUID = userDefaults.string(forKey: DeskbuddySettingsKeys.microphoneDeviceUID)
        guard let captureDeviceUID = MicrophoneDeviceCatalog.captureDeviceUID(
            savedDeviceUID: savedDeviceUID,
            availableDevices: MicrophoneDeviceCatalog.selectableInputDevices(from: readAllAudioDevices())
        ) else {
            return false
        }
        return pinInputDevice(uid: captureDeviceUID, on: audioEngine)
    }

    @discardableResult
    nonisolated static func pinInputDevice(uid deviceUID: String, on audioEngine: AVAudioEngine) -> Bool {
        guard let audioDeviceID = audioDeviceID(forUID: deviceUID),
              let inputAudioUnit = audioEngine.inputNode.audioUnit else {
            return false
        }
        var deviceIDToPin = audioDeviceID
        let setDeviceStatus = AudioUnitSetProperty(
            inputAudioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceIDToPin,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if setDeviceStatus != noErr {
            print("🎙️ Couldn't pin the microphone \(deviceUID) (status \(setDeviceStatus)); using the system default.")
        }
        return setDeviceStatus == noErr
    }

    nonisolated static func audioDeviceID(forUID deviceUID: String) -> AudioDeviceID? {
        allAudioDeviceIDs().first { readStringProperty(kAudioDevicePropertyDeviceUID, of: $0) == deviceUID }
    }

    // MARK: - CoreAudio reads

    nonisolated static func readAllAudioDevices() -> [MicrophoneDeviceDescriptor] {
        let defaultInputDeviceID = readDefaultInputDeviceID()
        return allAudioDeviceIDs().compactMap { audioDeviceID in
            guard let deviceUID = readStringProperty(kAudioDevicePropertyDeviceUID, of: audioDeviceID) else { return nil }
            let deviceName = readStringProperty(kAudioObjectPropertyName, of: audioDeviceID) ?? deviceUID
            return MicrophoneDeviceDescriptor(
                uid: deviceUID,
                name: deviceName,
                transportKind: MicrophoneTransportKind(transportTypeCode: readTransportTypeCode(of: audioDeviceID)),
                inputChannelCount: readInputChannelCount(of: audioDeviceID),
                isSystemDefaultInput: audioDeviceID == defaultInputDeviceID
            )
        }
    }

    nonisolated private static func systemPropertyAddress(_ propertySelector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: propertySelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    nonisolated private static func allAudioDeviceIDs() -> [AudioDeviceID] {
        var devicesAddress = systemPropertyAddress(kAudioHardwarePropertyDevices)
        var devicesDataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &devicesDataSize) == noErr,
              devicesDataSize > 0 else {
            return []
        }
        let deviceCount = Int(devicesDataSize) / MemoryLayout<AudioDeviceID>.size
        var audioDeviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        let readStatus = audioDeviceIDs.withUnsafeMutableBytes { deviceIDBytes in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &devicesDataSize, deviceIDBytes.baseAddress!)
        }
        return readStatus == noErr ? audioDeviceIDs : []
    }

    nonisolated private static func readDefaultInputDeviceID() -> AudioDeviceID? {
        var defaultInputAddress = systemPropertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        var defaultInputDeviceID = AudioDeviceID(0)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let readStatus = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultInputAddress, 0, nil, &propertySize, &defaultInputDeviceID)
        guard readStatus == noErr, defaultInputDeviceID != kAudioObjectUnknown else { return nil }
        return defaultInputDeviceID
    }

    /// CFString properties (UID, name). CoreAudio hands back a +1 reference.
    nonisolated private static func readStringProperty(_ propertySelector: AudioObjectPropertySelector, of audioDeviceID: AudioDeviceID) -> String? {
        var propertyAddress = systemPropertyAddress(propertySelector)
        var stringValue: Unmanaged<CFString>?
        var propertySize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let readStatus = withUnsafeMutablePointer(to: &stringValue) { stringValuePointer in
            AudioObjectGetPropertyData(audioDeviceID, &propertyAddress, 0, nil, &propertySize, stringValuePointer)
        }
        guard readStatus == noErr, let stringValue else { return nil }
        return stringValue.takeRetainedValue() as String
    }

    nonisolated private static func readTransportTypeCode(of audioDeviceID: AudioDeviceID) -> UInt32 {
        var transportAddress = systemPropertyAddress(kAudioDevicePropertyTransportType)
        var transportTypeCode: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)
        let readStatus = AudioObjectGetPropertyData(audioDeviceID, &transportAddress, 0, nil, &propertySize, &transportTypeCode)
        return readStatus == noErr ? transportTypeCode : 0
    }

    /// Sums the channels of the device's input streams; output-only devices have 0.
    nonisolated private static func readInputChannelCount(of audioDeviceID: AudioDeviceID) -> Int {
        var streamConfigurationAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var configurationDataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(audioDeviceID, &streamConfigurationAddress, 0, nil, &configurationDataSize) == noErr,
              configurationDataSize > 0 else {
            return 0
        }
        let bufferListMemory = UnsafeMutableRawPointer.allocate(
            byteCount: Int(configurationDataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListMemory.deallocate() }
        guard AudioObjectGetPropertyData(audioDeviceID, &streamConfigurationAddress, 0, nil, &configurationDataSize, bufferListMemory) == noErr else {
            return 0
        }
        let audioBufferList = UnsafeMutableAudioBufferListPointer(bufferListMemory.assumingMemoryBound(to: AudioBufferList.self))
        return audioBufferList.reduce(0) { channelTotal, audioBuffer in
            channelTotal + Int(audioBuffer.mNumberChannels)
        }
    }
}
