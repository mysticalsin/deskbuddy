//
//  BillingWorkerClient.swift
//  leanring-buddy
//
//  URLSession client for the worker's billing routes (P5 contract §3):
//  `GET /me/plan`, `POST /billing/checkout`, `POST /billing/portal`,
//  `GET /me/referral`, `POST /me/referral/code`, `POST /me/referral/claim`
//  and `POST /me/account/delete`. Every request carries the worker auth
//  headers; these routes need the signed-in user's access token, so an
//  app-token-only request comes back 401.
//

import Foundation

enum BillingWorkerClientError: LocalizedError, Equatable {
    /// 401: no signed-in user on the request.
    case signInRequired
    /// 402: out of credits; the paywall should show.
    case paymentRequired(PaymentRequiredResponse)
    /// 503: Stripe (or account deletion) isn't configured on the worker.
    case notConfigured(message: String)
    /// 409 from checkout: the user already subscribes; plan changes go through the portal.
    case alreadySubscribed(message: String)
    case workerError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .signInRequired:
            return String(localized: "Sign in to Deskbuddy to see your plan.")
        case .paymentRequired(let paymentRequiredResponse):
            return paymentRequiredResponse.error
        case .notConfigured(let message):
            return message.isEmpty ? String(localized: "Billing isn't set up on the Deskbuddy worker yet.") : message
        case .alreadySubscribed(let message):
            return message
        case .workerError(let statusCode, let message):
            return message.isEmpty ? String(localized: "The Deskbuddy worker returned \(statusCode).") : message
        case .invalidResponse:
            return String(localized: "The Deskbuddy worker sent an unexpected response.")
        }
    }
}

final class BillingWorkerClient {
    private let billingURLSession: URLSession = {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 30
        sessionConfiguration.timeoutIntervalForResource = 60
        sessionConfiguration.waitsForConnectivity = false
        return URLSession(configuration: sessionConfiguration)
    }()

    func fetchPlan() async throws -> PlanSummary {
        try await sendRequest(method: "GET", path: "/me/plan", jsonBody: nil)
    }

    func createCheckoutURL(plan: DeskbuddyPlanIdentifier) async throws -> URL {
        let redirectResponse: BillingRedirectResponse = try await sendRequest(
            method: "POST",
            path: "/billing/checkout",
            jsonBody: ["plan": plan.rawValue]
        )
        guard let checkoutURL = redirectResponse.validatedURL else { throw BillingWorkerClientError.invalidResponse }
        return checkoutURL
    }

    func createPortalURL() async throws -> URL {
        let redirectResponse: BillingRedirectResponse = try await sendRequest(method: "POST", path: "/billing/portal", jsonBody: [:])
        guard let portalURL = redirectResponse.validatedURL else { throw BillingWorkerClientError.invalidResponse }
        return portalURL
    }

    func fetchReferral() async throws -> ReferralSummary {
        try await sendRequest(method: "GET", path: "/me/referral", jsonBody: nil)
    }

    /// Creates the user's invite code; `customCode` nil keeps the existing code or generates one.
    func createReferralCode(customCode: String?) async throws -> ReferralSummary {
        var requestBody: [String: String] = [:]
        if let customCode { requestBody["code"] = customCode }
        return try await sendRequest(method: "POST", path: "/me/referral/code", jsonBody: requestBody)
    }

    func claimReferral(code: String) async throws -> ReferralSummary {
        try await sendRequest(method: "POST", path: "/me/referral/claim", jsonBody: ["code": code])
    }

    func deleteAccount(reason: AccountDeletionReason) async throws {
        let deletionResponse: AccountDeletionResponse = try await sendRequest(
            method: "POST",
            path: "/me/account/delete",
            jsonBody: ["reason": reason.rawValue]
        )
        guard deletionResponse.ok else { throw BillingWorkerClientError.invalidResponse }
    }

    // MARK: - Transport

    private struct AccountDeletionResponse: Decodable {
        let ok: Bool
    }

    private func sendRequest<ResponseBody: Decodable>(
        method: String,
        path: String,
        jsonBody: [String: String]?
    ) async throws -> ResponseBody {
        guard let requestURL = URL(string: AppBundleConfiguration.workerBaseURL + path) else {
            throw BillingWorkerClientError.invalidResponse
        }
        var workerRequest = URLRequest(url: requestURL)
        workerRequest.httpMethod = method
        workerRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody {
            workerRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            workerRequest.httpBody = try JSONEncoder().encode(jsonBody)
        }
        AppBundleConfiguration.applyWorkerAuthentication(to: &workerRequest)

        let (responseData, urlResponse) = try await billingURLSession.data(for: workerRequest)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw BillingWorkerClientError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if let paymentRequiredResponse = PaymentRequiredResponse.decodeIfPaymentRequired(statusCode: httpResponse.statusCode, responseBody: responseData) {
                throw BillingWorkerClientError.paymentRequired(paymentRequiredResponse)
            }
            // The worker's own `{error}` text; it never contains Stripe or Supabase bodies.
            let workerErrorMessage = (try? BillingJSON.decoder.decode(BillingWorkerErrorResponse.self, from: responseData))?.error ?? ""
            switch httpResponse.statusCode {
            case 401: throw BillingWorkerClientError.signInRequired
            case 503: throw BillingWorkerClientError.notConfigured(message: workerErrorMessage)
            case 409 where path == "/billing/checkout": throw BillingWorkerClientError.alreadySubscribed(message: workerErrorMessage)
            default: throw BillingWorkerClientError.workerError(statusCode: httpResponse.statusCode, message: workerErrorMessage)
            }
        }

        guard let decodedResponse = try? BillingJSON.decoder.decode(ResponseBody.self, from: responseData) else {
            throw BillingWorkerClientError.invalidResponse
        }
        return decodedResponse
    }
}
