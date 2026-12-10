//
//  BrowserBridge.swift
//  leanring-buddy
//
//  The app's end of the Chrome connection. The native browser host
//  long-polls `browser_poll` and posts `browser_reply` (contract §2.2); the
//  agent's `browser` tool sends commands through `sendCommand`, which waits
//  for the matching `result` (correlated by `id`) or a timeout.
//
//  Waiting is done with continuations, never by blocking a thread, so a 25 s
//  long poll and several in-flight commands share the main actor without
//  holding up anything else. The bookkeeping itself lives in the pure
//  `BrowserBridgeCore` and `BrowserTurnTracker`.
//
//  Settings (UserDefaults): `browserSelectedProfileID`, the Chrome profile
//  that receives commands.
//

import Combine
import Foundation

@MainActor
final class BrowserBridge: ObservableObject {
    nonisolated static let selectedProfileDefaultsKey = "browserSelectedProfileID"
    nonisolated static let maximumPollWaitMilliseconds = 25_000
    /// How often the published connection state is re-checked, so the UI
    /// notices a profile that stopped polling.
    nonisolated static let connectionRefreshIntervalSeconds: Double = 5

    enum CommandOutcome: Equatable {
        case result(LocalMCPJSONValue)
        /// The extension's error text, or why the command was never sent.
        case failure(message: String)
        case timedOut
    }

    @Published private(set) var selectedProfileID: String?
    /// The selected profile polled within the last 35 s.
    @Published private(set) var isExtensionConnected = false
    @Published private(set) var profileStatuses: [BrowserProfileStatus] = []

    /// The extension asked to open the app (`openApp`): show browser settings.
    var onOpenAppRequested: (() -> Void)?
    /// The user pressed Stop in Chrome; these turns lost browser access.
    var onBrowserAccessStoppedByUser: (([String]) -> Void)?
    /// Task ids of turns still running, for the `sweep` sent when the
    /// extension (re)connects. Turns this bridge saw using Chrome are added
    /// automatically.
    var liveTaskIDsProvider: () -> [String] = { [] }

    private var core: BrowserBridgeCore
    private var turnTracker = BrowserTurnTracker()
    private let userDefaults: UserDefaults
    private let currentDate: () -> Date

    private struct WaitingPoller {
        let pollerNumber: Int
        let continuation: CheckedContinuation<LocalMCPJSONValue, Never>
        let timeoutTask: Task<Void, Never>
    }

    private struct PendingCommand {
        let operation: String
        let taskID: String?
        let continuation: CheckedContinuation<CommandOutcome, Never>
        let timeoutTask: Task<Void, Never>
    }

    private var waitingPollersByProfileID: [String: WaitingPoller] = [:]
    private var pendingCommandsByID: [String: PendingCommand] = [:]
    private var nextPollerNumber = 1
    private var nextCommandNumber = 1
    private var connectionRefreshTask: Task<Void, Never>?

    init(userDefaults: UserDefaults = .standard, currentDate: @escaping () -> Date = Date.init) {
        self.userDefaults = userDefaults
        self.currentDate = currentDate
        let storedSelectedProfileID = userDefaults.string(forKey: Self.selectedProfileDefaultsKey)
        self.core = BrowserBridgeCore(selectedProfileID: storedSelectedProfileID?.isEmpty == false ? storedSelectedProfileID : nil)
        refreshPublishedState()
    }

    // MARK: - Connection monitoring

    func startConnectionMonitoring() {
        connectionRefreshTask?.cancel()
        connectionRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.connectionRefreshIntervalSeconds))
                guard !Task.isCancelled else { return }
                self?.refreshPublishedState()
            }
        }
    }

    /// Stops monitoring and answers every waiting poll and command, so no
    /// request is left hanging when the server shuts down.
    func shutDown() {
        connectionRefreshTask?.cancel()
        connectionRefreshTask = nil
        for profileID in Array(waitingPollersByProfileID.keys) {
            finishWaitingPoller(profileID: profileID, pollerNumber: nil)
        }
        for commandID in Array(pendingCommandsByID.keys) {
            resolvePendingCommand(commandID: commandID, outcome: .failure(message: BrowserAgentToolLogic.notConnectedMessage))
        }
    }

    // MARK: - Host side: browser_poll / browser_reply

    /// `browser_poll`: answers at once when this profile has messages or its
    /// `selected` value changed since its last answer, else after
    /// `waitMilliseconds` (at most 25 s) with no messages.
    func poll(profileID: String, waitMilliseconds: Int) async -> LocalMCPJSONValue {
        let pollRegistration = core.registerPoll(profileID: profileID, now: currentDate())
        if pollRegistration.didAutoSelect {
            persistSelectedProfileID()
        }
        enqueueSweepIfDue(profileID: profileID)

        // A host that restarted (or a retried request) replaces the older
        // poll; the old one gets an empty answer and its messages stay
        // queued for this newer poll.
        if let olderPoller = waitingPollersByProfileID.removeValue(forKey: profileID) {
            olderPoller.timeoutTask.cancel()
            olderPoller.continuation.resume(returning: Self.pollResponse(isSelected: core.selectedProfileID == profileID, messages: []))
        }
        refreshPublishedState()

        let clampedWaitMilliseconds = min(max(waitMilliseconds, 0), Self.maximumPollWaitMilliseconds)
        if core.hasPendingResponse(profileID: profileID) || clampedWaitMilliseconds == 0 {
            return takePollResponse(profileID: profileID)
        }

        return await withCheckedContinuation { (pollContinuation: CheckedContinuation<LocalMCPJSONValue, Never>) in
            let pollerNumber = nextPollerNumber
            nextPollerNumber += 1
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(clampedWaitMilliseconds))
                guard !Task.isCancelled else { return }
                self?.finishWaitingPoller(profileID: profileID, pollerNumber: pollerNumber)
            }
            waitingPollersByProfileID[profileID] = WaitingPoller(
                pollerNumber: pollerNumber,
                continuation: pollContinuation,
                timeoutTask: timeoutTask
            )
        }
    }

    /// `browser_reply`: an extension→host message (EXTENSION.md §7.2).
    func reply(profileID: String, message: LocalMCPJSONValue) {
        switch message["type"]?.stringValue {
        case "result":
            guard let commandID = Self.commandIDString(message["id"]) else { return }
            if let errorText = message["error"]?.stringValue {
                resolvePendingCommand(commandID: commandID, outcome: .failure(message: errorText))
            } else {
                resolvePendingCommand(commandID: commandID, outcome: .result(message["result"] ?? .null))
            }

        case "stop":
            // Only the selected profile runs our turns; a Stop pressed in
            // another profile's popup has nothing to stop here.
            guard profileID == core.selectedProfileID else { return }
            let stopReason = "the user pressed Stop in Chrome"
            let stoppedTaskIDs = turnTracker.stopAllBrowserUsingTasks(reason: stopReason)
            failPendingCommands(forTaskIDs: Set(stoppedTaskIDs), message: BrowserAgentToolLogic.accessStoppedMessage(reason: stopReason))
            onBrowserAccessStoppedByUser?(stoppedTaskIDs)

        case "openApp":
            onOpenAppRequested?()

        default:
            break
        }
    }

    // MARK: - Profile selection

    /// Makes `profileID` the one that receives commands (the settings UI's
    /// profile picker). Both profiles' waiting polls answer at once so their
    /// hosts send the new `ready`.
    func selectProfile(_ profileID: String) {
        let droppedMessages = core.selectProfile(profileID)
        persistSelectedProfileID()
        for droppedMessage in droppedMessages {
            if let droppedCommandID = Self.commandIDString(droppedMessage["id"]) {
                resolvePendingCommand(commandID: droppedCommandID, outcome: .failure(message: BrowserAgentToolLogic.notConnectedMessage))
            }
        }
        enqueueSweepIfDue(profileID: profileID)
        for waitingProfileID in Array(waitingPollersByProfileID.keys) {
            wakeWaitingPollerIfResponsePending(profileID: waitingProfileID)
        }
        refreshPublishedState()
    }

    // MARK: - Commands

    /// Queues a command for the selected profile and waits for its result.
    /// `buildCommand` gets the correlation id to put in the message.
    func sendCommand(
        operation: String,
        taskID: String?,
        timeoutSeconds: Double,
        buildCommand: (_ commandID: String) -> LocalMCPJSONValue
    ) async -> CommandOutcome {
        guard core.isExtensionConnected(now: currentDate()) else {
            return .failure(message: BrowserAgentToolLogic.notConnectedMessage)
        }
        if let taskID, let stopReason = turnTracker.stopReason(taskID: taskID) {
            return .failure(message: BrowserAgentToolLogic.accessStoppedMessage(reason: stopReason))
        }

        let commandID = makeCommandID()
        let command = buildCommand(commandID)
        return await withCheckedContinuation { (commandContinuation: CheckedContinuation<CommandOutcome, Never>) in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                guard !Task.isCancelled else { return }
                self?.timeOutCommand(commandID: commandID)
            }
            pendingCommandsByID[commandID] = PendingCommand(
                operation: operation,
                taskID: taskID,
                continuation: commandContinuation,
                timeoutTask: timeoutTask
            )
            core.enqueueForSelectedProfile(command)
            if let selectedProfileID = core.selectedProfileID {
                wakeWaitingPollerIfResponsePending(profileID: selectedProfileID)
            }
        }
    }

    /// App Stop: tells the extension to hand every tab back to the user and
    /// stops every turn using Chrome.
    func stopBrowserAccessFromApp() {
        let stopReason = "Deskbuddy stopped browser access"
        let stoppedTaskIDs = turnTracker.stopAllBrowserUsingTasks(reason: stopReason)
        failPendingCommands(forTaskIDs: Set(stoppedTaskIDs), message: BrowserAgentToolLogic.accessStoppedMessage(reason: stopReason))
        enqueueWithoutWaiting(.object(["type": .string("stop")]))
    }

    // MARK: - Turns

    /// The Chrome task id for this job's turn (see `BrowserTurnTracker`).
    func taskID(forJobID jobID: String, turnNumber: Int) -> String {
        turnTracker.taskID(forJobID: jobID, turnNumber: turnNumber)
    }

    func markBrowserUsed(jobID: String, taskID: String) {
        turnTracker.markBrowserUsed(jobID: jobID, taskID: taskID)
    }

    func stopReason(taskID: String) -> String? {
        turnTracker.stopReason(taskID: taskID)
    }

    /// Sends `end{task, tidy}` and stops this task's browser access in the
    /// app. `tidy:false` is the timeout path: the extension only detaches.
    func end(task taskID: String, tidy: Bool, reason: String = "the turn ended") {
        turnTracker.markEnded(taskID: taskID, reason: reason)
        enqueueEndCommand(taskID: taskID, tidy: tidy)
    }

    /// A job's turn ended (its `turn_end` event, or a cancel). Sends
    /// `end{tidy:true}` when that turn used the browser.
    func turnEnded(jobID: String) {
        guard let endedTaskID = turnTracker.turnEnded(jobID: jobID) else { return }
        enqueueEndCommand(taskID: endedTaskID, tidy: true)
    }

    // MARK: - Status

    /// The `status` operation's result.
    func statusResult() -> LocalMCPJSONValue {
        let now = currentDate()
        let browserProfiles: [LocalMCPJSONValue] = core.profileStatuses(now: now).map { profileStatus in
            .object([
                "profileId": .string(profileStatus.profileID),
                "selected": .bool(profileStatus.isSelected),
                "reachable": .bool(profileStatus.isReachable),
                "lastSeenSecondsAgo": .integer(Int(now.timeIntervalSince(profileStatus.lastSeen).rounded())),
            ])
        }
        var statusObject: [String: LocalMCPJSONValue] = [
            "connected": .bool(core.isExtensionConnected(now: now)),
            "profileSelected": .bool(core.selectedProfileID != nil),
            "extensionReachable": .bool(core.isAnyProfileReachable(now: now)),
            "browsers": .array(browserProfiles),
        ]
        if !core.isExtensionConnected(now: now) {
            statusObject["message"] = .string(BrowserAgentToolLogic.notConnectedMessage)
        }
        return .object(statusObject)
    }

    /// Messages waiting for the selected profile (tests and diagnostics).
    func queuedMessagesForSelectedProfile() -> [LocalMCPJSONValue] {
        guard let selectedProfileID = core.selectedProfileID else { return [] }
        return core.queuedMessages(profileID: selectedProfileID)
    }

    var pendingCommandCount: Int { pendingCommandsByID.count }

    /// Turns currently using Chrome (for a "working" indicator).
    var liveBrowserTaskIDs: [String] { turnTracker.liveTaskIDs }

    /// Fresh check, unlike the published `isExtensionConnected` which is
    /// refreshed every few seconds.
    var isConnectedNow: Bool { core.isExtensionConnected(now: currentDate()) }

    // MARK: - Private

    private func makeCommandID() -> String {
        let commandID = "c\(nextCommandNumber)"
        nextCommandNumber += 1
        return commandID
    }

    /// `end` and `sweep` need no answer; their results arrive with an id
    /// nobody waits for and are ignored.
    private func enqueueWithoutWaiting(_ message: LocalMCPJSONValue) {
        guard core.enqueueForSelectedProfile(message), let selectedProfileID = core.selectedProfileID else { return }
        wakeWaitingPollerIfResponsePending(profileID: selectedProfileID)
    }

    private func enqueueEndCommand(taskID: String, tidy: Bool) {
        // With nothing connected there's nobody to tell; the sweep on
        // reconnect ends the task instead.
        guard core.isExtensionConnected(now: currentDate()) else { return }
        enqueueWithoutWaiting(.object([
            "type": .string("command"),
            "id": .string(makeCommandID()),
            "operation": .string("end"),
            "task": .string(taskID),
            "tidy": .bool(tidy),
        ]))
    }

    private func enqueueSweepIfDue(profileID: String) {
        guard core.consumeSweepIfDue(profileID: profileID) else { return }
        let runningTaskIDs = Set(turnTracker.liveTaskIDs + liveTaskIDsProvider())
            .filter { turnTracker.stopReason(taskID: $0) == nil && !turnTracker.endedTaskIDs.contains($0) }
            .sorted()
        core.enqueueForSelectedProfile(.object([
            "type": .string("command"),
            "id": .string(makeCommandID()),
            "operation": .string("sweep"),
            "running": .array(runningTaskIDs.map { .string($0) }),
        ]))
    }

    private func takePollResponse(profileID: String) -> LocalMCPJSONValue {
        let pollAnswer = core.takePollResponse(profileID: profileID)
        return Self.pollResponse(isSelected: pollAnswer.isSelected, messages: pollAnswer.messages)
    }

    private static func pollResponse(isSelected: Bool, messages: [LocalMCPJSONValue]) -> LocalMCPJSONValue {
        .object([
            "ready": .object(["selected": .bool(isSelected), "app": .bool(true)]),
            "messages": .array(messages),
        ])
    }

    private func wakeWaitingPollerIfResponsePending(profileID: String) {
        guard waitingPollersByProfileID[profileID] != nil, core.hasPendingResponse(profileID: profileID) else { return }
        finishWaitingPoller(profileID: profileID, pollerNumber: nil)
    }

    /// Answers the profile's waiting poll. `pollerNumber` guards against a
    /// stale timeout answering a newer poll.
    private func finishWaitingPoller(profileID: String, pollerNumber: Int?) {
        guard let waitingPoller = waitingPollersByProfileID[profileID] else { return }
        if let pollerNumber, waitingPoller.pollerNumber != pollerNumber { return }
        waitingPollersByProfileID[profileID] = nil
        waitingPoller.timeoutTask.cancel()
        waitingPoller.continuation.resume(returning: takePollResponse(profileID: profileID))
    }

    private func resolvePendingCommand(commandID: String, outcome: CommandOutcome) {
        guard let pendingCommand = pendingCommandsByID.removeValue(forKey: commandID) else { return }
        pendingCommand.timeoutTask.cancel()
        pendingCommand.continuation.resume(returning: outcome)
    }

    private func timeOutCommand(commandID: String) {
        guard pendingCommandsByID[commandID] != nil else { return }
        // Never delivered: take it out so a late poll doesn't run a command
        // the caller already gave up on.
        _ = core.removeQueuedCommand(commandID: commandID)
        resolvePendingCommand(commandID: commandID, outcome: .timedOut)
    }

    private func failPendingCommands(forTaskIDs taskIDs: Set<String>, message: String) {
        let matchingCommandIDs = pendingCommandsByID.filter { _, pendingCommand in
            pendingCommand.taskID.map(taskIDs.contains) ?? false
        }.map(\.key)
        for matchingCommandID in matchingCommandIDs {
            _ = core.removeQueuedCommand(commandID: matchingCommandID)
            resolvePendingCommand(commandID: matchingCommandID, outcome: .failure(message: message))
        }
    }

    private func persistSelectedProfileID() {
        if let selectedProfileID = core.selectedProfileID {
            userDefaults.set(selectedProfileID, forKey: Self.selectedProfileDefaultsKey)
        }
    }

    private func refreshPublishedState() {
        let now = currentDate()
        if selectedProfileID != core.selectedProfileID {
            selectedProfileID = core.selectedProfileID
        }
        let connectedNow = core.isExtensionConnected(now: now)
        if isExtensionConnected != connectedNow {
            isExtensionConnected = connectedNow
        }
        let latestProfileStatuses = core.profileStatuses(now: now)
        if profileStatuses != latestProfileStatuses {
            profileStatuses = latestProfileStatuses
        }
    }

    /// The extension echoes our string ids; accept a number too.
    private static func commandIDString(_ idValue: LocalMCPJSONValue?) -> String? {
        switch idValue {
        case .string(let idText): return idText
        case .number: return idValue?.integerValue.map { String($0) }
        default: return nil
        }
    }
}
