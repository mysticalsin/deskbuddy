//
//  AuthSignInView.swift
//  leanring-buddy
//
//  Compact account section for the companion panel: email → 6-digit code,
//  Continue with Google / GitHub, and a signed-in row with Sign out. Errors
//  show inline under the controls. Embed with
//  `AuthSignInView(authManager: AuthManager.shared)`.
//

import SwiftUI

struct AuthSignInView: View {
    @ObservedObject var authManager: AuthManager

    @State private var emailAddressInput = ""
    @State private var emailCodeInput = ""
    /// The address the last code was sent to; non-nil switches to the code step.
    @State private var emailAddressAwaitingCode: String?
    @State private var isRequestInFlight = false
    @State private var inlineErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            switch authManager.state {
            case .signedIn(let signedInUser):
                signedInRow(signedInUser: signedInUser)
            case .unavailable(let reason):
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            case .signedOut, .signingIn:
                signedOutContent
            }

            if let visibleErrorMessage = inlineErrorMessage ?? authManager.lastCallbackErrorMessage {
                Text(visibleErrorMessage)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: authManager.state) { _, newState in
            if case .signedIn = newState {
                resetSignInForm()
            }
        }
    }

    // MARK: - Signed in

    private func signedInRow(signedInUser: AuthUser) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 16))
                .foregroundColor(DS.Colors.textSecondary)

            VStack(alignment: .leading, spacing: 1) {
                Text("Signed in")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                Text(signedInUser.email ?? "Your account")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: DS.Spacing.sm)

            Button("Sign out") {
                Task { await authManager.signOut() }
            }
            .buttonStyle(AuthPanelButtonStyle(emphasis: .quiet, isFullWidth: false))
            .pointerCursor()
        }
    }

    // MARK: - Signed out

    @ViewBuilder
    private var signedOutContent: some View {
        let isBusy = isRequestInFlight || authManager.state == .signingIn

        Text("Sign in to sync your account")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.textSecondary)

        if let emailAddressAwaitingCode {
            Text("Enter the code sent to \(emailAddressAwaitingCode)")
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            authTextField(placeholder: "6-digit code", text: $emailCodeInput, onSubmit: verifyEmailCode)
                .onChange(of: emailCodeInput) { _, typedCode in
                    // Digits only, at most 10 (Supabase allows 6–10 digit codes).
                    let digitsOnlyCode = String(typedCode.filter { $0.isASCII && $0.isNumber }.prefix(10))
                    if digitsOnlyCode != typedCode {
                        emailCodeInput = digitsOnlyCode
                    }
                }

            Button(action: verifyEmailCode) {
                buttonLabel(title: "Verify code", isShowingProgress: isBusy)
            }
            .buttonStyle(AuthPanelButtonStyle(emphasis: .primary))
            .disabled(isBusy || !AuthInputValidation.isPlausibleEmailCode(emailCodeInput))
            .pointerCursor(isEnabled: !isBusy)

            HStack(spacing: DS.Spacing.md) {
                Button("Use a different email") {
                    self.emailAddressAwaitingCode = nil
                    emailCodeInput = ""
                    inlineErrorMessage = nil
                }
                .buttonStyle(AuthPanelButtonStyle(emphasis: .quiet, isFullWidth: false))
                .pointerCursor()

                Button("Resend code") {
                    sendEmailCode(to: emailAddressAwaitingCode)
                }
                .buttonStyle(AuthPanelButtonStyle(emphasis: .quiet, isFullWidth: false))
                .disabled(isBusy)
                .pointerCursor(isEnabled: !isBusy)
            }
        } else {
            authTextField(placeholder: "you@example.com", text: $emailAddressInput) {
                sendEmailCode(to: emailAddressInput)
            }

            Button {
                sendEmailCode(to: emailAddressInput)
            } label: {
                buttonLabel(title: "Email me a code", isShowingProgress: isBusy)
            }
            .buttonStyle(AuthPanelButtonStyle(emphasis: .primary))
            .disabled(isBusy || !AuthInputValidation.isPlausibleEmailAddress(emailAddressInput))
            .pointerCursor(isEnabled: !isBusy)
        }

        HStack(spacing: DS.Spacing.sm) {
            Rectangle().fill(DS.Colors.borderSubtle).frame(height: 0.5)
            Text("or")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            Rectangle().fill(DS.Colors.borderSubtle).frame(height: 0.5)
        }
        .padding(.vertical, 2)

        ForEach(AuthOAuthProvider.allCases) { oauthProvider in
            Button {
                signIn(with: oauthProvider)
            } label: {
                Text("Continue with \(oauthProvider.displayName)")
            }
            .buttonStyle(AuthPanelButtonStyle(emphasis: .secondary))
            .disabled(isBusy)
            .pointerCursor(isEnabled: !isBusy)
        }
    }

    private func authTextField(placeholder: String, text: Binding<String>, onSubmit: @escaping () -> Void) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(DS.Colors.textPrimary)
            .autocorrectionDisabled()
            .onSubmit(onSubmit)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }

    private func buttonLabel(title: String, isShowingProgress: Bool) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            if isShowingProgress {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 12, height: 12)
            }
            Text(title)
        }
    }

    // MARK: - Actions

    private func sendEmailCode(to emailAddress: String) {
        let trimmedEmailAddress = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isRequestInFlight, AuthInputValidation.isPlausibleEmailAddress(trimmedEmailAddress) else { return }
        isRequestInFlight = true
        inlineErrorMessage = nil
        Task {
            do {
                try await authManager.sendEmailCode(to: trimmedEmailAddress)
                emailAddressAwaitingCode = trimmedEmailAddress
                emailCodeInput = ""
            } catch {
                inlineErrorMessage = error.localizedDescription
            }
            isRequestInFlight = false
        }
    }

    private func verifyEmailCode() {
        guard let emailAddressAwaitingCode, !isRequestInFlight,
              AuthInputValidation.isPlausibleEmailCode(emailCodeInput) else { return }
        isRequestInFlight = true
        inlineErrorMessage = nil
        Task {
            do {
                try await authManager.verifyEmailCode(email: emailAddressAwaitingCode, code: emailCodeInput)
            } catch {
                inlineErrorMessage = error.localizedDescription
            }
            isRequestInFlight = false
        }
    }

    private func signIn(with oauthProvider: AuthOAuthProvider) {
        guard !isRequestInFlight else { return }
        isRequestInFlight = true
        inlineErrorMessage = nil
        Task {
            do {
                try await authManager.signInWithOAuth(provider: oauthProvider)
            } catch AuthError.cancelled {
                // Closing the browser sheet is a choice, not an error.
            } catch {
                inlineErrorMessage = error.localizedDescription
            }
            isRequestInFlight = false
        }
    }

    private func resetSignInForm() {
        emailAddressInput = ""
        emailCodeInput = ""
        emailAddressAwaitingCode = nil
        inlineErrorMessage = nil
    }
}

/// Compact button style for the account section (the shared DS button styles
/// are sized for full-screen flows). Every emphasis has a hover state; the
/// pointer cursor comes from `.pointerCursor()` at the call site.
struct AuthPanelButtonStyle: ButtonStyle {
    enum Emphasis {
        case primary
        case secondary
        case quiet
    }

    let emphasis: Emphasis
    var isFullWidth: Bool = true

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: emphasis == .quiet ? 11 : 12, weight: .semibold))
            .foregroundColor(foregroundColor(isPressed: configuration.isPressed))
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .padding(.vertical, emphasis == .quiet ? 4 : 8)
            .padding(.horizontal, emphasis == .quiet ? 6 : DS.Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                    .stroke(emphasis == .secondary ? borderColor : Color.clear, lineWidth: 0.5)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1)
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .animation(.easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
            .onHover { isPointerInside in
                isHovered = isPointerInside
            }
    }

    private var isHoverActive: Bool { isHovered && isEnabled }

    private func foregroundColor(isPressed: Bool) -> Color {
        switch emphasis {
        case .primary:
            return DS.Colors.textOnAccent
        case .secondary:
            return DS.Colors.textPrimary
        case .quiet:
            return isHoverActive || isPressed ? DS.Colors.textPrimary : DS.Colors.textTertiary
        }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        switch emphasis {
        case .primary:
            if isPressed && isEnabled { return DS.Colors.accentHover.blendedWithWhite(fraction: DS.StateLayer.pressed) }
            return isHoverActive ? DS.Colors.accentHover : DS.Colors.accent
        case .secondary:
            if isPressed && isEnabled { return DS.Colors.surface4 }
            return isHoverActive ? DS.Colors.surface3 : DS.Colors.surface2
        case .quiet:
            return isHoverActive ? Color.white.opacity(DS.StateLayer.hover) : Color.clear
        }
    }

    private var borderColor: Color {
        return isHoverActive ? DS.Colors.borderStrong : DS.Colors.borderSubtle
    }
}
