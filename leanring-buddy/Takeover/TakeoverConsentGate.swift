//
//  TakeoverConsentGate.swift
//  leanring-buddy
//
//  Pure state machine behind TakeoverSession. It enforces the consent rule:
//  the takeover runs only for a task the user explicitly allowed on the
//  consent card, and that consent is single-use and not transferable to a
//  different task. Every input returns the side effects the session must
//  perform, so the rules are testable without windows or event taps.
//

import Foundation

nonisolated enum TakeoverState: Equatable, Sendable {
    case idle
    case awaitingConsent(task: String)
    case running(task: String, lastAction: String)
    case finished(summary: String)
    case stopped(reason: String)
    case failed(message: String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

nonisolated enum TakeoverGateEffect: Equatable, Sendable {
    case showConsentCard(task: String)
    case hideConsentCard
    /// The user allowed this task on the card; the session should now call start(task:).
    case startConsentedTask(task: String)
    /// Begin the agent loop, overlay and interrupt monitor.
    case beginRunning(task: String)
    /// Tear down the agent loop, overlay and interrupt monitor.
    case endRunning
}

nonisolated struct TakeoverConsentGate: Sendable {
    static let startingActionLabel = "Getting started"

    private(set) var state: TakeoverState = .idle
    /// Set by Allow on the card, consumed by the next matching start.
    private(set) var consentedTask: String?

    /// The model offered a takeover: show the card for this task.
    mutating func offer(task: String) -> [TakeoverGateEffect] {
        let normalizedTask = Self.normalizedTask(task)
        guard !normalizedTask.isEmpty, !state.isRunning else { return [] }
        consentedTask = nil
        state = .awaitingConsent(task: normalizedTask)
        return [.showConsentCard(task: normalizedTask)]
    }

    /// "Allow" on the consent card.
    mutating func userAllowed() -> [TakeoverGateEffect] {
        guard case .awaitingConsent(let task) = state else { return [] }
        consentedTask = task
        return [.hideConsentCard, .startConsentedTask(task: task)]
    }

    /// "Not now" on the consent card (or Esc / timeout while it is shown).
    mutating func userDeclined() -> [TakeoverGateEffect] {
        guard case .awaitingConsent = state else { return [] }
        consentedTask = nil
        state = .stopped(reason: "Not now")
        return [.hideConsentCard]
    }

    /// A request to start driving. Without consent for exactly this task it is
    /// refused and the consent card is shown instead.
    mutating func requestStart(task: String) -> [TakeoverGateEffect] {
        let normalizedTask = Self.normalizedTask(task)
        guard !normalizedTask.isEmpty, !state.isRunning else { return [] }

        guard let consentedTask, consentedTask == normalizedTask else {
            consentedTask = nil
            state = .awaitingConsent(task: normalizedTask)
            return [.showConsentCard(task: normalizedTask)]
        }

        self.consentedTask = nil
        state = .running(task: normalizedTask, lastAction: Self.startingActionLabel)
        return [.beginRunning(task: normalizedTask)]
    }

    mutating func recordAction(_ actionLabel: String) {
        guard case .running(let task, _) = state else { return }
        state = .running(task: task, lastAction: actionLabel)
    }

    /// Esc, the user talking, the user taking the mouse, or a limit.
    mutating func stop(reason: String) -> [TakeoverGateEffect] {
        consentedTask = nil
        switch state {
        case .running:
            state = .stopped(reason: reason)
            return [.endRunning]
        case .awaitingConsent:
            state = .stopped(reason: reason)
            return [.hideConsentCard]
        case .idle, .finished, .stopped, .failed:
            return []
        }
    }

    mutating func finish(summary: String) -> [TakeoverGateEffect] {
        guard state.isRunning else { return [] }
        state = .finished(summary: summary)
        return [.endRunning]
    }

    mutating func fail(message: String) -> [TakeoverGateEffect] {
        guard state.isRunning else { return [] }
        state = .failed(message: message)
        return [.endRunning]
    }

    static func normalizedTask(_ task: String) -> String {
        task.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
}
