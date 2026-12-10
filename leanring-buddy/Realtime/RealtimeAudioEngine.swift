//
//  RealtimeAudioEngine.swift
//  leanring-buddy
//
//  Full-duplex audio for the Realtime voice session: microphone capture and
//  assistant playback on ONE AVAudioEngine. Sharing the engine matters: with
//  voice processing enabled, Apple's echo canceller uses whatever the engine
//  plays as its reference signal, so the assistant's voice is removed from
//  the mic feed and doesn't trigger the server VAD or a barge-in.
//
//  The class is `nonisolated` (the app target defaults to MainActor) because
//  the tap and playback callbacks run on AVFoundation's own threads. State
//  touched from more than one thread is guarded by `playbackStateLock`;
//  capture state is only touched on the tap thread.
//

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

nonisolated final class RealtimeAudioEngine: @unchecked Sendable {

    enum AudioEngineError: LocalizedError {
        case microphoneInputFormatUnusable
        case realtimeFormatUnavailable

        var errorDescription: String? {
            switch self {
            case .microphoneInputFormatUnusable:
                return "The microphone reported an unusable audio format."
            case .realtimeFormatUnavailable:
                return "Couldn't create the 24 kHz realtime audio format."
            }
        }
    }

    /// ~40 ms of 24 kHz PCM16 mono: small enough for responsive VAD and
    /// barge-in, large enough not to flood the socket with tiny frames.
    static let microphoneChunkByteCount = 40 * RealtimeAudioFormat.bytesPerMillisecond

    /// Called on the capture thread with each PCM16 chunk and its 0...1 level.
    var onMicrophoneChunkCaptured: (@Sendable (_ pcm16Audio: Data, _ inputLevel: Float) -> Void)?
    /// Called on an AVFoundation thread when every scheduled buffer has played.
    var onPlaybackDrained: (@Sendable () -> Void)?

    private(set) var isEchoCancellationActive = false

    private let audioEngine = AVAudioEngine()
    private let assistantPlayerNode = AVAudioPlayerNode()
    private let realtimeCaptureFormat: AVAudioFormat
    private let realtimePlaybackFormat: AVAudioFormat
    private var engineConfigurationChangeObserver: NSObjectProtocol?
    private var isRunning = false
    /// Rebuilding the graph can itself post configuration-change
    /// notifications; ignoring them briefly prevents a rebuild loop.
    private var lastConfigurationChangeRebuildDate = Date.distantPast

    // Capture state: only touched on the input tap thread (or before the tap is installed).
    private var microphoneConverter: AVAudioConverter?
    private var microphoneConverterSourceFormat: AVAudioFormat?
    private var pendingMicrophonePCM16Bytes = Data()

    // Playback accounting, guarded by playbackStateLock.
    // A "run" is a stretch of back-to-back buffers; the player node is
    // restarted at the start of each run so its sample clock counts only
    // audio that is actually playing (not idle time between responses).
    private let playbackStateLock = NSLock()
    private var playbackGeneration = 0
    private var pendingScheduledBufferCount = 0
    private var framesPlayedBeforeCurrentRun: Int64 = 0
    private var framesScheduledInCurrentRun: Int64 = 0

    init() throws {
        guard let realtimeCaptureFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(RealtimeAudioFormat.sampleRate),
            channels: 1,
            interleaved: true
        ), let realtimePlaybackFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(RealtimeAudioFormat.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw AudioEngineError.realtimeFormatUnavailable
        }
        self.realtimeCaptureFormat = realtimeCaptureFormat
        self.realtimePlaybackFormat = realtimePlaybackFormat
    }

    deinit {
        if let engineConfigurationChangeObserver {
            NotificationCenter.default.removeObserver(engineConfigurationChangeObserver)
        }
    }

    // MARK: - Lifecycle

    /// Starts capture and playback. Tries voice processing (echo cancellation)
    /// first and falls back to a plain engine if the device can't do it.
    func start() throws {
        guard !isRunning else { return }

        do {
            try startEngineGraph(enableVoiceProcessing: true)
        } catch {
            print("⚠️ RealtimeAudioEngine: voice processing unavailable (\(error.localizedDescription)); continuing without echo cancellation")
            tearDownEngineGraph()
            try startEngineGraph(enableVoiceProcessing: false)
        }
        lastConfigurationChangeRebuildDate = Date()

        isRunning = true

        // A route change (headphones plugged in, default device switched)
        // stops the engine; rebuild the graph so the session keeps working.
        engineConfigurationChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { @Sendable [weak self] _ in
            self?.restartAfterConfigurationChange()
        }
    }

    func stop() {
        if let engineConfigurationChangeObserver {
            NotificationCenter.default.removeObserver(engineConfigurationChangeObserver)
            self.engineConfigurationChangeObserver = nil
        }
        flushPlayback()
        tearDownEngineGraph()
        // Leaving voice processing on keeps the system in "voice chat" mode
        // (and ducks other apps) even though we're no longer listening.
        if audioEngine.inputNode.isVoiceProcessingEnabled {
            try? audioEngine.inputNode.setVoiceProcessingEnabled(false)
        }
        isEchoCancellationActive = false
        isRunning = false
    }

    private func restartAfterConfigurationChange() {
        guard isRunning, Date().timeIntervalSince(lastConfigurationChangeRebuildDate) > 1 else { return }
        lastConfigurationChangeRebuildDate = Date()
        print("🔁 RealtimeAudioEngine: audio configuration changed, rebuilding engine")
        flushPlayback()
        tearDownEngineGraph()
        do {
            // Keep the current voice-processing mode; toggling it is what
            // tends to trigger further configuration changes.
            try startEngineGraph(enableVoiceProcessing: isEchoCancellationActive)
        } catch {
            print("⚠️ RealtimeAudioEngine: rebuild after configuration change failed: \(error.localizedDescription)")
        }
    }

    private func startEngineGraph(enableVoiceProcessing: Bool) throws {
        let inputNode = audioEngine.inputNode

        // Voice processing must be switched on before the graph is wired,
        // because it changes the input node's format.
        if inputNode.isVoiceProcessingEnabled != enableVoiceProcessing {
            try inputNode.setVoiceProcessingEnabled(enableVoiceProcessing)
        }
        if enableVoiceProcessing {
            // By default voice processing heavily ducks every other app's
            // audio; keep music and videos audible while Deskbuddy listens.
            inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                enableAdvancedDucking: false,
                duckingLevel: .min
            )
        }
        isEchoCancellationActive = enableVoiceProcessing

        let microphoneInputFormat = inputNode.outputFormat(forBus: 0)
        guard microphoneInputFormat.sampleRate > 0, microphoneInputFormat.channelCount > 0 else {
            throw AudioEngineError.microphoneInputFormatUnusable
        }

        if assistantPlayerNode.engine == nil {
            audioEngine.attach(assistantPlayerNode)
        }
        // The mixer resamples 24 kHz assistant audio to the output device rate.
        audioEngine.connect(assistantPlayerNode, to: audioEngine.mainMixerNode, format: realtimePlaybackFormat)

        resetMicrophoneConversionState()
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: microphoneInputFormat) { @Sendable [weak self] microphoneBuffer, _ in
            self?.processCapturedMicrophoneBuffer(microphoneBuffer)
        }

        audioEngine.prepare()
        try audioEngine.start()
    }

    private func tearDownEngineGraph() {
        audioEngine.inputNode.removeTap(onBus: 0)
        assistantPlayerNode.stop()
        audioEngine.stop()
    }

    // MARK: - Capture

    private func resetMicrophoneConversionState() {
        microphoneConverter = nil
        microphoneConverterSourceFormat = nil
        pendingMicrophonePCM16Bytes.removeAll(keepingCapacity: true)
    }

    private func processCapturedMicrophoneBuffer(_ microphoneBuffer: AVAudioPCMBuffer) {
        guard let convertedPCM16Audio = convertToRealtimePCM16(microphoneBuffer) else { return }
        pendingMicrophonePCM16Bytes.append(convertedPCM16Audio)

        while pendingMicrophonePCM16Bytes.count >= Self.microphoneChunkByteCount {
            let microphoneChunk = Data(pendingMicrophonePCM16Bytes.prefix(Self.microphoneChunkByteCount))
            pendingMicrophonePCM16Bytes.removeFirst(Self.microphoneChunkByteCount)
            onMicrophoneChunkCaptured?(microphoneChunk, Self.normalizedInputLevel(ofPCM16Audio: microphoneChunk))
        }
    }

    /// Resamples whatever the mic delivers (often 48 kHz, sometimes several
    /// channels with voice processing) to 24 kHz mono PCM16. The converter is
    /// kept between buffers so resampling stays continuous across chunk edges.
    private func convertToRealtimePCM16(_ microphoneBuffer: AVAudioPCMBuffer) -> Data? {
        if microphoneConverterSourceFormat != microphoneBuffer.format {
            // AVAudioConverter's default channel map keeps channel 0, which is
            // the processed voice channel when voice processing is on.
            microphoneConverter = AVAudioConverter(from: microphoneBuffer.format, to: realtimeCaptureFormat)
            microphoneConverterSourceFormat = microphoneBuffer.format
        }
        guard let microphoneConverter else { return nil }

        let sampleRateRatio = realtimeCaptureFormat.sampleRate / microphoneBuffer.format.sampleRate
        let outputFrameCapacity = AVAudioFrameCount((Double(microphoneBuffer.frameLength) * sampleRateRatio).rounded(.up) + 32)
        guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: realtimeCaptureFormat, frameCapacity: outputFrameCapacity) else {
            return nil
        }

        var hasSuppliedSourceBuffer = false
        var conversionError: NSError?
        let conversionStatus = microphoneConverter.convert(to: convertedBuffer, error: &conversionError) { _, inputStatus in
            if hasSuppliedSourceBuffer {
                inputStatus.pointee = .noDataNow
                return nil
            }
            hasSuppliedSourceBuffer = true
            inputStatus.pointee = .haveData
            return microphoneBuffer
        }

        guard conversionStatus != .error,
              convertedBuffer.frameLength > 0,
              let int16ChannelData = convertedBuffer.int16ChannelData else { return nil }
        return Data(bytes: int16ChannelData[0], count: Int(convertedBuffer.frameLength) * MemoryLayout<Int16>.size)
    }

    /// RMS level mapped from -50 dBFS...0 dBFS onto 0...1, so quiet rooms read
    /// near 0 and normal speech sits around 0.4-0.8 (good for meters and the
    /// barge-in speech threshold).
    static func normalizedInputLevel(ofPCM16Audio pcm16Audio: Data) -> Float {
        let sampleCount = pcm16Audio.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }

        let sumOfSquares: Double = pcm16Audio.withUnsafeBytes { rawBufferPointer in
            var runningSumOfSquares = 0.0
            for sampleIndex in 0..<sampleCount {
                let sampleValue = Double(Int16(littleEndian: rawBufferPointer.loadUnaligned(fromByteOffset: sampleIndex * 2, as: Int16.self))) / 32_768.0
                runningSumOfSquares += sampleValue * sampleValue
            }
            return runningSumOfSquares
        }

        let rootMeanSquare = (sumOfSquares / Double(sampleCount)).squareRoot()
        guard rootMeanSquare > 0 else { return 0 }
        let levelInDecibelsFullScale = 20 * log10(rootMeanSquare)
        let normalizedLevel = (levelInDecibelsFullScale + 50) / 50
        return Float(min(max(normalizedLevel, 0), 1))
    }

    // MARK: - Playback

    /// Schedules one assistant audio delta (24 kHz PCM16 mono) after whatever is already queued.
    func enqueueAssistantAudio(_ pcm16Audio: Data) {
        let frameCount = pcm16Audio.count / MemoryLayout<Int16>.size
        guard isRunning, frameCount > 0,
              let playbackBuffer = AVAudioPCMBuffer(pcmFormat: realtimePlaybackFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let floatChannelData = playbackBuffer.floatChannelData else { return }

        playbackBuffer.frameLength = AVAudioFrameCount(frameCount)
        pcm16Audio.withUnsafeBytes { rawBufferPointer in
            for frameIndex in 0..<frameCount {
                let sampleValue = Int16(littleEndian: rawBufferPointer.loadUnaligned(fromByteOffset: frameIndex * 2, as: Int16.self))
                floatChannelData[0][frameIndex] = Float(sampleValue) / 32_768.0
            }
        }

        playbackStateLock.lock()
        let startsNewPlaybackRun = pendingScheduledBufferCount == 0
        if startsNewPlaybackRun {
            // The previous run fully played, so all of it counts as heard.
            framesPlayedBeforeCurrentRun += framesScheduledInCurrentRun
            framesScheduledInCurrentRun = 0
        }
        framesScheduledInCurrentRun += Int64(frameCount)
        pendingScheduledBufferCount += 1
        let generationForThisBuffer = playbackGeneration
        playbackStateLock.unlock()

        if startsNewPlaybackRun {
            // Restarting zeroes the node's sample clock at the first frame of this run.
            assistantPlayerNode.stop()
            assistantPlayerNode.play()
        }

        assistantPlayerNode.scheduleBuffer(playbackBuffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            self?.handleScheduledBufferPlayedBack(generationForThisBuffer)
        }
    }

    /// Stops assistant audio immediately and forgets everything queued (barge-in).
    func flushPlayback() {
        playbackStateLock.lock()
        // Bumping the generation makes callbacks from the discarded buffers no-ops.
        playbackGeneration += 1
        pendingScheduledBufferCount = 0
        framesPlayedBeforeCurrentRun = 0
        framesScheduledInCurrentRun = 0
        playbackStateLock.unlock()

        assistantPlayerNode.stop()
    }

    /// Ms of assistant audio heard since the last flush. Exact within the
    /// current run (from the player's sample clock), not just per buffer.
    var playedMilliseconds: Int {
        playbackStateLock.lock()
        let framesPlayedBeforeCurrentRun = self.framesPlayedBeforeCurrentRun
        let framesScheduledInCurrentRun = self.framesScheduledInCurrentRun
        let pendingScheduledBufferCount = self.pendingScheduledBufferCount
        playbackStateLock.unlock()

        var framesPlayedInCurrentRun = framesScheduledInCurrentRun
        if pendingScheduledBufferCount > 0 {
            framesPlayedInCurrentRun = 0
            if let lastRenderTime = assistantPlayerNode.lastRenderTime,
               let playerTime = assistantPlayerNode.playerTime(forNodeTime: lastRenderTime),
               playerTime.sampleRate > 0 {
                let playerFramesAtRealtimeRate = Int64(Double(playerTime.sampleTime) * Double(RealtimeAudioFormat.sampleRate) / playerTime.sampleRate)
                framesPlayedInCurrentRun = min(max(playerFramesAtRealtimeRate, 0), framesScheduledInCurrentRun)
            }
        }

        let totalPlayedFrames = framesPlayedBeforeCurrentRun + framesPlayedInCurrentRun
        return Int(totalPlayedFrames * 1_000 / Int64(RealtimeAudioFormat.sampleRate))
    }

    private func handleScheduledBufferPlayedBack(_ bufferGeneration: Int) {
        playbackStateLock.lock()
        guard bufferGeneration == playbackGeneration, pendingScheduledBufferCount > 0 else {
            playbackStateLock.unlock()
            return
        }
        pendingScheduledBufferCount -= 1
        let didDrainAllScheduledAudio = pendingScheduledBufferCount == 0
        playbackStateLock.unlock()

        if didDrainAllScheduledAudio {
            onPlaybackDrained?()
        }
    }

    // MARK: - System output state

    /// True when the default output device is muted or its volume is zero,
    /// i.e. the user would not hear the reply.
    var isSystemOutputMuted: Bool {
        return Self.isDefaultOutputDeviceMutedOrSilent()
    }

    static func isDefaultOutputDeviceMutedOrSilent() -> Bool {
        var defaultOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
        var defaultOutputDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceIDByteSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let defaultDeviceStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultOutputDeviceAddress,
            0,
            nil,
            &deviceIDByteSize,
            &defaultOutputDeviceID
        )
        guard defaultDeviceStatus == noErr, defaultOutputDeviceID != kAudioObjectUnknown else { return false }

        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(defaultOutputDeviceID, &muteAddress) {
            var muteValue: UInt32 = 0
            var muteValueByteSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(defaultOutputDeviceID, &muteAddress, 0, nil, &muteValueByteSize, &muteValue) == noErr,
               muteValue != 0 {
                return true
            }
        }

        // The "virtual main volume" is what the menu-bar volume slider shows,
        // even on devices that only expose per-channel volume.
        var virtualMainVolumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(defaultOutputDeviceID, &virtualMainVolumeAddress) {
            var volumeScalar: Float32 = 1
            var volumeScalarByteSize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(defaultOutputDeviceID, &virtualMainVolumeAddress, 0, nil, &volumeScalarByteSize, &volumeScalar) == noErr {
                return volumeScalar <= 0.001
            }
        }

        return false
    }
}
