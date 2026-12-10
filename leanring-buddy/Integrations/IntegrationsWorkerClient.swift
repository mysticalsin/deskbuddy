//
//  IntegrationsWorkerClient.swift
//  leanring-buddy
//
//  URLSession client for the worker's integrations routes (contract §5.1):
//  `GET /agent/integrations`, `POST /agent/integrations/connect`,
//  `POST /agent/integrations/disconnect` and `POST /agent/composio/session`.
//  Every request carries the worker auth headers, so the worker scopes the
//  Composio data to the signed-in user (or the shared local user).
//

import Foundation

enum IntegrationsWorkerClientError: LocalizedError, Equatable {
    /// 503: the worker has no COMPOSIO_API_KEY.
    case integrationsNotConfigured
    case workerError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .integrationsNotConfigured:
            return "Integrations aren't set up on the Deskbuddy worker yet."
        case .workerError(let statusCode, let message):
            return message.isEmpty ? "The Deskbuddy worker returned \(statusCode)." : message
        case .invalidResponse:
            return "The Deskbuddy worker sent an unexpected response."
        }
    }
}

final class IntegrationsWorkerClient {
    private let integrationsURLSession: URLSession = {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 30
        sessionConfiguration.timeoutIntervalForResource = 60
        sessionConfiguration.waitsForConnectivity = false
        return URLSession(configuration: sessionConfiguration)
    }()

    func fetchIntegrations() async throws -> [IntegrationSummary] {
        let listResponse: IntegrationsListResponse = try await sendRequest(method: "GET", path: "/agent/integrations", jsonBody: nil)
        return listResponse.integrations
    }

    /// The URL the user opens in a browser to finish OAuth for `toolkit`.
    func startConnection(toolkit: String) async throws -> URL {
        let connectResponse: IntegrationsConnectResponse = try await sendRequest(
            method: "POST",
            path: "/agent/integrations/connect",
            jsonBody: ["toolkit": toolkit]
        )
        guard let redirectURL = URL(string: connectResponse.redirectUrl),
              redirectURL.scheme?.lowercased() == "https" else {
            throw IntegrationsWorkerClientError.invalidResponse
        }
        return redirectURL
    }

    func disconnect(accountID: String) async throws {
        let disconnectResponse: IntegrationsDisconnectResponse = try await sendRequest(
            method: "POST",
            path: "/agent/integrations/disconnect",
            jsonBody: ["accountId": accountID]
        )
        guard disconnectResponse.ok else { throw IntegrationsWorkerClientError.invalidResponse }
    }

    func createComposioSession() async throws -> ComposioMCPSessionResponse {
        try await sendRequest(method: "POST", path: "/agent/composio/session", jsonBody: [String: String]())
    }

    /// The headers `applyWorkerAuthentication` adds right now, for clients
    /// (the harness) that call the worker on the app's behalf.
    static func currentWorkerAuthenticationHeaders() -> [String: String] {
        guard let workerBaseURL = URL(string: AppBundleConfiguration.workerBaseURL) else { return [:] }
        var authenticationProbeRequest = URLRequest(url: workerBaseURL)
        AppBundleConfiguration.applyWorkerAuthentication(to: &authenticationProbeRequest)
        return authenticationProbeRequest.allHTTPHeaderFields ?? [:]
    }

    // MARK: - Transport

    private func sendRequest<ResponseBody: Decodable>(
        method: String,
        path: String,
        jsonBody: [String: String]?
    ) async throws -> ResponseBody {
        guard let requestURL = URL(string: AppBundleConfiguration.workerBaseURL + path) else {
            throw IntegrationsWorkerClientError.invalidResponse
        }
        var workerRequest = URLRequest(url: requestURL)
        workerRequest.httpMethod = method
        workerRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody {
            workerRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            workerRequest.httpBody = try JSONEncoder().encode(jsonBody)
        }
        AppBundleConfiguration.applyWorkerAuthentication(to: &workerRequest)

        let (responseData, urlResponse) = try await integrationsURLSession.data(for: workerRequest)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw IntegrationsWorkerClientError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 503 {
                throw IntegrationsWorkerClientError.integrationsNotConfigured
            }
            // The worker's own `{error}` text; it never contains upstream bodies.
            let workerErrorMessage = (try? JSONDecoder().decode(IntegrationsWorkerErrorResponse.self, from: responseData))?.error ?? ""
            throw IntegrationsWorkerClientError.workerError(statusCode: httpResponse.statusCode, message: workerErrorMessage)
        }

        guard let decodedResponse = try? JSONDecoder().decode(ResponseBody.self, from: responseData) else {
            throw IntegrationsWorkerClientError.invalidResponse
        }
        return decodedResponse
    }
}
