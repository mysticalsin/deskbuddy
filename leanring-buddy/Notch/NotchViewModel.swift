//
//  NotchViewModel.swift
//  leanring-buddy
//
//  State behind the notch surfaces. The integrator (CompanionManager wiring)
//  pushes activity, transcript, streamed response text and the mic level in,
//  and receives the user's intents (typed chat, unmute, stop) through the
//  callbacks. NotchWindowManager reports pointer hover so a finished reply is
//  not folded away while the user is reading it.
//

import Combine
import Foundation

enum NotchActivity: Equatable {
    case idle
    case listening
    case thinking
    case speaking
    case copiedReplyBecauseMuted
    case error(String)
}

@MainActor
final class NotchViewModel: ObservableObject {
    /// How long a finished reply (or a terminal muted/error state) stays
    /// visible before the notch folds back to idle.
    static let autoCollapseDelay: TimeInterval = 4

    @Published var activity: NotchActivity = .idle {
        didSet { handleActivityChange(from: oldValue, to: activity) }
    }
    @Published var userTranscriptText: String = ""
    /// Streams in token by token; the view fades in each new word.
    @Published var assistantResponseText: String = ""
    /// Normalised microphone level, 0...1. Drives the listening waveform.
    @Published var inputAudioLevel: Float = 0
    @Published var isChatComposerOpen: Bool = false {
        didSet {
            refreshExpansionState()
            if !isChatComposerOpen {
                restartAutoCollapseIfStillPending()
            }
        }
    }
    @Published var chatDraftText: String = ""

    /// Short one-off message (for example "Copied"), shown via `showTransientMessage`.
    @Published private(set) var transientMessageText: String?
    /// A proactive task suggestion waiting for "Do it" or "Not now" (nil when none).
    @Published private(set) var suggestionOfferTitle: String?
    /// True while any expanded surface should be on screen.
    @Published private(set) var isExpanded: Bool = false

    var onSubmitChatText: ((String) -> Void)?
    var onUnmuteRequested: (() -> Void)?
    var onStopRequested: (() -> Void)?
    /// The user answered the suggestion offer ("Do it" = true, "Not now" = false).
    var onSuggestionOfferAnswered: ((Bool) -> Void)?

    /// Set by NotchWindowManager from the pointer location. Hovering holds the
    /// expanded surface open; leaving restarts the collapse countdown.
    var isPointerHoveringExpandedSurface: Bool = false {
        didSet {
            guard oldValue != isPointerHoveringExpandedSurface else { return }
            if isPointerHoveringExpandedSurface {
                autoCollapseTask?.cancel()
            } else {
                restartAutoCollapseIfStillPending()
                if isTransientMessageDismissalDeferred {
                    isTransientMessageDismissalDeferred = false
                    scheduleTransientMessageDismissal(after: 1.5)
                }
            }
        }
    }

    /// True after a reply finished (activity went back to idle) while its text
    /// is still shown, or while a muted/error state is on screen.
    private var isAwaitingAutoCollapse = false
    private var autoCollapseTask: Task<Void, Never>?
    private var transientMessageDismissTask: Task<Void, Never>?
    private var suggestionOfferDismissTask: Task<Void, Never>?
    /// How long an unanswered suggestion stays on the notch.
    private static let suggestionOfferLifetime: TimeInterval = 30
    /// The transient message's time ran out while the pointer was on the
    /// surface; it is dismissed shortly after the pointer leaves.
    private var isTransientMessageDismissalDeferred = false

    // MARK: - Public API

    func openChatComposer() {
        isChatComposerOpen = true
    }

    func closeChatComposer() {
        isChatComposerOpen = false
    }

    func showTransientMessage(_ text: String, duration: TimeInterval) {
        transientMessageText = text
        isTransientMessageDismissalDeferred = false
        refreshExpansionState()
        scheduleTransientMessageDismissal(after: duration)
    }

    /// Offers a task suggestion with "Do it" / "Not now" buttons. It stays up
    /// until answered, or until `suggestionOfferLifetime` passes.
    func showSuggestionOffer(title: String) {
        suggestionOfferTitle = title
        refreshExpansionState()
        suggestionOfferDismissTask?.cancel()
        suggestionOfferDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.suggestionOfferLifetime))
            guard !Task.isCancelled, let self, self.suggestionOfferTitle != nil else { return }
            self.answerSuggestionOffer(accepted: false)
        }
    }

    func answerSuggestionOffer(accepted: Bool) {
        guard suggestionOfferTitle != nil else { return }
        suggestionOfferDismissTask?.cancel()
        suggestionOfferTitle = nil
        refreshExpansionState()
        onSuggestionOfferAnswered?(accepted)
    }

    /// Sends the trimmed draft (if any) and closes the composer so the reply
    /// has the surface and keyboard focus returns to the user's app.
    func submitChatDraft() {
        let trimmedChatDraftText = chatDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChatDraftText.isEmpty else { return }
        chatDraftText = ""
        userTranscriptText = trimmedChatDraftText
        assistantResponseText = ""
        // A previous reply's pending collapse must not fold the new turn.
        isAwaitingAutoCollapse = false
        autoCollapseTask?.cancel()
        // The integrator normally sets activity to .thinking inside this
        // callback, so the surface stays expanded when the composer closes.
        onSubmitChatText?(trimmedChatDraftText)
        closeChatComposer()
    }

    func requestStop() {
        onStopRequested?()
    }

    func requestUnmute() {
        onUnmuteRequested?()
    }

    // MARK: - Expansion and auto-collapse

    private func handleActivityChange(from previousActivity: NotchActivity, to newActivity: NotchActivity) {
        guard previousActivity != newActivity else { return }

        switch newActivity {
        case .idle:
            let wasTurnInProgress = previousActivity == .thinking || previousActivity == .speaking
            let hasTextToKeepShowing = !assistantResponseText.isEmpty || !userTranscriptText.isEmpty
            if wasTurnInProgress && hasTextToKeepShowing {
                // Keep the finished reply readable for a moment instead of
                // folding the notch the instant speech ends.
                beginAutoCollapseCountdown()
            } else {
                isAwaitingAutoCollapse = false
                autoCollapseTask?.cancel()
            }
        case .copiedReplyBecauseMuted, .error:
            beginAutoCollapseCountdown()
        case .listening, .thinking, .speaking:
            isAwaitingAutoCollapse = false
            autoCollapseTask?.cancel()
        }

        refreshExpansionState()
    }

    private func beginAutoCollapseCountdown() {
        isAwaitingAutoCollapse = true
        restartAutoCollapseIfStillPending()
    }

    private func restartAutoCollapseIfStillPending() {
        autoCollapseTask?.cancel()
        guard isAwaitingAutoCollapse else { return }
        guard !isChatComposerOpen, !isPointerHoveringExpandedSurface else { return }

        autoCollapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.autoCollapseDelay))
            guard !Task.isCancelled else { return }
            self?.collapseToIdleIfAllowed()
        }
    }

    private func collapseToIdleIfAllowed() {
        guard isAwaitingAutoCollapse, !isChatComposerOpen, !isPointerHoveringExpandedSurface else { return }
        isAwaitingAutoCollapse = false
        // Assigning .idle from a terminal state does not restart the countdown:
        // handleActivityChange only does that when coming from thinking/speaking.
        activity = .idle
        userTranscriptText = ""
        assistantResponseText = ""
        refreshExpansionState()
    }

    private func scheduleTransientMessageDismissal(after duration: TimeInterval) {
        transientMessageDismissTask?.cancel()
        transientMessageDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            // While the pointer is over the surface the message stays; leaving
            // the surface schedules a short dismissal instead.
            guard !self.isPointerHoveringExpandedSurface else {
                self.isTransientMessageDismissalDeferred = true
                return
            }
            self.transientMessageText = nil
            self.refreshExpansionState()
        }
    }

    private func refreshExpansionState() {
        let shouldBeExpanded = activity != .idle
            || isChatComposerOpen
            || transientMessageText != nil
            || suggestionOfferTitle != nil
            || isAwaitingAutoCollapse
        if isExpanded != shouldBeExpanded {
            isExpanded = shouldBeExpanded
        }
    }
}
