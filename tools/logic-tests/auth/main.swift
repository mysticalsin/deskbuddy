// Standalone logic tests for sign-in building blocks (Auth/AuthSession.swift):
// PKCE (RFC 7636 appendix B known answer), callback URL parsing (code, error,
// fragment), the session refresh window, token-response → session, storage
// round trip, unverified JWT `exp`/`sub` decoding, GoTrue URLs, error bodies
// and input validation. Compiled with the sources in sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

/// Builds an unsigned JWT-shaped token with the given payload.
func makeUnsignedJWT(payload: [String: Any]) -> String {
    let headerSegment = Base64URL.encode(try! JSONSerialization.data(withJSONObject: ["alg": "HS256", "typ": "JWT"]))
    let payloadSegment = Base64URL.encode(try! JSONSerialization.data(withJSONObject: payload))
    return "\(headerSegment).\(payloadSegment).c2lnbmF0dXJl"
}

// MARK: - PKCE

print("PKCE")
// RFC 7636 appendix B: these verifier octets give this verifier and challenge.
let rfcVerifierOctets: [UInt8] = [116, 24, 223, 180, 151, 153, 224, 37, 79, 250, 96, 125, 216, 173, 187, 186,
                                  22, 212, 37, 77, 105, 214, 191, 240, 91, 88, 5, 88, 83, 132, 141, 121]
let rfcCodeVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
check(Base64URL.encode(Data(rfcVerifierOctets)) == rfcCodeVerifier, "RFC 7636 B: octets base64url-encode to the verifier")
check(AuthPKCE.codeChallengeS256(forCodeVerifier: rfcCodeVerifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
      "RFC 7636 B: S256 challenge matches the known answer")

let generatedVerifier = AuthPKCE.generateCodeVerifier()
let allowedVerifierCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
check(generatedVerifier.count == 43, "generated verifier is 43 chars (32 bytes)")
check(generatedVerifier.unicodeScalars.allSatisfy { allowedVerifierCharacters.contains($0) }, "generated verifier uses only unreserved chars")
check(generatedVerifier != AuthPKCE.generateCodeVerifier(), "two generated verifiers differ")
check(!AuthPKCE.codeChallengeS256(forCodeVerifier: generatedVerifier).contains("="), "challenge has no padding")

// MARK: - Callback parsing

print("Callback parsing")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback?code=abc-123")!) == .authorizationCode("abc-123"),
      "code in query")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback#code=frag-code")!) == .authorizationCode("frag-code"),
      "code in fragment")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback?error=access_denied&error_description=User%20denied%20access")!)
      == .failure(errorCode: "access_denied", errorDescription: "User denied access"),
      "error + percent-encoded description in query")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback#error=server_error&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired")!)
      == .failure(errorCode: "server_error", errorDescription: "Email link is invalid or has expired"),
      "error in fragment, form-encoded spaces")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback?code=ok#error=access_denied")!)
      == .failure(errorCode: "access_denied", errorDescription: nil),
      "an error anywhere wins over a code")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback?error_description=Something%20broke")!)
      == .failure(errorCode: "unknown_error", errorDescription: "Something broke"),
      "description without error code")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback")!) == .missingCode, "bare callback → missingCode")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://auth-callback?code=")!) == .missingCode, "empty code → missingCode")
check(AuthCallbackURL.parse(URL(string: "DESKBUDDY://Auth-Callback?code=x")!) == .authorizationCode("x"), "scheme/host case-insensitive")
check(AuthCallbackURL.parse(URL(string: "deskbuddy://other?code=x")!) == nil, "other host is not ours")
check(AuthCallbackURL.parse(URL(string: "https://auth-callback?code=x")!) == nil, "other scheme is not ours")

// MARK: - Session refresh window

print("Session refresh window")
let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)
let sessionExpiringIn10Minutes = AuthSession(
    accessToken: "access",
    refreshToken: "refresh",
    expiresAt: referenceNow.addingTimeInterval(600),
    user: AuthUser(id: "user-1", email: "a@example.com")
)
check(!sessionExpiringIn10Minutes.needsRefresh(now: referenceNow), "10 min before expiry: no refresh")
check(!sessionExpiringIn10Minutes.needsRefresh(now: referenceNow.addingTimeInterval(539)), "61 s before expiry: no refresh")
check(sessionExpiringIn10Minutes.needsRefresh(now: referenceNow.addingTimeInterval(540)), "60 s before expiry: refresh")
check(sessionExpiringIn10Minutes.needsRefresh(now: referenceNow.addingTimeInterval(700)), "after expiry: refresh")
check(!sessionExpiringIn10Minutes.isAccessTokenExpired(now: referenceNow.addingTimeInterval(599)), "1 s before expiry: not expired")
check(sessionExpiringIn10Minutes.isAccessTokenExpired(now: referenceNow.addingTimeInterval(600)), "at expiry: expired")
check(sessionExpiringIn10Minutes.refreshDueDate == referenceNow.addingTimeInterval(540), "refresh due 60 s before expiry")

let storedSessionData = try! AuthSession.encodeForStorage(sessionExpiringIn10Minutes)
check((try? AuthSession.decodeFromStorage(storedSessionData)) == sessionExpiringIn10Minutes, "storage round trip")
let storedSessionJSON = String(decoding: storedSessionData, as: UTF8.self)
check(storedSessionJSON.contains("\"expiresAt\":1800000600"), "stored expiry is Unix seconds")

// MARK: - Token response → session

print("Token response → session")
let accessTokenWithClaims = makeUnsignedJWT(payload: ["sub": "jwt-user", "exp": 1_800_003_600, "aud": "authenticated"])
func decodeTokenResponse(_ json: String) -> SupabaseTokenResponse {
    return try! JSONDecoder().decode(SupabaseTokenResponse.self, from: Data(json.utf8))
}

let fullTokenResponse = decodeTokenResponse("""
{"access_token":"\(accessTokenWithClaims)","token_type":"bearer","expires_in":3600,"expires_at":1800003000,"refresh_token":"r1","user":{"id":"u-1","email":"me@example.com","aud":"authenticated"}}
""")
let sessionFromFullResponse = try! AuthSession.fromTokenResponse(fullTokenResponse, now: referenceNow)
check(sessionFromFullResponse.expiresAt == Date(timeIntervalSince1970: 1_800_003_000), "expires_at wins")
check(sessionFromFullResponse.user == AuthUser(id: "u-1", email: "me@example.com"), "user from response")
check(sessionFromFullResponse.refreshToken == "r1", "refresh token kept")

let expiresInOnlyResponse = decodeTokenResponse("""
{"access_token":"\(accessTokenWithClaims)","expires_in":3600,"refresh_token":"r2","user":{"id":"u-2","email":null}}
""")
let sessionFromExpiresIn = try! AuthSession.fromTokenResponse(expiresInOnlyResponse, now: referenceNow, fallbackUser: AuthUser(id: "u-2", email: "kept@example.com"))
check(sessionFromExpiresIn.expiresAt == referenceNow.addingTimeInterval(3600), "now + expires_in when expires_at is missing")
check(sessionFromExpiresIn.user.email == "kept@example.com", "fallback email kept when response user has none")

let jwtOnlyResponse = decodeTokenResponse("""
{"access_token":"\(accessTokenWithClaims)","refresh_token":"r3"}
""")
let sessionFromJWT = try! AuthSession.fromTokenResponse(jwtOnlyResponse, now: referenceNow)
check(sessionFromJWT.expiresAt == Date(timeIntervalSince1970: 1_800_003_600), "JWT exp when the response has no expiry")
check(sessionFromJWT.user == AuthUser(id: "jwt-user", email: nil), "JWT sub when the response has no user")

let opaqueTokenResponse = decodeTokenResponse("""
{"access_token":"not-a-jwt","refresh_token":"r4"}
""")
check((try? AuthSession.fromTokenResponse(opaqueTokenResponse, now: referenceNow)) == nil, "no user anywhere → throws")

// MARK: - JWT decode

print("JWT decode (unverified)")
let decodedClaims = AuthJWTClaims.decodeUnverified(fromJWT: accessTokenWithClaims)
check(decodedClaims?.subject == "jwt-user", "sub decoded")
check(decodedClaims?.expiresAt == Date(timeIntervalSince1970: 1_800_003_600), "exp decoded")
// Payload whose base64url needs padding and uses '-'/'_' characters.
let awkwardPayloadToken = makeUnsignedJWT(payload: ["sub": "?>?>", "exp": 1.5e9])
check(AuthJWTClaims.decodeUnverified(fromJWT: awkwardPayloadToken)?.subject == "?>?>", "base64url payload with -/_ and no padding")
check(AuthJWTClaims.decodeUnverified(fromJWT: awkwardPayloadToken)?.expiresAt == Date(timeIntervalSince1970: 1.5e9), "fractional/float exp")
check(AuthJWTClaims.decodeUnverified(fromJWT: makeUnsignedJWT(payload: ["sub": "x"]))?.expiresAt == nil, "missing exp → nil")
check(AuthJWTClaims.decodeUnverified(fromJWT: "only.two") == nil, "two segments → nil")
check(AuthJWTClaims.decodeUnverified(fromJWT: "a.!!!.c") == nil, "garbage payload → nil")

// MARK: - GoTrue URLs

print("GoTrue URLs")
let projectURL = URL(string: "https://abcd.supabase.co")!
let authorizeURL = SupabaseAuthEndpoints.authorizeURL(projectURL: projectURL, provider: "github",
                                                     redirectTo: AuthCallbackURL.redirectURLString, codeChallenge: "E9M-_x")!
let authorizeComponents = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
check(authorizeComponents.path == "/auth/v1/authorize", "authorize path")
check(authorizeComponents.queryItems?.first(where: { $0.name == "provider" })?.value == "github", "provider")
check(authorizeComponents.queryItems?.first(where: { $0.name == "redirect_to" })?.value == "deskbuddy://auth-callback", "redirect_to")
check(authorizeComponents.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value == "s256", "challenge method s256")
check(authorizeURL.absoluteString.contains("redirect_to=deskbuddy://auth-callback") || authorizeURL.absoluteString.contains("redirect_to=deskbuddy%3A%2F%2Fauth-callback"),
      "redirect_to survives encoding")
check(SupabaseAuthEndpoints.endpointURL(projectURL: projectURL, path: "token", queryItems: [URLQueryItem(name: "grant_type", value: "pkce")])?.absoluteString
      == "https://abcd.supabase.co/auth/v1/token?grant_type=pkce", "token endpoint")

// MARK: - Error bodies

print("GoTrue error bodies")
check(SupabaseAuthErrorMessage.readableMessage(fromResponseBody: Data(#"{"code":403,"error_code":"otp_expired","msg":"Token has expired or is invalid"}"#.utf8), statusCode: 403)
      == "Token has expired or is invalid", "msg shape")
check(SupabaseAuthErrorMessage.readableMessage(fromResponseBody: Data(#"{"error":"invalid_grant","error_description":"Invalid Refresh Token"}"#.utf8), statusCode: 400)
      == "Invalid Refresh Token", "error_description shape")
check(SupabaseAuthErrorMessage.readableMessage(fromResponseBody: Data(), statusCode: 502) == "HTTP 502", "empty body → status")

// MARK: - Input validation

print("Input validation")
check(AuthInputValidation.isPlausibleEmailAddress(" me@example.com "), "email with spaces around")
check(!AuthInputValidation.isPlausibleEmailAddress("me@example"), "email without a dot in the domain")
check(!AuthInputValidation.isPlausibleEmailAddress("@example.com"), "email without a local part")
check(!AuthInputValidation.isPlausibleEmailAddress("me@@example.com"), "email with two @")
check(AuthInputValidation.isPlausibleEmailCode("123456"), "6-digit code")
check(!AuthInputValidation.isPlausibleEmailCode("12345"), "5-digit code")
check(!AuthInputValidation.isPlausibleEmailCode("12345a"), "non-digit code")
check(!AuthInputValidation.isPlausibleEmailCode("١٢٣٤٥٦"), "non-ASCII digits rejected")

print("")
print("auth: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
