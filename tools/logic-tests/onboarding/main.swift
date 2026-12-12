// Standalone logic tests for the onboarding lane (Onboarding/*Models.swift,
// PermissionGuidePlacement.swift): the step machine (skip granted steps,
// back/next, resume after relaunch, auto-advance, primary actions, relaunch
// offer), completion persistence (both keys, legacy users, replay), the
// guide panel geometry, and the agent-permission probe interpretation.
// No TCC: permissions come from an in-memory fake probe.
// Compiled with the sources in sources.txt (see ../run.sh).

import CoreGraphics
import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

final class FakePermissionStatusProbe: PermissionStatusProbing {
    var statusesByPermissionKind: [PermissionKind: PermissionAuthorizationStatus] = [:]

    func currentStatus(of permissionKind: PermissionKind) -> PermissionAuthorizationStatus {
        statusesByPermissionKind[permissionKind] ?? .notDetermined
    }

    func grantEverything() {
        for permissionKind in PermissionKind.allCases {
            statusesByPermissionKind[permissionKind] = .granted
        }
    }
}

func makeIsolatedUserDefaults() -> UserDefaults {
    let suiteName = "deskbuddy.onboarding.tests.\(UUID().uuidString)"
    let isolatedUserDefaults = UserDefaults(suiteName: suiteName)!
    isolatedUserDefaults.removePersistentDomain(forName: suiteName)
    return isolatedUserDefaults
}

// MARK: - Step list

print("Step list")
let stepsWithSignIn = OnboardingFlowState.standardSteps(includesSignInStep: true)
check(stepsWithSignIn == [
    .welcome,
    .permission(.microphone),
    .permission(.screenRecording),
    .permission(.screenContent),
    .permission(.accessibility),
    .signIn,
    .tryPushToTalk,
    .done,
], "contract order: welcome, mic, screen recording, test shot, accessibility, sign-in, try, done")
check(!OnboardingFlowState.standardSteps(includesSignInStep: false).contains(.signIn), "sign-in step is optional")
check(OnboardingFlowState(includesSignInStep: false).progressDotCount == 7, "one progress dot per step")

// MARK: - Fresh run, nothing granted

print("Fresh run")
let freshProbe = FakePermissionStatusProbe()
var freshFlow = OnboardingFlowState(includesSignInStep: true)
freshFlow.begin(resumingAt: nil, permissionStatusProbe: freshProbe, isUserSignedIn: false)
check(freshFlow.currentStep == .welcome, "starts on welcome")
check(!freshFlow.canGoBack(permissionStatusProbe: freshProbe, isUserSignedIn: false), "no back on welcome")
freshFlow.goToNextStep(permissionStatusProbe: freshProbe, isUserSignedIn: false)
check(freshFlow.currentStep == .permission(.microphone), "next → microphone")
check(freshFlow.primaryAction(for: .microphone, permissionStatusProbe: freshProbe) == .requestAccess, "mic not asked → request")
check(!freshFlow.shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: freshProbe), "no auto-advance before grant")
freshProbe.statusesByPermissionKind[.microphone] = .granted
check(freshFlow.shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: freshProbe), "auto-advance once mic granted")
freshFlow.goToNextStep(permissionStatusProbe: freshProbe, isUserSignedIn: false)
check(freshFlow.currentStep == .permission(.screenRecording), "→ screen recording")
check(freshFlow.canGoBack(permissionStatusProbe: freshProbe, isUserSignedIn: false), "back is possible (welcome)")
freshFlow.goToPreviousStep(permissionStatusProbe: freshProbe, isUserSignedIn: false)
check(freshFlow.currentStep == .welcome, "back skips the granted mic step to welcome")

// MARK: - Primary actions and relaunch

print("Primary actions")
let actionProbe = FakePermissionStatusProbe()
var actionFlow = OnboardingFlowState(includesSignInStep: false)
actionFlow.begin(resumingAt: nil, permissionStatusProbe: actionProbe, isUserSignedIn: false)
check(actionFlow.primaryAction(for: .accessibility, permissionStatusProbe: actionProbe) == .requestAccess, "AX first press → system alert")
actionFlow.markPermissionRequested(.accessibility)
check(actionFlow.primaryAction(for: .accessibility, permissionStatusProbe: actionProbe) == .openSystemSettings, "AX after one request → Settings")
actionProbe.statusesByPermissionKind[.microphone] = .denied
check(actionFlow.primaryAction(for: .microphone, permissionStatusProbe: actionProbe) == .openSystemSettings, "mic denied before → Settings")
actionProbe.statusesByPermissionKind[.screenContent] = .denied
actionFlow.markPermissionRequested(.screenContent)
check(actionFlow.primaryAction(for: .screenContent, permissionStatusProbe: actionProbe) == .requestAccess, "test screenshot failed → try again")
actionProbe.statusesByPermissionKind[.accessibility] = .granted
check(actionFlow.primaryAction(for: .accessibility, permissionStatusProbe: actionProbe) == .continueToNextStep, "granted → continue")
check(!actionFlow.shouldOfferRelaunch(for: .screenRecording, permissionStatusProbe: actionProbe), "no relaunch offer before the request")
actionFlow.markPermissionRequested(.screenRecording)
check(actionFlow.shouldOfferRelaunch(for: .screenRecording, permissionStatusProbe: actionProbe), "relaunch offered after the screen recording request")
check(!actionFlow.shouldOfferRelaunch(for: .microphone, permissionStatusProbe: actionProbe), "no relaunch for microphone")
actionProbe.statusesByPermissionKind[.screenRecording] = .granted
check(!actionFlow.shouldOfferRelaunch(for: .screenRecording, permissionStatusProbe: actionProbe), "no relaunch once granted")

// MARK: - Skipping granted steps

print("Skipping")
let allGrantedProbe = FakePermissionStatusProbe()
allGrantedProbe.grantEverything()
var allGrantedFlow = OnboardingFlowState(includesSignInStep: true)
allGrantedFlow.begin(resumingAt: nil, permissionStatusProbe: allGrantedProbe, isUserSignedIn: true)
check(allGrantedFlow.currentStep == .welcome, "welcome is never skipped")
allGrantedFlow.goToNextStep(permissionStatusProbe: allGrantedProbe, isUserSignedIn: true)
check(allGrantedFlow.currentStep == .tryPushToTalk, "all granted + signed in → straight to try it")
check(!allGrantedFlow.shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: allGrantedProbe), "try step waits for the first push-to-talk")
allGrantedFlow.markPushToTalkSucceeded()
check(allGrantedFlow.shouldAutoAdvanceFromCurrentStep(permissionStatusProbe: allGrantedProbe), "pushToTalkSucceeded → auto-advance")
allGrantedFlow.goToNextStep(permissionStatusProbe: allGrantedProbe, isUserSignedIn: true)
check(allGrantedFlow.currentStep == .done && allGrantedFlow.isOnFinalStep, "→ done")
allGrantedFlow.goToNextStep(permissionStatusProbe: allGrantedProbe, isUserSignedIn: true)
check(allGrantedFlow.currentStep == .done, "next on done stays on done")
allGrantedFlow.goToPreviousStep(permissionStatusProbe: allGrantedProbe, isUserSignedIn: true)
check(allGrantedFlow.currentStep == .tryPushToTalk, "back from done → try it")

let partlyGrantedProbe = FakePermissionStatusProbe()
partlyGrantedProbe.statusesByPermissionKind[.microphone] = .granted
partlyGrantedProbe.statusesByPermissionKind[.screenRecording] = .granted
var partlyGrantedFlow = OnboardingFlowState(includesSignInStep: true)
partlyGrantedFlow.begin(resumingAt: nil, permissionStatusProbe: partlyGrantedProbe, isUserSignedIn: false)
partlyGrantedFlow.goToNextStep(permissionStatusProbe: partlyGrantedProbe, isUserSignedIn: false)
check(partlyGrantedFlow.currentStep == .permission(.screenContent), "skips granted mic + screen recording")
partlyGrantedFlow.goToNextStep(permissionStatusProbe: partlyGrantedProbe, isUserSignedIn: false)
check(partlyGrantedFlow.currentStep == .permission(.accessibility), "skip for now moves on without the grant")
partlyGrantedFlow.goToNextStep(permissionStatusProbe: partlyGrantedProbe, isUserSignedIn: false)
check(partlyGrantedFlow.currentStep == .signIn, "signed out → sign-in step shown")

// MARK: - Resume after relaunch

print("Resume")
let resumeProbe = FakePermissionStatusProbe()
resumeProbe.statusesByPermissionKind[.microphone] = .granted
var resumedFlow = OnboardingFlowState(includesSignInStep: false)
resumedFlow.begin(resumingAt: .permission(.screenRecording), permissionStatusProbe: resumeProbe, isUserSignedIn: false)
check(resumedFlow.currentStep == .permission(.screenRecording), "resumes on the saved step")
check(resumedFlow.primaryAction(for: .screenRecording, permissionStatusProbe: resumeProbe) == .openSystemSettings, "resumed permission step goes to Settings (alert already used)")
resumeProbe.statusesByPermissionKind[.screenRecording] = .granted
var resumedAfterGrantFlow = OnboardingFlowState(includesSignInStep: false)
resumedAfterGrantFlow.begin(resumingAt: .permission(.screenRecording), permissionStatusProbe: resumeProbe, isUserSignedIn: false)
check(resumedAfterGrantFlow.currentStep == .permission(.screenContent), "granted after relaunch → next pending step")
var resumedOnMissingStepFlow = OnboardingFlowState(includesSignInStep: false)
resumedOnMissingStepFlow.begin(resumingAt: .signIn, permissionStatusProbe: resumeProbe, isUserSignedIn: false)
check(resumedOnMissingStepFlow.currentStep == .welcome, "resume step not in this flow → welcome")

print("Step identifiers")
for onboardingStep in stepsWithSignIn {
    check(OnboardingStep(persistenceIdentifier: onboardingStep.persistenceIdentifier) == onboardingStep, "round trip \(onboardingStep.persistenceIdentifier)")
}
check(OnboardingStep(persistenceIdentifier: "permission.camera") == nil, "unknown permission identifier → nil")
check(OnboardingStep(persistenceIdentifier: "") == nil, "empty identifier → nil")

// MARK: - Completion persistence

print("Completion")
let completionUserDefaults = makeIsolatedUserDefaults()
let completionStore = OnboardingCompletionStore(userDefaults: completionUserDefaults)
check(completionStore.needsOnboarding, "fresh install needs onboarding")
completionStore.saveResumeStep(.permission(.screenRecording))
check(completionStore.loadResumeStep() == .permission(.screenRecording), "resume step saved")
let firstCompletionDate = Date(timeIntervalSince1970: 1_800_000_000)
completionStore.markCompleted(at: firstCompletionDate)
check(completionUserDefaults.object(forKey: "deskbuddy.onboarding.completedAt.v1") as? Date == firstCompletionDate, "finish writes deskbuddy.onboarding.completedAt.v1")
check(completionUserDefaults.bool(forKey: "hasCompletedOnboarding"), "finish keeps writing legacy hasCompletedOnboarding")
check(!completionStore.needsOnboarding, "finished → no onboarding")
check(completionStore.loadResumeStep() == nil, "finish clears the resume step")

print("Replay")
let replayProbe = FakePermissionStatusProbe()
replayProbe.grantEverything()
var replayFlow = OnboardingFlowState(includesSignInStep: true)
replayFlow.markPushToTalkSucceeded()
replayFlow.begin(resumingAt: nil, permissionStatusProbe: replayProbe, isUserSignedIn: false)
check(replayFlow.currentStep == .welcome, "replay starts on welcome")
check(!replayFlow.hasPushToTalkTrySucceeded && replayFlow.requestedPermissionKinds.isEmpty, "replay resets per-run state")
replayFlow.goToNextStep(permissionStatusProbe: replayProbe, isUserSignedIn: false)
check(replayFlow.currentStep == .signIn, "replay skips granted permissions, keeps sign-in when signed out")
let replayCompletionDate = Date(timeIntervalSince1970: 1_900_000_000)
completionStore.markCompleted(at: replayCompletionDate)
check(completionStore.completedAt == replayCompletionDate && !completionStore.needsOnboarding, "finishing a replay refreshes the timestamp")

let legacyUserDefaults = makeIsolatedUserDefaults()
legacyUserDefaults.set(true, forKey: "hasCompletedOnboarding")
check(!OnboardingCompletionStore(userDefaults: legacyUserDefaults).needsOnboarding, "legacy-onboarded users are not re-onboarded")

// MARK: - Deep links

print("Deep links")
check(PermissionKind.screenRecording.systemSettingsPane.deepLinkURLString
      == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture", "screen recording deep link")
check(PermissionKind.microphone.systemSettingsPane.deepLinkURLString.hasSuffix("?Privacy_Microphone"), "microphone deep link")
check(PermissionKind.accessibility.systemSettingsPane.deepLinkURLString.hasSuffix("?Privacy_Accessibility"), "accessibility deep link")
check(PermissionKind.screenContent.systemSettingsPane == .screenCapture, "test screenshot uses the screen recording pane")
check(SystemSettingsPrivacyPane.allCases.allSatisfy { $0.deepLinkURL != nil }, "every pane builds a URL")
check(!PermissionKind.screenContent.usesFloatingGuideInSystemSettings, "no guide for the test screenshot")

// MARK: - Guide placement

print("Guide placement")
let primaryScreenHeight: CGFloat = 1000
let convertedFrame = PermissionGuidePlacement.appKitFrame(
    fromQuartzWindowBounds: CGRect(x: 100, y: 50, width: 700, height: 600),
    primaryScreenHeight: primaryScreenHeight
)
check(convertedFrame == CGRect(x: 100, y: 350, width: 700, height: 600), "quartz top-left → AppKit bottom-left")
let screenVisibleFrame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
let guidePanelSize = CGSize(width: 300, height: 140)
let originRightOfSettings = PermissionGuidePlacement.guidePanelOrigin(
    settingsWindowAppKitFrame: convertedFrame, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame
)
check(originRightOfSettings == CGPoint(x: 812, y: 720), "room on the right → beside the right edge, aligned with the list")
let settingsNearRightEdge = CGRect(x: 1000, y: 200, width: 580, height: 600)
let originLeftOfSettings = PermissionGuidePlacement.guidePanelOrigin(
    settingsWindowAppKitFrame: settingsNearRightEdge, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame
)
check(originLeftOfSettings.x == 1000 - 12 - 300, "no room on the right → left side")
let fullScreenSettings = CGRect(x: 0, y: 0, width: 1600, height: 1000)
let originOverSettings = PermissionGuidePlacement.guidePanelOrigin(
    settingsWindowAppKitFrame: fullScreenSettings, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame
)
check(originOverSettings == CGPoint(x: 1600 - 300 - 16, y: 16), "no room either side → bottom-right corner inside")
let originWithoutSettings = PermissionGuidePlacement.guidePanelOrigin(
    settingsWindowAppKitFrame: nil, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame
)
check(originWithoutSettings == CGPoint(x: 1284, y: 16), "no Settings window → bottom-right of the screen")
let settingsAboveTopEdge = CGRect(x: 100, y: 900, width: 700, height: 600)
let clampedOriginNearTop = PermissionGuidePlacement.guidePanelOrigin(
    settingsWindowAppKitFrame: settingsAboveTopEdge, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame
)
check(clampedOriginNearTop.y == 1000 - 140 - 16, "clamped under the top of the visible frame")

// MARK: - Agent permission probes

print("Agent permission probes")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: 0) == .allowed, "AE noErr → allowed")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: -1743) == .notAllowed, "AE -1743 → not allowed")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: -1744) == .notAskedYet, "AE -1744 → not asked yet")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: -600) == .targetAppNotRunning, "AE -600 → app not running")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: nil) == .unknown, "AE timeout → unknown")
check(AgentPermissionProbeInterpretation.accessState(forAutomationProbeResultCode: -50) == .unknown, "AE other error → unknown")
check(AgentPermissionProbeInterpretation.accessState(forFolderOpenErrorNumber: nil) == .allowed, "opendir ok → allowed")
check(AgentPermissionProbeInterpretation.accessState(forFolderOpenErrorNumber: EPERM) == .notAllowed, "EPERM → not allowed")
check(AgentPermissionProbeInterpretation.accessState(forFolderOpenErrorNumber: EACCES) == .notAllowed, "EACCES → not allowed")
check(AgentPermissionProbeInterpretation.accessState(forFolderOpenErrorNumber: ENOENT) == .unknown, "ENOENT → unknown")
check(!AgentPermissionProbeInterpretation.shouldProbeFolderAutomatically(folderIdentifier: "desktop", previouslyCheckedFolderIdentifiers: []),
      "never-checked folder is not probed automatically (could prompt)")
check(AgentPermissionProbeInterpretation.shouldProbeFolderAutomatically(folderIdentifier: "desktop", previouslyCheckedFolderIdentifiers: ["desktop"]),
      "checked folder is re-probed automatically")
check(AgentPermissionAccessState.partiallyAllowed.isAllowed && !AgentPermissionAccessState.notAskedYet.isAllowed, "isAllowed")
check(Set(AgentFolderProbeTarget.standardFolders.map(\.identifier)) == ["desktop", "documents", "downloads", "pictures"], "folder rows")
check(Set(AgentAutomationTarget.commonTargets.map(\.bundleIdentifier)).count == AgentAutomationTarget.commonTargets.count, "automation targets are unique")

print("")
print("onboarding: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
