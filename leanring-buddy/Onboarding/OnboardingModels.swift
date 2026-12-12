//
//  OnboardingModels.swift
//  leanring-buddy
//
//  Pure (Foundation-only) model of the first-run onboarding: which permissions
//  Deskbuddy needs, how their live status is read (through a probe protocol so
//  the logic suite can fake it without TCC), the ordered step list with its
//  skip/back/next rules, and where completion is stored. The AppKit side
//  (`OnboardingCoordinator`, the window, the guide panel, the live probe) only
//  calls into these types, so every navigation rule is covered by
//  `tools/logic-tests/onboarding`.
//

import Foundation

// MARK: - System Settings deep links

/// Privacy panes of System Settings. The raw value is the anchor the
/// `x-apple.systempreferences:` URL scheme understands; the legacy
/// `com.apple.preference.security` pane id still routes to the right place on
/// macOS 14 and 15, which keeps one URL format for every pane.
nonisolated enum SystemSettingsPrivacyPane: String, CaseIterable {
    case microphone = "Privacy_Microphone"
    case screenCapture = "Privacy_ScreenCapture"
    case accessibility = "Privacy_Accessibility"
    case filesAndFolders = "Privacy_FilesAndFolders"
    case camera = "Privacy_Camera"
    case contacts = "Privacy_Contacts"
    case calendars = "Privacy_Calendars"
    case reminders = "Privacy_Reminders"
    case photos = "Privacy_Photos"
    case locationServices = "Privacy_LocationServices"
    case automation = "Privacy_Automation"

    var deepLinkURLString: String {
        "x-apple.systempreferences:com.apple.preference.security?\(rawValue)"
    }

    var deepLinkURL: URL? {
        URL(string: deepLinkURLString)
    }
}

// MARK: - Permission kinds and status

/// The permissions the guided first run asks for, in the order they appear.
/// `screenContent` is not a separate TCC service: it is a one-time test
/// screenshot that proves ScreenCaptureKit really works (macOS can still show
/// its own picker or alert the first time). `CompanionManager` counts it in
/// `allPermissionsGranted`, so onboarding has to cover it too.
nonisolated enum PermissionKind: String, CaseIterable, Codable, Hashable {
    case microphone
    case screenRecording
    case screenContent
    case accessibility

    var systemSettingsPane: SystemSettingsPrivacyPane {
        switch self {
        case .microphone: return .microphone
        case .screenRecording, .screenContent: return .screenCapture
        case .accessibility: return .accessibility
        }
    }

    /// macOS often keeps reporting Screen Recording as off to a running
    /// process until it relaunches, so that step offers a relaunch.
    var mayNeedRelaunchAfterGrant: Bool {
        self == .screenRecording
    }

    /// Whether the floating guide next to System Settings helps for this
    /// permission. The test screenshot has no Settings toggle to point at.
    var usesFloatingGuideInSystemSettings: Bool {
        self != .screenContent
    }

    /// Accessibility and Screen Recording lists accept the app bundle dragged
    /// in from the guide when Deskbuddy is missing from the list.
    var acceptsDraggedAppBundleInSystemSettingsList: Bool {
        self == .accessibility || self == .screenRecording
    }
}

nonisolated enum PermissionAuthorizationStatus: String, Equatable {
    /// Never answered: a system prompt can still appear.
    case notDetermined
    /// Explicitly refused. Only System Settings can change it now.
    case denied
    case granted
}

/// Reads the live status of a permission. The app uses
/// `LivePermissionStatusProbe`; tests use an in-memory fake.
nonisolated protocol PermissionStatusProbing {
    func currentStatus(of permissionKind: PermissionKind) -> PermissionAuthorizationStatus
}

/// What the big button on a permission step does right now.
nonisolated enum PermissionStepPrimaryAction: Equatable {
    /// Ask macOS (system alert, or the test screenshot for screen content).
    case requestAccess
    /// The one-time alert was already used or refused: send the user to the
    /// exact Settings pane, with the floating guide.
    case openSystemSettings
    /// Already granted; the step is about to advance on its own.
    case continueToNextStep
}

// MARK: - Steps

nonisolated enum OnboardingStep: Hashable {
    case welcome
    case permission(PermissionKind)
    case signIn
    case tryPushToTalk
    case done

    /// Stable string saved while onboarding is in progress, so a relaunch
    /// (needed after Screen Recording) resumes on the same step.
    var persistenceIdentifier: String {
        switch self {
        case .welcome: return "welcome"
        case .permission(let permissionKind): return "permission.\(permissionKind.rawValue)"
        case .signIn: return "signIn"
        case .tryPushToTalk: return "tryPushToTalk"
        case .done: return "done"
        }
    }

    init?(persistenceIdentifier: String) {
        switch persistenceIdentifier {
        case "welcome": self = .welcome
        case "signIn": self = .signIn
        case "tryPushToTalk": self = .tryPushToTalk
        case "done": self = .done
        default:
            let permissionPrefix = "permission."
            guard persistenceIdentifier.hasPrefix(permissionPrefix),
                  let permissionKind = PermissionKind(rawValue: String(persistenceIdentifier.dropFirst(permissionPrefix.count))) else {
                return nil
            }
            self = .permission(permissionKind)
        }
    }

    var isPermissionStep: Bool {
        if case .permission = self { return true }
        return false
    }
}

/// The step machine. A value type with no side effects: the coordinator asks
/// it where to go and what the current step's button does, then performs the
/// actual requests, window changes and persistence.
nonisolated struct OnboardingFlowState: Equatable {
    let steps: [OnboardingStep]
    private(set) var currentStepIndex: Int = 0
    /// Permissions whose request was already triggered in this run. macOS
    /// shows the Accessibility / Screen Recording alert only once, so after
    /// one request the step switches to "Open System Settings".
    private(set) var requestedPermissionKinds: Set<PermissionKind> = []
    private(set) var hasPushToTalkTrySucceeded = false

    /// welcome → microphone → screen recording → test screenshot →
    /// accessibility → (sign-in) → try push-to-talk → done.
    static func standardSteps(includesSignInStep: Bool) -> [OnboardingStep] {
        var orderedSteps: [OnboardingStep] = [
            .welcome,
            .permission(.microphone),
            .permission(.screenRecording),
            .permission(.screenContent),
            .permission(.accessibility),
        ]
        if includesSignInStep {
            orderedSteps.append(.signIn)
        }
        orderedSteps.append(.tryPushToTalk)
        orderedSteps.append(.done)
        return orderedSteps
    }

    init(includesSignInStep: Bool) {
        self.steps = OnboardingFlowState.standardSteps(includesSignInStep: includesSignInStep)
    }

    var currentStep: OnboardingStep {
        steps[currentStepIndex]
    }

    var progressDotCount: Int {
        steps.count
    }

    var isOnFinalStep: Bool {
        currentStepIndex == steps.count - 1
    }

    /// A step is skipped when there is nothing left to do on it. Welcome and
    /// done are never skipped; neither is "try it" (it is the payoff).
    func shouldSkip(
        _ onboardingStep: OnboardingStep,
        permissionStatusProbe: PermissionStatusProbing,
        isUserSignedIn: Bool
    ) -> Bool {
        switch onboardingStep {
        case .permission(let permissionKind):
            return permissionStatusProbe.currentStatus(of: permissionKind) == .granted
        case .signIn:
            return isUserSignedIn
        case .welcome, .tryPushToTalk, .done:
            return false
        }
    }

    /// Positions the flow at the start, or at a saved step after a relaunch,
    /// then moves past anything that is already done.
    mutating func begin(
        resumingAt resumeStep: OnboardingStep?,
        permissionStatusProbe: PermissionStatusProbing,
        isUserSignedIn: Bool
    ) {
        requestedPermissionKinds = []
        hasPushToTalkTrySucceeded = false
        if let resumeStep, let resumeStepIndex = steps.firstIndex(of: resumeStep) {
            currentStepIndex = resumeStepIndex
            // Resuming on a permission step almost always follows a relaunch
            // after that permission's request, and macOS will not show its
            // one-time alert again: go straight to "Open System Settings".
            if case .permission(let resumedPermissionKind) = resumeStep {
                requestedPermissionKinds.insert(resumedPermissionKind)
            }
        } else {
            currentStepIndex = 0
        }
        if shouldSkip(currentStep, permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn) {
            goToNextStep(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn)
        }
    }

    /// Moves to the next step that still needs the user. `done` is never
    /// skipped, so this always lands somewhere.
    mutating func goToNextStep(permissionStatusProbe: PermissionStatusProbing, isUserSignedIn: Bool) {
        var candidateStepIndex = currentStepIndex + 1
        while candidateStepIndex < steps.count {
            if !shouldSkip(steps[candidateStepIndex], permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn) {
                currentStepIndex = candidateStepIndex
                return
            }
            candidateStepIndex += 1
        }
        currentStepIndex = steps.count - 1
    }

    /// Moves to the closest earlier step that still needs the user (granted
    /// permission steps would only flash and bounce forward again).
    mutating func goToPreviousStep(permissionStatusProbe: PermissionStatusProbing, isUserSignedIn: Bool) {
        if let previousStepIndex = previousVisibleStepIndex(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn) {
            currentStepIndex = previousStepIndex
        }
    }

    func canGoBack(permissionStatusProbe: PermissionStatusProbing, isUserSignedIn: Bool) -> Bool {
        previousVisibleStepIndex(permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn) != nil
    }

    private func previousVisibleStepIndex(permissionStatusProbe: PermissionStatusProbing, isUserSignedIn: Bool) -> Int? {
        var candidateStepIndex = currentStepIndex - 1
        while candidateStepIndex >= 0 {
            if !shouldSkip(steps[candidateStepIndex], permissionStatusProbe: permissionStatusProbe, isUserSignedIn: isUserSignedIn) {
                return candidateStepIndex
            }
            candidateStepIndex -= 1
        }
        return nil
    }

    mutating func markPermissionRequested(_ permissionKind: PermissionKind) {
        requestedPermissionKinds.insert(permissionKind)
    }

    mutating func markPushToTalkSucceeded() {
        hasPushToTalkTrySucceeded = true
    }

    /// True when the current step's goal was reached (a permission flipped
    /// on, or the first push-to-talk worked), so the flow can move on alone.
    func shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: PermissionStatusProbing) -> Bool {
        switch currentStep {
        case .permission(let permissionKind):
            return permissionStatusProbe.currentStatus(of: permissionKind) == .granted
        case .tryPushToTalk:
            return hasPushToTalkTrySucceeded
        case .welcome, .signIn, .done:
            return false
        }
    }

    func primaryAction(
        for permissionKind: PermissionKind,
        permissionStatusProbe: PermissionStatusProbing
    ) -> PermissionStepPrimaryAction {
        switch permissionStatusProbe.currentStatus(of: permissionKind) {
        case .granted:
            return .continueToNextStep
        case .denied:
            // The test screenshot is not a TCC switch: retrying it is the fix.
            return permissionKind == .screenContent ? .requestAccess : .openSystemSettings
        case .notDetermined:
            if permissionKind == .screenContent {
                return .requestAccess
            }
            return requestedPermissionKinds.contains(permissionKind) ? .openSystemSettings : .requestAccess
        }
    }

    /// The relaunch offer appears once the user has been through the request
    /// for a permission macOS may only apply after a restart.
    func shouldOfferRelaunch(
        for permissionKind: PermissionKind,
        permissionStatusProbe: PermissionStatusProbing
    ) -> Bool {
        permissionKind.mayNeedRelaunchAfterGrant
            && requestedPermissionKinds.contains(permissionKind)
            && permissionStatusProbe.currentStatus(of: permissionKind) != .granted
    }
}

// MARK: - Persistence

/// Where onboarding progress and completion live in UserDefaults.
/// Completion writes the new timestamp key and keeps the legacy
/// `hasCompletedOnboarding` bool true, because `CompanionManager` (overlay,
/// notch, realtime auto-connect) still reads the legacy key.
nonisolated struct OnboardingCompletionStore {
    static let completedAtUserDefaultsKey = "deskbuddy.onboarding.completedAt.v1"
    static let legacyHasCompletedOnboardingUserDefaultsKey = "hasCompletedOnboarding"
    static let resumeStepUserDefaultsKey = "deskbuddy.onboarding.resumeStep.v1"

    let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    var completedAt: Date? {
        userDefaults.object(forKey: OnboardingCompletionStore.completedAtUserDefaultsKey) as? Date
    }

    /// People who finished the older onboarding (legacy key only) are not
    /// sent through the new flow again.
    var needsOnboarding: Bool {
        completedAt == nil
            && !userDefaults.bool(forKey: OnboardingCompletionStore.legacyHasCompletedOnboardingUserDefaultsKey)
    }

    func markCompleted(at completionDate: Date) {
        userDefaults.set(completionDate, forKey: OnboardingCompletionStore.completedAtUserDefaultsKey)
        userDefaults.set(true, forKey: OnboardingCompletionStore.legacyHasCompletedOnboardingUserDefaultsKey)
        clearResumeStep()
    }

    func saveResumeStep(_ onboardingStep: OnboardingStep) {
        userDefaults.set(onboardingStep.persistenceIdentifier, forKey: OnboardingCompletionStore.resumeStepUserDefaultsKey)
    }

    func loadResumeStep() -> OnboardingStep? {
        guard let savedIdentifier = userDefaults.string(forKey: OnboardingCompletionStore.resumeStepUserDefaultsKey) else {
            return nil
        }
        return OnboardingStep(persistenceIdentifier: savedIdentifier)
    }

    func clearResumeStep() {
        userDefaults.removeObject(forKey: OnboardingCompletionStore.resumeStepUserDefaultsKey)
    }
}
