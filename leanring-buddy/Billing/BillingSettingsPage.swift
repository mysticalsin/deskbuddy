//
//  BillingSettingsPage.swift
//  leanring-buddy
//
//  Settings → Billing: current plan, shared usage meter, the plans to move
//  to (Stripe Checkout in the browser) and "Manage billing" (Stripe portal:
//  change or cancel the plan, payment method, invoices). Signed out it shows
//  the sign-in view. Provider: `AnyView(BillingSettingsPage(planController:
//  .shared, authManager: .shared))`.
//

import SwiftUI

struct BillingSettingsPage: View {
    @ObservedObject var planController: PlanController
    @ObservedObject var authManager: AuthManager

    /// Plan whose checkout is being requested, for the per-row progress state.
    @State private var planBeingOpened: DeskbuddyPlanIdentifier?
    @State private var actionErrorMessage: String?

    static let searchableRowTitles = ["Your plan", "Usage", "Plans", "Manage billing", "Invoices", "Cancel plan"]

    var body: some View {
        SettingsPageScaffold("Billing", subtitle: "Your plan, usage and payments.") {
            if case .signedIn = authManager.state {
                signedInContent
            } else {
                BillingSignedOutGroup(authManager: authManager, explanation: "Sign in to see your plan and upgrade.")
            }
        }
        .task(id: planController.isSignedIn) {
            if planController.isSignedIn { await planController.refresh() }
        }
    }

    // MARK: - Signed in

    @ViewBuilder
    private var signedInContent: some View {
        if let planSummary = planController.plan {
            SettingsGroup("Your plan") {
                PlanStatusRow(planSummary: planSummary)
                SettingsRowDivider()
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    PlanUsageMeterView(planUsage: planSummary.usage)
                    if planSummary.bonusCredits > 0 {
                        Text("Includes \(planSummary.bonusCredits) bonus credits from invites, used after your plan's allowance.")
                            .font(.system(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.vertical, DS.Spacing.md)
            }

            if planSummary.billingAvailable {
                plansGroup(planSummary: planSummary)
                manageBillingGroup(planSummary: planSummary)
            } else {
                BillingInlineMessage(message: String(localized: "Paid plans aren't available on this Deskbuddy server yet."), isError: false)
            }
        } else {
            planLoadingGroup
        }

        if let visibleErrorMessage = actionErrorMessage {
            BillingInlineMessage(message: visibleErrorMessage)
        }
    }

    @ViewBuilder
    private var planLoadingGroup: some View {
        SettingsGroup("Your plan") {
            switch planController.planLoadState {
            case .failed(let message):
                SettingsActionRow("Couldn't load your plan", caption: message, buttonTitle: "Try again") {
                    Task { await planController.refresh() }
                }
            case .idle, .loading:
                SettingsRow("Checking your plan…") {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private func plansGroup(planSummary: PlanSummary) -> some View {
        let paidPlans = planSummary.plans.filter { $0.id.isPaid }
        return SettingsGroup("Plans", caption: "Checkout and billing open in your browser. Prices are per month.") {
            ForEach(Array(paidPlans.enumerated()), id: \.element.id) { planIndex, planEntry in
                if planIndex > 0 { SettingsRowDivider() }
                SettingsRow("\(planEntry.displayName) · \(planEntry.formattedMonthlyPrice)", caption: planEntry.formattedAllowance) {
                    planRowTrailingContent(planEntry: planEntry, planSummary: planSummary)
                }
            }
        }
    }

    @ViewBuilder
    private func planRowTrailingContent(planEntry: PlanCatalogEntry, planSummary: PlanSummary) -> some View {
        if planEntry.id == planSummary.plan {
            Text("Current plan")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
        } else {
            HStack(spacing: DS.Spacing.xs) {
                if planBeingOpened == planEntry.id {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
                // A paid user switches in the portal; checkout would start a second subscription.
                SettingsPillButton(planSummary.plan.isPaid ? "Switch" : "Upgrade", isProminent: !planSummary.plan.isPaid) {
                    openPlan(planEntry.id, currentPlan: planSummary.plan)
                }
                .disabled(planController.isOpeningStripePage)
            }
        }
    }

    @ViewBuilder
    private func manageBillingGroup(planSummary: PlanSummary) -> some View {
        if planSummary.plan.isPaid || planSummary.status != "none" {
            SettingsGroup("Subscription") {
                SettingsActionRow(
                    "Manage billing",
                    caption: "Change or cancel your plan, update your payment method and download invoices in Stripe.",
                    buttonTitle: "Open"
                ) {
                    runStripeAction { try await planController.openPortal() }
                }
                .disabled(planController.isOpeningStripePage)
            }
        }
    }

    // MARK: - Actions

    private func openPlan(_ requestedPlan: DeskbuddyPlanIdentifier, currentPlan: DeskbuddyPlanIdentifier) {
        planBeingOpened = requestedPlan
        runStripeAction {
            if currentPlan.isPaid {
                try await planController.openPortal()
            } else {
                try await planController.openCheckout(plan: requestedPlan)
            }
        }
    }

    private func runStripeAction(_ stripeAction: @escaping () async throws -> Void) {
        actionErrorMessage = nil
        Task {
            do {
                try await stripeAction()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
            planBeingOpened = nil
        }
    }
}
