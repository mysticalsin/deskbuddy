//
//  AuthManager.swift
//  leanring-buddy
//
//  Deskbuddy accounts: Supabase email-code and Google/GitHub (PKCE) sign-in,
//  session persistence in the Keychain, token refresh and the worker auth
//  headers. Integrator API:
//    - `state` (signedOut / signingIn / signedIn(user) / unavailable(reason))
//    - `sendEmailCode(to:)`, `verifyEmailCode(email:code:)`
//    - `signInWithOAuth(provider:)`, `signOut()`
//    - `validAccessToken()`, `workerAuthHeaders()`
//    - `handleOpenURL(_:)` from the app delegate's `application(_:open:)`
//      (email magic links arrive as `deskbuddy://auth-callback?code=…`)
//

import AppKit
import AuthenticationServices
import Combine
import Foundation

enum AuthState: Equatable {
    case signedOut
    case signingIn
    case signedIn(AuthUser)
    /// Sign-in can't work in this build, e.g. `SupabaseURL` isn't configured.
    case unavailable(reason: String)
}

enum AuthOAuthProvider: String, CaseIterable, Identifiable {
    case google
    case github

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: return "Google"
        case .github: return "GitHub"
        }
    }
}

@MainActor
final class AuthManager: ObservableObject {
    static let shared = AuthManager()

    @Published private(set) var state: AuthState
    /// Error from a sign-in that finished outside a direct call, e.g. an email
    /// link opened from Mail. Direct calls throw instead.
    @Published private(set) var lastCallbackErrorMessage: String?

    private static let sessionKeychainAccount = "supabase.session"
    /// PKCE verifier for the magic link in the last code email. Kept in the
    /// Keychain so the link still works if the app relaunched in between.
    private static let emailLinkCodeVerifierKeychainAccount = "supabase.emailLinkCodeVerifier"
    /// Retry delay after a refresh fails for a transient reason (offline, 5xx).
    private static let transientRefreshRetryDelaySeconds: TimeInterval = 30

    private let supabaseAuthClient: SupabaseAuthClient?
    private let keychainStore: KeychainStore
    private var currentSession: AuthSession?
    /// One refresh at a time: Supabase rotates refresh tokens, so two parallel
    /// refreshes with the same token would race and could revoke the session.
    private var inFlightRefreshTask: Task<AuthSession?, Never>?
    private var backgroundRefreshTask: Task<Void, Never>?
    /// Held for the lifetime of an OAuth browser sheet.
    private var activeWebAuthenticationSession: ASWebAuthenticationSession?
    private let webAuthenticationPresentationAnchorProvider = AuthWebPresentationAnchorProvider()

    init(keychainStore: KeychainStore = .shared, urlSession: URLSession = .shared) {
        self.keychainStore = keychainStore

        if let configuredSupabaseURLString = AppBundleConfiguration.supabaseURL,
           let supabaseProjectURL = URL(string: configuredSupabaseURLString),
           let supabaseURLScheme = supabaseProjectURL.scheme?.lowercased(),
           supabaseURLScheme == "https" || supabaseURLScheme == "http",
           let supabaseAnonKey = AppBundleConfiguration.supabaseAnonKey {
            supabaseAuthClient = SupabaseAuthClient(projectURL: supabaseProjectURL, anonKey: supabaseAnonKey, urlSession: urlSession)
            state = .signedOut
        } else {
            supabaseAuthClient = nil
            state = .unavailable(reason: "Sign-in isn't set up in this build (SupabaseURL / SupabaseAnonKey missing).")
        }

        if supabaseAuthClient != nil {
            restorePersistedSession()
        }
    }

    // MARK: - Email code

    /// Emails a sign-in code (and magic link) to `emailAddress`. Creates the
    /// account on first use.
    func sendEmailCode(to emailAddress: String) async throws {
        let supabaseAuthClient = try requireConfiguredClient()
        let trimmedEmailAddress = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AuthInputValidation.isPlausibleEmailAddress(trimmedEmailAddress) else {
            throw AuthError.invalidEmailAddress
        }

        let emailLinkCodeVerifier = AuthPKCE.generateCodeVerifier()
        keychainStore.set(Data(emailLinkCodeVerifier.utf8), account: Self.emailLinkCodeVerifierKeychainAccount)
        lastCallbackErrorMessage = nil

        try await supabaseAuthClient.sendEmailOTP(
            emailAddress: trimmedEmailAddress,
            codeChallenge: AuthPKCE.codeChallengeS256(forCodeVerifier: emailLinkCodeVerifier),
            redirectTo: AuthCallbackURL.redirectURLString
        )
    }

    /// Signs in with the code from the email.
    func verifyEmailCode(email emailAddress: String, code emailCode: String) async throws {
        let supabaseAuthClient = try requireConfiguredClient()
        let trimmedEmailAddress = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmailCode = emailCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AuthInputValidation.isPlausibleEmailAddress(trimmedEmailAddress) else {
            throw AuthError.invalidEmailAddress
        }
        guard AuthInputValidation.isPlausibleEmailCode(trimmedEmailCode) else {
            throw AuthError.invalidEmailCode
        }

        state = .signingIn
        do {
            let tokenResponse = try await supabaseAuthClient.verifyEmailOTP(emailAddress: trimmedEmailAddress, emailCode: trimmedEmailCode)
            adoptSession(try buildSession(fromTokenResponse: tokenResponse, fallbackUser: nil))
            keychainStore.remove(account: Self.emailLinkCodeVerifierKeychainAccount)
        } catch {
            restoreStateAfterFailedSignIn()
            throw error
        }
    }

    // MARK: - OAuth

    /// Google / GitHub sign-in in an `ASWebAuthenticationSession` browser
    /// sheet, PKCE code flow back to `deskbuddy://auth-callback`. Throws
    /// `AuthError.cancelled` when the user closes the sheet.
    func signInWithOAuth(provider: AuthOAuthProvider) async throws {
        let supabaseAuthClient = try requireConfiguredClient()
        let oauthCodeVerifier = AuthPKCE.generateCodeVerifier()
        guard let authorizeURL = SupabaseAuthEndpoints.authorizeURL(
            projectURL: supabaseAuthClient.projectURL,
            provider: provider.rawValue,
            redirectTo: AuthCallbackURL.redirectURLString,
            codeChallenge: AuthPKCE.codeChallengeS256(forCodeVerifier: oauthCodeVerifier)
        ) else {
            throw AuthError.invalidResponse
        }

        lastCallbackErrorMessage = nil
        state = .signingIn
        do {
            let callbackURL = try await runWebAuthenticationSession(authorizeURL: authorizeURL)
            try await completeSignIn(fromCallbackURL: callbackURL, codeVerifier: oauthCodeVerifier)
        } catch {
            restoreStateAfterFailedSignIn()
            throw error
        }
    }

    /// Handles `deskbuddy://auth-callback…` opened from outside the app (an
    /// email magic link). Returns false for any other URL so the caller can
    /// route it elsewhere. OAuth callbacks normally arrive through the
    /// `ASWebAuthenticationSession` completion instead.
    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        guard AuthCallbackURL.isAuthCallback(url) else { return false }
        guard supabaseAuthClient != nil else { return true }

        guard let storedVerifierData = keychainStore.data(account: Self.emailLinkCodeVerifierKeychainAccount),
              let emailLinkCodeVerifier = String(data: storedVerifierData, encoding: .utf8) else {
            if case .failure(_, let errorDescription)? = AuthCallbackURL.parse(url) {
                lastCallbackErrorMessage = errorDescription ?? "Sign-in failed. Try again."
            } else {
                lastCallbackErrorMessage = "This sign-in link is no longer valid. Request a new code."
            }
            return true
        }

        lastCallbackErrorMessage = nil
        state = .signingIn
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.completeSignIn(fromCallbackURL: url, codeVerifier: emailLinkCodeVerifier)
                self.keychainStore.remove(account: Self.emailLinkCodeVerifierKeychainAccount)
            } catch {
                self.restoreStateAfterFailedSignIn()
                self.lastCallbackErrorMessage = error.localizedDescription
            }
        }
        return true
    }

    // MARK: - Sign out

    /// Forgets the session locally right away, then revokes this device's
    /// refresh token on the server (best effort).
    func signOut() async {
        let signedOutSession = currentSession
        clearLocalSession()
        guard let signedOutSession, let supabaseAuthClient else { return }
        do {
            try await supabaseAuthClient.signOut(accessToken: signedOutSession.accessToken)
        } catch {
            print("⚠️ AuthManager: server sign-out failed (local session already cleared): \(error.localizedDescription)")
        }
    }

    // MARK: - Tokens

    /// The current access token, refreshed first when it is within 60 s of
    /// expiry. Concurrent callers share one refresh. Nil when signed out or
    /// when the session could not be refreshed and has expired.
    func validAccessToken() async -> String? {
        guard let sessionAtCallTime = currentSession else { return nil }
        if !sessionAtCallTime.needsRefresh(now: Date()) {
            return sessionAtCallTime.accessToken
        }

        if let refreshedSession = await refreshSessionCoalescingConcurrentCallers() {
            return refreshedSession.accessToken
        }

        // A transient refresh failure: the old token may still be good for a few seconds.
        if let stillCurrentSession = currentSession, !stillCurrentSession.isAccessTokenExpired(now: Date()) {
            return stillCurrentSession.accessToken
        }
        return nil
    }

    /// Headers for a worker request. Signed in: `Authorization: Bearer <jwt>`
    /// plus `X-App-Token` when one is configured. Signed out: the app token only.
    func workerAuthHeaders() async -> [String: String] {
        var workerHeaders: [String: String] = [:]
        if let workerAppToken = AppBundleConfiguration.workerAppToken {
            workerHeaders["X-App-Token"] = workerAppToken
        }
        if let accessToken = await validAccessToken() {
            workerHeaders["Authorization"] = "Bearer \(accessToken)"
        }
        return workerHeaders
    }

    // MARK: - Session lifecycle

    private func restorePersistedSession() {
        guard let storedSessionData = keychainStore.data(account: Self.sessionKeychainAccount) else { return }
        guard let restoredSession = try? AuthSession.decodeFromStorage(storedSessionData) else {
            print("⚠️ AuthManager: stored session is unreadable; discarding it")
            keychainStore.remove(account: Self.sessionKeychainAccount)
            return
        }

        currentSession = restoredSession
        AppBundleConfiguration.signedInWorkerAccessToken = restoredSession.accessToken
        state = .signedIn(restoredSession.user)
        // Refreshes immediately when the stored token is already (nearly) expired.
        scheduleBackgroundRefresh()
        Task { [weak self] in
            await self?.refreshUserProfile()
        }
    }

    /// Picks up account changes made elsewhere (e.g. a changed email).
    private func refreshUserProfile() async {
        guard let supabaseAuthClient, let accessToken = await validAccessToken() else { return }
        do {
            let userResponse = try await supabaseAuthClient.fetchUser(accessToken: accessToken)
            guard let sessionToUpdate = currentSession, sessionToUpdate.user.id == userResponse.id else { return }
            let updatedUser = AuthUser(id: userResponse.id, email: userResponse.email ?? sessionToUpdate.user.email)
            guard updatedUser != sessionToUpdate.user else { return }
            adoptSession(AuthSession(
                accessToken: sessionToUpdate.accessToken,
                refreshToken: sessionToUpdate.refreshToken,
                expiresAt: sessionToUpdate.expiresAt,
                user: updatedUser
            ))
        } catch {
            print("⚠️ AuthManager: couldn't load the user profile: \(error.localizedDescription)")
        }
    }

    private func completeSignIn(fromCallbackURL callbackURL: URL, codeVerifier: String) async throws {
        let supabaseAuthClient = try requireConfiguredClient()
        switch AuthCallbackURL.parse(callbackURL) {
        case .authorizationCode(let authorizationCode):
            let tokenResponse = try await supabaseAuthClient.exchangeAuthorizationCode(
                authorizationCode: authorizationCode,
                codeVerifier: codeVerifier
            )
            adoptSession(try buildSession(fromTokenResponse: tokenResponse, fallbackUser: nil))
        case .failure(let errorCode, let errorDescription):
            throw AuthError.callbackFailed(message: errorDescription ?? "Sign-in failed (\(errorCode)).")
        case .missingCode, .none:
            throw AuthError.callbackFailed(message: "Sign-in didn't return a code. Try again.")
        }
    }

    private func buildSession(fromTokenResponse tokenResponse: SupabaseTokenResponse, fallbackUser: AuthUser?) throws -> AuthSession {
        do {
            return try AuthSession.fromTokenResponse(tokenResponse, now: Date(), fallbackUser: fallbackUser)
        } catch {
            throw AuthError.invalidResponse
        }
    }

    /// Makes `session` current: persists it, publishes the signed-in state and
    /// schedules the next background refresh.
    private func adoptSession(_ session: AuthSession) {
        currentSession = session
        AppBundleConfiguration.signedInWorkerAccessToken = session.accessToken
        do {
            keychainStore.set(try AuthSession.encodeForStorage(session), account: Self.sessionKeychainAccount)
        } catch {
            print("⚠️ AuthManager: couldn't encode the session for storage: \(error.localizedDescription)")
        }
        state = .signedIn(session.user)
        lastCallbackErrorMessage = nil
        scheduleBackgroundRefresh()
    }

    private func clearLocalSession() {
        currentSession = nil
        AppBundleConfiguration.signedInWorkerAccessToken = nil
        inFlightRefreshTask = nil
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
        keychainStore.remove(account: Self.sessionKeychainAccount)
        state = supabaseAuthClient == nil
            ? .unavailable(reason: "Sign-in isn't set up in this build (SupabaseURL / SupabaseAnonKey missing).")
            : .signedOut
    }

    private func restoreStateAfterFailedSignIn() {
        if let currentSession {
            state = .signedIn(currentSession.user)
        } else if case .signingIn = state {
            state = .signedOut
        }
    }

    // MARK: - Refresh

    private func refreshSessionCoalescingConcurrentCallers() async -> AuthSession? {
        if let inFlightRefreshTask {
            return await inFlightRefreshTask.value
        }
        guard let sessionToRefresh = currentSession, let supabaseAuthClient else { return nil }

        let refreshTask = Task { [weak self] () -> AuthSession? in
            guard let self else { return nil }
            return await self.performRefresh(of: sessionToRefresh, using: supabaseAuthClient)
        }
        inFlightRefreshTask = refreshTask
        let refreshedSession = await refreshTask.value
        if inFlightRefreshTask == refreshTask {
            inFlightRefreshTask = nil
        }
        return refreshedSession
    }

    private func performRefresh(of sessionToRefresh: AuthSession, using supabaseAuthClient: SupabaseAuthClient) async -> AuthSession? {
        do {
            let tokenResponse = try await supabaseAuthClient.refreshSession(refreshToken: sessionToRefresh.refreshToken)
            let refreshedSession = try buildSession(fromTokenResponse: tokenResponse, fallbackUser: sessionToRefresh.user)
            // Signed out (or signed in as someone else) while the request was in flight.
            guard currentSession?.refreshToken == sessionToRefresh.refreshToken else { return currentSession }
            adoptSession(refreshedSession)
            return refreshedSession
        } catch AuthError.server(let statusCode, let message) where (400...403).contains(statusCode) {
            // The refresh token was revoked, reused or its user deleted: the session is over.
            print("⚠️ AuthManager: refresh rejected (\(statusCode): \(message)); signing out")
            if currentSession?.refreshToken == sessionToRefresh.refreshToken {
                clearLocalSession()
            }
            return nil
        } catch {
            print("⚠️ AuthManager: refresh failed, will retry: \(error.localizedDescription)")
            if currentSession?.refreshToken == sessionToRefresh.refreshToken {
                scheduleBackgroundRefresh(afterDelaySeconds: Self.transientRefreshRetryDelaySeconds)
            }
            return nil
        }
    }

    /// Refreshes `refreshSkewSeconds` before expiry so worker calls rarely
    /// wait on a refresh. `validAccessToken()` still refreshes on demand, e.g.
    /// after the Mac wakes from sleep past the scheduled time.
    private func scheduleBackgroundRefresh(afterDelaySeconds explicitDelaySeconds: TimeInterval? = nil) {
        backgroundRefreshTask?.cancel()
        guard let currentSession else {
            backgroundRefreshTask = nil
            return
        }
        let secondsUntilRefresh = max(0, explicitDelaySeconds ?? currentSession.refreshDueDate.timeIntervalSinceNow)
        backgroundRefreshTask = Task { [weak self] in
            if secondsUntilRefresh > 0 {
                try? await Task.sleep(nanoseconds: UInt64(secondsUntilRefresh * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            _ = await self.validAccessToken()
        }
    }

    // MARK: - Helpers

    private func requireConfiguredClient() throws -> SupabaseAuthClient {
        guard let supabaseAuthClient else {
            if case .unavailable(let reason) = state {
                throw AuthError.notConfigured(reason: reason)
            }
            throw AuthError.notConfigured(reason: "Sign-in isn't set up in this build.")
        }
        return supabaseAuthClient
    }

    private func runWebAuthenticationSession(authorizeURL: URL) async throws -> URL {
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            // `@Sendable` keeps this completion nonisolated: AuthenticationServices
            // may call it off the main thread.
            let webAuthenticationSession = ASWebAuthenticationSession(
                url: authorizeURL,
                callbackURLScheme: AuthCallbackURL.scheme
            ) { @Sendable [weak self] callbackURL, sessionError in
                Task { @MainActor [weak self] in
                    self?.activeWebAuthenticationSession = nil
                }
                if let sessionError {
                    if let webAuthenticationError = sessionError as? ASWebAuthenticationSessionError,
                       webAuthenticationError.code == .canceledLogin {
                        continuation.resume(throwing: AuthError.cancelled)
                    } else {
                        continuation.resume(throwing: AuthError.callbackFailed(message: sessionError.localizedDescription))
                    }
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: AuthError.invalidResponse)
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            webAuthenticationSession.presentationContextProvider = webAuthenticationPresentationAnchorProvider
            // Reuse the browser's cookies so an existing Google/GitHub login carries over.
            webAuthenticationSession.prefersEphemeralWebBrowserSession = false
            activeWebAuthenticationSession = webAuthenticationSession

            // The app is a non-activating menu bar agent; bring it forward so
            // the sign-in sheet isn't hidden behind the frontmost app.
            NSApp.activate(ignoringOtherApps: true)
            if !webAuthenticationSession.start() {
                activeWebAuthenticationSession = nil
                continuation.resume(throwing: AuthError.callbackFailed(message: "Couldn't open the sign-in window."))
            }
        }
    }
}

/// Supplies a window for the OAuth sheet. A menu bar app often has no key
/// window, so fall back to any visible window, then a fresh one (macOS then
/// shows the sheet as its own window).
final class AuthWebPresentationAnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        return NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible })
            ?? ASPresentationAnchor()
    }
}
