//
//  ElevenLabsTTSClient.swift
//  leanring-buddy
//
//  Streams text-to-speech audio from ElevenLabs and plays it back
//  through the system audio output. Uses the streaming endpoint so
//  playback begins before the full audio has been generated.
//

import AVFoundation
import Foundation

@MainActor
final class ElevenLabsTTSClient {
    private let proxyURL: URL
    private let session: URLSession

    /// The audio player for the current TTS playback. Kept alive so the
    /// audio finishes playing even if the caller doesn't hold a reference.
    private var audioPlayer: AVAudioPlayer?

    init(proxyURL: String) {
        self.proxyURL = URL(string: proxyURL)!

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: configuration)
    }

    /// Sends `text` to ElevenLabs TTS and plays the resulting audio.
    /// Throws on network or decoding errors. Cancellation-safe.
    func speakText(_ text: String) async throws {
        let audioData = try await fetchSpeechAudio(for: text)

        try Task.checkCancellation()

        let player = try AVAudioPlayer(data: audioData)
        self.audioPlayer = player
        // "Speech speed" setting. Rate has to be enabled before playback starts.
        player.enableRate = true
        player.rate = Float(HomeSettingsStore.shared.voiceSpeed)
        player.play()
        print("🔊 ElevenLabs TTS: playing \(audioData.count / 1024)KB audio")
    }

    /// Downloads the spoken audio for `text` without playing it. `speakText`
    /// uses it, and live lessons call it ahead of time so the next line can
    /// start the moment the current one ends.
    func fetchSpeechAudio(for text: String) async throws -> Data {
        var request = URLRequest(url: proxyURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        AppBundleConfiguration.applyWorkerAuthentication(to: &request)

        let body: [String: Any] = [
            "text": text,
            "model_id": "eleven_flash_v2_5",
            "voice_settings": [
                "stability": 0.5,
                "similarity_boost": 0.75
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "ElevenLabsTTS", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid response"])
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw NSError(domain: "ElevenLabsTTS", code: httpResponse.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "TTS API error (\(httpResponse.statusCode)): \(errorBody)"])
        }

        return data
    }

    /// Plays already-downloaded audio and returns when it ends: true when it
    /// played to the end, false when `stopPlayback()` (or anything else)
    /// interrupted it. Live lessons use this to know when to start the next
    /// line. `speakText` does not wait and is unchanged.
    func playAudioUntilFinished(_ audioData: Data) async throws -> Bool {
        let player = try AVAudioPlayer(data: audioData)
        // Anyone still waiting on an earlier clip is told it was interrupted.
        stopPlayback()

        audioPlayer = player
        player.enableRate = true
        player.rate = Float(HomeSettingsStore.shared.voiceSpeed)
        player.delegate = playbackFinishedDelegate

        return await withCheckedContinuation { continuation in
            playbackFinishedContinuation = continuation
            if !player.play() {
                resolvePlaybackWaiter(finishedNaturally: false)
            }
        }
    }

    /// Whether TTS audio is currently playing back.
    var isPlaying: Bool {
        audioPlayer?.isPlaying ?? false
    }

    /// Stops any in-progress playback immediately.
    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        resolvePlaybackWaiter(finishedNaturally: false)
    }

    // MARK: - Completion-aware playback (live lessons)

    /// Resumed once when the clip passed to `playAudioUntilFinished` ends or is stopped.
    private var playbackFinishedContinuation: CheckedContinuation<Bool, Never>?

    private lazy var playbackFinishedDelegate: PlaybackFinishedDelegate = {
        let delegate = PlaybackFinishedDelegate()
        delegate.onPlayerFinished = { [weak self] finishedPlayer, finishedSuccessfully in
            // A callback from a clip that was already replaced or stopped must
            // not end the clip that is playing now.
            guard let self, finishedPlayer === self.audioPlayer else { return }
            self.resolvePlaybackWaiter(finishedNaturally: finishedSuccessfully)
        }
        return delegate
    }()

    private func resolvePlaybackWaiter(finishedNaturally: Bool) {
        guard let continuation = playbackFinishedContinuation else { return }
        playbackFinishedContinuation = nil
        continuation.resume(returning: finishedNaturally)
    }

    /// AVAudioPlayer reports completion through a delegate, which needs an NSObject.
    private final class PlaybackFinishedDelegate: NSObject, AVAudioPlayerDelegate {
        var onPlayerFinished: (@MainActor (AVAudioPlayer, Bool) -> Void)?

        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            Task { @MainActor in
                self.onPlayerFinished?(player, flag)
            }
        }
    }
}
