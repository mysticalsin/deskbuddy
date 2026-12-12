//
//  PaywallView.swift
//  leanring-buddy
//
//  The "you're out of credits" sheet shown in its own floating window when a
//  worker call returns 402 (or from an "Upgrade" button). Explains why, shows
//  the shared usage meter, offers the paid plans (Stripe Checkout opens in the
//  browser) and a "Not now" dismiss. Signed out, it shows the sign-in view.
//

import SwiftUI

struct PaywallView: View {
    @ObservedObject var planController: PlanController
    @ObservedObject var authManager: AuthManager
    let onDismiss: () -> Void

    @State private var planBeingOpened: DeskbuddyPlanIdentifier?
    @State private var actionErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(headline)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text(explanation)
                    .font(.system(size: 13))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let usageToShow = PaywallContent.usageToShow(
                paymentRequired: planController.paywallPaymentRequiredResponse,
                planSummary: planController.plan
            ) {
                PlanUsageMeterView(planUsage: usageToShow)
            }

            if case .signedIn = authManager.state {
                upgradeOptions
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Text("Sign in to upgrade")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    AuthSignInView(authManager: AuthManager.shared)
                }
            }

            if let visibleErrorMessage = actionErrorMessage {
                BillingInlineMessage(message: visibleErrorMessage)
            }

            HStack {
                if planController.onOpenBillingSettingsRequested != nil, planController.isSignedIn {
                    SettingsPillButton("See all plans") {
                        planController.onOpenBillingSettingsRequested?()
                        onDismiss()
                    }
                }
                Spacer()
                SettingsPillButton("Not now") { onDismiss() }
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 440)
        .background(DS.Colors.background)
        .onChange(of: authManager.state) { _, newAuthState in
            // Signing in from the paywall: pick up the plan so the options show prices.
            if case .signedIn = newAuthState { Task { await planController.refresh() } }
        }
    }

    // MARK: - Copy

    private var headline: String {
        let usedUpAllowance = PaywallContent.usageToShow(
            paymentRequired: planController.paywallPaymentRequiredResponse,
            planSummary: planController.plan
        )?.isAllowanceUsedUp ?? true
        return usedUpAllowance
            ? String(localized: "You've used up your credits")
            : String(localized: "Get more out of Deskbuddy")
    }

    private var explanation: String {
        if let serverMessage = planController.paywallPaymentRequiredResponse?.error, !serverMessage.isEmpty {
            return serverMessage + " " + String(localized: "Voice and agents share one allowance. Dictation stays unlimited.")
        }
        return String(localized: "Voice and agents share one allowance. Dictation stays unlimited.")
    }

    // MARK: - Plans

    @ViewBuilder
    private var upgradeOptions: some View {
        if let planSummary = planController.plan, !planSummary.billingAvailable {
            BillingInlineMessage(message: String(localized: "Paid plans aren't available on this Deskbuddy server yet."), isError: false)
        } else {
            let catalogEntries = planController.plan?.plans ?? []
            HStack(spacing: DS.Spacing.md) {
                ForEach(PaywallContent.upgradePlanIdentifiers(planSummary: planController.plan), id: \.self) { planIdentifier in
                    if let planEntry = catalogEntries.first(where: { $0.id == planIdentifier }) {
                        PlanOptionCard(
                            planEntry: planEntry,
                            callToActionTitle: String(localized: "Get \(planEntry.displayName)"),
                            isBusy: planBeingOpened == planIdentifier
                        ) { startCheckout(planIdentifier) }
                    } else {
                        // Plan list not loaded yet: still offer the plan by name.
                        SettingsPillButton(String(localized: "Get \(planIdentifier.rawValue.capitalized)"), isProminent: true) {
                            startCheckout(planIdentifier)
                        }
                    }
                }
            }
            .disabled(planController.isOpeningStripePage)
        }
    }

    private func startCheckout(_ requestedPlan: DeskbuddyPlanIdentifier) {
        actionErrorMessage = nil
        planBeingOpened = requestedPlan
        Task {
            do {
                try await planController.openCheckout(plan: requestedPlan)
            } catch {
                actionErrorMessage = error.localizedDescription
            }
            planBeingOpened = nil
        }
    }
}
