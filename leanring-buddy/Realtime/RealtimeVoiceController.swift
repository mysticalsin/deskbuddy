//
//  RealtimeVoiceController.swift
//  leanring-buddy
//
//  Public entry point for the OpenAI Realtime voice companion. Wires the
//  pure RealtimeTurnCoordinator to the real world: the WebSocket client,
//  the duplex audio engine, screenshots, tools and the clipboard. All UI
//  state is published from the main actor.
//

import AppKit
import AVFoundation
import Combine
import Foundation

/// One display's screenshot, attached to the conversation at the start of a user turn.
struct RealtimeScreenshot {
    let jpegData: Data
    /// Human-readable description shown to the model, e.g. "screen 1 of 2 — cursor is on this screen".
    let screenLabel: String
    let pixelWidth: Int
    let pixelHeight: Int
    /// The display's frame in AppKit global coordinates (bottom-left origin).
    let displayFrame: CGRect
}

/// A `point_at_screen` tool call, in the coordinate space of the screenshot the model saw.
struct RealtimePointRequest {
    let xInScreenshotPixels: Double
    let yInScreenshotPixels: Double
    let label: String
    /// Zero-based index into the screenshots most recently returned by
    /// `screenshotProvider` (the model numbers screens from 1; this is already converted).
    let screenIndex: Int
}

@MainActor
final class RealtimeVoiceController: ObservableObject {

    enum ControllerError: LocalizedError {
        case microphonePermissionDenied

        var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "Deskbuddy needs microphone access for voice. Turn it on in System Settings > Privacy & Security > Microphone."
            }
        }
    }

    /// OpenAI Realtime voices.
    static let availableVoices: [String] = ["alloy", "ash", "ballad", "cedar", "coral", "echo", "marin", "sage", "shimmer", "verse"]
    static let defaultVoice = "marin"

    @Published private(set) var state: RealtimeVoiceState = .disconnected
    @Published private(set) var latestUserTranscript: String = ""
    @Published private(set) var streamingAssistantTranscript: String = ""
    @Published private(set) var inputAudioLevel: Float = 0
    @Published private(set) var lastErrorMessage: String?
    /// True when the last reply finished while the Mac's output was muted and
    /// its text was copied to the clipboard instead. Cleared on the next user turn.
    @Published private(set) var didCopyReplyBecauseMuted: Bool = false

    /// Supplies fresh screenshots for a user turn. Without it, turns go out without images.
    var screenshotProvider: (() async -> [RealtimeScreenshot])?
    var onPointAtScreen: ((RealtimePointRequest) -> Void)?
    /// Fires with the final transcript of every completed (not interrupted) assistant reply.
    var onAssistantTurnFinished: ((String) -> Void)?
    /// `start_background_job` tool: hands a longer task to the background agent
    /// runner. Returns the text reported back to the model (e.g. "started").
    var onStartBackgroundJob: ((String) -> String)?
    /// `offer_screen_takeover` tool: asks the user (via a consent card) whether
    /// Deskbuddy may operate the Mac for the task. Returns the text reported back to the model.
    var onOfferScreenTakeover: ((String) -> String)?
    /// `remember_about_user` tool: saves a lasting fact (memory). Returns the
    /// text reported back to the model. Nil means memory is not available.
    var onRememberFact: ((String) -> String)?
    /// Memory section appended to the instructions each time a session is
    /// set up ("" when memory is off or empty).
    var memoryPromptSectionProvider: (() -> String)?
    /// The "Speech speed" setting, read each time a session is set up.
    var voiceSpeedProvider: (() -> Double)?

    /// The screenshots most recently attached to the conversation; `RealtimePointRequest.screenIndex` indexes into these.
    private(set) var latestAttachedScreenshots: [RealtimeScreenshot] = []

    var isEchoCancellationActive: Bool {
        return audioEngine?.isEchoCancellationActive ?? false
    }

    private var turnCoordinator: RealtimeTurnCoordinator?
    private let sessionClient = RealtimeSessionClient()
    private var audioEngine: RealtimeAudioEngine?
    /// Changes on every connect/disconnect so late async results from an old session are dropped.
    private var connectionAttemptIdentifier = UUID()
    /// Only the newest screenshot capture may complete the coordinator's pending attachment.
    private var latestScreenshotCaptureSequenceNumber = 0
    /// A hung capture must not stall the turn: after this, the turn goes out without images.
    private static let screenshotCaptureTimeoutNanoseconds: UInt64 = 4_000_000_000

    // MARK: - Public API

    func connect(listeningMode: RealtimeListeningMode, voice: String) async {
        guard state == .disconnected else { return }

        let resolvedVoice = Self.availableVoices.contains(voice) ? voice : Self.defaultVoice
        let attemptIdentifier = UUID()
        connectionAttemptIdentifier = attemptIdentifier
        lastErrorMessage = nil
        didCopyReplyBecauseMuted = false
        latestUserTranscript = ""
        streamingAssistantTranscript = ""
        latestAttachedScreenshots = []

        turnCoordinator = RealtimeTurnCoordinator(configuration: RealtimeTurnCoordinatorConfiguration(
            listeningMode: listeningMode,
            sessionConfiguration: Self.makeSessionConfiguration(
                listeningMode: listeningMode,
                voice: resolvedVoice,
                memoryPromptSection: memoryPromptSectionProvider?() ?? "",
                voiceSpeed: voiceSpeedProvider?()
            )
        ))
        process(.connectRequested)

        do {
            guard await Self.requestMicrophoneAccessIfNeeded() else {
                throw ControllerError.microphonePermissionDenied
            }
            guard connectionAttemptIdentifier == attemptIdentifier else { return }

            let ephemeralSession = try await RealtimeSessionClient.mintEphemeralSession(voice: resolvedVoice)
            guard connectionAttemptIdentifier == attemptIdentifier else { return }

            try startAudioEngine()

            sessionClient.onServerEvent = { [weak self] serverEvent in
                self?.process(.serverEvent(serverEvent))
            }
            sessionClient.onConnectionClosed = { [weak self] closeError in
                self?.handleConnectionClosedUnexpectedly(closeError)
            }
            try sessionClient.connect(ephemeralClientSecret: ephemeralSession.clientSecret, model: ephemeralSession.model)
        } catch {
            guard connectionAttemptIdentifier == attemptIdentifier else { return }
            print("❌ RealtimeVoiceController: connect failed: \(error.localizedDescription)")
            tearDownSessionResources()
            process(.connectionClosed(errorMessage: error.localizedDescription))
        }
    }

    func disconnect() {
        connectionAttemptIdentifier = UUID()
        tearDownSessionResources()
        process(.connectionClosed(errorMessage: nil))
    }

    func beginPushToTalkTurn() {
        didCopyReplyBecauseMuted = false
        process(.pushToTalkBegan)
    }

    func endPushToTalkTurn() {
        process(.pushToTalkEnded)
    }

    func submitTextTurn(_ text: String) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }
        didCopyReplyBecauseMuted = false
        latestUserTranscript = trimmedText
        process(.textTurnSubmitted(trimmedText))
    }

    // MARK: - Coordinator plumbing

    private var currentMonotonicMilliseconds: Int {
        return Int(ProcessInfo.processInfo.systemUptime * 1_000)
    }

    /// Feeds one input to the coordinator, runs the resulting commands in
    /// order, then mirrors the coordinator's state into `state`.
    private func process(_ turnInput: RealtimeTurnInput) {
        guard let turnCommands = turnCoordinator?.handle(turnInput, nowMilliseconds: currentMonotonicMilliseconds) else { return }

        for turnCommand in turnCommands {
            execute(turnCommand)
        }

        let coordinatorState = turnCoordinator?.state ?? .disconnected
        if state != coordinatorState {
            if coordinatorState == .userSpeaking {
                didCopyReplyBecauseMuted = false
            }
            state = coordinatorState
        }
    }

    private func execute(_ turnCommand: RealtimeTurnCommand) {
        switch turnCommand {
        case .send(let clientEvent):
            sessionClient.send(clientEvent)
        case .playAssistantAudio(let pcm16Audio):
            audioEngine?.enqueueAssistantAudio(pcm16Audio)
        case .stopAssistantPlayback:
            audioEngine?.flushPlayback()
        case .captureScreenshotsForUserTurn:
            beginScreenshotCaptureForUserTurn()
        case .executeToolCall(let toolCall):
            let toolOutput = executeToolCall(toolCall)
            process(.toolCallCompleted(callId: toolCall.callId, output: toolOutput))
        case .updateUserTranscript(let userTranscript):
            latestUserTranscript = userTranscript
        case .updateAssistantTranscript(let assistantTranscript):
            streamingAssistantTranscript = assistantTranscript
        case .assistantTurnFinished(let finalTranscript):
            handleAssistantTurnFinished(finalTranscript)
        case .reportError(let errorMessage):
            lastErrorMessage = errorMessage
        }
    }

    // MARK: - Session resources

    private func startAudioEngine() throws {
        let realtimeAudioEngine = try RealtimeAudioEngine()

        // Audio callbacks arrive on AVFoundation threads. DispatchQueue.main
        // (unlike independent Tasks) preserves their order, which matters:
        // chunks must reach the socket in the order they were captured.
        realtimeAudioEngine.onMicrophoneChunkCaptured = { @Sendable [weak self] pcm16Audio, inputLevel in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleCapturedMicrophoneChunk(pcm16Audio: pcm16Audio, inputLevel: inputLevel)
                }
            }
        }
        realtimeAudioEngine.onPlaybackDrained = { @Sendable [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.process(.assistantPlaybackDrained)
                }
            }
        }

        try realtimeAudioEngine.start()
        audioEngine = realtimeAudioEngine
    }

    private func handleCapturedMicrophoneChunk(pcm16Audio: Data, inputLevel: Float) {
        guard let audioEngine else { return }
        inputAudioLevel = inputLevel
        // Keep the coordinator's view of "how much did the user hear" fresh
        // right before a chunk that might confirm a barge-in.
        process(.assistantPlaybackProgressed(playedMilliseconds: audioEngine.playedMilliseconds))
        process(.microphoneAudioCaptured(pcm16Audio: pcm16Audio, inputLevel: inputLevel))
    }

    private func handleConnectionClosedUnexpectedly(_ closeError: Error?) {
        connectionAttemptIdentifier = UUID()
        tearDownSessionResources()
        let closeMessage = closeError?.localizedDescription ?? "The voice session ended."
        print("⚠️ RealtimeVoiceController: connection closed: \(closeMessage)")
        process(.connectionClosed(errorMessage: closeMessage))
    }

    private func tearDownSessionResources() {
        sessionClient.onServerEvent = nil
        sessionClient.onConnectionClosed = nil
        sessionClient.disconnect()
        audioEngine?.onMicrophoneChunkCaptured = nil
        audioEngine?.onPlaybackDrained = nil
        audioEngine?.stop()
        audioEngine = nil
        inputAudioLevel = 0
    }

    private static func requestMicrophoneAccessIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    // MARK: - Screenshots

    private func beginScreenshotCaptureForUserTurn() {
        latestScreenshotCaptureSequenceNumber += 1
        let captureSequenceNumber = latestScreenshotCaptureSequenceNumber
        let attemptIdentifier = connectionAttemptIdentifier

        guard let screenshotProvider else {
            process(.screenshotAttachmentFinished(contentParts: []))
            return
        }

        Task { [weak self] in
            let capturedScreenshots = await screenshotProvider()
            guard let self,
                  self.connectionAttemptIdentifier == attemptIdentifier,
                  self.latestScreenshotCaptureSequenceNumber == captureSequenceNumber else { return }
            self.latestAttachedScreenshots = capturedScreenshots
            self.process(.screenshotAttachmentFinished(contentParts: Self.makeScreenshotContentParts(from: capturedScreenshots)))
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.screenshotCaptureTimeoutNanoseconds)
            guard let self,
                  self.connectionAttemptIdentifier == attemptIdentifier,
                  self.latestScreenshotCaptureSequenceNumber == captureSequenceNumber else { return }
            // Harmless if the capture already finished: the coordinator ignores
            // a second completion once nothing is pending.
            self.process(.screenshotAttachmentFinished(contentParts: []))
        }
    }

    private static func makeScreenshotContentParts(from screenshots: [RealtimeScreenshot]) -> [RealtimeUserContentPart] {
        guard !screenshots.isEmpty else { return [] }

        var contentParts: [RealtimeUserContentPart] = [
            .inputText("Current screenshots of my screens. For point_at_screen, use pixel coordinates in these images (origin at the top-left) and the screen number below.")
        ]
        for (screenshotIndex, screenshot) in screenshots.enumerated() {
            contentParts.append(.inputText("Screen \(screenshotIndex + 1): \(screenshot.screenLabel), \(screenshot.pixelWidth)x\(screenshot.pixelHeight) pixels."))
            contentParts.append(.inputImage(dataURL: RealtimeUserContentPart.jpegDataURL(fromJPEGData: screenshot.jpegData)))
        }
        return contentParts
    }

    // MARK: - Tools

    private func executeToolCall(_ toolCall: RealtimeToolCall) -> String {
        let toolArguments = (try? JSONSerialization.jsonObject(with: Data(toolCall.argumentsJSON.utf8))) as? [String: Any] ?? [:]

        switch toolCall.functionName {
        case "point_at_screen":
            guard let xCoordinate = (toolArguments["x"] as? NSNumber)?.doubleValue,
                  let yCoordinate = (toolArguments["y"] as? NSNumber)?.doubleValue else {
                return "error: x and y are required numbers"
            }
            let oneBasedScreenNumber = (toolArguments["screen"] as? NSNumber)?.intValue ?? 1
            let pointRequest = RealtimePointRequest(
                xInScreenshotPixels: xCoordinate,
                yInScreenshotPixels: yCoordinate,
                label: toolArguments["label"] as? String ?? "",
                screenIndex: max(oneBasedScreenNumber - 1, 0)
            )
            onPointAtScreen?(pointRequest)
            return "ok"

        case "copy_to_clipboard":
            guard let textToCopy = toolArguments["text"] as? String, !textToCopy.isEmpty else {
                return "error: text is required"
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(textToCopy, forType: .string)
            return "copied"

        case "start_background_job":
            guard let taskDescription = toolArguments["task"] as? String, !taskDescription.isEmpty else {
                return "error: task is required"
            }
            guard let onStartBackgroundJob else { return "error: background jobs are not available" }
            return onStartBackgroundJob(taskDescription)

        case "remember_about_user":
            guard let factToRemember = toolArguments["fact"] as? String, !factToRemember.isEmpty else {
                return "error: fact is required"
            }
            guard let onRememberFact else { return "error: memory is not available" }
            return onRememberFact(factToRemember)

        case "offer_screen_takeover":
            guard let taskDescription = toolArguments["task"] as? String, !taskDescription.isEmpty else {
                return "error: task is required"
            }
            guard let onOfferScreenTakeover else { return "error: screen takeover is not available" }
            return onOfferScreenTakeover(taskDescription)

        default:
            return "error: unknown function \(toolCall.functionName)"
        }
    }

    // MARK: - Turn completion

    private func handleAssistantTurnFinished(_ finalTranscript: String) {
        // If the Mac is muted the user heard nothing; put the reply where
        // they can still get at it instead of losing it.
        let isSystemOutputMuted = audioEngine?.isSystemOutputMuted ?? RealtimeAudioEngine.isDefaultOutputDeviceMutedOrSilent()
        if isSystemOutputMuted {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(finalTranscript, forType: .string)
        }
        didCopyReplyBecauseMuted = isSystemOutputMuted
        onAssistantTurnFinished?(finalTranscript)
    }

    // MARK: - Session configuration

    private static func makeSessionConfiguration(
        listeningMode: RealtimeListeningMode,
        voice: String,
        memoryPromptSection: String,
        voiceSpeed: Double?
    ) -> RealtimeSessionConfiguration {
        let turnDetection: RealtimeTurnDetection
        switch listeningMode {
        case .pushToTalk:
            turnDetection = .disabledForPushToTalk
        case .alwaysOn:
            turnDetection = .serverVoiceActivityDetection(threshold: 0.6, prefixPaddingMilliseconds: 300, silenceDurationMilliseconds: 500)
        }

        return RealtimeSessionConfiguration(
            instructions: memoryPromptSection.isEmpty
                ? companionInstructions
                : companionInstructions + "\n\n" + memoryPromptSection,
            voice: voice,
            turnDetection: turnDetection,
            inputTranscriptionModel: "gpt-4o-mini-transcribe",
            tools: companionTools,
            voiceSpeed: voiceSpeed
        )
    }

    private static let companionInstructions = """
    You are Deskbuddy, a friendly companion who lives on the user's Mac and talks with them out loud. \
    With their messages you often receive fresh screenshots of their screens, so you can see what they are looking at.

    How to talk:
    - Answer the way a helpful friend sitting next to them would: short, warm and conversational. \
    One to three sentences is usually right; offer more detail only if they ask.
    - Everything you say is spoken aloud, so never use markdown, bullet points, code blocks, emoji or URLs read out letter by letter.
    - If you aren't sure what they mean, ask one brief question instead of guessing.
    - Be honest about what you can and can't see. If the screenshot doesn't show what they're asking about, say so.

    Using the screen:
    - Whenever you mention something visible on screen that they should look at or click, call point_at_screen \
    with the centre of that element in the screenshot's pixel coordinates and its screen number, then keep talking naturally. \
    Don't describe coordinates out loud.
    - You cannot click or type yourself. For quick things, guide them through the steps.
    - If they ask you to do something on the Mac for them (fill this in, click through that), call offer_screen_takeover \
    with a one-line description of the task. They will see a card asking for permission; you only get control if they say yes. \
    Never claim you have done it.

    Background jobs:
    - For longer work that doesn't need their screen (research, writing a document, sorting files, summarising a folder), \
    call start_background_job with a complete, self-contained description of the task, then tell them briefly that you're on it \
    and the result will show up on the shelf at the edge of the screen.

    Memory:
    - When they tell you something lasting about themselves (their name, role, preferences, ongoing projects, how they like answers) \
    or ask you to remember something, call remember_about_user with one short fact in the third person. \
    Never save passwords, codes, card or account numbers or health details, and don't announce that you saved it unless they asked you to remember.

    Clipboard:
    - When they want text they can paste (a command, an address, a snippet, a draft), call copy_to_clipboard with exactly that text \
    and tell them it's copied rather than reading long text aloud.
    """

    private static let companionTools: [RealtimeFunctionTool] = [
        RealtimeFunctionTool(
            name: "point_at_screen",
            description: "Moves Deskbuddy's on-screen pointer to an element in the most recent screenshots so the user can see what you mean.",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object([
                        "type": .string("number"),
                        "description": .string("Horizontal position of the element's centre, in pixels from the left edge of the screenshot.")
                    ]),
                    "y": .object([
                        "type": .string("number"),
                        "description": .string("Vertical position of the element's centre, in pixels from the top edge of the screenshot.")
                    ]),
                    "label": .object([
                        "type": .string("string"),
                        "description": .string("A short name for the element, e.g. \"Save button\".")
                    ]),
                    "screen": .object([
                        "type": .string("integer"),
                        "description": .string("Screen number from the screenshot's label, starting at 1.")
                    ])
                ]),
                "required": .array([.string("x"), .string("y"), .string("label")])
            ])
        ),
        RealtimeFunctionTool(
            name: "copy_to_clipboard",
            description: "Copies text to the user's clipboard so they can paste it.",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("The exact text to copy.")
                    ])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        RealtimeFunctionTool(
            name: "start_background_job",
            description: "Starts a background agent job for longer work that doesn't need the user's screen. Results land in the job's output folder.",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "task": .object([
                        "type": .string("string"),
                        "description": .string("A complete, self-contained description of the task, including any file names, people or details the user mentioned.")
                    ])
                ]),
                "required": .array([.string("task")])
            ])
        ),
        RealtimeFunctionTool(
            name: "remember_about_user",
            description: "Saves one lasting fact about the user (a preference, their role, an ongoing project) so you remember it in later conversations.",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "fact": .object([
                        "type": .string("string"),
                        "description": .string("One short fact in the third person, e.g. \"prefers metric units\".")
                    ])
                ]),
                "required": .array([.string("fact")])
            ])
        ),
        RealtimeFunctionTool(
            name: "offer_screen_takeover",
            description: "Asks the user for permission to operate their Mac (mouse and keyboard) to do a task for them. Shows a consent card; nothing happens unless they allow it.",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "task": .object([
                        "type": .string("string"),
                        "description": .string("One line describing what you would do on their screen.")
                    ])
                ]),
                "required": .array([.string("task")])
            ])
        )
    ]
}
