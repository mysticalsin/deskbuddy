//
//  PlanController.swift
//  leanring-buddy
//
//  `@MainActor` owner of the signed-in user's plan, usage and referral state
//  (P5 contract §3). Integrator API (`PlanController.shared`):
//    - `plan`, `referral`, `planLoadState`, `refresh()`, `refreshReferral()`
//    - `openCheckout(plan:)`, `openPortal()` (Stripe pages open in the browser;
//      the plan refreshes when the app becomes active again)
//    - `createReferralCode(customCode:)`, `claimReferral(code:)`
//    - `deleteAccount(reason:)` (worker delete, then sign out and local cleanup)
//    - `presentPaywall(_:)`, `dismissPaywall()`, `handleWorkerResponse(statusCode:responseBody:)`
//    - `onOpenBillingSettingsRequested`: set to open Settings → Billing
//  It follows `AuthManager.shared.state`: signing in loads the cached plan and
//  refreshes; signing out clears everything.
//

import AppKit
import Combine
import Foundation

enum PlanLoadState: Equatable {
    case idle
    case loading
    case failed(message: String)
}

@MainActor
final class PlanController: ObservableObject {
    static let shared = PlanController(authManager: AuthManager.shared)

    @Published private(set) var plan: PlanSummary?
    @Published private(set) var planLoadState: PlanLoadState = .idle
    @Published private(set) var referral: ReferralSummary?
    /// The 402 that opened the paywall (nil when opened without one, e.g. "Upgrade").
    @Published private(set) var paywallPaymentRequiredResponse: PaymentRequiredResponse?
    @Published private(set) var isPaywallPresented = false
    /// A checkout or portal URL is being requested; buttons show progress and disable.
    @Published private(set) var isOpeningStripePage = false

    /// Opens Settings → Billing (the integrator points it at the Home window). Nil hides "See all plans".
    var onOpenBillingSettingsRequested: (() -> Void)?

    private let authManager: AuthManager
    private let billingWorkerClient = BillingWorkerClient()
    private let planSnapshotStore = PlanSnapshotStore(userDefaults: .standard)
    private lazy var paywallWindowManager = PaywallWindowManager(planController: self)
    private var authStateSubscription: AnyCancellable?
    private var appActivationObserver: NSObjectProtocol?
    /// Set after opening Stripe in the browser, so coming back to the app refreshes the plan once.
    private var isWaitingForBrowserReturn = false
    private var signedInUserID: String?

    init(authManager: AuthManager) {
        self.authManager = authManager
        authStateSubscription = authManager.$state
            .removeDuplicates()
            .sink { [weak self] newAuthState in
                Task { @MainActor [weak self] in
                    self?.authStateDidChange(to: newAuthState)
                }
            }
        appActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isWaitingForBrowserReturn else { return }
                self.isWaitingForBrowserReturn = false
                await self.refresh()
            }
        }
    }

    var isSignedIn: Bool { signedInUserID != nil }

    // MARK: - Plan

    func refresh() async {
        guard let userIDAtRequestStart = signedInUserID else {
            plan = nil
            planLoadState = .idle
            return
        }
        planLoadState = .loading
        do {
            let fetchedPlan = try await billingWorkerClient.fetchPlan()
            // The user may have signed out or switched accounts while this was in flight.
            guard signedInUserID == userIDAtRequestStart else { return }
            plan = fetchedPlan
            planSnapshotStore.save(fetchedPlan, forUserID: userIDAtRequestStart)
            planLoadState = .idle
        } catch {
            guard signedInUserID == userIDAtRequestStart else { return }
            planLoadState = .failed(message: error.localizedDescription)
        }
    }

    /// Opens Stripe Checkout for `plan` in the browser. A user who already subscribes is sent to the portal instead.
    func openCheckout(plan requestedPlan: DeskbuddyPlanIdentifier) async throws {
        guard requestedPlan.isPaid else { return }
        isOpeningStripePage = true
        defer { isOpeningStripePage = false }
        do {
            let checkoutURL = try await billingWorkerClient.createCheckoutURL(plan: requestedPlan)
            openInBrowser(checkoutURL)
        } catch BillingWorkerClientError.alreadySubscribed {
            let portalURL = try await billingWorkerClient.createPortalURL()
            openInBrowser(portalURL)
        }
    }

    /// Opens the Stripe customer portal (change plan, payment method, invoices, cancel).
    func openPortal() async throws {
        isOpeningStripePage = true
        defer { isOpeningStripePage = false }
        let portalURL = try await billingWorkerClient.createPortalURL()
        openInBrowser(portalURL)
    }

    private func openInBrowser(_ stripePageURL: URL) {
        isWaitingForBrowserReturn = true
        NSWorkspace.shared.open(stripePageURL)
    }

    // MARK: - Referral

    func refreshReferral() async {
        guard let userIDAtRequestStart = signedInUserID else {
            referral = nil
            return
        }
        guard let fetchedReferral = try? await billingWorkerClient.fetchReferral(),
              signedInUserID == userIDAtRequestStart else { return }
        referral = fetchedReferral
    }

    /// Creates (or, with `customCode`, renames) the user's invite code. Throws the worker's message (taken, invalid…).
    func createReferralCode(customCode: String? = nil) async throws {
        referral = try await billingWorkerClient.createReferralCode(customCode: customCode)
    }

    /// Applies a friend's invite code. Both users get the bonus credits, so the plan refreshes too.
    func claimReferral(code: String) async throws {
        referral = try await billingWorkerClient.claimReferral(code: code)
        await refresh()
    }

    // MARK: - Account

    /// Deletes the account on the worker (Stripe subscription, Supabase user, plan records),
    /// then signs out and clears this user's local billing cache.
    func deleteAccount(reason: AccountDeletionReason = .other) async throws {
        try await billingWorkerClient.deleteAccount(reason: reason)
        if let signedInUserID {
            planSnapshotStore.remove(forUserID: signedInUserID)
        }
        await authManager.signOut()
        clearUserState()
    }

    // MARK: - Paywall

    /// Shows the paywall window. Pass the decoded 402 when a worker call triggered it.
    func presentPaywall(_ paymentRequiredResponse: PaymentRequiredResponse? = nil) {
        paywallPaymentRequiredResponse = paymentRequiredResponse
        isPaywallPresented = true
        paywallWindowManager.show()
        Task { await refresh() }
    }

    func dismissPaywall() {
        paywallWindowManager.close()
    }

    /// Called by the paywall window when it closes (button or title-bar close).
    func paywallWindowDidClose() {
        isPaywallPresented = false
        paywallPaymentRequiredResponse = nil
    }

    /// Integrator helper for any worker client: presents the paywall and returns true when the response is a 402.
    @discardableResult
    func handleWorkerResponse(statusCode: Int, responseBody: Data) -> Bool {
        guard let paymentRequiredResponse = PaymentRequiredResponse.decodeIfPaymentRequired(statusCode: statusCode, responseBody: responseBody) else {
            return false
        }
        presentPaywall(paymentRequiredResponse)
        return true
    }

    // MARK: - Auth tracking

    private func authStateDidChange(to newAuthState: AuthState) {
        switch newAuthState {
        case .signedIn(let signedInUser):
            guard signedInUserID != signedInUser.id else { return }
            signedInUserID = signedInUser.id
            plan = planSnapshotStore.load(forUserID: signedInUser.id)
            referral = nil
            Task {
                await refresh()
                await refreshReferral()
            }
        case .signedOut, .unavailable:
            clearUserState()
        case .signingIn:
            break
        }
    }

    private func clearUserState() {
        signedInUserID = nil
        plan = nil
        referral = nil
        planLoadState = .idle
        isWaitingForBrowserReturn = false
    }
}
