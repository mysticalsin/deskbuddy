//
//  MicrophoneDeviceCatalog.swift
//  leanring-buddy
//
//  Pure rules for the Microphone page: which CoreAudio devices count as
//  selectable microphones, their order, how a saved choice resolves when the
//  device is unplugged, and the level-meter maths. The CoreAudio reads live
//  in `MicrophoneDeviceProvider`; this file stays Foundation-only so the
//  logic suite can test it.
//

import Foundation

nonisolated enum MicrophoneTransportKind: Equatable {
    case builtIn
    case usb
    case bluetooth
    case continuityCamera
    case aggregate
    case virtual
    case other

    /// Builds a CoreAudio four-character code ("bltn") without importing CoreAudio.
    static func fourCharacterCode(_ fourCharacters: String) -> UInt32 {
        fourCharacters.utf8.prefix(4).reduce(UInt32(0)) { packedCode, characterByte in
            (packedCode << 8) | UInt32(characterByte)
        }
    }

    /// Maps `kAudioDevicePropertyTransportType` values.
    init(transportTypeCode: UInt32) {
        switch transportTypeCode {
        case Self.fourCharacterCode("bltn"):
            self = .builtIn
        case Self.fourCharacterCode("usb "):
            self = .usb
        case Self.fourCharacterCode("blue"), Self.fourCharacterCode("blea"):
            self = .bluetooth
        case Self.fourCharacterCode("ccwd"), Self.fourCharacterCode("ccwl"):
            self = .continuityCamera
        case Self.fourCharacterCode("grup"):
            self = .aggregate
        case Self.fourCharacterCode("virt"):
            self = .virtual
        default:
            self = .other
        }
    }

    /// Built-in and wired mics first: they are the most reliable for speech,
    /// and Bluetooth headsets drop to low-quality audio while their mic is open.
    var listOrderRank: Int {
        switch self {
        case .builtIn: return 0
        case .usb: return 1
        case .other: return 2
        case .continuityCamera: return 3
        case .bluetooth: return 4
        case .aggregate: return 5
        case .virtual: return 6
        }
    }
}

nonisolated struct MicrophoneDeviceDescriptor: Equatable, Identifiable {
    /// CoreAudio device UID: stable across launches and reconnects, unlike the AudioDeviceID.
    let uid: String
    let name: String
    let transportKind: MicrophoneTransportKind
    let inputChannelCount: Int
    let isSystemDefaultInput: Bool

    var id: String { uid }
}

nonisolated enum MicrophoneSelectionResolution: Equatable {
    /// No device saved: follow the macOS default input.
    case systemDefault
    case device(MicrophoneDeviceDescriptor)
    /// A device is saved but isn't connected; capture falls back to the default.
    case unavailable(savedDeviceUID: String)
}

nonisolated enum MicrophoneDeviceCatalog {
    /// Private aggregate devices macOS creates for its own default routing.
    static let systemAggregateUIDPrefix = "CADefaultDeviceAggregate-"

    /// Devices with at least one input channel, minus the system's own
    /// aggregates, ordered built-in → wired → Bluetooth → virtual, then by name.
    static func selectableInputDevices(from allDevices: [MicrophoneDeviceDescriptor]) -> [MicrophoneDeviceDescriptor] {
        allDevices
            .filter { $0.inputChannelCount > 0 }
            .filter { !$0.uid.hasPrefix(systemAggregateUIDPrefix) }
            .sorted { firstDevice, secondDevice in
                if firstDevice.transportKind.listOrderRank != secondDevice.transportKind.listOrderRank {
                    return firstDevice.transportKind.listOrderRank < secondDevice.transportKind.listOrderRank
                }
                return firstDevice.name.localizedStandardCompare(secondDevice.name) == .orderedAscending
            }
    }

    static func resolveSelection(
        savedDeviceUID: String?,
        availableDevices: [MicrophoneDeviceDescriptor]
    ) -> MicrophoneSelectionResolution {
        let trimmedSavedDeviceUID = savedDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedSavedDeviceUID.isEmpty else { return .systemDefault }
        if let savedDevice = availableDevices.first(where: { $0.uid == trimmedSavedDeviceUID }) {
            return .device(savedDevice)
        }
        return .unavailable(savedDeviceUID: trimmedSavedDeviceUID)
    }

    /// The device UID to actually capture from: the saved device when it is
    /// connected, otherwise nil (= leave the system default in place).
    static func captureDeviceUID(
        savedDeviceUID: String?,
        availableDevices: [MicrophoneDeviceDescriptor]
    ) -> String? {
        if case .device(let savedDevice) = resolveSelection(savedDeviceUID: savedDeviceUID, availableDevices: availableDevices) {
            return savedDevice.uid
        }
        return nil
    }
}

nonisolated enum MicrophoneLevelMath {
    /// Quieter than this reads as silence on the meter.
    static let silenceFloorDecibels: Float = -55

    static func rootMeanSquare(of samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumOfSquares: Float = 0
        for sample in samples {
            sumOfSquares += sample * sample
        }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }

    /// Maps an RMS amplitude to 0…1 on a decibel scale, because speech
    /// spans a wide dynamic range and a linear meter would barely move.
    static func normalizedLevel(rootMeanSquare: Float) -> Double {
        guard rootMeanSquare.isFinite, rootMeanSquare > 0 else { return 0 }
        let levelInDecibels = 20 * log10(rootMeanSquare)
        guard levelInDecibels > silenceFloorDecibels else { return 0 }
        let normalizedValue = (levelInDecibels - silenceFloorDecibels) / -silenceFloorDecibels
        return Double(min(max(normalizedValue, 0), 1))
    }

    /// Fast attack, slow release, so the bars jump with speech and settle smoothly.
    static func smoothedLevel(previousLevel: Double, newLevel: Double) -> Double {
        let smoothingFactor = newLevel > previousLevel ? 0.6 : 0.15
        return previousLevel + (newLevel - previousLevel) * smoothingFactor
    }

    static func litBarCount(forLevel level: Double, totalBarCount: Int) -> Int {
        guard totalBarCount > 0, level.isFinite else { return 0 }
        let clampedLevel = min(max(level, 0), 1)
        return Int((clampedLevel * Double(totalBarCount)).rounded())
    }
}
