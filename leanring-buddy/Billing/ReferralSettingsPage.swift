//
//  ReferralSettingsPage.swift
//  leanring-buddy
//
//  Settings → Referral: your invite code (create, rename, copy), how many
//  friends joined with it, and a field to apply a friend's code once. Both
//  people get the worker's bonus credits. Provider:
//  `AnyView(ReferralSettingsPage(planController: .shared, authManager: .shared))`.
//

import AppKit
import SwiftUI

struct ReferralSettingsPage: View {
    @ObservedObject var planController: PlanController
    @ObservedObject var authManager: AuthManager

    @State private var customCodeInput = ""
    @State private var friendCodeInput = ""
    @State private var isSavingCode = false
    @State private var isClaimingCode = false
    @State private var codeErrorMessage: String?
    @State private var claimErrorMessage: String?
    @State private var claimSuccessMessage: String?
    @State private var didJustCopyCode = false

    static let searchableRowTitles = ["Your invite code", "Friends who joined", "Friend's code"]

    var body: some View {
        SettingsPageScaffold("Referral", subtitle: "Invite friends to Deskbuddy and you both get bonus credits.") {
            if case .signedIn = authManager.state {
                signedInContent
            } else {
                BillingSignedOutGroup(authManager: authManager, explanation: "Sign in to get your invite code.")
            }
        }
        .task(id: planController.isSignedIn) {
            if planController.isSignedIn { await planController.refreshReferral() }
        }
    }

    @ViewBuilder
    private var signedInContent: some View {
        let referralSummary = planController.referral
        let bonusCreditCount = referralSummary?.bonusCreditsPerReferral ?? 0

        SettingsGroup(
            "Your invite code",
            caption: bonusCreditCount > 0
                ? String(localized: "When a friend applies your code, you both get \(bonusCreditCount) bonus credits.")
                : nil
        ) {
            if let inviteCode = referralSummary?.code {
                SettingsRow(inviteCode, caption: "Share this code with a friend.") {
                    SettingsPillButton(didJustCopyCode ? "Copied" : "Copy") {
                        copyToPasteboard(inviteCode)
                    }
                }
                SettingsRowDivider()
                SettingsRow("Choose your own code", caption: "4 to 20 letters, digits or dashes.") {
                    HStack(spacing: DS.Spacing.xs) {
                        BillingTextField(inviteCode, text: $customCodeInput) { saveCustomCode() }
                            .frame(width: 160)
                        SettingsPillButton("Save") { saveCustomCode() }
                            .disabled(isSavingCode || ReferralCodeRules.normalizedCode(customCodeInput) == nil)
                    }
                }
                SettingsRowDivider()
                SettingsRow("Friends who joined") {
                    Text("\(referralSummary?.referredCount ?? 0)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                }
            } else {
                SettingsRow("You don't have an invite code yet") {
                    HStack(spacing: DS.Spacing.xs) {
                        if isSavingCode { ProgressView().controlSize(.small).scaleEffect(0.7) }
                        SettingsPillButton("Create my code", isProminent: true) { createGeneratedCode() }
                            .disabled(isSavingCode)
                    }
                }
            }
        }

        if let codeErrorMessage {
            BillingInlineMessage(message: codeErrorMessage)
        }

        SettingsGroup("Friend's code") {
            if let claimedCode = referralSummary?.claimedCode {
                SettingsRow("You joined with \(claimedCode)", caption: "Each account can use one invite code.") {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                SettingsRow("Have a friend's code?", caption: "You can apply one code, once.") {
                    HStack(spacing: DS.Spacing.xs) {
                        BillingTextField("FRIEND-CODE", text: $friendCodeInput) { claimFriendCode() }
                            .frame(width: 160)
                        if isClaimingCode { ProgressView().controlSize(.small).scaleEffect(0.7) }
                        SettingsPillButton("Apply") { claimFriendCode() }
                            .disabled(isClaimingCode || ReferralCodeRules.normalizedCode(friendCodeInput) == nil)
                    }
                }
            }
        }

        if let claimErrorMessage {
            BillingInlineMessage(message: claimErrorMessage)
        } else if let claimSuccessMessage {
            BillingInlineMessage(message: claimSuccessMessage, isError: false)
        }
    }

    // MARK: - Actions

    private func copyToPasteboard(_ inviteCode: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(inviteCode, forType: .string)
        didJustCopyCode = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didJustCopyCode = false
        }
    }

    private func createGeneratedCode() {
        guard !isSavingCode else { return }
        isSavingCode = true
        codeErrorMessage = nil
        Task {
            do {
                try await planController.createReferralCode()
            } catch {
                codeErrorMessage = error.localizedDescription
            }
            isSavingCode = false
        }
    }

    private func saveCustomCode() {
        guard !isSavingCode, let normalizedCode = ReferralCodeRules.normalizedCode(customCodeInput) else { return }
        isSavingCode = true
        codeErrorMessage = nil
        Task {
            do {
                try await planController.createReferralCode(customCode: normalizedCode)
                customCodeInput = ""
            } catch {
                codeErrorMessage = error.localizedDescription
            }
            isSavingCode = false
        }
    }

    private func claimFriendCode() {
        guard !isClaimingCode, let normalizedCode = ReferralCodeRules.normalizedCode(friendCodeInput) else { return }
        isClaimingCode = true
        claimErrorMessage = nil
        claimSuccessMessage = nil
        Task {
            do {
                try await planController.claimReferral(code: normalizedCode)
                friendCodeInput = ""
                claimSuccessMessage = String(localized: "Code applied. Your bonus credits are in your allowance.")
            } catch {
                claimErrorMessage = error.localizedDescription
            }
            isClaimingCode = false
        }
    }
}
