//
//  OnboardingCoordinator.swift
//  leanring-buddy
//
//  Runs the guided first run in its own window: welcome → microphone →
//  screen recording → test screenshot → accessibility → (sign-in) → try
//  push-to-talk → done. Navigation rules live in `OnboardingFlowState`
//  (pure, tested); this class performs the side effects: requests, polling,
//  the floating guide next to System Settings, relaunch, persistence.
//
//  Integrator API: `needsOnboarding`, `start()`, `replayWelcomeTour()`,
//  `onFinished`, `onTryPushToTalkRequested`, `pushToTalkSucceeded()`.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class OnboardingCoordinator: NSObject, ObservableObject, NSWindowDelegate {
    private static let permissionPollingIntervalSeconds: TimeInterval = 1.0
    /// How long a step shows its "ready" state before moving on, so the
    /// user sees that the grant landed.
    private static let autoAdvanceDelaySeconds: Double = 0.9

    @Published private(set) var flowState = OnboardingFlowState(includesSignInStep: false)
    /// Snapshot of live statuses so SwiftUI re-renders when one flips.
    @Published private(set) var permissionStatusesByKind: [PermissionKind: PermissionAuthorizationStatus] = [:]
    @Published private(set) var isOnboardingWindowVisible = false
    @Published private(set) var isPermissionRequestInFlight = false
    @Published private(set) var didLastTestScreenshotFail = false
    /// True between "goal reached" and the automatic move to the next step.
    @Published private(set) var isShowingStepSuccess = false

    /// Called after the user finishes the last step (completion is already
    /// persisted). The integrator shows the cursor overlay / notch here.
    var onFinished: (() -> Void)?
    /// Called when the "try it" step appears, so the integrator can make sure
    /// push-to-talk is live (overlay ready, shortcut monitor running).
    var onTryPushToTalkRequested: (() -> Void)?

    let authManager: AuthManager
    private let permissionStatusProbe: PermissionStatusProbing
    private let completionStore: OnboardingCompletionStore
    private let guidePanelController = PermissionGuidePanelController()
    private var onboardingWindow: NSWindow?
    private var permissionPollingTimer: Timer?
    private var appDidBecomeActiveObserver: NSObjectProtocol?
    private var pendingAutoAdvanceTask: Task<Void, Never>?
    private var authStateCancellable: AnyCancellable?
    /// Set while `finish()` closes the window, so `windowWillClose` can tell
    /// a finished run from the user closing the window midway.
    private var isClosingBecauseFinished = false

    init(
        permissionStatusProbe: PermissionStatusProbing = LivePermissionStatusProbe(),
        completionStore: OnboardingCompletionStore = OnboardingCompletionStore(),
        authManager: AuthManager? = nil
    ) {
        self.permissionStatusProbe = permissionStatusProbe
        self.completionStore = completionStore
        // Resolved here rather than as a default argument: default arguments
        // are evaluated outside the main actor, where `shared` isn't reachable.
        self.authManager = authManager ?? AuthManager.shared
        super.init()
        // A sign-in that completes on the sign-in step moves the flow on.
        authStateCancellable = self.authManager.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.checkWhetherCurrentStepGoalWasReached()
                }
            }
    }

    // MARK: - Integrator API

    /// True until the flow was finished once (or the legacy onboarding was).
    var needsOnboarding: Bool {
        completionStore.needsOnboarding
    }

    /// Shows the onboarding window. Resumes on the saved step when the app
    /// was relaunched midway (Screen Recording), else starts at welcome.
    func start() {
        beginFlow(resumingAt: completionStore.loadResumeStep())
    }

    /// Runs the tour again from the welcome screen. Steps that are already
    /// done (granted permissions, signed in) are skipped.
    func replayWelcomeTour() {
        completionStore.clearResumeStep()
        beginFlow(resumingAt: nil)
    }

    /// The integrator calls this after the first push-to-talk turn worked
    /// (for example when a non-empty transcript arrived).
    func pushToTalkSucceeded() {
        flowState.markPushToTalkSucceeded()
        checkWhetherCurrentStepGoalWasReached()
    }

    // MARK: - Status the view reads

    var isUserSignedIn: Bool {
        if case .signedIn = authManager.state { return true }
        return false
    }

    private var isSignInAvailable: Bool {
        if case .unavailable = authManager.state { return false }
        return true
    }

    func status(of permissionKind: PermissionKind) -> PermissionAuthorizationStatus {
        permissionStatusesByKind[permissionKind] ?? permissionStatusProbe.currentStatus(of: permissionKind)
    }

    func primaryAction(for permissionKind: PermissionKind) -> PermissionStepPrimaryAction {
        flowState.primaryAction(for: permissionKind, permissionStatusProbe: permissionStatusProbe)
    }

    func shouldOfferRelaunch(for permissionKind: PermissionKind) -> Bool {
        flowState.shouldOfferRelaunch(for: permissionKind, permissionStatusProbe: permissionStatusProbe)
    }

    func hasRequested(_ permissionKind: PermissionKind) -> Bool {
        flowState.requestedPermissionKinds.contains(permissionKind)
    }

    var canGoBack: Bool {
        flowState.canGoBack(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn)
    }

    // MARK: - Actions from the view

    func goToNextStep() {
        flowState.goToNextStep(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn)
        didEnterCurrentStep()
    }

    func goToPreviousStep() {
        flowState.goToPreviousStep(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn)
        didEnterCurrentStep()
    }

    /// The big button on a permission step.
    func performPrimaryAction(for permissionKind: PermissionKind) {
        switch primaryAction(for: permissionKind) {
        case .continueToNextStep:
            goToNextStep()
        case .openSystemSettings:
            openSystemSettings(for: permissionKind)
        case .requestAccess:
            requestAccess(for: permissionKind)
        }
    }

    func openSystemSettings(for permissionKind: PermissionKind) {
        flowState.markPermissionRequested(permissionKind)
        LivePermissionRequester.openSystemSettings(for: permissionKind.systemSettingsPane)
        guidePanelController.beginGuiding(permissionKind: permissionKind)
    }

    /// Saves the current step so the relaunched app resumes right here.
    func relaunchToApplyPermission() {
        completionStore.saveResumeStep(flowState.currentStep)
        LivePermissionRequester.relaunchApplication()
    }

    /// Last step's button: persists completion (both keys) and closes.
    func finish() {
        completionStore.markCompleted(at: Date())
        isClosingBecauseFinished = true
        onboardingWindow?.close()
        isClosingBecauseFinished = false
        onFinished?()
    }

    // MARK: - Flow

    private func beginFlow(resumingAt resumeStep: OnboardingStep?) {
        var newFlowState = OnboardingFlowState(includesSignInStep: isSignInAvailable)
        newFlowState.begin(resumingAt: resumeStep, permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn)
        flowState = newFlowState
        refreshPermissionStatusSnapshot()
        showOnboardingWindow()
        startPermissionPolling()
        didEnterCurrentStep()
    }

    private func didEnterCurrentStep() {
        pendingAutoAdvanceTask?.cancel()
        pendingAutoAdvanceTask = nil
        isShowingStepSuccess = false
        didLastTestScreenshotFail = false
        guidePanelController.stopGuiding()
        completionStore.saveResumeStep(flowState.currentStep)

        if flowState.currentStep == .tryPushToTalk {
            onTryPushToTalkRequested?()
        }
        checkWhetherCurrentStepGoalWasReached()
    }

    private func requestAccess(for permissionKind: PermissionKind) {
        guard !isPermissionRequestInFlight else { return }
        isPermissionRequestInFlight = true
        didLastTestScreenshotFail = false
        flowState.markPermissionRequested(permissionKind)
        Task { @MainActor in
            let permissionRequestOutcome = await LivePermissionRequester.requestAccess(for: permissionKind)
            isPermissionRequestInFlight = false
            switch permissionRequestOutcome {
            case .openedSystemSettings:
                guidePanelController.beginGuiding(permissionKind: permissionKind)
            case .presentedSystemPrompt:
                // The Accessibility and Screen Recording alerts both offer
                // "Open System Settings"; have the guide ready for when the
                // user takes that route (it only shows beside Settings).
                if permissionKind != .microphone {
                    guidePanelController.beginGuiding(permissionKind: permissionKind)
                }
            case .testCaptureFailed:
                didLastTestScreenshotFail = true
            case .alreadyGranted, .testCaptureSucceeded:
                break
            }
            refreshPermissionStatusSnapshot()
            checkWhetherCurrentStepGoalWasReached()
        }
    }

    private func checkWhetherCurrentStepGoalWasReached() {
        guard isOnboardingWindowVisible, pendingAutoAdvanceTask == nil else { return }

        let isSignInStepDone = flowState.currentStep == .signIn && isUserSignedIn
        guard isSignInStepDone || flowState.shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: permissionStatusProbe) else {
            return
        }

        let stepThatReachedItsGoal = flowState.currentStep
        let wasGuidingInSystemSettings = guidePanelController.isGuiding
        guidePanelController.stopGuiding()
        isShowingStepSuccess = true
        // The user granted from System Settings: bring the flow back to them.
        if wasGuidingInSystemSettings {
            bringOnboardingWindowToFront()
        }

        pendingAutoAdvanceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(OnboardingCoordinator.autoAdvanceDelaySeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.pendingAutoAdvanceTask = nil
            guard self.flowState.currentStep == stepThatReachedItsGoal else { return }
            self.goToNextStep()
        }
    }

    // MARK: - Polling

    private func startPermissionPolling() {
        if permissionPollingTimer == nil {
            permissionPollingTimer = Timer.scheduledTimer(withTimeInterval: OnboardingCoordinator.permissionPollingIntervalSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPermissionStatusSnapshot()
                    self?.checkWhetherCurrentStepGoalWasReached()
                }
            }
        }
        // Returning from System Settings is the most likely moment a status
        // changed, so check right away instead of waiting for the next tick.
        if appDidBecomeActiveObserver == nil {
            appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPermissionStatusSnapshot()
                    self?.checkWhetherCurrentStepGoalWasReached()
                }
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollingTimer?.invalidate()
        permissionPollingTimer = nil
        if let appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(appDidBecomeActiveObserver)
        }
        appDidBecomeActiveObserver = nil
    }

    private func refreshPermissionStatusSnapshot() {
        var latestStatusesByKind: [PermissionKind: PermissionAuthorizationStatus] = [:]
        for permissionKind in PermissionKind.allCases {
            latestStatusesByKind[permissionKind] = permissionStatusProbe.currentStatus(of: permissionKind)
        }
        if latestStatusesByKind != permissionStatusesByKind {
            permissionStatusesByKind = latestStatusesByKind
        }
    }

    // MARK: - Window

    private func showOnboardingWindow() {
        if onboardingWindow == nil {
            let onboardingHostingController = NSHostingController(rootView: OnboardingWindowView(onboardingCoordinator: self))
            let newOnboardingWindow = NSWindow(contentViewController: onboardingHostingController)
            newOnboardingWindow.styleMask = [.titled, .closable, .fullSizeContentView]
            newOnboardingWindow.titlebarAppearsTransparent = true
            newOnboardingWindow.titleVisibility = .hidden
            newOnboardingWindow.title = String(localized: "Welcome to Deskbuddy")
            newOnboardingWindow.isMovableByWindowBackground = true
            newOnboardingWindow.isReleasedWhenClosed = false
            newOnboardingWindow.appearance = NSAppearance(named: .darkAqua)
            newOnboardingWindow.backgroundColor = NSColor(DS.Colors.background)
            newOnboardingWindow.setContentSize(NSSize(width: OnboardingWindowView.windowWidth, height: OnboardingWindowView.windowHeight))
            newOnboardingWindow.delegate = self
            newOnboardingWindow.center()
            onboardingWindow = newOnboardingWindow
        }
        isOnboardingWindowVisible = true
        bringOnboardingWindowToFront()
    }

    private func bringOnboardingWindowToFront() {
        // Deskbuddy is a menu bar app (LSUIElement), so it has to activate
        // itself for its window to come forward.
        NSApp.activate()
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }

    /// Closing midway keeps the saved step, so the next `start()` resumes.
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === onboardingWindow else { return }
        pendingAutoAdvanceTask?.cancel()
        pendingAutoAdvanceTask = nil
        stopPermissionPolling()
        guidePanelController.stopGuiding()
        isOnboardingWindowVisible = false
        onboardingWindow = nil
        if !isClosingBecauseFinished {
            print("🧭 Onboarding closed before finishing, on step \(flowState.currentStep.persistenceIdentifier)")
        }
    }
}
