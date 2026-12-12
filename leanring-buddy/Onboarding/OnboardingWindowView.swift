//
//  OnboardingWindowView.swift
//  leanring-buddy
//
//  Content of the onboarding window: one step per screen (icon, title,
//  why we ask, the step's controls), progress dots, and a footer with Back /
//  Skip for now / the step's main button. All state and actions come from
//  `OnboardingCoordinator`.
//

import SwiftUI

struct OnboardingWindowView: View {
    static let windowWidth: CGFloat = 520
    static let windowHeight: CGFloat = 580

    @ObservedObject var onboardingCoordinator: OnboardingCoordinator

    var body: some View {
        VStack(spacing: 0) {
            stepContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, DS.Spacing.xxxl)
                .padding(.top, 48)
                .id(onboardingCoordinator.flowState.currentStep)
                .transition(.opacity)

            OnboardingProgressDots(
                dotCount: onboardingCoordinator.flowState.progressDotCount,
                currentDotIndex: onboardingCoordinator.flowState.currentStepIndex
            )
            .padding(.bottom, DS.Spacing.lg)

            footer
                .padding(.horizontal, DS.Spacing.xxl)
                .padding(.bottom, DS.Spacing.xxl)
        }
        .frame(width: OnboardingWindowView.windowWidth, height: OnboardingWindowView.windowHeight)
        .background(DS.Colors.background)
        .animation(.easeInOut(duration: DS.Animation.normal), value: onboardingCoordinator.flowState.currentStepIndex)
    }

    // MARK: - Steps

    @ViewBuilder
    private var stepContent: some View {
        switch onboardingCoordinator.flowState.currentStep {
        case .welcome:
            OnboardingStepHeader(
                systemImageName: "hand.wave.fill",
                title: "Hi, I'm Deskbuddy",
                explanation: "I live in your menu bar. Hold Control + Option, ask about anything on your screen, and I'll answer out loud and point at things. First, a few Mac permissions. It takes about a minute."
            )
        case .permission(let permissionKind):
            permissionStepContent(permissionKind: permissionKind)
        case .signIn:
            VStack(spacing: DS.Spacing.xl) {
                OnboardingStepHeader(
                    systemImageName: "person.crop.circle",
                    title: "Sign in (optional)",
                    explanation: "An account keeps your plan and settings with you. You can skip this and sign in later from Settings."
                )
                AuthSignInView(authManager: onboardingCoordinator.authManager)
                    .frame(maxWidth: 340)
                stepSuccessLine(text: "You're signed in.")
            }
        case .tryPushToTalk:
            tryPushToTalkStepContent
        case .done:
            OnboardingStepHeader(
                systemImageName: "checkmark.seal.fill",
                title: "You're all set",
                explanation: "Find me in the menu bar any time. Whenever you need a hand, hold Control + Option and ask."
            )
        }
    }

    private func permissionStepContent(permissionKind: PermissionKind) -> some View {
        VStack(spacing: DS.Spacing.lg) {
            switch permissionKind {
            case .microphone:
                OnboardingStepHeader(
                    systemImageName: "mic.fill",
                    title: "Can I hear you?",
                    explanation: "I only listen while you hold Control + Option. Nothing is recorded in the background."
                )
            case .screenRecording:
                OnboardingStepHeader(
                    systemImageName: "rectangle.dashed.badge.record",
                    title: "Let me see your screen",
                    explanation: "When you ask me something, I take a screenshot so I know what you're looking at. Only when you press the shortcut, never on my own."
                )
            case .screenContent:
                OnboardingStepHeader(
                    systemImageName: "camera.viewfinder",
                    title: "One test screenshot",
                    explanation: "I'll take a single small screenshot to check that everything works. macOS may ask you to confirm once."
                )
            case .accessibility:
                OnboardingStepHeader(
                    systemImageName: "accessibility",
                    title: "Let me hear the shortcut",
                    explanation: "Accessibility lets me notice Control + Option from any app and point at buttons on your screen."
                )
            }

            permissionStepStatus(permissionKind: permissionKind)
        }
    }

    @ViewBuilder
    private func permissionStepStatus(permissionKind: PermissionKind) -> some View {
        let currentStatus = onboardingCoordinator.status(of: permissionKind)
        VStack(spacing: DS.Spacing.md) {
            if currentStatus == .granted {
                stepSuccessLine(text: permissionReadyText(permissionKind: permissionKind))
            } else if onboardingCoordinator.isPermissionRequestInFlight {
                HStack(spacing: DS.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for macOS…")
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            } else if permissionKind == .screenContent && onboardingCoordinator.didLastTestScreenshotFail {
                VStack(spacing: DS.Spacing.sm) {
                    Text("I couldn't take the test screenshot. Make sure Screen Recording is on for Deskbuddy, then try again.")
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.warningText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Screen Recording settings") {
                        onboardingCoordinator.openSystemSettings(for: .screenRecording)
                    }
                    .dsTextButtonStyle(fontSize: 12)
                }
            } else if onboardingCoordinator.hasRequested(permissionKind) && permissionKind != .screenContent {
                Text("Turn Deskbuddy on in System Settings. I'll notice as soon as you do.")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if currentStatus == .denied {
                Text("Access was turned off earlier. You can switch it back on in System Settings.")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if onboardingCoordinator.shouldOfferRelaunch(for: permissionKind) {
                VStack(spacing: DS.Spacing.sm) {
                    Text("Already switched it on? macOS applies Screen Recording after Deskbuddy restarts.")
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    SettingsPillButton(String(localized: "Quit & Reopen Deskbuddy")) {
                        onboardingCoordinator.relaunchToApplyPermission()
                    }
                }
                .padding(DS.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .fill(DS.Colors.surface1)
                )
            }
        }
        .frame(maxWidth: 380)
    }

    private var tryPushToTalkStepContent: some View {
        let hasAccessibility = onboardingCoordinator.status(of: .accessibility) == .granted
        return VStack(spacing: DS.Spacing.xl) {
            OnboardingStepHeader(
                systemImageName: "waveform",
                title: "Give it a try",
                explanation: "Hold Control + Option, ask me something about your screen, then let go."
            )
            HStack(spacing: DS.Spacing.sm) {
                OnboardingKeycap(label: "control")
                Text(verbatim: "+")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                OnboardingKeycap(label: "option")
            }
            if onboardingCoordinator.flowState.hasPushToTalkTrySucceeded {
                stepSuccessLine(text: "That worked. Nice!")
            } else if !hasAccessibility {
                Text("The shortcut needs Accessibility. Go back to turn it on, or skip and do it later.")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.warningText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            } else {
                Text("Try: \u{201C}What am I looking at?\u{201D}")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }

    @ViewBuilder
    private func stepSuccessLine(text: LocalizedStringKey) -> some View {
        if onboardingCoordinator.isShowingStepSuccess || onboardingCoordinator.flowState.currentStep == .signIn && onboardingCoordinator.isUserSignedIn {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(DS.Colors.success)
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
    }

    private func permissionReadyText(permissionKind: PermissionKind) -> LocalizedStringKey {
        switch permissionKind {
        case .microphone: return "Microphone is ready."
        case .screenRecording: return "Screen Recording is ready."
        case .screenContent: return "Screen capture works."
        case .accessibility: return "Accessibility is ready."
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: DS.Spacing.lg) {
            if onboardingCoordinator.canGoBack && onboardingCoordinator.flowState.currentStep != .done {
                Button("Back") {
                    onboardingCoordinator.goToPreviousStep()
                }
                .dsTextButtonStyle(fontSize: 13)
            }

            Spacer(minLength: 0)

            if isSkippableStep {
                Button("Skip for now") {
                    onboardingCoordinator.goToNextStep()
                }
                .dsTextButtonStyle(fontSize: 13)
            }

            if let primaryButtonTitle {
                Button(action: performPrimaryAction) {
                    Text(primaryButtonTitle)
                }
                .dsPrimaryButtonStyle(isFullWidth: false)
                .disabled(onboardingCoordinator.isPermissionRequestInFlight || onboardingCoordinator.isShowingStepSuccess)
            }
        }
        .frame(height: 52)
    }

    private var isSkippableStep: Bool {
        switch onboardingCoordinator.flowState.currentStep {
        case .permission(let permissionKind):
            return onboardingCoordinator.status(of: permissionKind) != .granted
        case .tryPushToTalk:
            return !onboardingCoordinator.flowState.hasPushToTalkTrySucceeded
        case .welcome, .signIn, .done:
            return false
        }
    }

    /// nil hides the main button (the "try it" step advances on its own).
    private var primaryButtonTitle: LocalizedStringKey? {
        switch onboardingCoordinator.flowState.currentStep {
        case .welcome:
            return "Let's go"
        case .permission(let permissionKind):
            switch onboardingCoordinator.primaryAction(for: permissionKind) {
            case .continueToNextStep:
                return "Continue"
            case .openSystemSettings:
                return "Open System Settings"
            case .requestAccess:
                return requestAccessButtonTitle(permissionKind: permissionKind)
            }
        case .signIn:
            return onboardingCoordinator.isUserSignedIn ? "Continue" : "Maybe later"
        case .tryPushToTalk:
            return nil
        case .done:
            return "Start using Deskbuddy"
        }
    }

    private func requestAccessButtonTitle(permissionKind: PermissionKind) -> LocalizedStringKey {
        switch permissionKind {
        case .microphone: return "Allow microphone"
        case .screenRecording: return "Allow screen recording"
        case .screenContent: return onboardingCoordinator.didLastTestScreenshotFail ? "Try again" : "Take test screenshot"
        case .accessibility: return "Allow accessibility"
        }
    }

    private func performPrimaryAction() {
        switch onboardingCoordinator.flowState.currentStep {
        case .welcome, .signIn, .tryPushToTalk:
            onboardingCoordinator.goToNextStep()
        case .permission(let permissionKind):
            onboardingCoordinator.performPrimaryAction(for: permissionKind)
        case .done:
            onboardingCoordinator.finish()
        }
    }
}

// MARK: - Pieces

private struct OnboardingStepHeader: View {
    let systemImageName: String
    let title: LocalizedStringKey
    let explanation: LocalizedStringKey

    var body: some View {
        VStack(spacing: DS.Spacing.lg) {
            ZStack {
                Circle()
                    .fill(DS.Colors.accentSubtle)
                    .frame(width: 84, height: 84)
                Image(systemName: systemImageName)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundColor(DS.Colors.accentText)
            }
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .multilineTextAlignment(.center)
            Text(explanation)
                .font(.system(size: 14))
                .foregroundColor(DS.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
        }
    }
}

private struct OnboardingKeycap: View {
    let label: String

    var body: some View {
        Text(verbatim: label)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundColor(DS.Colors.textPrimary)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface3)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(DS.Colors.borderStrong, lineWidth: 1)
                    )
            )
    }
}

/// One dot per step: finished steps are dim, the current one is a wider
/// accent pill, upcoming ones are outlines.
private struct OnboardingProgressDots: View {
    let dotCount: Int
    let currentDotIndex: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<dotCount, id: \.self) { dotIndex in
                Capsule()
                    .fill(dotFillColor(dotIndex: dotIndex))
                    .frame(width: dotIndex == currentDotIndex ? 18 : 6, height: 6)
            }
        }
        .animation(.easeInOut(duration: DS.Animation.normal), value: currentDotIndex)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(currentDotIndex + 1) of \(dotCount)"))
    }

    private func dotFillColor(dotIndex: Int) -> Color {
        if dotIndex == currentDotIndex { return DS.Colors.accent }
        if dotIndex < currentDotIndex { return DS.Colors.textTertiary }
        return DS.Colors.borderStrong
    }
}
