//
//  AuthSession.swift
//  leanring-buddy
//
//  Pure (Foundation + CryptoKit only) building blocks for Supabase sign-in:
//  the stored session, PKCE verifier/challenge, OAuth/magic-link callback
//  parsing, GoTrue URL building and an unverified JWT payload reader. No
//  networking or UI here so tools/logic-tests/auth can compile this file on
//  its own.
//
//  Every type is explicitly `nonisolated` because the app target defaults to
//  MainActor isolation, while sessions are also encoded/decoded off the main
//  actor (Keychain reads, URLSession completions).
//

import CryptoKit
import Foundation

// MARK: - Session

/// The signed-in Supabase user, as much of it as the app needs.
nonisolated struct AuthUser: Codable, Equatable, Sendable {
    let id: String
    let email: String?
}

/// A Supabase session as persisted in the Keychain (account `supabase.session`).
nonisolated struct AuthSession: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    /// When the access token stops being accepted.
    let expiresAt: Date
    let user: AuthUser

    /// Refresh this long before the access token expires, so a token handed
    /// to the worker cannot expire in flight or under modest clock skew.
    static let refreshSkewSeconds: TimeInterval = 60

    /// True once the access token is within `refreshSkewSeconds` of expiry.
    func needsRefresh(now: Date) -> Bool {
        return now.addingTimeInterval(Self.refreshSkewSeconds) >= expiresAt
    }

    /// True once the access token is past its expiry (no skew).
    func isAccessTokenExpired(now: Date) -> Bool {
        return now >= expiresAt
    }

    /// When a background refresh should run: `refreshSkewSeconds` before expiry.
    var refreshDueDate: Date {
        return expiresAt.addingTimeInterval(-Self.refreshSkewSeconds)
    }

    // MARK: Storage encoding

    /// Dates as Unix seconds so the stored JSON is readable and stable.
    static func encodeForStorage(_ session: AuthSession) throws -> Data {
        let storageEncoder = JSONEncoder()
        storageEncoder.dateEncodingStrategy = .secondsSince1970
        return try storageEncoder.encode(session)
    }

    static func decodeFromStorage(_ storedSessionData: Data) throws -> AuthSession {
        let storageDecoder = JSONDecoder()
        storageDecoder.dateDecodingStrategy = .secondsSince1970
        return try storageDecoder.decode(AuthSession.self, from: storedSessionData)
    }
}

// MARK: - GoTrue token response

/// Body of a successful GoTrue `/token` or `/verify` response.
nonisolated struct SupabaseTokenResponse: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Double?
    let expiresAt: Double?
    let user: SupabaseUserResponse?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case expiresAt = "expires_at"
        case user
    }
}

/// Body of GoTrue `GET /user` (and the `user` object inside token responses).
nonisolated struct SupabaseUserResponse: Decodable, Sendable {
    let id: String
    let email: String?
}

nonisolated enum AuthSessionBuildError: Error, Equatable {
    case missingUserIdentity
}

extension AuthSession {
    /// Builds a session from a GoTrue token response. Expiry comes from
    /// `expires_at`, else `now + expires_in`, else the JWT `exp` claim, else a
    /// conservative one minute so the app refreshes almost immediately. The
    /// user comes from the response, else the JWT `sub` claim.
    /// `fallbackUser` keeps the known email when a refresh omits the user.
    static func fromTokenResponse(
        _ tokenResponse: SupabaseTokenResponse,
        now: Date,
        fallbackUser: AuthUser? = nil
    ) throws -> AuthSession {
        let accessTokenClaims = AuthJWTClaims.decodeUnverified(fromJWT: tokenResponse.accessToken)

        let resolvedExpiryDate: Date
        if let expiresAtUnixSeconds = tokenResponse.expiresAt {
            resolvedExpiryDate = Date(timeIntervalSince1970: expiresAtUnixSeconds)
        } else if let expiresInSeconds = tokenResponse.expiresIn {
            resolvedExpiryDate = now.addingTimeInterval(expiresInSeconds)
        } else if let claimedExpiryDate = accessTokenClaims?.expiresAt {
            resolvedExpiryDate = claimedExpiryDate
        } else {
            resolvedExpiryDate = now.addingTimeInterval(60)
        }

        let resolvedUser: AuthUser
        if let responseUser = tokenResponse.user {
            resolvedUser = AuthUser(id: responseUser.id, email: responseUser.email ?? fallbackUser?.email)
        } else if let fallbackUser {
            resolvedUser = fallbackUser
        } else if let subjectFromToken = accessTokenClaims?.subject {
            resolvedUser = AuthUser(id: subjectFromToken, email: nil)
        } else {
            throw AuthSessionBuildError.missingUserIdentity
        }

        return AuthSession(
            accessToken: tokenResponse.accessToken,
            refreshToken: tokenResponse.refreshToken,
            expiresAt: resolvedExpiryDate,
            user: resolvedUser
        )
    }
}

// MARK: - Base64URL

nonisolated enum Base64URL {
    /// RFC 4648 §5 base64url without padding.
    static func encode(_ data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes base64url with or without padding.
    static func decode(_ base64URLString: String) -> Data? {
        var standardBase64String = base64URLString
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddingLength = (4 - standardBase64String.count % 4) % 4
        standardBase64String += String(repeating: "=", count: paddingLength)
        return Data(base64Encoded: standardBase64String)
    }
}

// MARK: - PKCE (RFC 7636)

nonisolated enum AuthPKCE {
    /// A fresh high-entropy code verifier: 32 random bytes, base64url, 43 chars.
    /// `SystemRandomNumberGenerator` is cryptographically secure on Apple platforms.
    static func generateCodeVerifier() -> String {
        var systemRandomNumberGenerator = SystemRandomNumberGenerator()
        let randomVerifierBytes = (0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &systemRandomNumberGenerator) }
        return Base64URL.encode(Data(randomVerifierBytes))
    }

    /// S256 challenge: base64url(SHA-256(ASCII(verifier))).
    static func codeChallengeS256(forCodeVerifier codeVerifier: String) -> String {
        let verifierDigest = SHA256.hash(data: Data(codeVerifier.utf8))
        return Base64URL.encode(Data(verifierDigest))
    }
}

// MARK: - Callback URL

/// What a `deskbuddy://auth-callback…` URL carried.
nonisolated enum AuthCallbackResult: Equatable, Sendable {
    /// PKCE authorization code to exchange with the stored verifier.
    case authorizationCode(String)
    /// The provider or Supabase reported an error.
    case failure(errorCode: String, errorDescription: String?)
    /// Our callback URL, but with neither a code nor an error.
    case missingCode
}

nonisolated enum AuthCallbackURL {
    static let scheme = "deskbuddy"
    static let host = "auth-callback"
    static let redirectURLString = "deskbuddy://auth-callback"

    /// True for `deskbuddy://auth-callback` (any query/fragment).
    static func isAuthCallback(_ url: URL) -> Bool {
        return url.scheme?.lowercased() == scheme && url.host?.lowercased() == host
    }

    /// Parses an auth callback. Returns nil when the URL is not our callback.
    /// Supabase puts `code` in the query for PKCE, but errors can arrive in
    /// either the query or the fragment (implicit-flow style), so both are
    /// read; the query wins when a key appears in both.
    static func parse(_ url: URL) -> AuthCallbackResult? {
        guard isAuthCallback(url) else { return nil }

        var callbackParameters: [String: String] = [:]
        let urlComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let fragment = urlComponents?.fragment {
            for (parameterName, parameterValue) in parseFormEncodedParameters(fragment) {
                callbackParameters[parameterName] = parameterValue
            }
        }
        for queryItem in urlComponents?.queryItems ?? [] {
            if let queryValue = queryItem.value {
                callbackParameters[queryItem.name] = queryValue
            }
        }

        if let errorCode = nonEmpty(callbackParameters["error"]) ?? nonEmpty(callbackParameters["error_code"]) {
            return .failure(errorCode: errorCode, errorDescription: nonEmpty(callbackParameters["error_description"]))
        }
        if let errorDescription = nonEmpty(callbackParameters["error_description"]) {
            return .failure(errorCode: "unknown_error", errorDescription: errorDescription)
        }
        if let authorizationCode = nonEmpty(callbackParameters["code"]) {
            return .authorizationCode(authorizationCode)
        }
        return .missingCode
    }

    /// Parses `a=1&b=two+words` (form encoding: `+` is a space).
    private static func parseFormEncodedParameters(_ formEncodedString: String) -> [(String, String)] {
        return formEncodedString.split(separator: "&").compactMap { parameterPair in
            let keyAndValue = parameterPair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = keyAndValue.first else { return nil }
            let rawValue = keyAndValue.count > 1 ? String(keyAndValue[1]) : ""
            let decodedKey = String(rawKey).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(rawKey)
            let decodedValue = rawValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawValue
            return (decodedKey, decodedValue)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - GoTrue URLs

nonisolated enum SupabaseAuthEndpoints {
    /// `{projectURL}/auth/v1/authorize?provider=…&redirect_to=…&code_challenge=…&code_challenge_method=s256`
    static func authorizeURL(projectURL: URL, provider: String, redirectTo: String, codeChallenge: String) -> URL? {
        guard var authorizeComponents = URLComponents(
            url: projectURL.appendingPathComponent("auth/v1/authorize"),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        authorizeComponents.queryItems = [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "redirect_to", value: redirectTo),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "s256"),
        ]
        return authorizeComponents.url
    }

    /// `{projectURL}/auth/v1/{path}` plus optional query items.
    static func endpointURL(projectURL: URL, path: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard var endpointComponents = URLComponents(
            url: projectURL.appendingPathComponent("auth/v1/\(path)"),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        if !queryItems.isEmpty {
            endpointComponents.queryItems = queryItems
        }
        return endpointComponents.url
    }
}

// MARK: - JWT (unverified)

/// The two access-token claims the app reads. The signature is NOT verified:
/// the worker verifies tokens; the app only needs `exp` for scheduling and
/// `sub` as a fallback user id.
nonisolated struct AuthJWTClaims: Equatable, Sendable {
    let subject: String?
    let expiresAt: Date?

    static func decodeUnverified(fromJWT jsonWebToken: String) -> AuthJWTClaims? {
        let tokenSegments = jsonWebToken.split(separator: ".", omittingEmptySubsequences: false)
        guard tokenSegments.count == 3,
              let payloadData = Base64URL.decode(String(tokenSegments[1])),
              let payloadObject = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }
        let subject = payloadObject["sub"] as? String
        var expiresAt: Date?
        if let expiryUnixSeconds = payloadObject["exp"] as? NSNumber {
            expiresAt = Date(timeIntervalSince1970: expiryUnixSeconds.doubleValue)
        }
        return AuthJWTClaims(subject: subject, expiresAt: expiresAt)
    }
}

// MARK: - GoTrue error bodies

nonisolated enum SupabaseAuthErrorMessage {
    /// GoTrue error bodies come in a few shapes depending on version and
    /// route: `{msg}`, `{error_description}`, `{message}` or `{error}`. Returns
    /// the most human-readable one, else a trimmed raw body, else the status.
    static func readableMessage(fromResponseBody responseBody: Data, statusCode: Int) -> String {
        if let errorObject = try? JSONSerialization.jsonObject(with: responseBody) as? [String: Any] {
            for messageKey in ["msg", "error_description", "message", "error"] {
                if let message = errorObject[messageKey] as? String, !message.isEmpty {
                    return message
                }
            }
        }
        let rawBody = String(decoding: responseBody, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return rawBody.isEmpty ? "HTTP \(statusCode)" : String(rawBody.prefix(200))
    }
}

// MARK: - Input validation

nonisolated enum AuthInputValidation {
    /// Loose shape check (something@something.tld); the server is the authority.
    static func isPlausibleEmailAddress(_ emailAddress: String) -> Bool {
        let trimmedEmailAddress = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmailAddress.contains(" "),
              let atSignIndex = trimmedEmailAddress.firstIndex(of: "@") else { return false }
        let localPart = trimmedEmailAddress[..<atSignIndex]
        let domainPart = trimmedEmailAddress[trimmedEmailAddress.index(after: atSignIndex)...]
        return !localPart.isEmpty
            && domainPart.contains(".")
            && !domainPart.hasPrefix(".")
            && !domainPart.hasSuffix(".")
            && !domainPart.contains("@")
    }

    /// Supabase email OTPs are 6 digits by default; projects can configure up to 10.
    static func isPlausibleEmailCode(_ emailCode: String) -> Bool {
        let trimmedEmailCode = emailCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return (6...10).contains(trimmedEmailCode.count) && trimmedEmailCode.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
