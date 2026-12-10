//
//  BrowserBridgeCore.swift
//  leanring-buddy
//
//  Pure (Foundation-only) state behind the browser bridge, kept apart from
//  continuations and timers so the logic tests can drive it step by step.
//
//  `BrowserBridgeCore` is the host side of contract §2.2: which Chrome
//  profile is selected, when each profile last polled, the messages queued
//  for the selected profile, and whether a profile's next poll must return
//  at once (its `selected` value changed, or messages are waiting).
//
//  `BrowserTurnTracker` is the app side of §2.1's turn lifecycle: the task id
//  (`<jobId>/<turnNumber>`) each job's current turn uses in Chrome, which
//  turns used the browser (they get `end{tidy:true}` at turn_end), and which
//  were stopped (a timeout, or the user pressing Stop in Chrome).
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated struct BrowserProfileStatus: Equatable, Sendable {
    let profileID: String
    let lastSeen: Date
    let isSelected: Bool
    /// Polled within the freshness window.
    let isReachable: Bool
}

nonisolated struct BrowserBridgeCore: Sendable {
    /// A profile counts as connected when it polled this recently. Polls
    /// last at most 25 s, so 35 s leaves room for the host's round trip.
    static let connectionFreshnessSeconds: TimeInterval = 35

    private(set) var selectedProfileID: String?
    private(set) var lastSeenByProfileID: [String: Date] = [:]
    /// The `selected` value each profile was last told; a difference means
    /// its next poll answers at once so the host can send `ready`.
    private var lastReportedSelectedByProfileID: [String: Bool] = [:]
    private var queuedMessagesByProfileID: [String: [LocalMCPJSONValue]] = [:]
    /// The selected profile whose (re)connection still needs a `sweep`.
    private(set) var profileIDAwaitingSweep: String?

    init(selectedProfileID: String?) {
        self.selectedProfileID = selectedProfileID
    }

    struct PollRegistration: Equatable, Sendable {
        let isSelected: Bool
        /// No profile was selected, so this one became the selected one.
        let didAutoSelect: Bool
    }

    // MARK: - Polls

    /// Records a poll. The first profile to poll when none is selected
    /// becomes selected. A selected profile that was not connected (never
    /// seen, or silent for longer than the freshness window) is due a sweep.
    mutating func registerPoll(profileID: String, now: Date) -> PollRegistration {
        let wasReachableBeforeThisPoll = isProfileReachable(profileID, now: now)
        var didAutoSelect = false
        if selectedProfileID == nil {
            selectedProfileID = profileID
            didAutoSelect = true
            profileIDAwaitingSweep = profileID
        } else if selectedProfileID == profileID && !wasReachableBeforeThisPoll {
            profileIDAwaitingSweep = profileID
        }
        lastSeenByProfileID[profileID] = now
        return PollRegistration(isSelected: selectedProfileID == profileID, didAutoSelect: didAutoSelect)
    }

    /// True once for a selected profile that needs a sweep; the caller
    /// queues the sweep command.
    mutating func consumeSweepIfDue(profileID: String) -> Bool {
        guard profileIDAwaitingSweep == profileID, selectedProfileID == profileID else { return false }
        profileIDAwaitingSweep = nil
        return true
    }

    /// A poll from this profile should answer now rather than wait.
    func hasPendingResponse(profileID: String) -> Bool {
        let isSelected = selectedProfileID == profileID
        if lastReportedSelectedByProfileID[profileID] != isSelected { return true }
        return isSelected && !(queuedMessagesByProfileID[profileID] ?? []).isEmpty
    }

    /// The poll answer: the current `selected` value plus every queued
    /// message (only the selected profile ever has any). Records what this
    /// profile was told.
    mutating func takePollResponse(profileID: String) -> (isSelected: Bool, messages: [LocalMCPJSONValue]) {
        let isSelected = selectedProfileID == profileID
        lastReportedSelectedByProfileID[profileID] = isSelected
        let queuedMessages = isSelected ? (queuedMessagesByProfileID[profileID] ?? []) : []
        queuedMessagesByProfileID[profileID] = nil
        return (isSelected, queuedMessages)
    }

    // MARK: - Messages

    /// Queues a host→extension message for the selected profile. False when
    /// no profile is selected.
    @discardableResult
    mutating func enqueueForSelectedProfile(_ message: LocalMCPJSONValue) -> Bool {
        guard let selectedProfileID else { return false }
        queuedMessagesByProfileID[selectedProfileID, default: []].append(message)
        return true
    }

    /// Takes a command that was never delivered back out of the queue (it
    /// timed out). True when it was still queued.
    mutating func removeQueuedCommand(commandID: String) -> Bool {
        for (profileID, queuedMessages) in queuedMessagesByProfileID {
            if let messageIndex = queuedMessages.firstIndex(where: { $0["id"]?.stringValue == commandID }) {
                queuedMessagesByProfileID[profileID]?.remove(at: messageIndex)
                return true
            }
        }
        return false
    }

    func queuedMessages(profileID: String) -> [LocalMCPJSONValue] {
        queuedMessagesByProfileID[profileID] ?? []
    }

    // MARK: - Selection

    /// Makes `profileID` the selected profile. Returns the messages that
    /// were queued for the previously selected one; they will never be
    /// delivered, so the caller fails their commands.
    mutating func selectProfile(_ profileID: String) -> [LocalMCPJSONValue] {
        guard selectedProfileID != profileID else { return [] }
        var droppedMessages: [LocalMCPJSONValue] = []
        if let previouslySelectedProfileID = selectedProfileID {
            droppedMessages = queuedMessagesByProfileID[previouslySelectedProfileID] ?? []
            queuedMessagesByProfileID[previouslySelectedProfileID] = nil
        }
        selectedProfileID = profileID
        profileIDAwaitingSweep = profileID
        return droppedMessages
    }

    // MARK: - Connection state

    func isProfileReachable(_ profileID: String, now: Date) -> Bool {
        guard let lastSeen = lastSeenByProfileID[profileID] else { return false }
        return now.timeIntervalSince(lastSeen) <= Self.connectionFreshnessSeconds
    }

    /// The selected profile polled within the freshness window.
    func isExtensionConnected(now: Date) -> Bool {
        guard let selectedProfileID else { return false }
        return isProfileReachable(selectedProfileID, now: now)
    }

    func isAnyProfileReachable(now: Date) -> Bool {
        lastSeenByProfileID.keys.contains { isProfileReachable($0, now: now) }
    }

    /// Every profile that has polled since launch, most recent first.
    func profileStatuses(now: Date) -> [BrowserProfileStatus] {
        lastSeenByProfileID
            .map { profileID, lastSeen in
                BrowserProfileStatus(
                    profileID: profileID,
                    lastSeen: lastSeen,
                    isSelected: profileID == selectedProfileID,
                    isReachable: isProfileReachable(profileID, now: now)
                )
            }
            .sorted { $0.lastSeen > $1.lastSeen }
    }
}

// MARK: - Turn tracking

nonisolated struct BrowserTurnTracker: Sendable {
    /// `<jobId>#<turnNumber>` → the task id that turn uses in Chrome.
    private var assignedTaskIDByTurnKey: [String: String] = [:]
    /// Job id → the task id of its current turn, once that turn has sent a
    /// browser command.
    private(set) var browserUsingTaskIDByJobID: [String: String] = [:]
    /// Task ids that got `end` (or were stopped). The extension refuses a
    /// task id forever after it ended, so these are never handed out again.
    private(set) var endedTaskIDs: Set<String> = []
    private var stopReasonByTaskID: [String: String] = [:]

    init() {}

    /// The task id for this job's turn: `<jobId>/<turnNumber>`, moved past
    /// any number this session already ended. A turn number can repeat when
    /// the integrator derives it from history that a cancelled turn didn't
    /// add to; reusing an ended id would lock the new turn out of Chrome.
    mutating func taskID(forJobID jobID: String, turnNumber: Int) -> String {
        let turnKey = "\(jobID)#\(turnNumber)"
        if let assignedTaskID = assignedTaskIDByTurnKey[turnKey] {
            return assignedTaskID
        }
        let otherAssignedTaskIDs = Set(assignedTaskIDByTurnKey.values)
        var candidateTurnNumber = max(turnNumber, 1)
        while endedTaskIDs.contains("\(jobID)/\(candidateTurnNumber)")
                || otherAssignedTaskIDs.contains("\(jobID)/\(candidateTurnNumber)") {
            candidateTurnNumber += 1
        }
        let newTaskID = "\(jobID)/\(candidateTurnNumber)"
        assignedTaskIDByTurnKey[turnKey] = newTaskID
        return newTaskID
    }

    mutating func markBrowserUsed(jobID: String, taskID: String) {
        browserUsingTaskIDByJobID[jobID] = taskID
    }

    /// Why this task can no longer use Chrome, or nil.
    func stopReason(taskID: String) -> String? {
        stopReasonByTaskID[taskID]
    }

    /// The job's turn ended. Returns the task id to send `end{tidy:true}`
    /// for: only when the turn used the browser and wasn't already ended.
    mutating func turnEnded(jobID: String) -> String? {
        let browserUsingTaskID = browserUsingTaskIDByJobID.removeValue(forKey: jobID)
        // Forget this job's turn assignments so its next turn gets a fresh id.
        for (turnKey, assignedTaskID) in assignedTaskIDByTurnKey where assignedTaskID.hasPrefix(jobID + "/") {
            assignedTaskIDByTurnKey[turnKey] = nil
            endedTaskIDs.insert(assignedTaskID)
        }
        guard let browserUsingTaskID else { return nil }
        let wasAlreadyEnded = stopReasonByTaskID[browserUsingTaskID] != nil
        endedTaskIDs.insert(browserUsingTaskID)
        return wasAlreadyEnded ? nil : browserUsingTaskID
    }

    /// Ends one task now (a timeout's `end{tidy:false}`, or an explicit end).
    mutating func markEnded(taskID: String, reason: String) {
        endedTaskIDs.insert(taskID)
        if stopReasonByTaskID[taskID] == nil {
            stopReasonByTaskID[taskID] = reason
        }
    }

    /// The user pressed Stop in Chrome: every turn using the browser is
    /// stopped. Returns those task ids.
    mutating func stopAllBrowserUsingTasks(reason: String) -> [String] {
        let stoppedTaskIDs = liveTaskIDs
        for stoppedTaskID in stoppedTaskIDs {
            markEnded(taskID: stoppedTaskID, reason: reason)
        }
        return stoppedTaskIDs
    }

    /// Turns that used the browser and haven't ended: the `running` list
    /// for a sweep.
    var liveTaskIDs: [String] {
        browserUsingTaskIDByJobID.values
            .filter { !endedTaskIDs.contains($0) }
            .sorted()
    }
}
