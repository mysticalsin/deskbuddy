//
//  SystemOutputMuteController.swift
//  leanring-buddy
//
//  Reads and clears the mute state of the default audio output device through
//  CoreAudio. Used to detect "the Mac is muted" before a spoken reply (the
//  reply is copied to the clipboard instead) and to back the notch's Unmute
//  button.
//

import AudioToolbox
import CoreAudio
import Foundation

enum SystemOutputMuteController {
    /// Volume restored by `unmuteDefaultOutput()` when the output was at zero.
    private static let restoredOutputVolume: Float32 = 0.3

    /// True when the default output device is muted or its volume is zero.
    /// Returns false when there is no output device or it exposes neither
    /// property, because silence cannot be proven then.
    static func isDefaultOutputMuted() -> Bool {
        guard let defaultOutputDeviceID = defaultOutputDeviceID() else { return false }

        if let isMuted = readMuteState(of: defaultOutputDeviceID), isMuted {
            return true
        }
        if let outputVolume = readOutputVolume(of: defaultOutputDeviceID), outputVolume <= 0 {
            return true
        }
        return false
    }

    /// Clears mute on the default output device and, if its volume is zero,
    /// raises it to 0.3 so the next spoken reply is audible.
    static func unmuteDefaultOutput() {
        guard let defaultOutputDeviceID = defaultOutputDeviceID() else { return }

        // Some devices only expose mute per channel instead of on the main
        // element, so each candidate element is cleared when it is settable.
        for muteElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var muteAddress = outputPropertyAddress(selector: kAudioDevicePropertyMute, element: muteElement)
            guard isPropertySettable(objectID: defaultOutputDeviceID, address: &muteAddress) else { continue }
            var unmutedValue: UInt32 = 0
            let status = AudioObjectSetPropertyData(
                defaultOutputDeviceID, &muteAddress, 0, nil,
                UInt32(MemoryLayout<UInt32>.size), &unmutedValue
            )
            if status != noErr {
                print("⚠️ Unmute: couldn't clear mute on element \(muteElement) (status \(status))")
            }
        }

        if let outputVolume = readOutputVolume(of: defaultOutputDeviceID), outputVolume <= 0 {
            var volumeAddress = outputPropertyAddress(
                selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                element: kAudioObjectPropertyElementMain
            )
            guard isPropertySettable(objectID: defaultOutputDeviceID, address: &volumeAddress) else { return }
            var newOutputVolume = restoredOutputVolume
            let status = AudioObjectSetPropertyData(
                defaultOutputDeviceID, &volumeAddress, 0, nil,
                UInt32(MemoryLayout<Float32>.size), &newOutputVolume
            )
            if status != noErr {
                print("⚠️ Unmute: couldn't raise output volume (status \(status))")
            }
        }
    }

    // MARK: - CoreAudio helpers

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var defaultOutputDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultOutputDeviceID = AudioDeviceID(kAudioObjectUnknown)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &defaultOutputDeviceAddress, 0, nil,
            &propertySize, &defaultOutputDeviceID
        )
        guard status == noErr, defaultOutputDeviceID != kAudioObjectUnknown else { return nil }
        return defaultOutputDeviceID
    }

    /// Mute state from the main element, falling back to channel 1 for
    /// devices that only expose per-channel mute. Nil when neither exists.
    private static func readMuteState(of outputDeviceID: AudioDeviceID) -> Bool? {
        for muteElement in [kAudioObjectPropertyElementMain, 1] {
            var muteAddress = outputPropertyAddress(selector: kAudioDevicePropertyMute, element: muteElement)
            guard AudioObjectHasProperty(outputDeviceID, &muteAddress) else { continue }
            var muteValue: UInt32 = 0
            var propertySize = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(outputDeviceID, &muteAddress, 0, nil, &propertySize, &muteValue)
            if status == noErr {
                return muteValue != 0
            }
        }
        return nil
    }

    /// The virtual main volume (0...1). AudioToolbox derives it from the
    /// per-channel volumes on devices without a main volume control, which is
    /// what the menu bar volume slider shows.
    private static func readOutputVolume(of outputDeviceID: AudioDeviceID) -> Float32? {
        var volumeAddress = outputPropertyAddress(
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            element: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(outputDeviceID, &volumeAddress) else { return nil }
        var outputVolume: Float32 = 0
        var propertySize = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(outputDeviceID, &volumeAddress, 0, nil, &propertySize, &outputVolume)
        return status == noErr ? outputVolume : nil
    }

    private static func outputPropertyAddress(
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    private static func isPropertySettable(
        objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress
    ) -> Bool {
        guard AudioObjectHasProperty(objectID, &address) else { return false }
        var isSettable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(objectID, &address, &isSettable)
        return status == noErr && isSettable.boolValue
    }
}
