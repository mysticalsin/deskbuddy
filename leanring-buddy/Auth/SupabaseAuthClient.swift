//
//  SupabaseAuthClient.swift
//  leanring-buddy
//
//  Minimal Supabase Auth (GoTrue) REST client over URLSession. No SDK: the
//  app only needs email OTP, PKCE code exchange, refresh, user and logout.
//  Every request carries the project's anon key in the `apikey` header.
//

import Foundation

/// Errors surfaced by sign-in. `errorDescription` is shown inline in the UI.
nonisolated enum AuthError: LocalizedError, Equatable {
    case notConfigured(reason: String)
    case invalidEmailAddress
    case invalidEmailCode
    case server(statusCode: Int, message: String)
    case network(message: String)
    case invalidResponse
    case callbackFailed(message: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured(let reason):
            return reason
        case .invalidEmailAddress:
            return "Enter a valid email address."
        case .invalidEmailCode:
            return "Enter the 6-digit code from the email."
        case .server(let statusCode, let message):
            if statusCode == 429 {
                return "Too many attempts. Wait a minute, then try again."
            }
            return message
        case .network(let message):
            return "Couldn't reach the sign-in server. \(message)"
        case .invalidResponse:
            return "The sign-in server sent an unexpected response."
        case .callbackFailed(let message):
            return message
        case .cancelled:
            return "Sign-in was cancelled."
        }
    }
}

nonisolated struct SupabaseAuthClient: Sendable {
    let projectURL: URL
    let anonKey: String
    let urlSession: URLSession

    // MARK: Email OTP

    /// `POST /auth/v1/otp`. Sends the email with a 6-digit code (and a magic
    /// link). The PKCE challenge makes the link come back to
    /// `deskbuddy://auth-callback?code=…` instead of carrying tokens.
    func sendEmailOTP(emailAddress: String, codeChallenge: String, redirectTo: String) async throws {
        let requestBody: [String: Any] = [
            "email": emailAddress,
            "create_user": true,
            "code_challenge": codeChallenge,
            "code_challenge_method": "s256",
        ]
        let otpRequest = try makeJSONRequest(
            path: "otp",
            queryItems: [URLQueryItem(name: "redirect_to", value: redirectTo)],
            jsonBody: requestBody
        )
        _ = try await performRequest(otpRequest)
    }

    /// `POST /auth/v1/verify` with the code the user typed.
    func verifyEmailOTP(emailAddress: String, emailCode: String) async throws -> SupabaseTokenResponse {
        let verifyRequest = try makeJSONRequest(
            path: "verify",
            jsonBody: ["email": emailAddress, "token": emailCode, "type": "email"]
        )
        return try decode(SupabaseTokenResponse.self, from: try await performRequest(verifyRequest))
    }

    // MARK: Tokens

    /// `POST /auth/v1/token?grant_type=pkce` (OAuth or magic-link callback code).
    func exchangeAuthorizationCode(authorizationCode: String, codeVerifier: String) async throws -> SupabaseTokenResponse {
        let exchangeRequest = try makeJSONRequest(
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "pkce")],
            jsonBody: ["auth_code": authorizationCode, "code_verifier": codeVerifier]
        )
        return try decode(SupabaseTokenResponse.self, from: try await performRequest(exchangeRequest))
    }

    /// `POST /auth/v1/token?grant_type=refresh_token`. Supabase rotates the
    /// refresh token, so the returned one replaces the stored one.
    func refreshSession(refreshToken: String) async throws -> SupabaseTokenResponse {
        let refreshRequest = try makeJSONRequest(
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "refresh_token")],
            jsonBody: ["refresh_token": refreshToken]
        )
        return try decode(SupabaseTokenResponse.self, from: try await performRequest(refreshRequest))
    }

    // MARK: User

    /// `GET /auth/v1/user`.
    func fetchUser(accessToken: String) async throws -> SupabaseUserResponse {
        guard let userURL = SupabaseAuthEndpoints.endpointURL(projectURL: projectURL, path: "user") else {
            throw AuthError.invalidResponse
        }
        var userRequest = URLRequest(url: userURL)
        userRequest.httpMethod = "GET"
        userRequest.timeoutInterval = 15
        userRequest.setValue(anonKey, forHTTPHeaderField: "apikey")
        userRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try decode(SupabaseUserResponse.self, from: try await performRequest(userRequest))
    }

    /// `POST /auth/v1/logout?scope=local`: revokes this device's refresh token.
    func signOut(accessToken: String) async throws {
        var logoutRequest = try makeJSONRequest(
            path: "logout",
            queryItems: [URLQueryItem(name: "scope", value: "local")],
            jsonBody: [:]
        )
        logoutRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        logoutRequest.timeoutInterval = 5
        _ = try await performRequest(logoutRequest)
    }

    // MARK: Plumbing

    private func makeJSONRequest(path: String, queryItems: [URLQueryItem] = [], jsonBody: [String: Any]) throws -> URLRequest {
        guard let endpointURL = SupabaseAuthEndpoints.endpointURL(projectURL: projectURL, path: path, queryItems: queryItems) else {
            throw AuthError.invalidResponse
        }
        var jsonRequest = URLRequest(url: endpointURL)
        jsonRequest.httpMethod = "POST"
        jsonRequest.timeoutInterval = 20
        jsonRequest.setValue(anonKey, forHTTPHeaderField: "apikey")
        jsonRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        jsonRequest.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        return jsonRequest
    }

    private func performRequest(_ request: URLRequest) async throws -> Data {
        let responseData: Data
        let urlResponse: URLResponse
        do {
            (responseData, urlResponse) = try await urlSession.data(for: request)
        } catch {
            throw AuthError.network(message: error.localizedDescription)
        }
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw AuthError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw AuthError.server(
                statusCode: httpResponse.statusCode,
                message: SupabaseAuthErrorMessage.readableMessage(fromResponseBody: responseData, statusCode: httpResponse.statusCode)
            )
        }
        return responseData
    }

    private func decode<DecodedResponse: Decodable>(_ responseType: DecodedResponse.Type, from responseData: Data) throws -> DecodedResponse {
        do {
            return try JSONDecoder().decode(responseType, from: responseData)
        } catch {
            throw AuthError.invalidResponse
        }
    }
}
