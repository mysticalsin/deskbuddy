//
//  TakeoverSession.swift
//  leanring-buddy
//
//  Integrator API for "screen takeover": Deskbuddy operating the Mac with the
//  Claude computer-use toolset, only after the user says yes on a card.
//
//  Flow: the voice companion ends an offer with [TAKEOVER:<task>]
//  (TakeoverTagParser) → integrator calls offer(task:) → consent card →
//  Allow → start(task:) → agent loop:
//    screenshot → Messages API (computer_toolset_20260801) → run the batch of
//    actions → tool_results (screenshots as images) → repeat,
//  for at most 40 model turns and 10 minutes, checking for Esc / hand-back
//  between every action. Esc, the user talking (integrator calls
//  handBack(reason:)), or the user moving / clicking the mouse ends it.
//  The consent rules themselves live in the pure TakeoverConsentGate.
//

import AppKit
import Combine
import Foundation

@MainActor
final class TakeoverSession: ObservableObject {
    @Published private(set) var state: TakeoverState = .idle

    /// Called once whenever a session that was offered or running ends, with
    /// a plain sentence for the voice companion: the model's summary when it
    /// finished, otherwise why it stopped or failed.
    var onFinished: ((String) -> Void)?

    /// Headers that authenticate worker requests. Defaults to the app token
    /// (`X-App-Token`) exactly as AppBundleConfiguration applies it.
    var workerAuthHeadersProvider: () async -> [String: String] = {
        var headerCarrierRequest = URLRequest(url: URL(string: "https://worker.invalid")!)
        AppBundleConfiguration.applyWorkerAuthentication(to: &headerCarrierRequest)
        return headerCarrierRequest.allHTTPHeaderFields ?? [:]
    }

    /// Display to drive; nil means the one under the pointer when the session starts.
    var preferredDisplayIdentifier: CGDirectDisplayID?

    /// Text to append to the voice companion's system prompt.
    static let modelTakeoverInstructions: String = TakeoverPrompts.voiceCompanionInstructions

    static let maximumModelTurnCount = 40
    static let maximumSessionDuration: Duration = .seconds(10 * 60)
    static let takeoverModelUserDefaultsKey = "takeoverModel"
    private static let messagesRequestTimeout: TimeInterval = 180
    private static let retryDelayAfterTransientFailure: Duration = .seconds(2)

    private var consentGate = TakeoverConsentGate()
    private let consentCardController = TakeoverConsentCardPanelController()
    private let overlayWindowManager = TakeoverOverlayWindowManager()
    private let escapeInterruptMonitor = EscapeInterruptMonitor()
    private let computerActionExecutor = ComputerActionExecutor()
    private var handBackDetector = TakeoverHandBackDetector()
    private var agentLoopTask: Task<Void, Never>?
    private let messagesURLSession: URLSession
    private var isOutcomeReportPending = false
    private var didCurrentSessionRun = false

    init() {
        let sessionConfiguration = URLSessionConfiguration.default
        sessionConfiguration.timeoutIntervalForRequest = Self.messagesRequestTimeout
        sessionConfiguration.timeoutIntervalForResource = Self.messagesRequestTimeout
        messagesURLSession = URLSession(configuration: sessionConfiguration)

        escapeInterruptMonitor.onEscapePressed = { [weak self] in
            self?.handBack(reason: "You pressed Esc")
        }
        escapeInterruptMonitor.onUserMouseEvent = { [weak self] userMouseEventKind, userCursorLocation in
            guard let self, self.state.isRunning else { return }
            if self.handBackDetector.isHandBack(
                userMouseEventKind: userMouseEventKind,
                at: userCursorLocation,
                timestamp: ProcessInfo.processInfo.systemUptime
            ) {
                self.handBack(reason: userMouseEventKind == .click ? "You clicked, so you have control again" : "You moved the mouse, so you have control again")
            }
        }
        computerActionExecutor.onAgentWillMoveCursor = { [weak self] agentCursorLocation in
            self?.handBackDetector.agentMovedCursor(to: agentCursorLocation, timestamp: ProcessInfo.processInfo.systemUptime)
        }
    }

    // MARK: - Public API

    /// The model offered a takeover: show the consent card.
    func offer(task: String) {
        apply(consentGate.offer(task: task))
    }

    /// Starts driving, but only for a task the user allowed on the card.
    /// Otherwise the state moves to `awaitingConsent` and the card is shown.
    /// When it starts, this returns after the session has ended.
    func start(task: String) async {
        apply(consentGate.requestStart(task: task))
        if let agentLoopTask {
            await agentLoopTask.value
        }
    }

    /// Ends an offer or a running session now (Esc, the user talking, the
    /// user taking the mouse). Safe to call at any time.
    func handBack(reason: String) {
        apply(consentGate.stop(reason: reason))
    }

    // MARK: - Gate effects

    private func apply(_ gateEffects: [TakeoverGateEffect]) {
        syncPublishedStateWithGate()

        for gateEffect in gateEffects {
            switch gateEffect {
            case .showConsentCard(let task):
                consentCardController.present(task: task) { [weak self] didAllow in
                    guard let self else { return }
                    self.apply(didAllow ? self.consentGate.userAllowed() : self.consentGate.userDeclined())
                }
            case .hideConsentCard:
                consentCardController.dismiss()
            case .startConsentedTask(let task):
                Task { @MainActor [weak self] in
                    await self?.start(task: task)
                }
            case .beginRunning(let task):
                beginRunning(task: task)
            case .endRunning:
                endRunning()
            }
        }

        // An effect (e.g. a failed beginRunning) may have moved the gate on.
        syncPublishedStateWithGate()
        reportOutcomeIfSessionEnded()
    }

    /// Copies the gate's state and remembers that an offer/run is in flight,
    /// so its ending is reported exactly once.
    private func syncPublishedStateWithGate() {
        state = consentGate.state
        switch state {
        case .awaitingConsent:
            isOutcomeReportPending = true
            didCurrentSessionRun = false
        case .running:
            isOutcomeReportPending = true
            didCurrentSessionRun = true
        case .idle, .finished, .stopped, .failed:
            break
        }
    }

    private func reportOutcomeIfSessionEnded() {
        guard isOutcomeReportPending else { return }
        let outcomeSentence: String
        switch state {
        case .finished(let summary):
            outcomeSentence = summary
        case .stopped(let reason):
            outcomeSentence = didCurrentSessionRun ? "Stopped before finishing: \(reason)." : "The user did not allow it (\(reason))."
        case .failed(let message):
            outcomeSentence = "Couldn't finish: \(message)"
        case .idle, .awaitingConsent, .running:
            return
        }
        isOutcomeReportPending = false
        onFinished?(outcomeSentence)
    }

    // MARK: - Running

    private func beginRunning(task: String) {
        // Without the tap, Esc and hand-back would not work: refuse to drive.
        guard escapeInterruptMonitor.start() else {
            apply(consentGate.fail(message: "Deskbuddy needs Accessibility permission to watch for Esc while it drives."))
            return
        }
        handBackDetector.resetReference(to: computerActionExecutor.currentCursorLocation())

        let targetDisplayIdentifier = preferredDisplayIdentifier
            ?? TakeoverScreenshotProvider.displayIdentifierUnderMouse()
            ?? CGMainDisplayID()
        overlayWindowManager.updateCurrentAction(TakeoverConsentGate.startingActionLabel)
        overlayWindowManager.show(statusDisplayIdentifier: targetDisplayIdentifier)

        agentLoopTask = Task { @MainActor [weak self] in
            await self?.runAgentLoop(task: task, targetDisplayIdentifier: targetDisplayIdentifier)
        }
    }

    private func endRunning() {
        agentLoopTask?.cancel()
        agentLoopTask = nil
        computerActionExecutor.releaseEverythingHeldByAgent()
        escapeInterruptMonitor.stop()
        overlayWindowManager.hide()
    }

    private func recordAction(_ actionLabel: String) {
        consentGate.recordAction(actionLabel)
        state = consentGate.state
        overlayWindowManager.updateCurrentAction(actionLabel)
    }

    /// True while this loop should keep going: still running, not cancelled.
    private func isLoopStillWanted() -> Bool {
        state.isRunning && !Task.isCancelled
    }

    private func runAgentLoop(task: String, targetDisplayIdentifier: CGDirectDisplayID) async {
        let sessionDeadline = ContinuousClock.now + Self.maximumSessionDuration
        let requestConfiguration = TakeoverMessagesRequestConfiguration(model: Self.configuredModel())
        let shouldStopAction: () -> Bool = { [weak self] in
            guard let self else { return true }
            return !self.isLoopStillWanted() || ContinuousClock.now >= sessionDeadline
        }

        do {
            var latestScreenshot = try await TakeoverScreenshotProvider.captureScreenshot(ofDisplay: targetDisplayIdentifier)
            guard isLoopStillWanted() else { return }

            // Append-only: earlier turns are never edited, so replayed thinking
            // blocks stay valid and the cached prefix keeps hitting.
            var conversationMessages: [TakeoverJSONValue] = [
                TakeoverMessagesProtocol.initialUserMessage(
                    task: task,
                    base64EncodedScreenshot: latestScreenshot.base64EncodedImage,
                    screenshotMediaType: latestScreenshot.mediaType,
                    screenshotWidthInPixels: latestScreenshot.coordinateMapping.screenshotWidthInPixels,
                    screenshotHeightInPixels: latestScreenshot.coordinateMapping.screenshotHeightInPixels
                )
            ]

            for _ in 1...Self.maximumModelTurnCount {
                guard isLoopStillWanted() else { return }
                guard ContinuousClock.now < sessionDeadline else {
                    apply(consentGate.stop(reason: "the 10 minute limit was reached"))
                    return
                }

                recordAction("Thinking")
                let parsedResponse = try await sendMessagesRequest(configuration: requestConfiguration, conversationMessages: conversationMessages)
                guard isLoopStillWanted() else { return }
                conversationMessages.append(TakeoverMessagesProtocol.assistantMessage(contentBlocks: parsedResponse.contentBlocks))

                if parsedResponse.stopReason == "refusal" {
                    apply(consentGate.fail(message: "Claude declined to continue this task."))
                    return
                }
                if parsedResponse.toolUseCalls.isEmpty {
                    if parsedResponse.stopReason == "max_tokens" {
                        apply(consentGate.fail(message: "the reply was cut off before it finished."))
                    } else {
                        apply(consentGate.finish(summary: parsedResponse.combinedText.isEmpty ? "Done." : parsedResponse.combinedText))
                    }
                    return
                }

                var toolResultBlocks: [TakeoverJSONValue] = []
                var hasEarlierActionFailed = false

                for toolUseCall in parsedResponse.toolUseCalls {
                    // Every tool_use must get a result; after a failure the rest
                    // are answered with the documented "not executed" error.
                    if hasEarlierActionFailed {
                        toolResultBlocks.append(TakeoverMessagesProtocol.toolResultBlock(
                            toolUseIdentifier: toolUseCall.toolUseIdentifier,
                            outcome: .error(TakeoverMessagesProtocol.notExecutedAfterEarlierFailureText)
                        ))
                        continue
                    }
                    if shouldStopAction() {
                        if isLoopStillWanted() {
                            apply(consentGate.stop(reason: "the 10 minute limit was reached"))
                        }
                        return
                    }

                    let actionOutcome: TakeoverToolResultOutcome
                    do {
                        guard toolUseCall.toolsetName == TakeoverMessagesProtocol.computerToolsetName else {
                            throw TakeoverComputerActionParseError.unsupportedAction(toolUseCall.actionName)
                        }
                        let computerAction = try TakeoverComputerActionParser.parse(actionName: toolUseCall.actionName, input: toolUseCall.input)
                        recordAction(computerAction.statusLabel)

                        if computerAction == .screenshot {
                            latestScreenshot = try await TakeoverScreenshotProvider.captureScreenshot(ofDisplay: targetDisplayIdentifier)
                            actionOutcome = .screenshot(base64EncodedImage: latestScreenshot.base64EncodedImage, mediaType: latestScreenshot.mediaType)
                        } else {
                            let executionResult = await computerActionExecutor.execute(
                                computerAction,
                                coordinateMapping: latestScreenshot.coordinateMapping,
                                shouldStop: shouldStopAction
                            )
                            switch executionResult {
                            case .completed(let resultText):
                                actionOutcome = .text(resultText)
                            case .failed(let errorText):
                                actionOutcome = .error(errorText)
                            case .interrupted:
                                if isLoopStillWanted() {
                                    apply(consentGate.stop(reason: "the 10 minute limit was reached"))
                                }
                                return
                            }
                        }
                    } catch let actionParseError as TakeoverComputerActionParseError {
                        actionOutcome = .error(actionParseError.messageForModel)
                    }

                    guard isLoopStillWanted() else { return }
                    if case .error = actionOutcome { hasEarlierActionFailed = true }
                    toolResultBlocks.append(TakeoverMessagesProtocol.toolResultBlock(
                        toolUseIdentifier: toolUseCall.toolUseIdentifier,
                        outcome: actionOutcome
                    ))
                }

                conversationMessages.append(TakeoverMessagesProtocol.toolResultsUserMessage(toolResultBlocks: toolResultBlocks))
            }

            apply(consentGate.stop(reason: "the \(Self.maximumModelTurnCount) step limit was reached"))
        } catch {
            // Cancellation means someone already ended the session.
            guard isLoopStillWanted() else { return }
            apply(consentGate.fail(message: error.localizedDescription))
        }
    }

    // MARK: - Messages API (through the worker)

    private static func configuredModel() -> String {
        let configuredModel = UserDefaults.standard.string(forKey: takeoverModelUserDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let configuredModel, !configuredModel.isEmpty else {
            return TakeoverMessagesRequestConfiguration.defaultModel
        }
        return configuredModel
    }

    private func sendMessagesRequest(
        configuration: TakeoverMessagesRequestConfiguration,
        conversationMessages: [TakeoverJSONValue]
    ) async throws -> TakeoverParsedResponse {
        guard let messagesURL = URL(string: AppBundleConfiguration.workerBaseURL + "/agent/anthropic/v1/messages") else {
            throw TakeoverSessionError.invalidWorkerURL
        }

        var messagesRequest = URLRequest(url: messagesURL)
        messagesRequest.httpMethod = "POST"
        messagesRequest.timeoutInterval = Self.messagesRequestTimeout
        messagesRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let anthropicBetaHeaderValue = TakeoverMessagesProtocol.anthropicBetaHeaderValue(configuration: configuration) {
            messagesRequest.setValue(anthropicBetaHeaderValue, forHTTPHeaderField: "anthropic-beta")
        }
        for (headerName, headerValue) in await workerAuthHeadersProvider() {
            messagesRequest.setValue(headerValue, forHTTPHeaderField: headerName)
        }
        messagesRequest.httpBody = try TakeoverMessagesProtocol.requestBody(
            configuration: configuration,
            systemPrompt: TakeoverPrompts.computerUseSystemPrompt,
            conversationMessages: conversationMessages
        ).encodedData()

        // One retry for rate limits and overload; anything else fails the session.
        for attemptNumber in 1...2 {
            let (responseData, urlResponse) = try await messagesURLSession.data(for: messagesRequest)
            let statusCode = (urlResponse as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(statusCode) {
                return try TakeoverMessagesProtocol.parseResponse(responseData)
            }
            // 402 = the plan's allowance is used up: open the paywall and end
            // the session with a short message instead of the raw worker body.
            if PlanController.shared.handleWorkerResponse(statusCode: statusCode, responseBody: responseData) {
                throw TakeoverSessionError.planLimitReached
            }
            let isTransientFailure = statusCode == 429 || statusCode >= 500
            if isTransientFailure && attemptNumber == 1 {
                try await Task.sleep(for: Self.retryDelayAfterTransientFailure)
                continue
            }
            let upstreamMessage: String
            do {
                _ = try TakeoverMessagesProtocol.parseResponse(responseData)
                upstreamMessage = "HTTP \(statusCode)"
            } catch TakeoverMessagesResponseError.apiError(_, let apiErrorMessage) {
                upstreamMessage = apiErrorMessage
            } catch {
                upstreamMessage = String(data: responseData.prefix(200), encoding: .utf8) ?? "HTTP \(statusCode)"
            }
            throw TakeoverSessionError.requestFailed(statusCode: statusCode, message: upstreamMessage)
        }
        throw TakeoverSessionError.requestFailed(statusCode: 0, message: "no response")
    }
}

enum TakeoverSessionError: LocalizedError {
    case invalidWorkerURL
    case requestFailed(statusCode: Int, message: String)
    case planLimitReached

    var errorDescription: String? {
        switch self {
        case .planLimitReached:
            return "your plan's limit is reached. upgrade to keep going."
        case .invalidWorkerURL:
            return "the worker URL is not valid."
        case .requestFailed(let statusCode, let message):
            return "the model request failed (\(statusCode)): \(message)"
        }
    }
}
