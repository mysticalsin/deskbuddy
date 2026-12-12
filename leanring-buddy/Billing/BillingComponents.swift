//
//  BillingComponents.swift
//  leanring-buddy
//
//  Small views shared by the Account, Billing and Referral pages and the
//  paywall: the usage meter, a plan option card, the text field, the
//  signed-out group, and inline error/notice text. Dark DS styling; every
//  clickable element shows a pointer cursor and a hover state.
//

import SwiftUI

/// "Voice and agents share one allowance" meter: bar + "12 of 40 credits used" + reset time.
struct PlanUsageMeterView: View {
    let planUsage: PlanUsage

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            GeometryReader { meterGeometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(planUsage.isAllowanceUsedUp ? DS.Colors.warning : DS.Colors.accent)
                        .frame(width: max(6, meterGeometry.size.width * planUsage.usedFraction))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityLabel(Text(PlanFormatting.usageCaption(for: planUsage)))

            HStack(spacing: DS.Spacing.sm) {
                Text(PlanFormatting.usageCaption(for: planUsage))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Spacer(minLength: DS.Spacing.sm)
                if let resetsAt = planUsage.resetsAt {
                    Text("Resets \(resetsAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
        }
    }
}

/// A selectable plan tile: name, price, allowance and a call-to-action. Used by the paywall.
struct PlanOptionCard: View {
    let planEntry: PlanCatalogEntry
    let callToActionTitle: String
    let isBusy: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(planEntry.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text(planEntry.formattedMonthlyPrice)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text(planEntry.formattedAllowance)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                Spacer(minLength: DS.Spacing.sm)
                HStack(spacing: DS.Spacing.xs) {
                    if isBusy {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 12, height: 12)
                    }
                    Text(callToActionTitle)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(DS.Colors.textOnAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Capsule().fill(isHovered ? DS.Colors.accentHover : DS.Colors.accent))
            }
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface3 : DS.Colors.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                    .stroke(isHovered ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .onHover { isHovering in
            isHovered = isHovering && !isBusy
        }
        .pointerCursor(isEnabled: !isBusy)
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }
}

/// Single-line text field in the settings style.
struct BillingTextField: View {
    let placeholder: String
    @Binding var text: String
    let onSubmit: () -> Void

    init(_ placeholder: String, text: Binding<String>, onSubmit: @escaping () -> Void = {}) {
        self.placeholder = placeholder
        self._text = text
        self.onSubmit = onSubmit
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(DS.Colors.textPrimary)
            .autocorrectionDisabled()
            .onSubmit(onSubmit)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }
}

/// Red (error) or tertiary (notice) text under a group.
struct BillingInlineMessage: View {
    let message: String
    var isError: Bool = true

    var body: some View {
        Text(message)
            .font(.system(size: 11))
            .foregroundColor(isError ? DS.Colors.destructiveText : DS.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The signed-out group every billing page shows: why to sign in, plus the shared sign-in view.
struct BillingSignedOutGroup: View {
    @ObservedObject var authManager: AuthManager
    let explanation: String

    var body: some View {
        SettingsGroup("Account", caption: explanation) {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text("You're not signed in")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                AuthSignInView(authManager: authManager)
            }
            .padding(DS.Spacing.lg)
            .frame(maxWidth: 360, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Plan name + status line used at the top of the Account and Billing pages.
struct PlanStatusRow: View {
    let planSummary: PlanSummary

    var body: some View {
        SettingsRow(planTitle, caption: statusCaption) {
            if planSummary.hasPaymentProblem {
                Text("Payment problem")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.warningText)
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(DS.Colors.warning.opacity(0.15)))
            }
        }
    }

    private var planTitle: String {
        let planName = planSummary.currentPlanEntry?.displayName ?? planSummary.plan.rawValue.capitalized
        return String(localized: "You're on \(planName)")
    }

    private var statusCaption: String {
        if planSummary.hasPaymentProblem {
            return String(localized: "Stripe couldn't charge your card. Update your payment method to keep your plan.")
        }
        guard planSummary.plan.isPaid else {
            return String(localized: "Voice and agents share one allowance. Dictation is unlimited.")
        }
        guard let renewsAt = planSummary.renewsAt else {
            return String(localized: "Voice and agents share one allowance. Dictation is unlimited.")
        }
        let renewalDateText = renewsAt.formatted(date: .abbreviated, time: .omitted)
        return planSummary.cancelAtPeriodEnd
            ? String(localized: "Ends on \(renewalDateText). You won't be charged again.")
            : String(localized: "Renews on \(renewalDateText).")
    }
}
