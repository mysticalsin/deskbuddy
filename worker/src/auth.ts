/**
 * Request authorization for the Deskbuddy worker.
 *
 * A request is allowed when either:
 *   (a) `X-App-Token` matches the APP_TOKEN secret (constant-time compare), or
 *   (b) `Authorization: Bearer <jwt>` is a valid Supabase access token:
 *       - HS256 signed with SUPABASE_JWT_SECRET (legacy project secret), or
 *       - ES256 / RS256 signed by a key from SUPABASE_JWKS_URL
 *         (`https://<ref>.supabase.co/auth/v1/.well-known/jwks.json`),
 *       with `exp` in the future, `aud` = "authenticated" and, when
 *       SUPABASE_URL is set, `iss` = `${SUPABASE_URL}/auth/v1`.
 *
 * With neither APP_TOKEN nor any Supabase verification config, every request
 * is refused with 500 so a misconfigured deploy is never an open proxy.
 */

export interface AuthEnv {
  APP_TOKEN?: string;
  /** Legacy Supabase JWT secret (Project Settings → API → JWT secret) for HS256 tokens. */
  SUPABASE_JWT_SECRET?: string;
  /** JWKS endpoint for asymmetric (ES256/RS256) Supabase signing keys. */
  SUPABASE_JWKS_URL?: string;
  /** Project URL, e.g. https://abcd.supabase.co. When set, `iss` must match. */
  SUPABASE_URL?: string;
}

export interface SupabaseAccessTokenClaims {
  sub: string;
  exp: number;
  aud: string | string[];
  iss?: string;
  email?: string;
  role?: string;
  [claimName: string]: unknown;
}

const SUPABASE_AUTHENTICATED_AUDIENCE = "authenticated";
const JWKS_CACHE_TTL_MILLISECONDS = 10 * 60 * 1000;
/** An unknown `kid` refetches the JWKS (key rotation), but at most this often. */
const JWKS_UNKNOWN_KID_REFETCH_MILLISECONDS = 30 * 1000;

/** Compares two strings in time independent of where they first differ. */
export function constantTimeEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const leftBytes = encoder.encode(left);
  const rightBytes = encoder.encode(right);
  let difference = leftBytes.length ^ rightBytes.length;
  const longestLength = Math.max(leftBytes.length, rightBytes.length);
  for (let index = 0; index < longestLength; index++) {
    difference |= (leftBytes[index] ?? 0) ^ (rightBytes[index] ?? 0);
  }
  return difference === 0;
}

function jsonError(message: string, status: number): Response {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: { "content-type": "application/json" },
  });
}

/**
 * Returns null when the request may proceed, else the error response to send
 * (500 when the worker has no auth configured, 401 otherwise).
 */
export async function authorizeRequest(request: Request, env: AuthEnv): Promise<Response | null> {
  const isAppTokenConfigured = Boolean(env.APP_TOKEN);
  const isSupabaseVerificationConfigured = Boolean(env.SUPABASE_JWT_SECRET) || Boolean(env.SUPABASE_JWKS_URL);

  if (!isAppTokenConfigured && !isSupabaseVerificationConfigured) {
    console.error("Neither APP_TOKEN nor Supabase JWT verification is configured; refusing all requests");
    return jsonError("Worker is not configured: set APP_TOKEN or SUPABASE_JWT_SECRET / SUPABASE_JWKS_URL", 500);
  }

  if (isAppTokenConfigured) {
    const providedAppToken = request.headers.get("x-app-token") ?? "";
    if (providedAppToken && constantTimeEqual(providedAppToken, env.APP_TOKEN as string)) {
      return null;
    }
  }

  if (isSupabaseVerificationConfigured) {
    const bearerToken = readBearerToken(request);
    if (bearerToken && (await verifySupabaseAccessToken(bearerToken, env))) {
      return null;
    }
  }

  return jsonError("Unauthorized", 401);
}

function readBearerToken(request: Request): string | null {
  const authorizationHeader = request.headers.get("authorization") ?? "";
  const bearerMatch = /^Bearer\s+(\S+)$/i.exec(authorizationHeader.trim());
  return bearerMatch ? bearerMatch[1] : null;
}

// ── JWT verification ──────────────────────────────────────────────────────

/**
 * Verifies a Supabase access token's signature and claims. Returns the claims
 * when valid, else null. Never throws.
 */
export async function verifySupabaseAccessToken(
  accessToken: string,
  env: AuthEnv,
  nowUnixSeconds: number = Date.now() / 1000
): Promise<SupabaseAccessTokenClaims | null> {
  try {
    const tokenSegments = accessToken.split(".");
    if (tokenSegments.length !== 3) return null;
    const [encodedHeader, encodedPayload, encodedSignature] = tokenSegments;

    const header = JSON.parse(base64UrlToString(encodedHeader)) as { alg?: unknown; kid?: unknown };
    const claims = JSON.parse(base64UrlToString(encodedPayload)) as SupabaseAccessTokenClaims;
    const signatureBytes = base64UrlToBytes(encodedSignature);
    const signingInputBytes = new TextEncoder().encode(`${encodedHeader}.${encodedPayload}`);

    const isSignatureValid = await verifyJWTSignature(
      typeof header.alg === "string" ? header.alg : "",
      typeof header.kid === "string" ? header.kid : undefined,
      signingInputBytes,
      signatureBytes,
      env
    );
    if (!isSignatureValid) return null;

    return areClaimsValid(claims, env, nowUnixSeconds) ? claims : null;
  } catch {
    return null;
  }
}

function areClaimsValid(claims: SupabaseAccessTokenClaims, env: AuthEnv, nowUnixSeconds: number): boolean {
  if (!claims || typeof claims !== "object") return false;
  if (typeof claims.exp !== "number" || claims.exp <= nowUnixSeconds) return false;
  if (typeof claims.sub !== "string" || claims.sub === "") return false;

  const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
  if (!audiences.includes(SUPABASE_AUTHENTICATED_AUDIENCE)) return false;

  if (env.SUPABASE_URL) {
    const expectedIssuer = `${env.SUPABASE_URL.replace(/\/+$/, "")}/auth/v1`;
    if (claims.iss !== expectedIssuer) return false;
  }
  return true;
}

async function verifyJWTSignature(
  algorithm: string,
  keyId: string | undefined,
  signingInputBytes: Uint8Array,
  signatureBytes: Uint8Array,
  env: AuthEnv
): Promise<boolean> {
  if (algorithm === "HS256") {
    if (!env.SUPABASE_JWT_SECRET) return false;
    const hmacKey = await importHMACVerificationKey(env.SUPABASE_JWT_SECRET);
    return crypto.subtle.verify("HMAC", hmacKey, signatureBytes, signingInputBytes);
  }

  if (algorithm === "ES256" || algorithm === "RS256") {
    if (!env.SUPABASE_JWKS_URL) return false;
    const signingJWK = await findSigningJWK(env.SUPABASE_JWKS_URL, keyId, algorithm);
    if (!signingJWK) return false;

    if (algorithm === "ES256") {
      if (signingJWK.kty !== "EC" || signingJWK.crv !== "P-256") return false;
      const ecdsaKey = await crypto.subtle.importKey(
        "jwk",
        { kty: "EC", crv: "P-256", x: signingJWK.x, y: signingJWK.y },
        { name: "ECDSA", namedCurve: "P-256" },
        false,
        ["verify"]
      );
      // JWS ES256 signatures are raw r||s (64 bytes), the format WebCrypto expects.
      return crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, ecdsaKey, signatureBytes, signingInputBytes);
    }

    if (signingJWK.kty !== "RSA") return false;
    const rsaKey = await crypto.subtle.importKey(
      "jwk",
      { kty: "RSA", n: signingJWK.n, e: signingJWK.e },
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"]
    );
    return crypto.subtle.verify("RSASSA-PKCS1-v1_5", rsaKey, signatureBytes, signingInputBytes);
  }

  // "none" and every other algorithm are refused.
  return false;
}

let cachedHMACVerificationKey: { secret: string; key: CryptoKey } | null = null;

async function importHMACVerificationKey(jwtSecret: string): Promise<CryptoKey> {
  if (cachedHMACVerificationKey?.secret === jwtSecret) {
    return cachedHMACVerificationKey.key;
  }
  // Supabase signs with the secret string's UTF-8 bytes (not base64-decoded).
  const hmacKey = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(jwtSecret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"]
  );
  cachedHMACVerificationKey = { secret: jwtSecret, key: hmacKey };
  return hmacKey;
}

// ── JWKS cache ────────────────────────────────────────────────────────────

interface SigningJWK {
  kty?: string;
  kid?: string;
  alg?: string;
  use?: string;
  crv?: string;
  x?: string;
  y?: string;
  n?: string;
  e?: string;
}

let jwksCache: { jwksURL: string; keys: SigningJWK[]; fetchedAtMilliseconds: number } | null = null;

/** Clears the in-memory JWKS and HMAC key caches (tests only). */
export function resetAuthCachesForTests(): void {
  jwksCache = null;
  cachedHMACVerificationKey = null;
}

async function findSigningJWK(jwksURL: string, keyId: string | undefined, algorithm: string): Promise<SigningJWK | null> {
  const nowMilliseconds = Date.now();
  const isCacheFresh =
    jwksCache !== null &&
    jwksCache.jwksURL === jwksURL &&
    nowMilliseconds - jwksCache.fetchedAtMilliseconds < JWKS_CACHE_TTL_MILLISECONDS;

  if (!isCacheFresh) {
    await refreshJWKSCache(jwksURL);
  }

  let matchingJWK = pickJWK(jwksCache?.keys ?? [], keyId, algorithm);
  // A key we haven't seen may mean the project rotated keys: refetch, rate-limited.
  if (
    !matchingJWK &&
    jwksCache !== null &&
    nowMilliseconds - jwksCache.fetchedAtMilliseconds >= JWKS_UNKNOWN_KID_REFETCH_MILLISECONDS
  ) {
    await refreshJWKSCache(jwksURL);
    matchingJWK = pickJWK(jwksCache?.keys ?? [], keyId, algorithm);
  }
  return matchingJWK;
}

async function refreshJWKSCache(jwksURL: string): Promise<void> {
  try {
    const jwksResponse = await fetch(jwksURL, { headers: { accept: "application/json" } });
    if (!jwksResponse.ok) {
      console.error(`[auth] JWKS fetch failed with ${jwksResponse.status}`);
      return;
    }
    const jwksBody = (await jwksResponse.json()) as { keys?: unknown };
    const fetchedKeys = Array.isArray(jwksBody?.keys) ? (jwksBody.keys as SigningJWK[]) : [];
    jwksCache = { jwksURL, keys: fetchedKeys, fetchedAtMilliseconds: Date.now() };
  } catch (error) {
    console.error("[auth] JWKS fetch failed:", error);
  }
}

function pickJWK(keys: SigningJWK[], keyId: string | undefined, algorithm: string): SigningJWK | null {
  const expectedKeyType = algorithm === "ES256" ? "EC" : "RSA";
  const candidateKeys = keys.filter(
    (candidateKey) =>
      candidateKey.kty === expectedKeyType &&
      (candidateKey.use === undefined || candidateKey.use === "sig") &&
      (candidateKey.alg === undefined || candidateKey.alg === algorithm)
  );
  if (keyId !== undefined) {
    return candidateKeys.find((candidateKey) => candidateKey.kid === keyId) ?? null;
  }
  // Without a kid only an unambiguous single key is acceptable.
  return candidateKeys.length === 1 ? candidateKeys[0] : null;
}

// ── base64url ─────────────────────────────────────────────────────────────

function base64UrlToBytes(base64UrlString: string): Uint8Array {
  const standardBase64 = base64UrlString.replace(/-/g, "+").replace(/_/g, "/");
  const paddedBase64 = standardBase64 + "=".repeat((4 - (standardBase64.length % 4)) % 4);
  const binaryString = atob(paddedBase64);
  const decodedBytes = new Uint8Array(binaryString.length);
  for (let index = 0; index < binaryString.length; index++) {
    decodedBytes[index] = binaryString.charCodeAt(index);
  }
  return decodedBytes;
}

function base64UrlToString(base64UrlString: string): string {
  return new TextDecoder().decode(base64UrlToBytes(base64UrlString));
}
