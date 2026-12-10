//
//  RealtimeTurnCoordinator.swift
//  leanring-buddy
//
//  Pure state machine for one Realtime voice session. It owns turn-taking
//  rules only: when to commit audio, when a `response.create` may be sent,
//  when user speech is long enough to interrupt the assistant, and when to
//  ask for fresh screenshots. It never touches audio hardware, sockets or
//  AppKit; it receives inputs and returns commands for the caller to run.
//  That keeps the rules unit-testable without a Mac audio stack.
//

import Foundation

nonisolated enum RealtimeVoiceState: Equatable, Sendable {
    case disconnected
    case connecting
    case listening
    case userSpeaking
    case thinking
    case assistantSpeaking
}

nonisolated enum RealtimeListeningMode: Equatable, Sendable {
    case pushToTalk
    case alwaysOn
}

nonisolated struct RealtimeToolCall: Equatable, Sendable {
    let callId: String
    let functionName: String
    let argumentsJSON: String
}

/// Everything that can happen to a session, from the server or locally.
nonisolated enum RealtimeTurnInput: Equatable, Sendable {
    case connectRequested
    case connectionClosed(errorMessage: String?)
    case serverEvent(RealtimeServerEvent)
    case pushToTalkBegan
    case pushToTalkEnded
    case textTurnSubmitted(String)
    /// One captured microphone chunk (24 kHz PCM16 mono) and its 0...1 input level.
    case microphoneAudioCaptured(pcm16Audio: Data, inputLevel: Float)
    /// Total ms of assistant audio played since playback was last stopped.
    case assistantPlaybackProgressed(playedMilliseconds: Int)
    case assistantPlaybackDrained
    /// Result of a `.captureScreenshotsForUserTurn` command (empty on failure).
    case screenshotAttachmentFinished(contentParts: [RealtimeUserContentPart])
    case toolCallCompleted(callId: String, output: String)
}

/// Side effects the caller must perform, in order.
nonisolated enum RealtimeTurnCommand: Equatable, Sendable {
    case send(RealtimeClientEvent)
    case playAssistantAudio(pcm16Audio: Data)
    case stopAssistantPlayback
    case captureScreenshotsForUserTurn
    case executeToolCall(RealtimeToolCall)
    case updateUserTranscript(String)
    case updateAssistantTranscript(String)
    case assistantTurnFinished(transcript: String)
    case reportError(String)
}

nonisolated struct RealtimeTurnCoordinatorConfiguration: Equatable, Sendable {
    var listeningMode: RealtimeListeningMode
    var sessionConfiguration: RealtimeSessionConfiguration
    /// User speech that starts while the assistant is talking must contain at
    /// least this much speech-like audio before it counts as an interruption.
    /// Shorter bursts (coughs, "mm-hm", leftover echo) are ignored.
    var bargeInMinimumSpeechMilliseconds = 250
    /// Microphone level (0...1) at or above which a chunk counts as speech-like.
    var bargeInSpeechLevelThreshold: Float = 0.3
    var screenshotMinimumIntervalMilliseconds = 3_000
    /// The API rejects commits of less than ~100 ms of audio.
    var minimumCommittableAudioMilliseconds = 100
}

nonisolated struct RealtimeTurnCoordinator {
    private enum ConnectionPhase { case disconnected, connecting, connected }

    /// What we currently believe about the user's voice in always-on mode.
    private enum UserSpeechPhase: Equatable {
        case silent
        /// Speech detected while the assistant was talking; not yet long enough to interrupt.
        case bargeInCandidate(accumulatedSpeechLikeMilliseconds: Int)
        /// Speech that counts as a real user turn.
        case acceptedTurn
    }

    let configuration: RealtimeTurnCoordinatorConfiguration

    private var connectionPhase = ConnectionPhase.disconnected
    /// The minted session starts with the server's default turn detection
    /// (which auto-creates responses). No mic audio goes up until our own
    /// `session.update` has been applied.
    private var hasSessionConfigurationBeenApplied = false

    // User input
    private var isPushToTalkHeld = false
    private var pushToTalkCapturedAudioMilliseconds = 0
    private var userSpeechPhase = UserSpeechPhase.silent
    /// Set when always-on speech ends as an accepted turn; consumed by the
    /// server's `input_audio_buffer.committed`, which follows speech_stopped.
    private var isAwaitingCommitForAcceptedSpeech = false

    // Response lifecycle
    /// True from the moment we send `response.create` (not when the server
    /// acknowledges it) until `response.done`, so two creates can never overlap.
    private var isResponseInFlight = false
    private var isAwaitingResponseCreatedAcknowledgement = false
    private var isCurrentResponseCancelled = false
    private var assistantTranscriptForCurrentResponse = ""
    private var currentResponseHasProducedAudio = false
    private var functionNamesByCallId: [String: String] = [:]

    // Queued work that needs a `response.create`
    private var queuedConversationItems: [RealtimeConversationItem] = []
    private var hasQueuedResponseRequest = false
    private var isAwaitingScreenshotAttachment = false
    private var lastScreenshotCaptureRequestMilliseconds: Int?

    // Assistant playback accounting, all in ms since playback was last stopped.
    private var currentAssistantAudioItemId: String?
    private var currentAssistantAudioItemPlaybackStartMilliseconds = 0
    private var currentAssistantAudioItemReceivedMilliseconds = 0
    private var totalScheduledAssistantAudioMilliseconds = 0
    private var totalPlayedAssistantAudioMilliseconds = 0
    private var hasUndrainedAssistantAudio = false

    init(configuration: RealtimeTurnCoordinatorConfiguration) {
        self.configuration = configuration
    }

    // MARK: - Derived state

    var state: RealtimeVoiceState {
        switch connectionPhase {
        case .disconnected: return .disconnected
        case .connecting: return .connecting
        case .connected: break
        }
        if isPushToTalkHeld || userSpeechPhase == .acceptedTurn {
            return .userSpeaking
        }
        if hasUndrainedAssistantAudio || (isResponseInFlight && currentResponseHasProducedAudio && !isCurrentResponseCancelled) {
            return .assistantSpeaking
        }
        if isResponseInFlight || hasQueuedResponseRequest {
            return .thinking
        }
        return .listening
    }

    /// Whether the controller should be streaming microphone audio upstream.
    var isMicrophoneStreamingActive: Bool {
        guard connectionPhase == .connected, hasSessionConfigurationBeenApplied else { return false }
        switch configuration.listeningMode {
        case .alwaysOn: return true
        case .pushToTalk: return isPushToTalkHeld
        }
    }

    /// Ms of the current assistant audio item the user has actually heard;
    /// this is what `conversation.item.truncate` must report.
    var playedMillisecondsOfCurrentAssistantAudioItem: Int {
        let playedSinceItemStarted = totalPlayedAssistantAudioMilliseconds - currentAssistantAudioItemPlaybackStartMilliseconds
        return min(max(playedSinceItemStarted, 0), currentAssistantAudioItemReceivedMilliseconds)
    }

    // MARK: - Input handling

    mutating func handle(_ input: RealtimeTurnInput, nowMilliseconds: Int) -> [RealtimeTurnCommand] {
        switch input {
        case .connectRequested:
            resetSessionState()
            connectionPhase = .connecting
            return []

        case .connectionClosed(let errorMessage):
            let hadAssistantAudio = hasUndrainedAssistantAudio
            resetSessionState()
            connectionPhase = .disconnected
            var commands: [RealtimeTurnCommand] = []
            if hadAssistantAudio { commands.append(.stopAssistantPlayback) }
            if let errorMessage { commands.append(.reportError(errorMessage)) }
            return commands

        case .serverEvent(let serverEvent):
            return handleServerEvent(serverEvent, nowMilliseconds: nowMilliseconds)

        case .pushToTalkBegan:
            guard connectionPhase == .connected,
                  configuration.listeningMode == .pushToTalk,
                  !isPushToTalkHeld else { return [] }
            // Pressing the key is explicit intent, so interrupt immediately (no 250 ms gate).
            var commands = interruptAssistantIfNeeded()
            isPushToTalkHeld = true
            pushToTalkCapturedAudioMilliseconds = 0
            commands.append(.send(.inputAudioBufferClear))
            commands += screenshotCommandsForUserTurnStart(nowMilliseconds: nowMilliseconds)
            return commands

        case .pushToTalkEnded:
            guard isPushToTalkHeld else { return [] }
            isPushToTalkHeld = false
            guard pushToTalkCapturedAudioMilliseconds >= configuration.minimumCommittableAudioMilliseconds else {
                // Too short to be a question (an accidental tap); drop it rather
                // than let the server reject an undersized commit.
                return [.send(.inputAudioBufferClear)]
            }
            var commands: [RealtimeTurnCommand] = [.send(.inputAudioBufferCommit)]
            hasQueuedResponseRequest = true
            commands += drainQueuedResponseIfPossible()
            return commands

        case .textTurnSubmitted(let submittedText):
            let trimmedText = submittedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard connectionPhase == .connected, !trimmedText.isEmpty else { return [] }
            var commands = screenshotCommandsForUserTurnStart(nowMilliseconds: nowMilliseconds)
            queuedConversationItems.append(.userMessage(contentParts: [.inputText(trimmedText)]))
            hasQueuedResponseRequest = true
            commands += drainQueuedResponseIfPossible()
            return commands

        case .microphoneAudioCaptured(let pcm16Audio, let inputLevel):
            return handleMicrophoneAudio(pcm16Audio: pcm16Audio, inputLevel: inputLevel, nowMilliseconds: nowMilliseconds)

        case .assistantPlaybackProgressed(let playedMilliseconds):
            totalPlayedAssistantAudioMilliseconds = playedMilliseconds
            return []

        case .assistantPlaybackDrained:
            hasUndrainedAssistantAudio = false
            return []

        case .screenshotAttachmentFinished(let contentParts):
            guard isAwaitingScreenshotAttachment else { return [] }
            isAwaitingScreenshotAttachment = false
            var commands: [RealtimeTurnCommand] = []
            if !contentParts.isEmpty && connectionPhase == .connected {
                commands.append(.send(.conversationItemCreate(.userMessage(contentParts: contentParts))))
            }
            commands += drainQueuedResponseIfPossible()
            return commands

        case .toolCallCompleted(let callId, let output):
            guard connectionPhase == .connected else { return [] }
            queuedConversationItems.append(.functionCallOutput(callId: callId, output: output))
            hasQueuedResponseRequest = true
            return drainQueuedResponseIfPossible()
        }
    }

    // MARK: - Server events

    private mutating func handleServerEvent(_ serverEvent: RealtimeServerEvent, nowMilliseconds: Int) -> [RealtimeTurnCommand] {
        switch serverEvent {
        case .sessionCreated:
            // The socket is live once the server greets us; configure it before anything else.
            connectionPhase = .connected
            return [.send(.sessionUpdate(configuration.sessionConfiguration))]

        case .sessionUpdated:
            hasSessionConfigurationBeenApplied = true
            return []

        case .unknown:
            return []

        case .inputAudioBufferSpeechStarted:
            guard configuration.listeningMode == .alwaysOn else { return [] }
            if isAssistantAudible {
                // Might be the user, might be a cough or echo: wait for the gate.
                userSpeechPhase = .bargeInCandidate(accumulatedSpeechLikeMilliseconds: 0)
                return []
            }
            // The user started talking again before any reply audio: the pending
            // answer would be stale, so cancel it and treat this as one longer turn.
            var commands = interruptAssistantIfNeeded()
            userSpeechPhase = .acceptedTurn
            commands += screenshotCommandsForUserTurnStart(nowMilliseconds: nowMilliseconds)
            return commands

        case .inputAudioBufferSpeechStopped:
            guard configuration.listeningMode == .alwaysOn else { return [] }
            // A barge-in candidate that never passed the gate is discarded here.
            isAwaitingCommitForAcceptedSpeech = (userSpeechPhase == .acceptedTurn)
            userSpeechPhase = .silent
            return []

        case .inputAudioBufferCommitted:
            guard configuration.listeningMode == .alwaysOn, isAwaitingCommitForAcceptedSpeech else { return [] }
            isAwaitingCommitForAcceptedSpeech = false
            hasQueuedResponseRequest = true
            return drainQueuedResponseIfPossible()

        case .inputAudioTranscriptionCompleted(_, let transcript):
            let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedTranscript.isEmpty ? [] : [.updateUserTranscript(trimmedTranscript)]

        case .responseCreated:
            // Also covers a response the server started on its own.
            isResponseInFlight = true
            isAwaitingResponseCreatedAcknowledgement = false
            return []

        case .responseOutputItemAdded(_, _, let itemType, let functionName, let callId):
            if itemType == "function_call", let callId, let functionName {
                functionNamesByCallId[callId] = functionName
            }
            return []

        case .responseOutputAudioDelta(_, let itemId, let pcm16Audio):
            guard !isCurrentResponseCancelled else { return [] }
            if itemId != currentAssistantAudioItemId {
                currentAssistantAudioItemId = itemId
                currentAssistantAudioItemPlaybackStartMilliseconds = totalScheduledAssistantAudioMilliseconds
                currentAssistantAudioItemReceivedMilliseconds = 0
            }
            let deltaDurationMilliseconds = RealtimeAudioFormat.durationInMilliseconds(ofPCM16ByteCount: pcm16Audio.count)
            currentAssistantAudioItemReceivedMilliseconds += deltaDurationMilliseconds
            totalScheduledAssistantAudioMilliseconds += deltaDurationMilliseconds
            hasUndrainedAssistantAudio = true
            currentResponseHasProducedAudio = true
            return [.playAssistantAudio(pcm16Audio: pcm16Audio)]

        case .responseOutputAudioTranscriptDelta(_, _, let delta):
            guard !isCurrentResponseCancelled else { return [] }
            assistantTranscriptForCurrentResponse += delta
            return [.updateAssistantTranscript(assistantTranscriptForCurrentResponse)]

        case .responseOutputAudioTranscriptDone(_, _, let transcript):
            guard !isCurrentResponseCancelled else { return [] }
            assistantTranscriptForCurrentResponse = transcript
            return [.updateAssistantTranscript(transcript)]

        case .responseFunctionCallArgumentsDone(_, _, let callId, let functionName, let argumentsJSON):
            // If the user interrupted, the model's plan is stale; don't act on it.
            guard !isCurrentResponseCancelled else { return [] }
            guard let resolvedFunctionName = functionName ?? functionNamesByCallId[callId] else {
                queuedConversationItems.append(.functionCallOutput(callId: callId, output: "error: unknown function"))
                hasQueuedResponseRequest = true
                return drainQueuedResponseIfPossible()
            }
            return [.executeToolCall(RealtimeToolCall(callId: callId, functionName: resolvedFunctionName, argumentsJSON: argumentsJSON))]

        case .responseDone(_, let status):
            var commands: [RealtimeTurnCommand] = []
            let finishedTranscript = assistantTranscriptForCurrentResponse.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isCurrentResponseCancelled && status != "cancelled" && !finishedTranscript.isEmpty {
                commands.append(.assistantTurnFinished(transcript: finishedTranscript))
            }
            isResponseInFlight = false
            isAwaitingResponseCreatedAcknowledgement = false
            commands += drainQueuedResponseIfPossible()
            return commands

        case .error(let serverError):
            return handleServerError(serverError)
        }
    }

    private mutating func handleServerError(_ serverError: RealtimeServerError) -> [RealtimeTurnCommand] {
        // Expected races (cancelling a response that just finished, truncating
        // past what the server has) are harmless and not worth surfacing.
        let harmlessErrorCodes: Set<String> = ["response_cancel_not_active", "invalid_value_truncate_audio_end_ms"]
        if let errorCode = serverError.code, harmlessErrorCodes.contains(errorCode) {
            return []
        }

        var commands: [RealtimeTurnCommand] = [.reportError(serverError.message)]
        // A `response.create` the server rejected never produces `response.done`;
        // release the in-flight flag so the queue doesn't stall forever.
        if isAwaitingResponseCreatedAcknowledgement && serverError.code != "conversation_already_has_active_response" {
            isAwaitingResponseCreatedAcknowledgement = false
            isResponseInFlight = false
            commands += drainQueuedResponseIfPossible()
        }
        return commands
    }

    // MARK: - Microphone and barge-in gate

    private mutating func handleMicrophoneAudio(pcm16Audio: Data, inputLevel: Float, nowMilliseconds: Int) -> [RealtimeTurnCommand] {
        guard isMicrophoneStreamingActive, !pcm16Audio.isEmpty else { return [] }

        let chunkDurationMilliseconds = RealtimeAudioFormat.durationInMilliseconds(ofPCM16ByteCount: pcm16Audio.count)
        if isPushToTalkHeld {
            pushToTalkCapturedAudioMilliseconds += chunkDurationMilliseconds
        }

        var commands: [RealtimeTurnCommand] = [.send(.inputAudioBufferAppend(pcm16Audio: pcm16Audio))]

        if case .bargeInCandidate(let accumulatedSpeechLikeMilliseconds) = userSpeechPhase {
            let isSpeechLikeChunk = inputLevel >= configuration.bargeInSpeechLevelThreshold
            let updatedSpeechLikeMilliseconds = accumulatedSpeechLikeMilliseconds + (isSpeechLikeChunk ? chunkDurationMilliseconds : 0)

            if !isAssistantAudible {
                // The assistant finished on its own while the user was talking:
                // no interruption needed, it's simply the user's turn now.
                userSpeechPhase = .acceptedTurn
                commands += screenshotCommandsForUserTurnStart(nowMilliseconds: nowMilliseconds)
            } else if updatedSpeechLikeMilliseconds >= configuration.bargeInMinimumSpeechMilliseconds {
                commands += interruptAssistantIfNeeded()
                userSpeechPhase = .acceptedTurn
                commands += screenshotCommandsForUserTurnStart(nowMilliseconds: nowMilliseconds)
            } else {
                userSpeechPhase = .bargeInCandidate(accumulatedSpeechLikeMilliseconds: updatedSpeechLikeMilliseconds)
            }
        }

        return commands
    }

    private var isAssistantAudible: Bool {
        return hasUndrainedAssistantAudio
            || (isResponseInFlight && currentResponseHasProducedAudio && !isCurrentResponseCancelled)
    }

    /// Cancels the in-flight response, tells the server how much of the
    /// assistant's audio was actually heard (so its memory of the conversation
    /// matches the user's), and silences local playback.
    private mutating func interruptAssistantIfNeeded() -> [RealtimeTurnCommand] {
        var commands: [RealtimeTurnCommand] = []

        if isResponseInFlight && !isCurrentResponseCancelled {
            commands.append(.send(.responseCancel))
            isCurrentResponseCancelled = true
        }

        if hasUndrainedAssistantAudio {
            if let currentAssistantAudioItemId {
                commands.append(.send(.conversationItemTruncate(
                    itemId: currentAssistantAudioItemId,
                    contentIndex: 0,
                    audioEndMilliseconds: playedMillisecondsOfCurrentAssistantAudioItem
                )))
            }
            commands.append(.stopAssistantPlayback)
            resetAssistantPlaybackAccounting()
        }

        return commands
    }

    // MARK: - Screenshots and response queue

    private mutating func screenshotCommandsForUserTurnStart(nowMilliseconds: Int) -> [RealtimeTurnCommand] {
        if let lastScreenshotCaptureRequestMilliseconds,
           nowMilliseconds - lastScreenshotCaptureRequestMilliseconds < configuration.screenshotMinimumIntervalMilliseconds {
            return []
        }
        lastScreenshotCaptureRequestMilliseconds = nowMilliseconds
        isAwaitingScreenshotAttachment = true
        return [.captureScreenshotsForUserTurn]
    }

    /// Sends every queued item plus a single `response.create`, but only when
    /// no response is in flight, the user is not mid-utterance, and the turn's
    /// screenshots (if any) have been attached, so the model always sees the
    /// screen it is being asked about. Every place that clears one of those
    /// blockers calls this again.
    private mutating func drainQueuedResponseIfPossible() -> [RealtimeTurnCommand] {
        guard connectionPhase == .connected,
              hasQueuedResponseRequest,
              !isResponseInFlight,
              !isPushToTalkHeld,
              userSpeechPhase != .acceptedTurn,
              !isAwaitingScreenshotAttachment else { return [] }

        var commands: [RealtimeTurnCommand] = queuedConversationItems.map { queuedConversationItem in
            .send(.conversationItemCreate(queuedConversationItem))
        }
        commands.append(.send(.responseCreate))
        commands.append(.updateAssistantTranscript(""))

        queuedConversationItems.removeAll()
        hasQueuedResponseRequest = false
        isResponseInFlight = true
        isAwaitingResponseCreatedAcknowledgement = true
        isCurrentResponseCancelled = false
        currentResponseHasProducedAudio = false
        assistantTranscriptForCurrentResponse = ""
        return commands
    }

    // MARK: - Resets

    private mutating func resetAssistantPlaybackAccounting() {
        currentAssistantAudioItemId = nil
        currentAssistantAudioItemPlaybackStartMilliseconds = 0
        currentAssistantAudioItemReceivedMilliseconds = 0
        totalScheduledAssistantAudioMilliseconds = 0
        totalPlayedAssistantAudioMilliseconds = 0
        hasUndrainedAssistantAudio = false
    }

    private mutating func resetSessionState() {
        hasSessionConfigurationBeenApplied = false
        isPushToTalkHeld = false
        pushToTalkCapturedAudioMilliseconds = 0
        userSpeechPhase = .silent
        isAwaitingCommitForAcceptedSpeech = false
        isResponseInFlight = false
        isAwaitingResponseCreatedAcknowledgement = false
        isCurrentResponseCancelled = false
        assistantTranscriptForCurrentResponse = ""
        currentResponseHasProducedAudio = false
        functionNamesByCallId.removeAll()
        queuedConversationItems.removeAll()
        hasQueuedResponseRequest = false
        isAwaitingScreenshotAttachment = false
        lastScreenshotCaptureRequestMilliseconds = nil
        resetAssistantPlaybackAccounting()
    }
}
