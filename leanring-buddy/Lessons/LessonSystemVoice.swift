//
//  LessonSystemVoice.swift
//  leanring-buddy
//
//  The fallback voice for live lessons: macOS `AVSpeechSynthesizer`. It needs
//  no key and no network, so a lesson is still narrated when ElevenLabs is
//  missing or failing. `speak` returns when the line ends, which is how the
//  narrator knows to go to the next step.
//

import AVFoundation
import Foundation

@MainActor
final class LessonSystemVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var currentUtteranceIdentifier: ObjectIdentifier?
    private var finishedContinuation: CheckedContinuation<Bool, Never>?

    override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    /// Speaks `text` and returns true when it was said to the end, false when
    /// `stop()` (or another `speak`) cut it off.
    func speak(_ text: String) async -> Bool {
        stop()

        let utterance = AVSpeechUtterance(string: text)
        // The "speech speed" setting is a multiplier on the normal pace.
        let scaledRate = AVSpeechUtteranceDefaultSpeechRate * Float(HomeSettingsStore.shared.voiceSpeed)
        utterance.rate = min(max(scaledRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        currentUtteranceIdentifier = ObjectIdentifier(utterance)

        return await withCheckedContinuation { continuation in
            finishedContinuation = continuation
            speechSynthesizer.speak(utterance)
        }
    }

    func stop() {
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        resolveWaiter(finishedNaturally: false)
    }

    private func resolveWaiter(finishedNaturally: Bool) {
        currentUtteranceIdentifier = nil
        guard let continuation = finishedContinuation else { return }
        finishedContinuation = nil
        continuation.resume(returning: finishedNaturally)
    }

    // The delegate callbacks arrive off the main actor. Each one carries its
    // utterance's identity so a late callback for a line that was already
    // replaced is ignored (an identifier, because the utterance itself is not Sendable).
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedUtteranceIdentifier = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard finishedUtteranceIdentifier == self.currentUtteranceIdentifier else { return }
            self.resolveWaiter(finishedNaturally: true)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledUtteranceIdentifier = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard cancelledUtteranceIdentifier == self.currentUtteranceIdentifier else { return }
            self.resolveWaiter(finishedNaturally: false)
        }
    }
}
