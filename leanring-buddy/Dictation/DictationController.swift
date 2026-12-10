//
//  DictationController.swift
//  leanring-buddy
//
//  System-wide hold-to-dictate: hold the dictation combo in any app, speak,
//  release, and the (optionally cleaned) text is inserted into the app that
//  had focus when the combo went down.
//
//  Pipeline: DictationShortcutMonitor press → capture focus target →
//  BuddyDictationManager records (its own instance, separate from the
//  companion's) → release finalizes → DictationCleanupClient (optional) →
//  TextInjectionDelivery.
//
//  The controller is self-contained; the orchestrator creates it, calls
//  start(), and observes `onDictationActivityChanged` / published state.
//

import Combine
import CoreGraphics
import Foundation

@MainActor
final class DictationController: ObservableObject {
    static let cleanupEnabledUserDefaultsKey = "dictationCleanupEnabled"
    static let languageCodeUserDefaultsKey = "dictationLanguageCode"
    static let automaticLanguageCode = "auto"

    /// True from the moment the combo goes down until the text has been
    /// delivered (or the session ended without text). Covers recording,
    /// finalizing, cleanup and insertion.
    @Published private(set) var isDictating = false
    @Published private(set) var inputAudioLevel: CGFloat = 0
    @Published private(set) var lastDictatedText: String?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var lastDeliveryResult: TextInjectionResult?

    /// Fires with `true` when a dictation session starts and `false` when it
    /// fully ends. Lets the orchestrator pause companion push-to-talk, show a
    /// waveform, etc.
    var onDictationActivityChanged: ((Bool) -> Void)?

    let shortcutMonitor: DictationShortcutMonitor
    let correctionLearner: DictationCorrectionLearner

    private let dictationManager: BuddyDictationManager
    private let cleanupClient: DictationCleanupClient
    private let textInjectionDelivery: TextInjectionDelivery
    private let userDefaults: UserDefaults

    private var isStarted = false
    private var dictationManagerCancellables = Set<AnyCancellable>()
    private var pendingDictationStartTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var currentInjectionTarget: TextInjectionTarget?
    /// Set once the transcript for the current session has been handed off
    /// to cleanup/delivery, so the "ended without text" check doesn't also
    /// end the session.
    private var hasReceivedFinalTranscriptForCurrentSession = false

    init(
        shortcutMonitor: DictationShortcutMonitor,
        dictationManager: BuddyDictationManager,
        correctionLearner: DictationCorrectionLearner,
        cleanupClient: DictationCleanupClient,
        textInjectionDelivery: TextInjectionDelivery,
        userDefaults: UserDefaults = .standard
    ) {
        self.shortcutMonitor = shortcutMonitor
        self.dictationManager = dictationManager
        self.correctionLearner = correctionLearner
        self.cleanupClient = cleanupClient
        self.textInjectionDelivery = textInjectionDelivery
        self.userDefaults = userDefaults
    }

    convenience init(shortcutMonitor: DictationShortcutMonitor) {
        self.init(
            shortcutMonitor: shortcutMonitor,
            dictationManager: BuddyDictationManager(),
            correctionLearner: DictationCorrectionLearner(),
            cleanupClient: DictationCleanupClient(),
            textInjectionDelivery: TextInjectionDelivery()
        )
    }

    convenience init() {
        self.init(shortcutMonitor: DictationShortcutMonitor())
    }

    // MARK: - Settings

    var isCleanupEnabled: Bool {
        get {
            // `object(forKey:)` so an unset key means the default (on), not false.
            userDefaults.object(forKey: Self.cleanupEnabledUserDefaultsKey) as? Bool ?? true
        }
        set {
            userDefaults.set(newValue, forKey: Self.cleanupEnabledUserDefaultsKey)
        }
    }

    /// BCP-47-ish code like "en" or "fr", or "auto" to let cleanup keep
    /// whatever language was spoken.
    var languageCode: String {
        get {
            let savedLanguageCode = userDefaults.string(forKey: Self.languageCodeUserDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let savedLanguageCode, !savedLanguageCode.isEmpty else {
                return Self.automaticLanguageCode
            }
            return savedLanguageCode
        }
        set {
            userDefaults.set(newValue, forKey: Self.languageCodeUserDefaultsKey)
        }
    }

    var activeShortcut: DictationShortcut {
        shortcutMonitor.activeShortcut
    }

    // MARK: - Lifecycle

    func start() {
        guard !isStarted else {
            // Allow callers (e.g. a permission poller) to retry the tap.
            shortcutMonitor.start()
            return
        }
        isStarted = true

        shortcutMonitor.onDictationPressed = { [weak self] in
            self?.handleDictationShortcutPressed()
        }
        shortcutMonitor.onDictationReleased = { [weak self] in
            self?.handleDictationShortcutReleased()
        }
        bindDictationManagerState()
        shortcutMonitor.start()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        shortcutMonitor.onDictationPressed = nil
        shortcutMonitor.onDictationReleased = nil
        shortcutMonitor.stop()
        dictationManagerCancellables.removeAll()

        pendingDictationStartTask?.cancel()
        pendingDictationStartTask = nil
        deliveryTask?.cancel()
        deliveryTask = nil
        dictationManager.cancelCurrentDictation(preserveDraftText: false)
        endDictationSession()
    }

    // MARK: - Shortcut handling

    private func handleDictationShortcutPressed() {
        guard !isDictating else { return }

        // Capture focus first: starting the recorder can activate our app
        // (first-run microphone prompt), which would change the frontmost app.
        currentInjectionTarget = textInjectionDelivery.captureTarget()
        hasReceivedFinalTranscriptForCurrentSession = false
        lastErrorMessage = nil
        setDictating(true)

        dictationManager.updateContextualKeyterms(correctionLearner.transcriptionKeyterms())

        pendingDictationStartTask?.cancel()
        pendingDictationStartTask = Task { [weak self] in
            guard let self else { return }
            await self.dictationManager.startPushToTalkFromKeyboardShortcut(
                currentDraftText: "",
                updateDraftText: { _ in
                    // Partial transcripts aren't shown; the text is only inserted on release.
                },
                submitDraftText: { [weak self] finalTranscript in
                    self?.handleFinalTranscript(finalTranscript)
                }
            )
            // If the recorder failed to start (permissions, network) or the
            // start was cancelled by an early release, no transcript will come.
            self.endSessionIfRecorderFinishedWithoutTranscript()
        }
    }

    private func handleDictationShortcutReleased() {
        guard isDictating else { return }

        // Same as companion push-to-talk: cancelling the start task covers a
        // release that arrives before recording actually began.
        pendingDictationStartTask?.cancel()
        pendingDictationStartTask = nil
        dictationManager.stopPushToTalkFromKeyboardShortcut()
        endSessionIfRecorderFinishedWithoutTranscript()
    }

    // MARK: - Recorder state

    private func bindDictationManagerState() {
        dictationManager.$currentAudioPowerLevel
            .sink { [weak self] currentAudioPowerLevel in
                self?.inputAudioLevel = currentAudioPowerLevel
            }
            .store(in: &dictationManagerCancellables)

        dictationManager.$isKeyboardShortcutSessionActiveOrFinalizing
            .removeDuplicates()
            .filter { isSessionActiveOrFinalizing in !isSessionActiveOrFinalizing }
            .sink { [weak self] _ in
                self?.endSessionIfRecorderFinishedWithoutTranscript()
            }
            .store(in: &dictationManagerCancellables)

        dictationManager.$lastErrorMessage
            .compactMap { $0 }
            .sink { [weak self] recorderErrorMessage in
                guard let self, self.isDictating else { return }
                self.lastErrorMessage = recorderErrorMessage
            }
            .store(in: &dictationManagerCancellables)
    }

    /// BuddyDictationManager resets its published state *before* it calls
    /// `submitDraftText`, and doesn't call it at all for an empty transcript.
    /// So the "recorder went idle" signal is checked one main-queue hop later:
    /// by then a real transcript has already arrived via `handleFinalTranscript`.
    private func endSessionIfRecorderFinishedWithoutTranscript() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isDictating,
                  !self.hasReceivedFinalTranscriptForCurrentSession,
                  !self.dictationManager.isDictationInProgress else {
                return
            }
            self.endDictationSession()
        }
    }

    // MARK: - Cleanup + delivery

    private func handleFinalTranscript(_ finalTranscript: String) {
        guard isDictating, !hasReceivedFinalTranscriptForCurrentSession else { return }
        hasReceivedFinalTranscriptForCurrentSession = true

        let rawTranscript = finalTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTranscript.isEmpty else {
            endDictationSession()
            return
        }

        let injectionTarget = currentInjectionTarget
        let shouldCleanUpTranscript = isCleanupEnabled
        let cleanupLanguageCode = languageCode
        let preferredSpellings = correctionLearner.cleanupPreferredSpellings

        deliveryTask = Task { [weak self] in
            guard let self else { return }

            let textToInsert: String
            if shouldCleanUpTranscript {
                textToInsert = await self.cleanupClient.cleanUp(
                    rawText: rawTranscript,
                    languageCode: cleanupLanguageCode,
                    dictionaryEntries: preferredSpellings
                )
            } else {
                textToInsert = rawTranscript
            }

            guard !Task.isCancelled else { return }

            let deliveryResult = await self.textInjectionDelivery.deliver(textToInsert, to: injectionTarget)
            self.lastDictatedText = textToInsert
            self.lastDeliveryResult = deliveryResult

            switch deliveryResult {
            case .insertedViaAccessibility, .pasted:
                self.lastErrorMessage = nil
            case .copiedOnly(let reason):
                self.lastErrorMessage = "copied to clipboard: \(reason)"
            case .failed(let reason):
                self.lastErrorMessage = "couldn't insert dictation: \(reason)"
            }

            self.endDictationSession()
        }
    }

    private func endDictationSession() {
        currentInjectionTarget = nil
        deliveryTask = nil
        hasReceivedFinalTranscriptForCurrentSession = false
        inputAudioLevel = 0
        setDictating(false)
    }

    private func setDictating(_ isNowDictating: Bool) {
        guard isDictating != isNowDictating else { return }
        isDictating = isNowDictating
        onDictationActivityChanged?(isNowDictating)
    }
}
