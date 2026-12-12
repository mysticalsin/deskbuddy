//
//  AccountSettingsPage.swift
//  leanring-buddy
//
//  Settings → Account: who is signed in, a plan summary that mirrors the
//  Billing page, Log out, and Delete account (reason picker + typed "DELETE"
//  confirmation; on success the worker deletes everything and the app signs
//  out). Signed out it shows the sign-in view. Provider:
//  `AnyView(AccountSettingsPage(planController: .shared, authManager: .shared))`.
//

import SwiftUI

struct AccountSettingsPage: View {
    @ObservedObject var planController: PlanController
    @ObservedObject var authManager: AuthManager

    @State private var isDeleteAccountSheetPresented = false
    @State private var actionErrorMessage: String?

    static let searchableRowTitles = ["Email", "Plan", "Usage", "Log out", "Delete account"]

    var body: some View {
        SettingsPageScaffold("Account", subtitle: "Your Deskbuddy account and plan.") {
            if case .signedIn(let signedInUser) = authManager.state {
                signedInContent(signedInUser: signedInUser)
            } else {
                BillingSignedOutGroup(authManager: authManager, explanation: "Sign in to sync your plan and invite credits across Macs.")
            }
        }
        .sheet(isPresented: $isDeleteAccountSheetPresented) {
            DeleteAccountSheet(planController: planController, isPresented: $isDeleteAccountSheetPresented)
        }
        .task(id: planController.isSignedIn) {
            if planController.isSignedIn { await planController.refresh() }
        }
    }

    @ViewBuilder
    private func signedInContent(signedInUser: AuthUser) -> some View {
        SettingsGroup("Profile") {
            SettingsRow("Email") {
                Text(signedInUser.email ?? String(localized: "No email on file"))
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            SettingsRowDivider()
            SettingsActionRow("Log out", caption: "Deskbuddy keeps working with your local settings.", buttonTitle: "Log out") {
                Task { await authManager.signOut() }
            }
        }

        SettingsGroup("Plan") {
            if let planSummary = planController.plan {
                PlanStatusRow(planSummary: planSummary)
                SettingsRowDivider()
                PlanUsageMeterView(planUsage: planSummary.usage)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                if planSummary.billingAvailable {
                    SettingsRowDivider()
                    planActionRow(planSummary: planSummary)
                }
            } else if case .failed(let message) = planController.planLoadState {
                SettingsActionRow("Couldn't load your plan", caption: message, buttonTitle: "Try again") {
                    Task { await planController.refresh() }
                }
            } else {
                SettingsRow("Checking your plan…") {
                    ProgressView().controlSize(.small)
                }
            }
        }

        SettingsGroup("Delete account") {
            SettingsActionRow(
                "Delete account",
                caption: "Permanently erase your account, plan, usage and invite credits. Paid plans are cancelled right away.",
                buttonTitle: "Delete…",
                isDestructive: true
            ) {
                isDeleteAccountSheetPresented = true
            }
        }

        if let visibleErrorMessage = actionErrorMessage {
            BillingInlineMessage(message: visibleErrorMessage)
        }
    }

    @ViewBuilder
    private func planActionRow(planSummary: PlanSummary) -> some View {
        if planSummary.plan.isPaid {
            SettingsActionRow("Manage subscription", caption: "Opens Stripe in your browser.", buttonTitle: "Open") {
                runPlanAction { try await planController.openPortal() }
            }
            .disabled(planController.isOpeningStripePage)
        } else {
            SettingsRow("Get more credits", caption: "Pro and Max raise your monthly allowance.") {
                SettingsPillButton("Upgrade", isProminent: true) {
                    planController.presentPaywall()
                }
            }
        }
    }

    private func runPlanAction(_ planAction: @escaping () async throws -> Void) {
        actionErrorMessage = nil
        Task {
            do {
                try await planAction()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }
}

/// The destructive flow: why are you leaving (optional survey) + type DELETE + confirm.
struct DeleteAccountSheet: View {
    @ObservedObject var planController: PlanController
    @Binding var isPresented: Bool

    @State private var selectedDeletionReason: AccountDeletionReason?
    @State private var typedConfirmationText = ""
    @State private var isDeleting = false
    @State private var deletionErrorMessage: String?

    private var canDelete: Bool {
        AccountDeletionConfirmation.isConfirmed(typedText: typedConfirmationText) && !isDeleting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Delete your Deskbuddy account?")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text("This erases your account, plan, usage and invite credits. Any paid plan is cancelled now, without a refund for the current period. This can't be undone.")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Why are you leaving? (optional)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                VStack(spacing: 2) {
                    ForEach(AccountDeletionReason.allCases) { deletionReason in
                        DeletionReasonRow(
                            deletionReason: deletionReason,
                            isSelected: selectedDeletionReason == deletionReason
                        ) {
                            selectedDeletionReason = deletionReason
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Type DELETE to confirm")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                BillingTextField(AccountDeletionConfirmation.requiredConfirmationWord, text: $typedConfirmationText) {
                    if canDelete { deleteAccount() }
                }
            }

            if let deletionErrorMessage {
                BillingInlineMessage(message: deletionErrorMessage)
            }

            HStack(spacing: DS.Spacing.sm) {
                Spacer()
                if isDeleting {
                    ProgressView().controlSize(.small)
                }
                SettingsPillButton("Cancel") {
                    isPresented = false
                }
                .disabled(isDeleting)
                .keyboardShortcut(.cancelAction)
                SettingsPillButton("Delete account", isDestructive: true) {
                    deleteAccount()
                }
                .disabled(!canDelete)
            }
        }
        .padding(DS.Spacing.xxl)
        .frame(width: 440)
        .background(DS.Colors.surface1)
        .interactiveDismissDisabled(isDeleting)
    }

    private func deleteAccount() {
        guard canDelete else { return }
        isDeleting = true
        deletionErrorMessage = nil
        Task {
            do {
                try await planController.deleteAccount(reason: selectedDeletionReason ?? .other)
                isPresented = false
            } catch {
                deletionErrorMessage = error.localizedDescription
            }
            isDeleting = false
        }
    }
}

/// One radio-style survey row with hover and a pointer cursor.
private struct DeletionReasonRow: View {
    let deletionReason: AccountDeletionReason
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 12))
                    .foregroundColor(isSelected ? DS.Colors.accentText : DS.Colors.textTertiary)
                Text(deletionReason.displayTitle)
                    .font(.system(size: 12))
                    .foregroundColor(isHovered || isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                Spacer()
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(isHovered ? Color.white.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            isHovered = isHovering
        }
        .pointerCursor()
    }
}
