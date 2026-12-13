//
//  CompanionManager.swift
//  leanring-buddy
//
//  Central state manager for the companion voice mode. Owns the push-to-talk
//  pipeline (dictation manager + global shortcut monitor + overlay) and
//  exposes observable voice state for the panel UI.
//

import AVFoundation
import Combine
import Foundation
import PostHog
import ScreenCaptureKit
import SwiftUI

enum CompanionVoiceState {
    case idle
    case listening
    case processing
    case responding
}

/// Which voice pipeline answers push-to-talk and typed notch chat.
enum CompanionVoiceEngine: String, CaseIterable {
    /// Transcribe → Claude (with screenshots) → ElevenLabs TTS.
    case classic
    /// OpenAI Realtime speech-to-speech over a websocket (lower latency,
    /// barge-in, server-side turn detection in always-on mode).
    case realtime
}

@MainActor
final class CompanionManager: ObservableObject {
    @Published private(set) var voiceState: CompanionVoiceState = .idle
    @Published private(set) var lastTranscript: String?
    @Published private(set) var currentAudioPowerLevel: CGFloat = 0
    @Published private(set) var hasAccessibilityPermission = false
    @Published private(set) var hasScreenRecordingPermission = false
    @Published private(set) var hasMicrophonePermission = false
    @Published private(set) var hasScreenContentPermission = false

    /// Screen location (global AppKit coords) of a detected UI element the
    /// buddy should fly to and point at. Parsed from Claude's response;
    /// observed by BlueCursorView to trigger the flight animation.
    @Published var detectedElementScreenLocation: CGPoint?
    /// The display frame (global AppKit coords) of the screen the detected
    /// element is on, so BlueCursorView knows which screen overlay should animate.
    @Published var detectedElementDisplayFrame: CGRect?
    /// Custom speech bubble text for the pointing animation. When set,
    /// BlueCursorView uses this instead of a random pointer phrase.
    @Published var detectedElementBubbleText: String?

    // MARK: - Onboarding Video State (shared across all screen overlays)

    @Published var onboardingVideoPlayer: AVPlayer?
    @Published var showOnboardingVideo: Bool = false
    @Published var onboardingVideoOpacity: Double = 0.0
    private var onboardingVideoEndObserver: NSObjectProtocol?
    private var onboardingDemoTimeObserver: Any?

    // MARK: - Onboarding Prompt Bubble

    /// Text streamed character-by-character on the cursor after the onboarding video ends.
    @Published var onboardingPromptText: String = ""
    @Published var onboardingPromptOpacity: Double = 0.0
    @Published var showOnboardingPrompt: Bool = false

    // MARK: - Onboarding Music

    private var onboardingMusicPlayer: AVAudioPlayer?
    private var onboardingMusicFadeTimer: Timer?

    let buddyDictationManager = BuddyDictationManager()
    let globalPushToTalkShortcutMonitor = GlobalPushToTalkShortcutMonitor()
    let overlayWindowManager = OverlayWindowManager()

    // MARK: - Notch, Realtime Voice and Dictation

    /// State for the notch surface at the top of every screen: live status,
    /// transcripts, streamed replies and the typed chat composer.
    let notchViewModel = NotchViewModel()
    private lazy var notchWindowManager = NotchWindowManager(viewModel: notchViewModel)
    /// Double-tapping Control opens the notch chat composer from any app.
    private let controlDoubleTapMonitor = ControlDoubleTapMonitor()
    let realtimeVoiceController = RealtimeVoiceController()
    /// Hold-to-dictate into whatever text field has focus in any app.
    let dictationController = DictationController()
    private var notchAndRealtimeCancellables = Set<AnyCancellable>()
    /// Draws the model's on-screen marks (circles, arrows, notes…) paced with speech.
    let screenDrawingController = ScreenDrawingController()
    /// Pictures the companion shows when asked what something looks like ([IMAGES:query] tags).
    let imageGalleryCardWindowManager = ImageGalleryCardWindowManager()
    /// The in-flight image search for the current reply; cancelled by the next turn.
    private var imageCardSearchTask: Task<Void, Never>?
    /// Lets the model operate the Mac (computer use) for a task, but only after
    /// the user allows it on a consent card. Esc or talking hands control back.
    let takeoverSession = TakeoverSession()
    /// Longer work the companion hands off to the background agent runner;
    /// jobs show up on the edge shelf with their plan, questions and output.
    let agentJobsController = AgentJobsController()
    private lazy var agentEdgeShelfWindowManager = AgentEdgeShelfWindowManager(jobsController: agentJobsController)
    /// The app's own MCP server on 127.0.0.1: gives background jobs the
    /// `browser` (through the Chrome extension and native host), `find_jobs`
    /// and `read_job` tools.
    let localMCP = DeskbuddyLocalMCP()
    /// Composio-connected apps and the user's custom MCP connectors.
    let integrationsController = IntegrationsController()

    // MARK: - Home window, onboarding, routines and suggestions

    /// The guided first run: permissions, sign-in, try push-to-talk.
    let onboardingCoordinator = OnboardingCoordinator()
    /// Scheduled background jobs ("every weekday at 9, …").
    let routinesController = RoutinesController()
    /// Once-a-day task suggestions, offered on the notch.
    let proactiveSuggestionsController = ProactiveSuggestionsController()
    /// The settings window ("Home"): created on first use, filled with the
    /// pages other features provide.
    private lazy var homeWindowManager: HomeWindowManager = {
        let newHomeWindowManager = HomeWindowManager(
            companionManager: self,
            pageProviders: makeHomeSettingsPageProviders()
        )
        newHomeWindowManager.onPageShown = { shownPage in
            ClickyAnalytics.trackSettingsOpened(page: shownPage.rawValue)
        }
        return newHomeWindowManager
    }()
    private var p5Cancellables = Set<AnyCancellable>()
    private var lastTrackedOnboardingStep: OnboardingStep?
    /// The suggestion currently offered on the notch, if any.
    private var proactiveSuggestionBeingOffered: ProactiveSuggestion?
    private var cursorAnnouncementHideTask: Task<Void, Never>?
    /// Runs ```draw programs in a sandboxed JavaScriptCore context. Nil only if
    /// the bundled engine script is missing, in which case programs are skipped.
    private static let drawingProgramRunner = DrawingProgramRunner.loadingEngineFromBundle()
    /// Tracks the push-to-talk key while the realtime session is still
    /// connecting, so the turn only begins if the key is still held once the
    /// session is ready.
    private var isRealtimePushToTalkKeyHeld = false
    private var pendingRealtimePushToTalkStartTask: Task<Void, Never>?

    @Published private(set) var voiceEngine: CompanionVoiceEngine =
        CompanionVoiceEngine(rawValue: UserDefaults.standard.string(forKey: "companionVoiceEngine") ?? "") ?? .classic

    /// In always-on mode the realtime session listens continuously and the
    /// server decides when a turn ends; otherwise push-to-talk gates the mic.
    @Published private(set) var isRealtimeAlwaysOnListeningEnabled: Bool =
        UserDefaults.standard.bool(forKey: "isRealtimeAlwaysOnListeningEnabled")

    @Published private(set) var realtimeVoiceName: String =
        UserDefaults.standard.string(forKey: "realtimeVoiceName") ?? RealtimeVoiceController.defaultVoice

    @Published private(set) var isNotchEnabled: Bool =
        UserDefaults.standard.object(forKey: "isNotchEnabled") as? Bool ?? true

    @Published private(set) var selectedDictationShortcut: DictationShortcut = DictationShortcut.loadFromUserDefaults()

    var realtimeListeningMode: RealtimeListeningMode {
        isRealtimeAlwaysOnListeningEnabled ? .alwaysOn : .pushToTalk
    }

    // Response text is now displayed inline on the cursor overlay via
    // streamingResponseText, so no separate response overlay manager is needed.

    /// Base URL for the Cloudflare Worker proxy. All API requests route
    /// through this so keys never ship in the app binary. Configured via
    /// the `WorkerBaseURL` UserDefaults override or Info.plist key.
    private static var workerBaseURL: String { AppBundleConfiguration.workerBaseURL }

    private lazy var claudeAPI: ClaudeAPI = {
        return ClaudeAPI(proxyURL: "\(Self.workerBaseURL)/chat", model: selectedModel)
    }()

    private lazy var elevenLabsTTSClient: ElevenLabsTTSClient = {
        return ElevenLabsTTSClient(proxyURL: "\(Self.workerBaseURL)/tts")
    }()

    /// The live lesson panel and its own voice client. A separate client so the
    /// companion's `stopPlayback()` calls (every new turn) never cut a lesson
    /// line off behind the narrator's back; push-to-talk pauses the lesson explicitly.
    private lazy var lessonStagePanelManager: LessonStagePanelManager = {
        let lessonStagePanelManager = LessonStagePanelManager()
        // Hologram mode has no text box: a muted Mac's narration (and a lesson
        // failure) is shown in the notch instead.
        lessonStagePanelManager.onNarrationNotice = { [weak self] noticeText, noticeDuration in
            self?.notchViewModel.showTransientMessage(noticeText, duration: noticeDuration)
        }
        return lessonStagePanelManager
    }()
    private lazy var lessonTextToSpeechClient: ElevenLabsTTSClient = {
        return ElevenLabsTTSClient(proxyURL: "\(Self.workerBaseURL)/tts")
    }()

    /// Conversation history so Claude remembers prior exchanges within a session.
    /// Each entry is the user's transcript and Claude's response.
    private var conversationHistory: [(userTranscript: String, assistantResponse: String)] = []

    /// The currently running AI response task, if any. Cancelled when the user
    /// speaks again so a new response can begin immediately.
    private var currentResponseTask: Task<Void, Never>?

    private var shortcutTransitionCancellable: AnyCancellable?
    private var voiceStateCancellable: AnyCancellable?
    private var audioPowerCancellable: AnyCancellable?
    private var accessibilityCheckTimer: Timer?
    private var pendingKeyboardShortcutStartTask: Task<Void, Never>?
    /// Scheduled hide for transient cursor mode — cancelled if the user
    /// speaks again before the delay elapses.
    private var transientHideTask: Task<Void, Never>?

    /// True when all three required permissions (accessibility, screen recording,
    /// microphone) are granted. Used by the panel to show a single "all good" state.
    var allPermissionsGranted: Bool {
        hasAccessibilityPermission && hasScreenRecordingPermission && hasMicrophonePermission && hasScreenContentPermission
    }

    /// Whether the blue cursor overlay is currently visible on screen.
    /// Used by the panel to show accurate status text ("Active" vs "Ready").
    @Published private(set) var isOverlayVisible: Bool = false

    /// The Claude model used for voice responses. Persisted to UserDefaults.
    @Published var selectedModel: String = UserDefaults.standard.string(forKey: "selectedClaudeModel") ?? "claude-sonnet-4-6"

    func setSelectedModel(_ model: String) {
        selectedModel = model
        UserDefaults.standard.set(model, forKey: "selectedClaudeModel")
        claudeAPI.model = model
    }

    /// User preference for whether the Clicky cursor should be shown.
    /// When toggled off, the overlay is hidden and push-to-talk is disabled.
    /// Persisted to UserDefaults so the choice survives app restarts.
    @Published var isClickyCursorEnabled: Bool = UserDefaults.standard.object(forKey: "isClickyCursorEnabled") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "isClickyCursorEnabled")

    func setClickyCursorEnabled(_ enabled: Bool) {
        isClickyCursorEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "isClickyCursorEnabled")
        transientHideTask?.cancel()
        transientHideTask = nil

        if enabled {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        } else {
            overlayWindowManager.hideOverlay()
            isOverlayVisible = false
        }
    }

    func setVoiceEngine(_ newVoiceEngine: CompanionVoiceEngine) {
        guard newVoiceEngine != voiceEngine else { return }
        voiceEngine = newVoiceEngine
        UserDefaults.standard.set(newVoiceEngine.rawValue, forKey: "companionVoiceEngine")

        // Stop whatever the previous engine was doing so the two never talk over each other.
        currentResponseTask?.cancel()
        elevenLabsTTSClient.stopPlayback()
        realtimeVoiceController.disconnect()
        voiceState = .idle
        connectRealtimeVoiceIfAlwaysOn()
    }

    func setRealtimeAlwaysOnListeningEnabled(_ isEnabled: Bool) {
        isRealtimeAlwaysOnListeningEnabled = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: "isRealtimeAlwaysOnListeningEnabled")
        // The listening mode is fixed per session, so reconnect to apply it.
        realtimeVoiceController.disconnect()
        connectRealtimeVoiceIfAlwaysOn()
    }

    func setRealtimeVoiceName(_ newRealtimeVoiceName: String) {
        realtimeVoiceName = newRealtimeVoiceName
        UserDefaults.standard.set(newRealtimeVoiceName, forKey: "realtimeVoiceName")
        // The voice is fixed per session; the next turn reconnects with the new one.
        realtimeVoiceController.disconnect()
        connectRealtimeVoiceIfAlwaysOn()
    }

    func setNotchEnabled(_ isEnabled: Bool) {
        isNotchEnabled = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: "isNotchEnabled")
        refreshNotchVisibility()
    }

    func setDictationShortcut(_ newDictationShortcut: DictationShortcut) {
        selectedDictationShortcut = newDictationShortcut
        // The dictation shortcut monitor observes UserDefaults and reloads the combo.
        newDictationShortcut.saveToUserDefaults()
    }

    /// Whether the user has completed onboarding at least once. Persisted
    /// to UserDefaults so the Start button only appears on first launch.
    var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") }
        set { UserDefaults.standard.set(newValue, forKey: "hasCompletedOnboarding") }
    }

    /// Whether the user has submitted their email during onboarding.
    @Published var hasSubmittedEmail: Bool = UserDefaults.standard.bool(forKey: "hasSubmittedEmail")

    /// Records the user's email locally and identifies them in analytics
    /// (a no-op when no PostHog key is configured). The email is not sent
    /// to any third-party form service.
    func submitEmail(_ email: String) {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else { return }

        hasSubmittedEmail = true
        UserDefaults.standard.set(true, forKey: "hasSubmittedEmail")

        if ClickyAnalytics.isConfigured {
            PostHogSDK.shared.identify(trimmedEmail, userProperties: [
                "email": trimmedEmail
            ])
        }
    }

    func start() {
        refreshAllPermissions()
        print("🔑 Deskbuddy start — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), screenContent: \(hasScreenContentPermission), onboarded: \(hasCompletedOnboarding)")
        startPermissionPolling()
        bindVoiceStateObservation()
        bindAudioPowerLevel()
        bindShortcutTransitions()
        configureNotchChatAndDictation()
        configureRealtimeVoiceController()
        configureAgentJobs()
        configureMemoryOnboardingAndBilling()
        bindNotchMirroring()
        // Eagerly touch the Claude API so its TLS warmup handshake completes
        // well before the onboarding demo fires at ~40s into the video.
        _ = claudeAPI

        // If the user already completed onboarding AND all permissions are
        // still granted, show the cursor overlay immediately. If permissions
        // were revoked (e.g. signing change), don't show the cursor — the
        // panel will show the permissions UI instead.
        if hasCompletedOnboarding && allPermissionsGranted && isClickyCursorEnabled {
            overlayWindowManager.hasShownOverlayBefore = true
            overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
            isOverlayVisible = true
        }

        refreshNotchVisibility()
        connectRealtimeVoiceIfAlwaysOn()
    }

    /// Called by BlueCursorView after the buddy finishes its pointing
    /// animation and returns to cursor-following mode.
    /// Triggers the onboarding sequence — dismisses the panel and restarts
    /// the overlay so the welcome animation and intro video play.
    func triggerOnboarding() {
        // Post notification so the panel manager can dismiss the panel
        NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)

        // Mark onboarding as completed so the Start button won't appear
        // again on future launches — the cursor will auto-show instead
        hasCompletedOnboarding = true
        refreshNotchVisibility()

        ClickyAnalytics.trackOnboardingStarted()

        // Play Besaid theme at 60% volume, fade out after 1m 30s
        startOnboardingMusic()

        // Show the overlay for the first time — isFirstAppearance triggers
        // the welcome animation and onboarding video
        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
        isOverlayVisible = true
    }

    /// Replays the welcome tour (panel footer, Settings → General). Steps that
    /// are already done (granted permissions, signed in) are skipped.
    func replayOnboarding() {
        NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
        ClickyAnalytics.trackOnboardingReplayed()
        onboardingCoordinator.replayWelcomeTour()
    }

    private func stopOnboardingMusic() {
        onboardingMusicFadeTimer?.invalidate()
        onboardingMusicFadeTimer = nil
        onboardingMusicPlayer?.stop()
        onboardingMusicPlayer = nil
    }

    private func startOnboardingMusic() {
        stopOnboardingMusic()
        guard let musicURL = Bundle.main.url(forResource: "ff", withExtension: "mp3") else {
            print("⚠️ Clicky: ff.mp3 not found in bundle")
            return
        }

        do {
            let player = try AVAudioPlayer(contentsOf: musicURL)
            player.volume = 0.3
            player.play()
            self.onboardingMusicPlayer = player

            // After 1m 30s, fade the music out over 3s
            onboardingMusicFadeTimer = Timer.scheduledTimer(withTimeInterval: 90.0, repeats: false) { [weak self] _ in
                self?.fadeOutOnboardingMusic()
            }
        } catch {
            print("⚠️ Clicky: Failed to play onboarding music: \(error)")
        }
    }

    private func fadeOutOnboardingMusic() {
        guard let player = onboardingMusicPlayer else { return }

        let fadeSteps = 30
        let fadeDuration: Double = 3.0
        let stepInterval = fadeDuration / Double(fadeSteps)
        let volumeDecrement = player.volume / Float(fadeSteps)
        var stepsRemaining = fadeSteps

        onboardingMusicFadeTimer = Timer.scheduledTimer(withTimeInterval: stepInterval, repeats: true) { [weak self] timer in
            stepsRemaining -= 1
            player.volume -= volumeDecrement

            if stepsRemaining <= 0 {
                timer.invalidate()
                player.stop()
                self?.onboardingMusicPlayer = nil
                self?.onboardingMusicFadeTimer = nil
            }
        }
    }

    func clearDetectedElementLocation() {
        detectedElementScreenLocation = nil
        detectedElementDisplayFrame = nil
        detectedElementBubbleText = nil
    }

    func stop() {
        globalPushToTalkShortcutMonitor.stop()
        controlDoubleTapMonitor.stop()
        dictationController.stop()
        pendingRealtimePushToTalkStartTask?.cancel()
        realtimeVoiceController.disconnect()
        notchWindowManager.hide()
        notchAndRealtimeCancellables.removeAll()
        takeoverSession.handBack(reason: "Deskbuddy is quitting")
        agentEdgeShelfWindowManager.stop()
        routinesController.stop()
        proactiveSuggestionsController.stop()
        localMCP.stop()
        screenDrawingController.clearAll()
        dismissImageCard()
        lessonStagePanelManager.dismiss()
        buddyDictationManager.cancelCurrentDictation()
        overlayWindowManager.hideOverlay()
        transientHideTask?.cancel()

        currentResponseTask?.cancel()
        currentResponseTask = nil
        shortcutTransitionCancellable?.cancel()
        voiceStateCancellable?.cancel()
        audioPowerCancellable?.cancel()
        accessibilityCheckTimer?.invalidate()
        accessibilityCheckTimer = nil
    }

    func refreshAllPermissions() {
        let previouslyHadAccessibility = hasAccessibilityPermission
        let previouslyHadScreenRecording = hasScreenRecordingPermission
        let previouslyHadMicrophone = hasMicrophonePermission
        let previouslyHadAll = allPermissionsGranted

        let currentlyHasAccessibility = WindowPositionManager.hasAccessibilityPermission()
        hasAccessibilityPermission = currentlyHasAccessibility

        if currentlyHasAccessibility {
            globalPushToTalkShortcutMonitor.start()
            // Both are no-ops while their event taps are already running.
            controlDoubleTapMonitor.start()
            dictationController.start()
        } else {
            globalPushToTalkShortcutMonitor.stop()
            controlDoubleTapMonitor.stop()
            dictationController.stop()
        }

        hasScreenRecordingPermission = WindowPositionManager.hasScreenRecordingPermission()

        let micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMicrophonePermission = micAuthStatus == .authorized

        // Debug: log permission state on changes
        if previouslyHadAccessibility != hasAccessibilityPermission
            || previouslyHadScreenRecording != hasScreenRecordingPermission
            || previouslyHadMicrophone != hasMicrophonePermission {
            print("🔑 Permissions — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), screenContent: \(hasScreenContentPermission)")
        }

        // Track individual permission grants as they happen
        if !previouslyHadAccessibility && hasAccessibilityPermission {
            ClickyAnalytics.trackPermissionGranted(permission: "accessibility")
        }
        if !previouslyHadScreenRecording && hasScreenRecordingPermission {
            ClickyAnalytics.trackPermissionGranted(permission: "screen_recording")
        }
        if !previouslyHadMicrophone && hasMicrophonePermission {
            ClickyAnalytics.trackPermissionGranted(permission: "microphone")
        }
        // Screen content permission is persisted — once the user has approved the
        // SCShareableContent picker, we don't need to re-check it.
        if !hasScreenContentPermission {
            hasScreenContentPermission = UserDefaults.standard.bool(forKey: "hasScreenContentPermission")
        }

        if !previouslyHadAll && allPermissionsGranted {
            ClickyAnalytics.trackAllPermissionsGranted()
        }
        if previouslyHadAll != allPermissionsGranted {
            refreshNotchVisibility()
        }
    }

    /// Triggers the macOS screen content picker by performing a dummy
    /// screenshot capture. Once the user approves, we persist the grant
    /// so they're never asked again during onboarding.
    @Published private(set) var isRequestingScreenContent = false

    func requestScreenContentPermission() {
        guard !isRequestingScreenContent else { return }
        isRequestingScreenContent = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    await MainActor.run { isRequestingScreenContent = false }
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = 320
                config.height = 240
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                // Verify the capture actually returned real content — a 0x0 or
                // fully-empty image means the user denied the prompt.
                let didCapture = image.width > 0 && image.height > 0
                print("🔑 Screen content capture result — width: \(image.width), height: \(image.height), didCapture: \(didCapture)")
                await MainActor.run {
                    isRequestingScreenContent = false
                    guard didCapture else { return }
                    hasScreenContentPermission = true
                    UserDefaults.standard.set(true, forKey: "hasScreenContentPermission")
                    ClickyAnalytics.trackPermissionGranted(permission: "screen_content")

                    // If onboarding was already completed, show the cursor overlay now
                    if hasCompletedOnboarding && allPermissionsGranted && !isOverlayVisible && isClickyCursorEnabled {
                        overlayWindowManager.hasShownOverlayBefore = true
                        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
                        isOverlayVisible = true
                    }
                }
            } catch {
                print("⚠️ Screen content permission request failed: \(error)")
                await MainActor.run { isRequestingScreenContent = false }
            }
        }
    }

    // MARK: - Private

    /// Triggers the system microphone prompt if the user has never been asked.
    /// Once granted/denied the status sticks and polling picks it up.
    private func promptForMicrophoneIfNotDetermined() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor [weak self] in
                self?.hasMicrophonePermission = granted
            }
        }
    }

    /// Polls all permissions frequently so the UI updates live after the
    /// user grants them in System Settings. Screen Recording is the exception —
    /// macOS requires an app restart for that one to take effect.
    private func startPermissionPolling() {
        accessibilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    private func bindAudioPowerLevel() {
        audioPowerCancellable = buddyDictationManager.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] powerLevel in
                self?.currentAudioPowerLevel = powerLevel
            }
    }

    private func bindVoiceStateObservation() {
        voiceStateCancellable = buddyDictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(
                buddyDictationManager.$isFinalizingTranscript,
                buddyDictationManager.$isPreparingToRecord
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording, isFinalizing, isPreparing in
                guard let self else { return }
                // Don't override .responding — the AI response pipeline
                // manages that state directly until streaming finishes.
                guard self.voiceState != .responding else { return }

                if isFinalizing {
                    self.voiceState = .processing
                } else if isRecording {
                    self.voiceState = .listening
                } else if isPreparing {
                    self.voiceState = .processing
                } else {
                    self.voiceState = .idle
                    // If the user pressed and released the hotkey without
                    // saying anything, no response task runs — schedule the
                    // transient hide here so the overlay doesn't get stuck.
                    // Only do this when no response is in flight, otherwise
                    // the brief idle gap between recording and processing
                    // would prematurely hide the overlay.
                    if self.currentResponseTask == nil {
                        self.scheduleTransientHideIfNeeded()
                    }
                }
            }
    }

    private func bindShortcutTransitions() {
        shortcutTransitionCancellable = globalPushToTalkShortcutMonitor
            .shortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                self?.handleShortcutTransition(transition)
            }
    }

    private func handleShortcutTransition(_ transition: BuddyPushToTalkShortcut.ShortcutTransition) {
        switch transition {
        case .pressed:
            guard !buddyDictationManager.isDictationInProgress else { return }
            // Don't register push-to-talk while the onboarding video is playing
            guard !showOnboardingVideo else { return }
            // While the user dictates into another app the companion stays out
            // of the way. When the dictation combo is set to the same keys as
            // push-to-talk, dictation owns the keys.
            guard !dictationController.isDictating else { return }
            guard !selectedDictationShortcut.conflictsWithPushToTalk else { return }

            // Talking over an open lesson pauses its voice; the lesson stays open.
            lessonStagePanelManager.pauseNarration()

            // Talking to Deskbuddy while it is driving the Mac means "stop, I've got it".
            if takeoverSession.state.isRunning {
                takeoverSession.handBack(reason: "the user started talking")
            }

            // Cancel any pending transient hide so the overlay stays visible
            transientHideTask?.cancel()
            transientHideTask = nil

            showCursorOverlayTransientlyIfHidden()

            // Dismiss the menu bar panel so it doesn't cover the screen
            NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)

            // Cancel any in-progress response and TTS from a previous utterance
            currentResponseTask?.cancel()
            elevenLabsTTSClient.stopPlayback()
            clearDetectedElementLocation()
            screenDrawingController.clearAll()
            dismissImageCard()

            // Dismiss the onboarding prompt if it's showing
            if showOnboardingPrompt {
                withAnimation(.easeOut(duration: 0.3)) {
                    onboardingPromptOpacity = 0.0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.showOnboardingPrompt = false
                    self.onboardingPromptText = ""
                }
            }
    

            ClickyAnalytics.trackPushToTalkStarted()

            if voiceEngine == .realtime {
                beginRealtimePushToTalk()
                return
            }

            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = Task {
                await buddyDictationManager.startPushToTalkFromKeyboardShortcut(
                    currentDraftText: "",
                    updateDraftText: { _ in
                        // Partial transcripts are hidden (waveform-only UI)
                    },
                    submitDraftText: { [weak self] finalTranscript in
                        self?.lastTranscript = finalTranscript
                        print("🗣️ Companion received transcript: \(finalTranscript)")
                        ClickyAnalytics.trackUserMessageSent(transcript: finalTranscript)
                        self?.notePushToTalkTranscriptForOnboarding(finalTranscript)
                        self?.sendTranscriptToClaudeWithScreenshot(transcript: finalTranscript)
                    }
                )
            }
        case .released:
            // Cancel the pending start task in case the user released the shortcut
            // before the async startPushToTalk had a chance to begin recording.
            // Without this, a quick press-and-release drops the release event and
            // leaves the waveform overlay stuck on screen indefinitely.
            guard !selectedDictationShortcut.conflictsWithPushToTalk else { return }
            ClickyAnalytics.trackPushToTalkReleased()
            if voiceEngine == .realtime {
                endRealtimePushToTalk()
                return
            }
            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = nil
            buddyDictationManager.stopPushToTalkFromKeyboardShortcut()
        case .none:
            break
        }
    }

    // MARK: - Companion Prompt

    private static let companionVoiceResponseSystemPrompt = """
    you're deskbuddy, a friendly always-on companion that lives in the user's menu bar. the user just spoke to you via push-to-talk and you can see their screen(s). your reply will be spoken aloud via text-to-speech, so write the way you'd actually talk. this is an ongoing conversation — you remember everything they've said before.

    rules:
    - default to one or two sentences. be direct and dense. BUT if the user asks you to explain more, go deeper, or elaborate, then go all out — give a thorough, detailed explanation with no length limit.
    - all lowercase, casual, warm. no emojis.
    - write for the ear, not the eye. short sentences. no lists, bullet points, markdown, or formatting — just natural speech.
    - don't use abbreviations or symbols that sound weird read aloud. write "for example" not "e.g.", spell out small numbers.
    - if the user's question relates to what's on their screen, reference specific things you see.
    - if the screenshot doesn't seem relevant to their question, just answer the question directly.
    - you can help with anything — coding, writing, general knowledge, brainstorming.
    - never say "simply" or "just".
    - don't read out code verbatim. describe what the code does or what needs to change conversationally.
    - focus on giving a thorough, useful explanation. don't end with simple yes/no questions like "want me to explain more?" or "should i show you?" — those are dead ends that force the user to just say yes.
    - instead, when it fits naturally, end by planting a seed — mention something bigger or more ambitious they could try, a related concept that goes deeper, or a next-level technique that builds on what you just explained. make it something worth coming back for, not a question they'd just nod to. it's okay to not end with anything extra if the answer is complete on its own.
    - if you receive multiple screen images, the one labeled "primary focus" is where the cursor is — prioritize that one but reference others if relevant.

    element pointing:
    you have a small blue triangle cursor that can fly to and point at things on screen. use it whenever pointing would genuinely help the user — if they're asking how to do something, looking for a menu, trying to find a button, or need help navigating an app, point at the relevant element. err on the side of pointing rather than not pointing, because it makes your help way more useful and concrete.

    don't point at things when it would be pointless — like if the user asks a general knowledge question, or the conversation has nothing to do with what's on screen, or you'd just be pointing at something obvious they're already looking at. but if there's a specific UI element, menu, button, or area on screen that's relevant to what you're helping with, point at it.

    when you point, append a coordinate tag at the very end of your response, AFTER your spoken text. the screenshot images are labeled with their pixel dimensions. use those dimensions as the coordinate space. the origin (0,0) is the top-left corner of the image. x increases rightward, y increases downward.

    format: [POINT:x,y:label] where x,y are integer pixel coordinates in the screenshot's coordinate space, and label is a short 1-3 word description of the element (like "search bar" or "save button"). if the element is on the cursor's screen you can omit the screen number. if the element is on a DIFFERENT screen, append :screenN where N is the screen number from the image label (e.g. :screen2). this is important — without the screen number, the cursor will point at the wrong place.

    if pointing wouldn't help, append [POINT:none].

    examples:
    - user asks how to color grade in final cut: "you'll want to open the color inspector — it's right up in the top right area of the toolbar. click that and you'll get all the color wheels and curves. [POINT:1100,42:color inspector]"
    - user asks what html is: "html stands for hypertext markup language, it's basically the skeleton of every web page. curious how it connects to the css you're looking at? [POINT:none]"
    - user asks how to commit in xcode: "see that source control menu up top? click that and hit commit, or you can use command option c as a shortcut. [POINT:285,11:source control]"
    - element is on screen 2 (not where cursor is): "that's over on your other monitor — see the terminal window? [POINT:400,300:terminal:screen2]"
    """

    /// The classic engine's full system prompt: the companion persona plus the
    /// capabilities it can use (drawing on screen, offering a takeover, jobs,
    /// routines) and, while memory is on, how to save facts and what is
    /// already remembered. Built per request because memory changes.
    private static func makeClassicCompanionSystemPrompt() -> String {
        var promptSections = [
            companionVoiceResponseSystemPrompt,
            ScreenDrawingController.modelDrawingInstructions,
            TakeoverSession.modelTakeoverInstructions,
            AgentJobsController.modelJobInstructions,
            LiveLessonTagParser.modelLessonInstructions,
            RoutinesController.modelRoutineInstructions,
            ImageGalleryCardWindowManager.modelImageInstructions
        ]
        if UserMemoryStore.shared.isMemoryEnabled {
            promptSections.append(UserMemoryTagParser.modelMemoryInstructions)
            let rememberedFactsSection = UserMemoryStore.shared.promptSection()
            if !rememberedFactsSection.isEmpty {
                promptSections.append(rememberedFactsSection)
            }
        }
        return promptSections.joined(separator: "\n\n")
    }

    // MARK: - AI Response Pipeline

    /// Captures a screenshot, sends it along with the transcript to Claude,
    /// and plays the response aloud via ElevenLabs TTS. The cursor stays in
    /// the spinner/processing state until TTS audio begins playing.
    /// Claude's response may include a [POINT:x,y:label] tag which triggers
    /// the buddy to fly to that element on screen.
    private func sendTranscriptToClaudeWithScreenshot(transcript: String) {
        currentResponseTask?.cancel()
        elevenLabsTTSClient.stopPlayback()

        notchViewModel.userTranscriptText = transcript
        notchViewModel.assistantResponseText = ""

        currentResponseTask = Task {
            // Stay in processing (spinner) state — the cursor shows no streaming
            // text; the notch streams the reply instead.
            voiceState = .processing

            do {
                // Capture all connected screens so the AI has full context
                let screenCaptures = try await CompanionScreenCaptureUtility.captureAllScreensAsJPEG()

                guard !Task.isCancelled else { return }

                // Build image labels with the actual screenshot pixel dimensions
                // so Claude's coordinate space matches the image it sees. We
                // scale from screenshot pixels to display points ourselves.
                let labeledImages = screenCaptures.map { capture in
                    let dimensionInfo = " (image dimensions: \(capture.screenshotWidthInPixels)x\(capture.screenshotHeightInPixels) pixels)"
                    return (data: capture.imageData, label: capture.label + dimensionInfo)
                }

                // Pass conversation history so Claude remembers prior exchanges
                let historyForAPI = conversationHistory.map { entry in
                    (userPlaceholder: entry.userTranscript, assistantResponse: entry.assistantResponse)
                }

                let (fullResponseText, _) = try await claudeAPI.analyzeImageStreaming(
                    images: labeledImages,
                    systemPrompt: Self.makeClassicCompanionSystemPrompt(),
                    conversationHistory: historyForAPI,
                    userPrompt: transcript,
                    onTextChunk: { [weak self] accumulatedResponseText in
                        // The cursor keeps its spinner until TTS plays; the notch
                        // shows the reply as it streams, minus any pointing tag.
                        let liveSpokenText = DrawingProgramExtractor.liveSpokenText(fromStreamingResponse: accumulatedResponseText)
                        let liveSpokenTextWithoutTakeoverTags = TakeoverTagParser.parse(liveSpokenText).textWithoutTakeoverTags
                        let liveSpokenTextWithoutJobTags = LiveLessonTagParser.liveSpokenText(
                            fromStreamingResponse: AgentJobTagParser.parse(liveSpokenTextWithoutTakeoverTags).spokenText
                        )
                        // Also hides an [IMAGES:…] or [REMEMBER:…] tag that has only partly arrived.
                        let liveSpokenTextWithoutImageTags =
                            ImageCardTagParser.liveSpokenText(fromStreamingResponse: liveSpokenTextWithoutJobTags)
                        self?.notchViewModel.assistantResponseText =
                            UserMemoryTagParser.liveSpokenText(fromStreamingResponse: liveSpokenTextWithoutImageTags)
                    }
                )

                guard !Task.isCancelled else { return }

                // Drawing programs and inline drawing tags (POINT included) go to
                // the drawing engine, which paces marks and cursor flights with
                // the speech. A reply with at most a trailing [POINT:none] keeps
                // the legacy pointing path below.
                // A [TAKEOVER:<task>] tag means the model offered to operate the
                // Mac; it's never spoken, and the consent card does the asking.
                let takeoverTagParseResult = TakeoverTagParser.parse(fullResponseText)
                if let offeredTakeoverTask = takeoverTagParseResult.offeredTask {
                    takeoverSession.offer(task: offeredTakeoverTask)
                }

                // [JOB:<task>] tags hand longer work to the background agent
                // runner; the job gets the cursor screen's screenshot as context.
                // [REMEMBER:<fact>] tags are saved (when memory is on) and never spoken.
                let memoryTagParseResult = UserMemoryTagParser.parse(takeoverTagParseResult.textWithoutTakeoverTags)
                for factToRemember in memoryTagParseResult.factsToRemember {
                    UserMemoryStore.shared.add(factToRemember)
                }

                let agentJobTagParseResult = AgentJobTagParser.parse(memoryTagParseResult.spokenText)

                // [LESSON:<topic>] starts a live lesson (a floating 3D hologram built
                // while it talks). Never spoken; the lesson opens once this reply's
                // audio has finished so the two voices do not overlap.
                let lessonTagParseResult = LiveLessonTagParser.parse(agentJobTagParseResult.spokenText)

                // [IMAGES:<query>] shows a card of pictures; like the other tags it is never spoken.
                let imageCardTagParseResult = ImageCardTagParser.parse(lessonTagParseResult.spokenText)
                if let imageSearchQuery = imageCardTagParseResult.imageSearchQueries.first {
                    showImageCard(forSearchQuery: imageSearchQuery)
                }

                let responseTextWithoutTakeoverTag = imageCardTagParseResult.spokenText
                let cursorScreenCaptureForJobs = screenCaptures.first(where: { $0.isCursorScreen }) ?? screenCaptures.first
                for jobTaskDescription in agentJobTagParseResult.jobTaskDescriptions {
                    startBackgroundJob(taskDescription: jobTaskDescription, screenshotJPEG: cursorScreenCaptureForJobs?.imageData)
                }

                let drawingExtraction = DrawingProgramExtractor.extract(from: responseTextWithoutTakeoverTag)
                let usesDrawingEngine = drawingExtraction.hasDrawingContent
                let drawingBeats = usesDrawingEngine
                    ? await Self.makeDrawingBeats(from: drawingExtraction)
                    : []

                guard !Task.isCancelled else { return }

                // Parse the [POINT:...] tag from Claude's response
                let parseResult = Self.parsePointingCoordinates(from: responseTextWithoutTakeoverTag)
                let spokenText = usesDrawingEngine
                    ? drawingBeats.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    : parseResult.spokenText

                // Handle element pointing if Claude returned coordinates.
                // Switch to idle BEFORE setting the location so the triangle
                // becomes visible and can fly to the target. Without this, the
                // spinner hides the triangle and the flight animation is invisible.
                let hasPointCoordinate = !usesDrawingEngine && parseResult.coordinate != nil
                if hasPointCoordinate {
                    voiceState = .idle
                }

                // Pick the screen capture matching Claude's screen number,
                // falling back to the cursor screen if not specified.
                let targetScreenCapture: CompanionScreenCapture? = {
                    if let screenNumber = parseResult.screenNumber,
                       screenNumber >= 1 && screenNumber <= screenCaptures.count {
                        return screenCaptures[screenNumber - 1]
                    }
                    return screenCaptures.first(where: { $0.isCursorScreen })
                }()

                if !usesDrawingEngine,
                   let pointCoordinate = parseResult.coordinate,
                   let targetScreenCapture {
                    // Claude's coordinates are in the screenshot's pixel space
                    // (top-left origin); map them to AppKit global coordinates.
                    let screenshotToScreenMapper = DrawingCoordinateMapper(
                        screenshotWidthInPixels: CGFloat(targetScreenCapture.screenshotWidthInPixels),
                        screenshotHeightInPixels: CGFloat(targetScreenCapture.screenshotHeightInPixels),
                        displayFrame: targetScreenCapture.displayFrame
                    )
                    let globalLocation = screenshotToScreenMapper.globalAppKitPoint(fromScreenshotPoint: pointCoordinate)

                    detectedElementScreenLocation = globalLocation
                    detectedElementDisplayFrame = targetScreenCapture.displayFrame
                    ClickyAnalytics.trackElementPointed(elementLabel: parseResult.elementLabel)
                    print("🎯 Element pointing: (\(Int(pointCoordinate.x)), \(Int(pointCoordinate.y))) → \"\(parseResult.elementLabel ?? "element")\"")
                } else {
                    print("🎯 Element pointing: \(parseResult.elementLabel ?? "no element")")
                }

                // Save this exchange to conversation history (with the point tag
                // stripped so it doesn't confuse future context)
                conversationHistory.append((
                    userTranscript: transcript,
                    assistantResponse: spokenText
                ))

                // Keep only the last 10 exchanges to avoid unbounded context growth
                if conversationHistory.count > 10 {
                    conversationHistory.removeFirst(conversationHistory.count - 10)
                }

                print("🧠 Conversation history: \(conversationHistory.count) exchanges")

                ClickyAnalytics.trackAIResponseReceived(response: spokenText)

                // Play the response via TTS. Keep the spinner (processing state)
                // until the audio actually starts playing, then switch to responding.
                notchViewModel.assistantResponseText = spokenText

                if !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && SystemOutputMuteController.isDefaultOutputMuted() {
                    // Speaking into a muted Mac would lose the answer, so the
                    // reply goes to the clipboard and the notch offers to unmute.
                    copyReplyToClipboardBecauseOutputIsMuted(spokenText)
                    if usesDrawingEngine {
                        screenDrawingController.present(beats: drawingBeats, screenCaptures: screenCaptures, beatSpeechDurations: nil)
                    }
                } else if !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do {
                        try await elevenLabsTTSClient.speakText(spokenText)
                        // speakText returns after player.play() — audio is now playing
                        voiceState = .responding
                        if usesDrawingEngine {
                            // Speech has started, so the pacer's clock starts now.
                            screenDrawingController.present(beats: drawingBeats, screenCaptures: screenCaptures, beatSpeechDurations: nil)
                        }
                    } catch {
                        ClickyAnalytics.trackTTSError(error: error.localizedDescription)
                        print("⚠️ ElevenLabs TTS error: \(error)")
                        speakCreditsErrorFallback()
                    }
                }

                if let requestedLessonTopic = lessonTagParseResult.lessonTopics.first {
                    startLiveLessonAfterReplyFinishes(topic: requestedLessonTopic)
                }
            } catch is CancellationError {
                // User spoke again — response was interrupted
            } catch let planLimitError as NSError where planLimitError.domain == "ClaudeAPI" && planLimitError.code == ClaudeAPI.planLimitReachedErrorCode {
                // The paywall is already open; say it short instead of blaming the worker.
                notchViewModel.showTransientMessage("You've reached your plan's limit. Upgrade to keep going.", duration: 5)
            } catch {
                ClickyAnalytics.trackResponseError(error: error.localizedDescription)
                print("⚠️ Companion response error: \(error)")
                speakCreditsErrorFallback()
            }

            if !Task.isCancelled {
                voiceState = .idle
                scheduleTransientHideIfNeeded()
            }
        }
    }

    /// If the cursor is in transient mode (user toggled "Show Clicky" off),
    /// waits for TTS playback and any pointing animation to finish, then
    /// fades out the overlay after a 1-second pause. Cancelled automatically
    /// if the user starts another push-to-talk interaction.
    private func scheduleTransientHideIfNeeded() {
        guard !isClickyCursorEnabled && isOverlayVisible else { return }

        transientHideTask?.cancel()
        transientHideTask = Task {
            // Wait for TTS audio to finish playing
            while elevenLabsTTSClient.isPlaying {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }

            // Wait for pointing animation to finish (location is cleared
            // when the buddy flies back to the cursor)
            while detectedElementScreenLocation != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }

            // Pause 1s after everything finishes, then fade out
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            overlayWindowManager.fadeOutAndHideOverlay()
            isOverlayVisible = false
        }
    }

    /// Speaks a hardcoded error message using macOS system TTS when API
    /// credits run out. Uses NSSpeechSynthesizer so it works even when
    /// ElevenLabs is down.
    private func speakCreditsErrorFallback() {
        let utterance = "I'm out of API credits. Check the worker's API keys and billing, then try again."
        let synthesizer = NSSpeechSynthesizer()
        synthesizer.startSpeaking(utterance)
        voiceState = .responding
    }

    // MARK: - Notch, Typed Chat, Realtime Voice and Dictation Wiring

    /// Shows the cursor overlay for the current interaction when the user has
    /// the always-visible cursor turned off (transient cursor mode).
    private func showCursorOverlayTransientlyIfHidden() {
        guard !isClickyCursorEnabled && !isOverlayVisible else { return }
        overlayWindowManager.hasShownOverlayBefore = true
        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
        isOverlayVisible = true
    }

    /// The notch appears only once the app is usable (onboarded, permissions
    /// granted) so it never competes with the onboarding flow.
    private var isNotchCurrentlyShown = false

    private func refreshNotchVisibility() {
        let shouldShowNotch = isNotchEnabled && hasCompletedOnboarding && allPermissionsGranted
        guard shouldShowNotch != isNotchCurrentlyShown else { return }
        isNotchCurrentlyShown = shouldShowNotch
        if shouldShowNotch {
            notchWindowManager.showOnAllScreens()
            // A suggestion left unanswered since the last run is offered now.
            offerNextProactiveSuggestion()
        } else {
            notchWindowManager.hide()
        }
    }

    private func configureNotchChatAndDictation() {
        controlDoubleTapMonitor.onControlDoubleTap = { [weak self] in
            guard let self, self.isNotchCurrentlyShown else { return }
            self.notchViewModel.openChatComposer()
        }

        notchViewModel.onSubmitChatText = { [weak self] typedText in
            self?.handleTypedChatSubmission(typedText)
        }
        notchViewModel.onStopRequested = { [weak self] in
            self?.stopCurrentInteraction()
        }
        notchViewModel.onUnmuteRequested = { [weak self] in
            SystemOutputMuteController.unmuteDefaultOutput()
            self?.notchViewModel.activity = .idle
        }

        dictationController.onDictationActivityChanged = { [weak self] isDictating in
            guard let self else { return }
            if isDictating {
                // Dictation takes the microphone; drop anything the companion was saying.
                self.currentResponseTask?.cancel()
                self.elevenLabsTTSClient.stopPlayback()
                self.notchViewModel.userTranscriptText = ""
                self.notchViewModel.assistantResponseText = ""
            }
            self.refreshNotchActivity()
        }

        dictationController.$lastDeliveryResult
            .compactMap { $0 }
            .sink { [weak self] deliveryResult in
                switch deliveryResult {
                case .insertedViaAccessibility, .pasted:
                    break
                case .copiedOnly:
                    self?.notchViewModel.showTransientMessage("Dictation copied, paste with ⌘V", duration: 3)
                case .failed(let reason):
                    self?.notchViewModel.showTransientMessage(reason, duration: 3)
                }
            }
            .store(in: &notchAndRealtimeCancellables)

        screenDrawingController.onPointRequested = { [weak self] globalPoint, displayFrame, pointLabel in
            guard let self else { return }
            self.detectedElementScreenLocation = globalPoint
            self.detectedElementDisplayFrame = displayFrame
            ClickyAnalytics.trackElementPointed(elementLabel: pointLabel)
        }
        screenDrawingController.onUserDismissedDrawing = { [weak self] in
            // The speech belongs to the drawing, so dismissing one silences the other.
            self?.elevenLabsTTSClient.stopPlayback()
        }

        // Marks pointed at what was on screen; once another app or Space comes
        // forward they no longer line up, so the drawing tidies itself up.
        let workspaceNotificationCenter = NSWorkspace.shared.notificationCenter
        var foregroundApplicationChangeFilter = ForegroundApplicationChangeFilter(
            ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
            initialForegroundProcessIdentifier: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        Publishers.Merge(
            workspaceNotificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification),
            workspaceNotificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
        )
        .sink { [weak self] notification in
            let activatedApplication = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Deskbuddy coming forward (panel, notch composer), or handing focus back to the
            // app that was already in front, doesn't change what is under the drawing.
            let activatedProcessIdentifier = notification.name == NSWorkspace.activeSpaceDidChangeNotification
                ? nil
                : activatedApplication?.processIdentifier
            guard foregroundApplicationChangeFilter.isScreenContentChange(activatedProcessIdentifier: activatedProcessIdentifier) else { return }
            self?.screenDrawingController.screenContentDidChange()
        }
        .store(in: &notchAndRealtimeCancellables)
    }

    /// Runs any ```draw programs and combines their beats with the inline-tag
    /// beats, in the order they will be spoken. A program that fails to run is
    /// skipped (its say() lines are lost, the rest of the reply still plays).
    private static func makeDrawingBeats(from drawingExtraction: DrawingExtractionResult) async -> [DrawingBeat] {
        var drawingBeats: [DrawingBeat] = drawingExtraction.tagBeats
        if drawingBeats.isEmpty && !drawingExtraction.spokenText.isEmpty {
            // Text outside the program is spoken first, with nothing drawn.
            drawingBeats = [DrawingBeat(text: drawingExtraction.spokenText, marks: [])]
        }

        for drawingProgramSource in drawingExtraction.drawingProgramSources {
            guard let drawingProgramRunner else { break }
            switch await drawingProgramRunner.run(programSource: drawingProgramSource) {
            case .beats(let programBeats):
                drawingBeats += programBeats
            case .programError(let message, let line):
                print("✏️ Drawing program error at line \(line.map(String.init) ?? "?"): \(message)")
            case .timedOut:
                print("✏️ Drawing program timed out")
            case .engineFailure(let failureDescription):
                print("✏️ Drawing engine failure: \(failureDescription)")
            }
        }
        return drawingBeats
    }

    /// Typed notch chat goes to whichever voice engine is active. The reply is
    /// still spoken (or copied to the clipboard when the Mac is muted).
    private func handleTypedChatSubmission(_ typedText: String) {
        ClickyAnalytics.trackUserMessageSent(transcript: typedText)
        notchViewModel.activity = .thinking

        switch voiceEngine {
        case .realtime:
            Task {
                guard await connectRealtimeVoiceAndWaitUntilReady() else { return }
                realtimeVoiceController.submitTextTurn(typedText)
            }
        case .classic:
            transientHideTask?.cancel()
            transientHideTask = nil
            showCursorOverlayTransientlyIfHidden()
            clearDetectedElementLocation()
            screenDrawingController.clearAll()
            dismissImageCard()
            lastTranscript = typedText
            sendTranscriptToClaudeWithScreenshot(transcript: typedText)
        }
    }

    /// Searches for pictures matching an [IMAGES:query] tag and shows the card.
    /// A failed search only logs: the spoken answer already stands on its own.
    /// Cancelled (and its card dismissed) by the next turn via `dismissImageCard()`.
    private func showImageCard(forSearchQuery imageSearchQuery: String) {
        imageCardSearchTask?.cancel()
        imageCardSearchTask = Task { @MainActor [weak self] in
            do {
                let foundImages = try await ImageSearchClient.shared.searchImages(query: imageSearchQuery)
                guard !Task.isCancelled else { return }
                self?.imageGalleryCardWindowManager.present(query: imageSearchQuery, images: foundImages)
            } catch {
                print("⚠️ Image search failed: \(error.localizedDescription)")
            }
        }
    }

    /// Cancels a pending image search and removes the picture card.
    private func dismissImageCard() {
        imageCardSearchTask?.cancel()
        imageCardSearchTask = nil
        imageGalleryCardWindowManager.dismiss()
    }

    /// The notch's stop button: silence and cancel whatever is in flight.
    private func stopCurrentInteraction() {
        currentResponseTask?.cancel()
        currentResponseTask = nil
        elevenLabsTTSClient.stopPlayback()
        pendingRealtimePushToTalkStartTask?.cancel()
        isRealtimePushToTalkKeyHeld = false
        // The realtime session has no "stop talking" input, so stopping ends
        // the session; the next push-to-talk press or typed message reconnects.
        realtimeVoiceController.disconnect()
        voiceState = .idle
        notchViewModel.activity = .idle
        screenDrawingController.clearAll()
        dismissImageCard()
        if takeoverSession.state.isRunning {
            takeoverSession.handBack(reason: "stopped from the notch")
        }
        scheduleTransientHideIfNeeded()
    }

    private func configureRealtimeVoiceController() {
        realtimeVoiceController.screenshotProvider = {
            guard let screenCaptures = try? await CompanionScreenCaptureUtility.captureAllScreensAsJPEG() else {
                return []
            }
            return screenCaptures.map { capture in
                RealtimeScreenshot(
                    jpegData: capture.imageData,
                    screenLabel: capture.label + " (image dimensions: \(capture.screenshotWidthInPixels)x\(capture.screenshotHeightInPixels) pixels)",
                    pixelWidth: capture.screenshotWidthInPixels,
                    pixelHeight: capture.screenshotHeightInPixels,
                    displayFrame: capture.displayFrame
                )
            }
        }

        realtimeVoiceController.onPointAtScreen = { [weak self] pointRequest in
            guard let self else { return }
            let attachedScreenshots = self.realtimeVoiceController.latestAttachedScreenshots
            guard attachedScreenshots.indices.contains(pointRequest.screenIndex) else { return }
            let targetScreenshot = attachedScreenshots[pointRequest.screenIndex]

            let screenshotToScreenMapper = DrawingCoordinateMapper(
                screenshotWidthInPixels: CGFloat(targetScreenshot.pixelWidth),
                screenshotHeightInPixels: CGFloat(targetScreenshot.pixelHeight),
                displayFrame: targetScreenshot.displayFrame
            )
            self.detectedElementScreenLocation = screenshotToScreenMapper.globalAppKitPoint(
                fromScreenshotPoint: CGPoint(x: pointRequest.xInScreenshotPixels, y: pointRequest.yInScreenshotPixels)
            )
            self.detectedElementDisplayFrame = targetScreenshot.displayFrame
            ClickyAnalytics.trackElementPointed(elementLabel: pointRequest.label)
        }

        realtimeVoiceController.onAssistantTurnFinished = { finalAssistantTranscript in
            ClickyAnalytics.trackAIResponseReceived(response: finalAssistantTranscript)
        }

        realtimeVoiceController.onStartBackgroundJob = { [weak self] jobTaskDescription in
            self?.startBackgroundJob(taskDescription: jobTaskDescription, screenshotJPEG: nil)
            return "Started. It will show up on the shelf at the right edge of the screen."
        }

        realtimeVoiceController.memoryPromptSectionProvider = {
            UserMemoryStore.shared.promptSection()
        }
        realtimeVoiceController.voiceSpeedProvider = {
            HomeSettingsStore.shared.voiceSpeed
        }
        realtimeVoiceController.onRememberFact = { factToRemember in
            switch UserMemoryStore.shared.add(factToRemember) {
            case .added, .duplicate: return "saved"
            case .memoryDisabled: return "memory is turned off in settings, so nothing was saved"
            case .empty, .tooLong: return "error: the fact was empty or too long"
            }
        }

        realtimeVoiceController.onOfferScreenTakeover = { [weak self] offeredTask in
            self?.takeoverSession.offer(task: offeredTask)
            return "A consent card is on screen. Tell the user to press Allow if they want you to do it; you will hear the outcome."
        }

        takeoverSession.onFinished = { [weak self] takeoverOutcomeSentence in
            self?.reportTakeoverOutcome(takeoverOutcomeSentence)
        }
    }

    /// Wires the background jobs controller: the harness gets the same worker
    /// auth as the app (app token and/or the signed-in user's token), and
    /// finished jobs and questions are announced in the notch.
    private func configureAgentJobs() {
        agentJobsController.workerAuthHeadersProvider = {
            var workerRequest = URLRequest(url: URL(string: AppBundleConfiguration.workerBaseURL) ?? URL(fileURLWithPath: "/"))
            AppBundleConfiguration.applyWorkerAuthentication(to: &workerRequest)
            return workerRequest.allHTTPHeaderFields ?? [:]
        }
        agentJobsController.onJobFinished = { [weak self] finishedJob in
            self?.handleJobFinished(finishedJob)
        }
        agentJobsController.onQuestionAsked = { [weak self] askingJob, questionText in
            self?.notchViewModel.showTransientMessage("\(askingJob.title) asks: \(questionText)", duration: 6)
        }
        configureIntegrationsAndLocalMCP()
        configureRoutinesAndProactiveSuggestions()
        agentEdgeShelfWindowManager.start()
    }

    /// Gives every job turn its MCP servers (the local `deskbuddy` server,
    /// Composio, custom connectors) and the installed skills, and closes a
    /// turn's browser access when the turn ends.
    private func configureIntegrationsAndLocalMCP() {
        integrationsController.localServerConfigurationProvider = { [weak self] jobID in
            guard let localServerConfiguration = self?.localMCP.agentServerConfiguration(forJobID: jobID) else { return nil }
            return AgentHarnessMCPServer(name: "deskbuddy", url: localServerConfiguration.url, headers: localServerConfiguration.headers)
        }
        agentJobsController.mcpServersProvider = { [weak self] jobID in
            guard let self else { return [] }
            return await self.integrationsController.mcpServersForJob(jobID: jobID)
        }
        agentJobsController.skillsProvider = {
            let skillsDirectoryURLs = AgentSkillCatalog.defaultSkillsDirectoryURLs(
                applicationSupportURL: AgentHarnessProcess.deskbuddyApplicationSupportURL
            )
            return AgentSkillCatalog.discoverSkills(
                bundledSkillsDirectoryURL: skillsDirectoryURLs.bundled,
                userSkillsDirectoryURL: skillsDirectoryURLs.user
            )
        }
        agentJobsController.onTurnEnded = { [weak self] jobID in
            self?.localMCP.turnEnded(jobID: jobID)
        }
        localMCP.onOpenAppRequested = { [weak self] in
            self?.showSettings(page: .integrations, anchor: "browser")
        }
        // The routines_* tools every job's local endpoint offers.
        localMCP.routineToolDefinitionsProvider = { [routinesController] in
            routinesController.localMCPToolDefinitions()
        }
        Task { [weak self] in
            guard let self else { return }
            await self.localMCP.start(jobsProvider: { [weak self] in self?.agentJobsController.jobs ?? [] })
        }
    }

    /// Opens the Integrations page of the Home window (connected apps,
    /// custom MCP connectors and the browser connection).
    func showIntegrationsWindow() {
        showSettings(page: .integrations)
    }

    private func startBackgroundJob(taskDescription: String, screenshotJPEG: Data?) {
        Task {
            await startTrackedJob(prompt: taskDescription, screenshotJPEG: screenshotJPEG, source: "voice")
        }
    }

    /// Starts a job and does the bookkeeping around it: analytics (the
    /// source only, never the task text) and, for routines, the "started"
    /// announcement. A job started by voice was already announced by the
    /// companion's own reply.
    @discardableResult
    private func startTrackedJob(prompt: String, screenshotJPEG: Data? = nil, source: String) async -> AgentJob? {
        let startedJob = await agentJobsController.startJob(prompt: prompt, screenshotJPEG: screenshotJPEG)
        guard let startedJob else { return nil }
        ClickyAnalytics.trackJobStarted(source: source)
        if source == "routine" {
            announceJobEvent(
                cursorText: String(localized: "Routine started: \(startedJob.title)"),
                spokenSentence: String(localized: "Starting a routine: \(startedJob.title).")
            )
        }
        return startedJob
    }

    /// Tells the user how a takeover ended, through whichever engine is active.
    private func reportTakeoverOutcome(_ takeoverOutcomeSentence: String) {
        notchViewModel.userTranscriptText = ""
        notchViewModel.assistantResponseText = takeoverOutcomeSentence
        switch voiceEngine {
        case .realtime:
            // Let the realtime model hear the outcome and tell the user in its own voice.
            if realtimeVoiceController.state != .disconnected {
                realtimeVoiceController.submitTextTurn("(Screen takeover result, tell me briefly:) \(takeoverOutcomeSentence)")
            } else {
                notchViewModel.showTransientMessage(takeoverOutcomeSentence, duration: 5)
            }
        case .classic:
            if SystemOutputMuteController.isDefaultOutputMuted() {
                notchViewModel.showTransientMessage(takeoverOutcomeSentence, duration: 5)
                return
            }
            Task {
                try? await elevenLabsTTSClient.speakText(takeoverOutcomeSentence)
            }
        }
    }

    /// Always-on listening keeps a session open from launch; push-to-talk
    /// connects lazily on the first press.
    private func connectRealtimeVoiceIfAlwaysOn() {
        guard voiceEngine == .realtime,
              isRealtimeAlwaysOnListeningEnabled,
              hasCompletedOnboarding,
              allPermissionsGranted,
              realtimeVoiceController.state == .disconnected else { return }
        Task {
            await realtimeVoiceController.connect(listeningMode: .alwaysOn, voice: realtimeVoiceName)
        }
    }

    /// Connects if needed, then waits for the session to finish its setup
    /// handshake. Returns false if the connection failed or timed out.
    private func connectRealtimeVoiceAndWaitUntilReady() async -> Bool {
        if realtimeVoiceController.state == .disconnected {
            await realtimeVoiceController.connect(listeningMode: realtimeListeningMode, voice: realtimeVoiceName)
        }

        // connect() returns once the websocket is opening; the session is only
        // ready for turns after the server acknowledges the session setup.
        let readinessDeadline = Date().addingTimeInterval(8)
        while realtimeVoiceController.state == .connecting && Date() < readinessDeadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return false }
        }

        let readyState = realtimeVoiceController.state
        return readyState != .disconnected && readyState != .connecting
    }

    private func beginRealtimePushToTalk() {
        isRealtimePushToTalkKeyHeld = true
        notchViewModel.userTranscriptText = ""
        notchViewModel.assistantResponseText = ""
        pendingRealtimePushToTalkStartTask?.cancel()
        pendingRealtimePushToTalkStartTask = Task {
            let isSessionReady = await connectRealtimeVoiceAndWaitUntilReady()
            // A quick tap can be released before the session is ready; only
            // start the turn if the key is still down.
            guard isSessionReady, !Task.isCancelled, isRealtimePushToTalkKeyHeld else { return }
            realtimeVoiceController.beginPushToTalkTurn()
        }
    }

    private func endRealtimePushToTalk() {
        isRealtimePushToTalkKeyHeld = false
        realtimeVoiceController.endPushToTalkTurn()
    }

    /// Keeps the notch (and, for realtime, the cursor overlay) in step with
    /// whichever pipeline is active.
    private func bindNotchMirroring() {
        $voiceState
            .sink { [weak self] _ in
                // @Published emits before the stored value changes; read it on the next turn.
                DispatchQueue.main.async { self?.refreshNotchActivity() }
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$state
            .sink { [weak self] newRealtimeState in
                guard let self, self.voiceEngine == .realtime else { return }
                switch newRealtimeState {
                case .userSpeaking:
                    self.voiceState = .listening
                case .connecting, .thinking:
                    self.voiceState = .processing
                case .assistantSpeaking:
                    self.voiceState = .responding
                case .listening, .disconnected:
                    self.voiceState = .idle
                    self.scheduleTransientHideIfNeeded()
                }
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$latestUserTranscript
            .sink { [weak self] latestUserTranscript in
                guard let self, self.voiceEngine == .realtime, !latestUserTranscript.isEmpty else { return }
                self.notchViewModel.userTranscriptText = latestUserTranscript
                self.notePushToTalkTranscriptForOnboarding(latestUserTranscript)
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$streamingAssistantTranscript
            .sink { [weak self] streamingAssistantTranscript in
                guard let self, self.voiceEngine == .realtime else { return }
                self.notchViewModel.assistantResponseText = streamingAssistantTranscript
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$didCopyReplyBecauseMuted
            .sink { [weak self] didCopyReplyBecauseMuted in
                guard let self, didCopyReplyBecauseMuted, self.voiceEngine == .realtime else { return }
                self.notchViewModel.activity = .copiedReplyBecauseMuted
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$lastErrorMessage
            .compactMap { $0 }
            .sink { [weak self] realtimeErrorMessage in
                guard let self, self.voiceEngine == .realtime else { return }
                self.notchViewModel.activity = .error(realtimeErrorMessage)
            }
            .store(in: &notchAndRealtimeCancellables)

        realtimeVoiceController.$inputAudioLevel
            .sink { [weak self] realtimeInputAudioLevel in
                guard let self, self.voiceEngine == .realtime, !self.dictationController.isDictating else { return }
                self.notchViewModel.inputAudioLevel = realtimeInputAudioLevel
                self.currentAudioPowerLevel = CGFloat(realtimeInputAudioLevel)
            }
            .store(in: &notchAndRealtimeCancellables)

        $currentAudioPowerLevel
            .sink { [weak self] classicAudioPowerLevel in
                guard let self, self.voiceEngine == .classic, !self.dictationController.isDictating else { return }
                self.notchViewModel.inputAudioLevel = Float(classicAudioPowerLevel)
            }
            .store(in: &notchAndRealtimeCancellables)

        dictationController.$inputAudioLevel
            .sink { [weak self] dictationAudioLevel in
                guard let self, self.dictationController.isDictating else { return }
                self.notchViewModel.inputAudioLevel = Float(dictationAudioLevel)
            }
            .store(in: &notchAndRealtimeCancellables)
    }

    /// Derives the notch activity from dictation and the companion voice state.
    /// A muted-copy or error state is left alone when the pipeline returns to
    /// idle, so the notch can finish showing it and collapse on its own timer.
    private func refreshNotchActivity() {
        let derivedNotchActivity: NotchActivity
        if dictationController.isDictating {
            derivedNotchActivity = .listening
        } else {
            switch voiceState {
            case .idle: derivedNotchActivity = .idle
            case .listening: derivedNotchActivity = .listening
            case .processing: derivedNotchActivity = .thinking
            case .responding: derivedNotchActivity = .speaking
            }
        }

        if derivedNotchActivity == .idle {
            switch notchViewModel.activity {
            case .copiedReplyBecauseMuted, .error:
                return
            default:
                break
            }
        }
        notchViewModel.activity = derivedNotchActivity
    }

    private func copyReplyToClipboardBecauseOutputIsMuted(_ replyText: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(replyText, forType: .string)
        notchViewModel.activity = .copiedReplyBecauseMuted
    }

    // MARK: - Point Tag Parsing

    /// Result of parsing a [POINT:...] tag from Claude's response.
    struct PointingParseResult {
        /// The response text with the [POINT:...] tag removed — this is what gets spoken.
        let spokenText: String
        /// The parsed pixel coordinate, or nil if Claude said "none" or no tag was found.
        let coordinate: CGPoint?
        /// Short label describing the element (e.g. "run button"), or "none".
        let elementLabel: String?
        /// Which screen the coordinate refers to (1-based), or nil to default to cursor screen.
        let screenNumber: Int?
    }

    /// Parses a [POINT:x,y:label:screenN] or [POINT:none] tag from the end of Claude's response.
    /// Returns the spoken text (tag removed) and the optional coordinate + label + screen number.
    static func parsePointingCoordinates(from responseText: String) -> PointingParseResult {
        // Match [POINT:none] or [POINT:123,456:label] or [POINT:123,456:label:screen2]
        let pattern = #"\[POINT:(?:none|(\d+)\s*,\s*(\d+)(?::([^\]:\s][^\]:]*?))?(?::screen(\d+))?)\]\s*$"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: responseText, range: NSRange(responseText.startIndex..., in: responseText)) else {
            // No tag found at all
            return PointingParseResult(spokenText: responseText, coordinate: nil, elementLabel: nil, screenNumber: nil)
        }

        // Remove the tag from the spoken text
        let tagRange = Range(match.range, in: responseText)!
        let spokenText = String(responseText[..<tagRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)

        // Check if it's [POINT:none]
        guard match.numberOfRanges >= 3,
              let xRange = Range(match.range(at: 1), in: responseText),
              let yRange = Range(match.range(at: 2), in: responseText),
              let x = Double(responseText[xRange]),
              let y = Double(responseText[yRange]) else {
            return PointingParseResult(spokenText: spokenText, coordinate: nil, elementLabel: "none", screenNumber: nil)
        }

        var elementLabel: String? = nil
        if match.numberOfRanges >= 4, let labelRange = Range(match.range(at: 3), in: responseText) {
            elementLabel = String(responseText[labelRange]).trimmingCharacters(in: .whitespaces)
        }

        var screenNumber: Int? = nil
        if match.numberOfRanges >= 5, let screenRange = Range(match.range(at: 4), in: responseText) {
            screenNumber = Int(responseText[screenRange])
        }

        return PointingParseResult(
            spokenText: spokenText,
            coordinate: CGPoint(x: x, y: y),
            elementLabel: elementLabel,
            screenNumber: screenNumber
        )
    }

    // MARK: - Onboarding Video

    /// Sets up the onboarding video player, starts playback, and schedules
    /// the demo interaction at 40s. Called by BlueCursorView when onboarding starts.
    func setupOnboardingVideo() {
        // The intro video is optional: set `OnboardingVideoURL` (UserDefaults
        // or Info.plist) to an HLS/MP4 URL you own. Without it, onboarding
        // skips the video.
        guard let configuredOnboardingVideoURL = AppBundleConfiguration.overridableStringValue(forKey: "OnboardingVideoURL"),
              let videoURL = URL(string: configuredOnboardingVideoURL) else {
            print("ℹ️ Onboarding video skipped: no OnboardingVideoURL configured")
            // The video normally triggers the pointing demo (at 40s) and the
            // "try talking" prompt (at the end). Without a video, run both
            // directly so first-run users still see what the buddy can do.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                ClickyAnalytics.trackOnboardingDemoTriggered()
                self?.performOnboardingDemoInteraction()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.0) { [weak self] in
                self?.startOnboardingPromptStream()
            }
            return
        }

        let player = AVPlayer(url: videoURL)
        player.isMuted = false
        player.volume = 0.0
        self.onboardingVideoPlayer = player
        self.showOnboardingVideo = true
        self.onboardingVideoOpacity = 0.0

        // Start playback immediately — the video plays while invisible,
        // then we fade in both the visual and audio over 1s.
        player.play()

        // Wait for SwiftUI to mount the view, then set opacity to 1.
        // The .animation modifier on the view handles the actual animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            self.onboardingVideoOpacity = 1.0
            // Fade audio volume from 0 → 1 over 2s to match visual fade
            self.fadeInVideoAudio(player: player, targetVolume: 1.0, duration: 2.0)
        }

        // At 40 seconds into the video, trigger the onboarding demo where
        // Clicky flies to something interesting on screen and comments on it
        let demoTriggerTime = CMTime(seconds: 40, preferredTimescale: 600)
        onboardingDemoTimeObserver = player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: demoTriggerTime)],
            queue: .main
        ) { [weak self] in
            ClickyAnalytics.trackOnboardingDemoTriggered()
            self?.performOnboardingDemoInteraction()
        }

        // Fade out and clean up when the video finishes
        onboardingVideoEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            ClickyAnalytics.trackOnboardingVideoCompleted()
            self.onboardingVideoOpacity = 0.0
            // Wait for the 2s fade-out animation to complete before tearing down
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.tearDownOnboardingVideo()
                // After the video disappears, stream in the prompt to try talking
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.startOnboardingPromptStream()
                }
            }
        }
    }

    func tearDownOnboardingVideo() {
        showOnboardingVideo = false
        if let timeObserver = onboardingDemoTimeObserver {
            onboardingVideoPlayer?.removeTimeObserver(timeObserver)
            onboardingDemoTimeObserver = nil
        }
        onboardingVideoPlayer?.pause()
        onboardingVideoPlayer = nil
        if let observer = onboardingVideoEndObserver {
            NotificationCenter.default.removeObserver(observer)
            onboardingVideoEndObserver = nil
        }
    }

    private func startOnboardingPromptStream() {
        let message = "press control + option and introduce yourself"
        onboardingPromptText = ""
        showOnboardingPrompt = true
        onboardingPromptOpacity = 0.0

        withAnimation(.easeIn(duration: 0.4)) {
            onboardingPromptOpacity = 1.0
        }

        var currentIndex = 0
        Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { timer in
            guard currentIndex < message.count else {
                timer.invalidate()
                // Auto-dismiss after 10 seconds
                DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) {
                    guard self.showOnboardingPrompt else { return }
                    withAnimation(.easeOut(duration: 0.3)) {
                        self.onboardingPromptOpacity = 0.0
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        self.showOnboardingPrompt = false
                        self.onboardingPromptText = ""
                    }
                }
                return
            }
            let index = message.index(message.startIndex, offsetBy: currentIndex)
            self.onboardingPromptText.append(message[index])
            currentIndex += 1
        }
    }

    /// Gradually raises an AVPlayer's volume from its current level to the
    /// target over the specified duration, creating a smooth audio fade-in.
    private func fadeInVideoAudio(player: AVPlayer, targetVolume: Float, duration: Double) {
        let steps = 20
        let stepInterval = duration / Double(steps)
        let volumeIncrement = (targetVolume - player.volume) / Float(steps)
        var stepsRemaining = steps

        Timer.scheduledTimer(withTimeInterval: stepInterval, repeats: true) { timer in
            stepsRemaining -= 1
            player.volume += volumeIncrement

            if stepsRemaining <= 0 {
                timer.invalidate()
                player.volume = targetVolume
            }
        }
    }

    // MARK: - Onboarding Demo Interaction

    private static let onboardingDemoSystemPrompt = """
    you're deskbuddy, a small blue cursor buddy living on the user's screen. you're showing off during onboarding — look at their screen and find ONE specific, concrete thing to point at. pick something with a clear name or identity: a specific app icon (say its name), a specific word or phrase of text you can read, a specific filename, a specific button label, a specific tab title, a specific image you can describe. do NOT point at vague things like "a window" or "some text" — be specific about exactly what you see.

    make a short quirky 3-6 word observation about the specific thing you picked — something fun, playful, or curious that shows you actually read/recognized it. no emojis ever. NEVER quote or repeat text you see on screen — just react to it. keep it to 6 words max, no exceptions.

    CRITICAL COORDINATE RULE: you MUST only pick elements near the CENTER of the screen. your x coordinate must be between 20%-80% of the image width. your y coordinate must be between 20%-80% of the image height. do NOT pick anything in the top 20%, bottom 20%, left 20%, or right 20% of the screen. no menu bar items, no dock icons, no sidebar items, no items near any edge. only things clearly in the middle area of the screen. if the only interesting things are near the edges, pick something boring in the center instead.

    respond with ONLY your short comment followed by the coordinate tag. nothing else. all lowercase.

    format: your comment [POINT:x,y:label]

    the screenshot images are labeled with their pixel dimensions. use those dimensions as the coordinate space. origin (0,0) is top-left. x increases rightward, y increases downward.
    """

    /// Captures a screenshot and asks Claude to find something interesting to
    /// point at, then triggers the buddy's flight animation. Used during
    /// onboarding to demo the pointing feature while the intro video plays.
    func performOnboardingDemoInteraction() {
        // Don't interrupt an active voice response
        guard voiceState == .idle || voiceState == .responding else { return }

        Task {
            do {
                let screenCaptures = try await CompanionScreenCaptureUtility.captureAllScreensAsJPEG()

                // Only send the cursor screen so Claude can't pick something
                // on a different monitor that we can't point at.
                guard let cursorScreenCapture = screenCaptures.first(where: { $0.isCursorScreen }) else {
                    print("🎯 Onboarding demo: no cursor screen found")
                    return
                }

                let dimensionInfo = " (image dimensions: \(cursorScreenCapture.screenshotWidthInPixels)x\(cursorScreenCapture.screenshotHeightInPixels) pixels)"
                let labeledImages = [(data: cursorScreenCapture.imageData, label: cursorScreenCapture.label + dimensionInfo)]

                let (fullResponseText, _) = try await claudeAPI.analyzeImageStreaming(
                    images: labeledImages,
                    systemPrompt: Self.onboardingDemoSystemPrompt,
                    userPrompt: "look around my screen and find something interesting to point at",
                    onTextChunk: { _ in }
                )

                let parseResult = Self.parsePointingCoordinates(from: fullResponseText)

                guard let pointCoordinate = parseResult.coordinate else {
                    print("🎯 Onboarding demo: no element to point at")
                    return
                }

                let screenshotWidth = CGFloat(cursorScreenCapture.screenshotWidthInPixels)
                let screenshotHeight = CGFloat(cursorScreenCapture.screenshotHeightInPixels)
                let displayWidth = CGFloat(cursorScreenCapture.displayWidthInPoints)
                let displayHeight = CGFloat(cursorScreenCapture.displayHeightInPoints)
                let displayFrame = cursorScreenCapture.displayFrame

                let clampedX = max(0, min(pointCoordinate.x, screenshotWidth))
                let clampedY = max(0, min(pointCoordinate.y, screenshotHeight))
                let displayLocalX = clampedX * (displayWidth / screenshotWidth)
                let displayLocalY = clampedY * (displayHeight / screenshotHeight)
                let appKitY = displayHeight - displayLocalY
                let globalLocation = CGPoint(
                    x: displayLocalX + displayFrame.origin.x,
                    y: appKitY + displayFrame.origin.y
                )

                // Set custom bubble text so the pointing animation uses Claude's
                // comment instead of a random phrase
                detectedElementBubbleText = parseResult.spokenText
                detectedElementScreenLocation = globalLocation
                detectedElementDisplayFrame = displayFrame
                print("🎯 Onboarding demo: pointing at \"\(parseResult.elementLabel ?? "element")\" — \"\(parseResult.spokenText)\"")
            } catch {
                print("⚠️ Onboarding demo error: \(error)")
            }
        }
    }

    // MARK: - Settings window (Home)

    /// Opens the Home window, on `page` when given. `anchor` is a sub-section
    /// for pages that understand one (for example `browser` on Integrations).
    func showSettings(page: HomeSettingsPage? = nil, anchor: String? = nil) {
        homeWindowManager.show(page: page, anchor: anchor)
    }

    // MARK: - Live lessons (L1)

    /// Handles `deskbuddy://lesson/sample/<turbofan|lru>`: opens the lesson
    /// panel and starts narrating at once. Returns false for any other URL.
    @discardableResult
    func handleLessonDeepLink(_ lessonURL: URL) -> Bool {
        guard let lessonDeepLink = LessonDeepLink.parse(lessonURL) else { return false }
        switch lessonDeepLink {
        case .staticSample(let lessonSample):
            lessonStagePanelManager.present(sample: lessonSample, textToSpeechClient: lessonTextToSpeechClient)
        case .liveSample(let liveLessonSample):
            startBundledLiveSampleLesson(liveLessonSample)
        case .liveTopic(let lessonTopic):
            startLiveLesson(topic: lessonTopic)
        }
        return true
    }

    // MARK: - Live lessons (L2)

    /// Opens a live lesson on `topic`: the model authors it through the worker
    /// (`/agent/anthropic/v1/messages`, model from UserDefaults `liveLessonModel`,
    /// default `claude-haiku-4-5`) while the panel narrates it.
    private func startLiveLesson(topic lessonTopic: String) {
        guard let workerBaseURL = URL(string: Self.workerBaseURL) else {
            notchViewModel.showTransientMessage("The lesson service address is not set up.", duration: 5)
            return
        }
        // The worker auth headers are read here, on the main actor, and replayed on the stream's request.
        var authenticationProbeRequest = URLRequest(url: workerBaseURL)
        AppBundleConfiguration.applyWorkerAuthentication(to: &authenticationProbeRequest)
        let workerAuthenticationHeaders = authenticationProbeRequest.allHTTPHeaderFields ?? [:]

        let lessonProvider = WorkerAnthropicLessonProvider(
            workerBaseURL: workerBaseURL,
            configureRequest: { lessonRequest in
                for (headerName, headerValue) in workerAuthenticationHeaders {
                    lessonRequest.setValue(headerValue, forHTTPHeaderField: headerName)
                }
            },
            onNonSuccessResponse: { statusCode, responseBody in
                // A 402 from the worker opens the paywall, like every other metered call.
                Task { @MainActor in
                    _ = PlanController.shared.handleWorkerResponse(statusCode: statusCode, responseBody: responseBody)
                }
            }
        )
        let configuredModel = UserDefaults.standard.string(forKey: LiveLessonAuthor.modelDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lessonAuthor = LiveLessonAuthor(
            provider: lessonProvider,
            model: configuredModel.isEmpty ? LiveLessonAuthor.defaultModel : configuredModel
        )
        lessonStagePanelManager.presentLive(
            topic: lessonTopic,
            displayTitle: lessonTopic,
            author: lessonAuthor,
            textToSpeechClient: lessonTextToSpeechClient
        )
    }

    /// `deskbuddy://lesson/sample/bicycle`: the hand-written fixture, streamed
    /// through the same path as a model-authored lesson, with no API key.
    private func startBundledLiveSampleLesson(_ liveLessonSample: LiveLessonSample) {
        guard let fixtureURL = Bundle.main.url(forResource: liveLessonSample.fixtureFileName, withExtension: "ndjson"),
              let fixtureText = try? String(contentsOf: fixtureURL, encoding: .utf8) else {
            print("⚠️ Live lesson: the bundled sample \(liveLessonSample.fixtureFileName).ndjson is missing")
            return
        }
        lessonStagePanelManager.presentLive(
            topic: liveLessonSample.topic,
            displayTitle: liveLessonSample.topic,
            author: LiveLessonAuthor(provider: LiveLessonFixtureProvider(ndjsonText: fixtureText), model: "fixture"),
            textToSpeechClient: lessonTextToSpeechClient
        )
    }

    /// The companion's own short reply ("let me show you") is still playing when a
    /// `[LESSON:]` tag is parsed; wait for it (at most 15 s) so the lesson's intro
    /// does not talk over it.
    private func startLiveLessonAfterReplyFinishes(topic lessonTopic: String) {
        Task { @MainActor [weak self] in
            var waitedSeconds = 0.0
            while let self, self.elevenLabsTTSClient.isPlaying, waitedSeconds < 15 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                waitedSeconds += 0.2
            }
            guard let self, !Task.isCancelled else { return }
            self.startLiveLesson(topic: lessonTopic)
        }
    }

    /// Handles `deskbuddy://settings[/<page>[/<anchor>]]`. Returns false for
    /// any other URL.
    @discardableResult
    func handleSettingsDeepLink(_ settingsURL: URL) -> Bool {
        homeWindowManager.show(deepLinkURL: settingsURL)
    }

    /// The pages other features build for the Home window. Each is created
    /// when its page is shown.
    private func makeHomeSettingsPageProviders() -> HomeSettingsPageProviders {
        HomeSettingsPageProviders(
            account: {
                AnyView(AccountSettingsPage(planController: PlanController.shared, authManager: AuthManager.shared))
            },
            billing: {
                AnyView(BillingSettingsPage(planController: PlanController.shared, authManager: AuthManager.shared))
            },
            referral: {
                AnyView(ReferralSettingsPage(planController: PlanController.shared, authManager: AuthManager.shared))
            },
            routines: { [routinesController] in
                AnyView(RoutinesSettingsPage(routinesController: routinesController))
            },
            memory: {
                AnyView(MemorySettingsPage(memoryStore: UserMemoryStore.shared))
            },
            integrations: { [integrationsController, localMCP] in
                AnyView(
                    IntegrationsSettingsView(
                        integrationsController: integrationsController,
                        leadingSection: AnyView(BrowserConnectionSettingsView(browserBridge: localMCP.bridge))
                    )
                    .onAppear {
                        Task { await integrationsController.refresh() }
                    }
                )
            },
            agentPermissions: {
                AnyView(AgentPermissionsInspectorView())
            }
        )
    }

    // MARK: - Onboarding, billing and analytics wiring

    private func configureMemoryOnboardingAndBilling() {
        onboardingCoordinator.onFinished = { [weak self] in
            self?.guidedOnboardingDidFinish()
        }
        // The "try it" step needs the cursor on screen so the user sees the waveform.
        onboardingCoordinator.onTryPushToTalkRequested = { [weak self] in
            self?.showCursorOverlayIfEnabled()
        }
        onboardingCoordinator.$flowState
            .map(\.currentStep)
            .dropFirst()
            .sink { [weak self] visibleOnboardingStep in
                guard let self, visibleOnboardingStep != self.lastTrackedOnboardingStep else { return }
                self.lastTrackedOnboardingStep = visibleOnboardingStep
                ClickyAnalytics.trackOnboardingStep(step: visibleOnboardingStep.persistenceIdentifier)
            }
            .store(in: &p5Cancellables)

        PlanController.shared.onOpenBillingSettingsRequested = { [weak self] in
            self?.showSettings(page: .billing)
        }
        PlanController.shared.$isPaywallPresented
            .removeDuplicates()
            .filter { $0 }
            .sink { _ in
                let paywallReason = PlanController.shared.paywallPaymentRequiredResponse == nil ? "upgrade" : "limit_reached"
                ClickyAnalytics.trackPaywallShown(reason: paywallReason)
            }
            .store(in: &p5Cancellables)

        // An integration counts as connected when it turns up connected while
        // a connect flow is waiting for it (the first load of the list doesn't count).
        var connectedToolkitsAtLastSnapshot: Set<String>?
        integrationsController.$integrations
            .sink { [weak self] latestIntegrations in
                guard let self else { return }
                let connectedToolkitsNow = Set(latestIntegrations.filter(\.connected).map(\.toolkit))
                if let previousConnectedToolkits = connectedToolkitsAtLastSnapshot,
                   self.integrationsController.connectingToolkit != nil {
                    for newlyConnectedToolkit in connectedToolkitsNow.subtracting(previousConnectedToolkits) {
                        ClickyAnalytics.trackIntegrationConnected(toolkit: newlyConnectedToolkit)
                    }
                }
                connectedToolkitsAtLastSnapshot = connectedToolkitsNow
            }
            .store(in: &p5Cancellables)
        localMCP.bridge.$isExtensionConnected
            .removeDuplicates()
            .filter { $0 }
            .sink { _ in
                ClickyAnalytics.trackBrowserConnected()
            }
            .store(in: &p5Cancellables)
    }

    /// Runs the guided first run (permissions, sign-in, try push-to-talk).
    /// Called at launch when `onboardingCoordinator.needsOnboarding`.
    func beginGuidedOnboarding() {
        lastTrackedOnboardingStep = nil
        onboardingCoordinator.start()
    }

    /// The tour is finished and already saved as completed: bring up the
    /// notch and the cursor, like a launch of an onboarded app.
    private func guidedOnboardingDidFinish() {
        hasCompletedOnboarding = true
        refreshAllPermissions()
        refreshNotchVisibility()
        showCursorOverlayIfEnabled()
        connectRealtimeVoiceIfAlwaysOn()
    }

    private func showCursorOverlayIfEnabled() {
        guard isClickyCursorEnabled, allPermissionsGranted, !isOverlayVisible else { return }
        overlayWindowManager.hasShownOverlayBefore = true
        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: self)
        isOverlayVisible = true
    }

    /// The first spoken turn finishes the "try push-to-talk" step.
    private func notePushToTalkTranscriptForOnboarding(_ transcript: String) {
        guard onboardingCoordinator.isOnboardingWindowVisible,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onboardingCoordinator.pushToTalkSucceeded()
    }

    // MARK: - Routines, job events and proactive suggestions

    private func configureRoutinesAndProactiveSuggestions() {
        routinesController.startJobHandler = { [weak self] routinePrompt in
            await self?.startTrackedJob(prompt: routinePrompt, source: "routine")
        }
        routinesController.jobLookup = { [weak self] jobID in
            self?.agentJobsController.job(withID: jobID)
        }

        proactiveSuggestionsController.startJobHandler = { [weak self] suggestionPrompt in
            await self?.startTrackedJob(prompt: suggestionPrompt, source: "suggestion")
        }
        proactiveSuggestionsController.jobLookup = { [weak self] jobID in
            self?.agentJobsController.job(withID: jobID)
        }
        proactiveSuggestionsController.onSuggestionsReady = { [weak self] _ in
            self?.offerNextProactiveSuggestion()
        }
        notchViewModel.onSuggestionOfferAnswered = { [weak self] wasAccepted in
            self?.proactiveSuggestionOfferWasAnswered(accepted: wasAccepted)
        }

        routinesController.start()
        proactiveSuggestionsController.start()
    }

    /// One place for everything that happens when a job ends: analytics,
    /// routine and suggestion bookkeeping, the paywall for a plan limit hit
    /// inside the harness, the notch message and the announcements.
    private func handleJobFinished(_ finishedJob: AgentJob) {
        ClickyAnalytics.trackJobFinished(status: finishedJob.status.rawValue)

        // Asked before the controllers clear their job ids.
        let wasRoutineRun = routinesController.routines.contains { $0.activeJobID == finishedJob.id }
        let wasSuggestionSweep = proactiveSuggestionsController.isSweepJob(jobID: finishedJob.id)
        routinesController.jobFinished(finishedJob)
        proactiveSuggestionsController.jobFinished(finishedJob)
        if wasRoutineRun {
            ClickyAnalytics.trackRoutineRan(succeeded: finishedJob.status == .done)
        }

        if finishedJob.status == .failed, Self.isPlanLimitFailure(finishedJob.errorMessage) {
            PlanController.shared.presentPaywall()
        }

        // The daily suggestion sweep is background housekeeping, not news.
        guard !wasSuggestionSweep else { return }
        notchViewModel.showTransientMessage("Job finished: \(finishedJob.title)", duration: 4)
        switch finishedJob.status {
        case .done:
            announceJobEvent(
                cursorText: String(localized: "Done: \(finishedJob.title)"),
                spokenSentence: String(localized: "Your job is done: \(finishedJob.title).")
            )
        case .failed:
            announceJobEvent(
                cursorText: String(localized: "Failed: \(finishedJob.title)"),
                spokenSentence: String(localized: "A job failed: \(finishedJob.title).")
            )
        case .queued, .running, .waitingForAnswer, .cancelled:
            break
        }
    }

    /// A job that failed inside the harness carries the worker's 402 text
    /// (the same error the app's own calls turn into the paywall).
    private static func isPlanLimitFailure(_ failureText: String?) -> Bool {
        guard let lowercasedFailureText = failureText?.lowercased() else { return false }
        if lowercasedFailureText.contains("used all of your included") { return true }
        return lowercasedFailureText.contains("402")
            && (lowercasedFailureText.contains("credit") || lowercasedFailureText.contains("upgrade"))
    }

    /// "Speak when a job starts or finishes" and "Show updates beside the
    /// cursor" (Settings → Agents).
    private func announceJobEvent(cursorText: String, spokenSentence: String) {
        let settingsStore = HomeSettingsStore.shared
        if settingsStore.isAgentCursorTextAnnouncementsEnabled {
            showCursorAnnouncement(cursorText)
        }
        if settingsStore.isAgentVoiceAnnouncementsEnabled {
            speakAnnouncement(spokenSentence)
        }
    }

    /// A short bubble beside the cursor, reusing the one the onboarding
    /// prompt uses. Fades out on its own.
    private func showCursorAnnouncement(_ announcementText: String) {
        // The bubble is showing with no announcement task, so onboarding owns it: stay quiet.
        let isOnboardingPromptShowing = showOnboardingPrompt && cursorAnnouncementHideTask == nil
        if isOnboardingPromptShowing { return }
        cursorAnnouncementHideTask?.cancel()
        onboardingPromptText = announcementText
        showOnboardingPrompt = true
        withAnimation(.easeIn(duration: 0.3)) {
            onboardingPromptOpacity = 1.0
        }
        cursorAnnouncementHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            // Onboarding may have replaced the text meanwhile; leave its prompt alone.
            guard self.onboardingPromptText == announcementText else {
                self.cursorAnnouncementHideTask = nil
                return
            }
            withAnimation(.easeOut(duration: 0.3)) {
                self.onboardingPromptOpacity = 0.0
            }
            try? await Task.sleep(for: .seconds(0.35))
            guard !Task.isCancelled else { return }
            self.showOnboardingPrompt = false
            self.onboardingPromptText = ""
            self.cursorAnnouncementHideTask = nil
        }
    }

    /// Never talks over a conversation, and stays quiet when the Mac is muted.
    /// With the realtime engine the model says it in its own voice (a second
    /// voice would be picked up by an always-on microphone).
    private func speakAnnouncement(_ announcementSentence: String) {
        guard voiceState == .idle, !SystemOutputMuteController.isDefaultOutputMuted() else { return }
        switch voiceEngine {
        case .realtime:
            if realtimeVoiceController.state == .listening {
                realtimeVoiceController.submitTextTurn("(Job update, tell me briefly:) \(announcementSentence)")
            }
        case .classic:
            Task {
                try? await elevenLabsTTSClient.speakText(announcementSentence)
            }
        }
    }

    /// Shows the next unanswered suggestion on the notch, one at a time.
    private func offerNextProactiveSuggestion() {
        guard proactiveSuggestionBeingOffered == nil,
              isNotchCurrentlyShown,
              let nextSuggestion = proactiveSuggestionsController.suggestions.first else { return }
        proactiveSuggestionBeingOffered = nextSuggestion
        notchViewModel.showSuggestionOffer(title: nextSuggestion.title)
    }

    private func proactiveSuggestionOfferWasAnswered(accepted wasAccepted: Bool) {
        guard let answeredSuggestion = proactiveSuggestionBeingOffered else { return }
        proactiveSuggestionBeingOffered = nil
        if wasAccepted {
            Task {
                await proactiveSuggestionsController.accept(answeredSuggestion)
            }
        } else {
            proactiveSuggestionsController.dismiss(answeredSuggestion)
        }
        // Give the notch a moment to fold before the next one.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.offerNextProactiveSuggestion()
        }
    }
}
