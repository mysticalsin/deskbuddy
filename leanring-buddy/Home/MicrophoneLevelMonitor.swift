//
//  MicrophoneLevelMonitor.swift
//  leanring-buddy
//
//  The Microphone page's live input meter. Runs its own small AVAudioEngine
//  on the chosen device only while the page is on screen (the page starts it
//  in onAppear and stops it in onDisappear), so the mic indicator is never
//  left on by Settings.
//

import AVFoundation
import Combine
import Foundation

@MainActor
final class MicrophoneLevelMonitor: ObservableObject {
    /// 0…1, decibel-scaled and smoothed for the bars.
    @Published private(set) var inputLevel: Double = 0
    @Published private(set) var isRunning = false
    @Published private(set) var errorMessage: String?

    private var audioEngine: AVAudioEngine?

    /// (Re)starts metering on `deviceUID`, or on the system default when nil.
    /// Needs microphone permission; without it the meter stays at zero.
    func start(deviceUID: String?) {
        stop()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            errorMessage = String(localized: "Allow microphone access to see the input level.")
            return
        }

        let newAudioEngine = AVAudioEngine()
        if let deviceUID, !MicrophoneDeviceProvider.pinInputDevice(uid: deviceUID, on: newAudioEngine) {
            errorMessage = String(localized: "That microphone isn't available, so this shows the system default.")
        } else {
            errorMessage = nil
        }

        let inputNode = newAudioEngine.inputNode
        // Read the format after pinning: it follows the chosen device.
        let inputFormat = inputNode.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            errorMessage = String(localized: "No input is coming from this microphone.")
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: Self.makeLevelTapBlock { [weak self] measuredLevel in
            Task { @MainActor in
                self?.receiveMeasuredLevel(measuredLevel)
            }
        })

        do {
            newAudioEngine.prepare()
            try newAudioEngine.start()
            audioEngine = newAudioEngine
            isRunning = true
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = String(localized: "Couldn't open the microphone: \(error.localizedDescription)")
        }
    }

    func stop() {
        if let audioEngine {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
        }
        audioEngine = nil
        isRunning = false
        inputLevel = 0
    }

    private func receiveMeasuredLevel(_ measuredLevel: Double) {
        guard isRunning else { return }
        inputLevel = MicrophoneLevelMath.smoothedLevel(previousLevel: inputLevel, newLevel: measuredLevel)
    }

    /// Built in a nonisolated function so the tap closure isn't inferred as
    /// main-actor isolated: AVAudioEngine calls it on its own audio thread.
    nonisolated private static func makeLevelTapBlock(
        onLevelMeasured: @escaping @Sendable (Double) -> Void
    ) -> AVAudioNodeTapBlock {
        return { audioBuffer, _ in
            guard let channelSamples = audioBuffer.floatChannelData else { return }
            let firstChannelSamples = UnsafeBufferPointer(start: channelSamples[0], count: Int(audioBuffer.frameLength))
            let rootMeanSquare = MicrophoneLevelMath.rootMeanSquare(of: firstChannelSamples)
            onLevelMeasured(MicrophoneLevelMath.normalizedLevel(rootMeanSquare: rootMeanSquare))
        }
    }
}
