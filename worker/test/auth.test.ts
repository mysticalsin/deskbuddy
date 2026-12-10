import { afterEach, beforeEach, expect, test } from "bun:test";
import worker from "../src/index.ts";
import { authorizeRequest, resetAuthCachesForTests, verifySupabaseAccessToken } from "../src/auth.ts";

const SUPABASE_URL = "https://abcd.supabase.co";
const JWKS_URL = `${SUPABASE_URL}/auth/v1/.well-known/jwks.json`;
const JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long";
const baseEnv = { ANTHROPIC_API_KEY: "k", ELEVENLABS_API_KEY: "k", ELEVENLABS_VOICE_ID: "v", ASSEMBLYAI_API_KEY: "k" };

const originalDateNow = Date.now;
let upstreamCalls: string[] = [];
let jwksFetchCount = 0;
let jwksResponseBody: unknown = { keys: [] };

beforeEach(() => {
  resetAuthCachesForTests();
  upstreamCalls = [];
  jwksFetchCount = 0;
  jwksResponseBody = { keys: [] };
  globalThis.fetch = (async (input: any) => {
    const requestedURL = String(input);
    if (requestedURL === JWKS_URL) {
      jwksFetchCount++;
      return new Response(JSON.stringify(jwksResponseBody), { status: 200, headers: { "content-type": "application/json" } });
    }
    upstreamCalls.push(requestedURL);
    return new Response('{"ok":true}', { status: 200, headers: { "content-type": "application/json" } });
  }) as any;
});
afterEach(() => {
  Date.now = originalDateNow;
});

// ── token helpers ─────────────────────────────────────────────────────────

const textEncoder = new TextEncoder();
function base64UrlFromBytes(bytes: Uint8Array): string {
  let binaryString = "";
  for (const byte of bytes) binaryString += String.fromCharCode(byte);
  return btoa(binaryString).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
const base64UrlFromJSON = (value: unknown) => base64UrlFromBytes(textEncoder.encode(JSON.stringify(value)));
const nowSeconds = () => Math.floor(Date.now() / 1000);

function validClaims(overrides: Record<string, unknown> = {}) {
  return {
    sub: "5f6c2a1e-0000-4000-8000-000000000001",
    aud: "authenticated",
    role: "authenticated",
    email: "me@example.com",
    iss: `${SUPABASE_URL}/auth/v1`,
    iat: nowSeconds(),
    exp: nowSeconds() + 3600,
    ...overrides,
  };
}

async function signHS256(claims: unknown, secret: string = JWT_SECRET, header: Record<string, unknown> = { alg: "HS256", typ: "JWT" }) {
  const signingInput = `${base64UrlFromJSON(header)}.${base64UrlFromJSON(claims)}`;
  const hmacKey = await crypto.subtle.importKey("raw", textEncoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, textEncoder.encode(signingInput)));
  return `${signingInput}.${base64UrlFromBytes(signature)}`;
}

async function signWithPrivateKey(claims: unknown, header: Record<string, unknown>, privateKey: CryptoKey, algorithm: AlgorithmIdentifier | EcdsaParams) {
  const signingInput = `${base64UrlFromJSON(header)}.${base64UrlFromJSON(claims)}`;
  const signature = new Uint8Array(await crypto.subtle.sign(algorithm, privateKey, textEncoder.encode(signingInput)));
  return `${signingInput}.${base64UrlFromBytes(signature)}`;
}

async function generateES256KeyPair(keyId: string) {
  const keyPair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const publicJWK = (await crypto.subtle.exportKey("jwk", keyPair.publicKey)) as JsonWebKey;
  return { privateKey: keyPair.privateKey, publicJWK: { ...publicJWK, kid: keyId, alg: "ES256", use: "sig", key_ops: ["verify"] } };
}

const chatRequest = (headers: Record<string, string>) =>
  new Request("https://w.example/chat", { method: "POST", headers, body: "{}" });
const hsEnv = { ...baseEnv, APP_TOKEN: "secret-token", SUPABASE_JWT_SECRET: JWT_SECRET, SUPABASE_URL };
const jwksEnv = { ...baseEnv, APP_TOKEN: "secret-token", SUPABASE_JWKS_URL: JWKS_URL, SUPABASE_URL };

// ── HS256 ─────────────────────────────────────────────────────────────────

test("HS256: valid token is authorized and proxies /chat without an app token", async () => {
  const accessToken = await signHS256(validClaims());
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv)).toBeNull();
  const response = await worker.fetch(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv as any);
  expect(response.status).toBe(200);
  expect(upstreamCalls).toEqual(["https://api.anthropic.com/v1/messages"]);
});

test("HS256: expired token → 401 without calling upstream", async () => {
  const accessToken = await signHS256(validClaims({ exp: nowSeconds() - 5 }));
  const response = await worker.fetch(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv as any);
  expect(response.status).toBe(401);
  expect(upstreamCalls.length).toBe(0);
});

test("HS256: wrong audience → 401", async () => {
  const accessToken = await signHS256(validClaims({ aud: "anon" }));
  const response = await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv);
  expect(response?.status).toBe(401);
});

test("HS256: audience array containing authenticated is accepted", async () => {
  const accessToken = await signHS256(validClaims({ aud: ["other", "authenticated"] }));
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv)).toBeNull();
});

test("HS256: bad signature (other secret) → 401", async () => {
  const accessToken = await signHS256(validClaims(), "a-different-secret-that-is-also-long-enough!!");
  const response = await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv);
  expect(response?.status).toBe(401);
});

test("HS256: tampered payload → 401", async () => {
  const accessToken = await signHS256(validClaims());
  const [encodedHeader, , encodedSignature] = accessToken.split(".");
  const tamperedToken = `${encodedHeader}.${base64UrlFromJSON(validClaims({ sub: "someone-else" }))}.${encodedSignature}`;
  const response = await authorizeRequest(chatRequest({ authorization: `Bearer ${tamperedToken}` }), hsEnv);
  expect(response?.status).toBe(401);
});

test("HS256: wrong issuer → 401 when SUPABASE_URL is set; ignored when it isn't", async () => {
  const accessToken = await signHS256(validClaims({ iss: "https://evil.supabase.co/auth/v1" }));
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv))?.status).toBe(401);
  const { SUPABASE_URL: _unused, ...envWithoutIssuerCheck } = hsEnv;
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), envWithoutIssuerCheck)).toBeNull();
});

test("alg none and missing sub are refused", async () => {
  const unsignedToken = `${base64UrlFromJSON({ alg: "none", typ: "JWT" })}.${base64UrlFromJSON(validClaims())}.`;
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${unsignedToken}` }), hsEnv))?.status).toBe(401);
  const { sub: _sub, ...claimsWithoutSubject } = validClaims();
  const tokenWithoutSubject = await signHS256(claimsWithoutSubject);
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${tokenWithoutSubject}` }), hsEnv))?.status).toBe(401);
});

test("garbage bearer values → 401, never throw", async () => {
  for (const garbageToken of ["abc", "a.b.c", "....", "eyJ.eyJ.sig"]) {
    expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${garbageToken}` }), hsEnv))?.status).toBe(401);
  }
});

// ── JWKS (ES256 / RS256) ──────────────────────────────────────────────────

test("JWKS ES256: valid token is authorized; keys are cached across requests", async () => {
  const { privateKey, publicJWK } = await generateES256KeyPair("key-1");
  jwksResponseBody = { keys: [publicJWK] };
  const accessToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-1" }, privateKey, { name: "ECDSA", hash: "SHA-256" });

  const firstResponse = await worker.fetch(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv as any);
  expect(firstResponse.status).toBe(200);
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv)).toBeNull();
  expect(jwksFetchCount).toBe(1);
});

test("JWKS ES256: cache expires after 10 minutes", async () => {
  const { privateKey, publicJWK } = await generateES256KeyPair("key-1");
  jwksResponseBody = { keys: [publicJWK] };
  const accessToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-1" }, privateKey, { name: "ECDSA", hash: "SHA-256" });

  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv)).toBeNull();
  const startMilliseconds = originalDateNow();
  Date.now = () => startMilliseconds + 9 * 60 * 1000;
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv)).toBeNull();
  expect(jwksFetchCount).toBe(1);
  Date.now = () => startMilliseconds + 10 * 60 * 1000 + 1;
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv)).toBeNull();
  expect(jwksFetchCount).toBe(2);
});

test("JWKS ES256: token signed by a key not in the JWKS → 401", async () => {
  const { publicJWK } = await generateES256KeyPair("key-1");
  const { privateKey: attackerPrivateKey } = await generateES256KeyPair("key-1");
  jwksResponseBody = { keys: [publicJWK] };
  const forgedToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-1" }, attackerPrivateKey, { name: "ECDSA", hash: "SHA-256" });
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${forgedToken}` }), jwksEnv))?.status).toBe(401);
});

test("JWKS ES256: unknown kid → 401, refetch is rate-limited", async () => {
  const { privateKey, publicJWK } = await generateES256KeyPair("key-1");
  jwksResponseBody = { keys: [publicJWK] };
  const unknownKidToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-2" }, privateKey, { name: "ECDSA", hash: "SHA-256" });
  for (let attempt = 0; attempt < 3; attempt++) {
    expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${unknownKidToken}` }), jwksEnv))?.status).toBe(401);
  }
  expect(jwksFetchCount).toBe(1);
});

test("JWKS ES256: rotated key is picked up by a refetch after 30 s", async () => {
  const { publicJWK: oldPublicJWK } = await generateES256KeyPair("key-1");
  const { privateKey: newPrivateKey, publicJWK: newPublicJWK } = await generateES256KeyPair("key-2");
  jwksResponseBody = { keys: [oldPublicJWK] };
  const newKeyToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-2" }, newPrivateKey, { name: "ECDSA", hash: "SHA-256" });
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${newKeyToken}` }), jwksEnv))?.status).toBe(401);

  jwksResponseBody = { keys: [oldPublicJWK, newPublicJWK] };
  const startMilliseconds = originalDateNow();
  Date.now = () => startMilliseconds + 31 * 1000;
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${newKeyToken}` }), jwksEnv)).toBeNull();
  expect(jwksFetchCount).toBe(2);
});

test("JWKS RS256: valid token is authorized", async () => {
  const rsaKeyPair = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"]
  )) as CryptoKeyPair;
  const rsaPublicJWK = (await crypto.subtle.exportKey("jwk", rsaKeyPair.publicKey)) as JsonWebKey;
  jwksResponseBody = { keys: [{ ...rsaPublicJWK, kid: "rsa-1", alg: "RS256", use: "sig" }] };
  const accessToken = await signWithPrivateKey(validClaims(), { alg: "RS256", typ: "JWT", kid: "rsa-1" }, rsaKeyPair.privateKey, "RSASSA-PKCS1-v1_5");
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv)).toBeNull();
});

test("ES256 token is refused when only the HS256 secret is configured (no algorithm confusion)", async () => {
  const { privateKey } = await generateES256KeyPair("key-1");
  const accessToken = await signWithPrivateKey(validClaims(), { alg: "ES256", typ: "JWT", kid: "key-1" }, privateKey, { name: "ECDSA", hash: "SHA-256" });
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), hsEnv))?.status).toBe(401);
  expect(jwksFetchCount).toBe(0);
});

test("HS256 token is refused when only JWKS is configured", async () => {
  const accessToken = await signHS256(validClaims());
  expect((await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwksEnv))?.status).toBe(401);
});

// ── app token + configuration ─────────────────────────────────────────────

test("app-token path still works with Supabase configured", async () => {
  const response = await worker.fetch(chatRequest({ "x-app-token": "secret-token" }), hsEnv as any);
  expect(response.status).toBe(200);
});

test("wrong app token alone → 401; wrong app token plus a valid JWT → authorized", async () => {
  expect((await authorizeRequest(chatRequest({ "x-app-token": "secret-tokem" }), hsEnv))?.status).toBe(401);
  const accessToken = await signHS256(validClaims());
  expect(await authorizeRequest(chatRequest({ "x-app-token": "secret-tokem", authorization: `Bearer ${accessToken}` }), hsEnv)).toBeNull();
});

test("JWT-only deployment (no APP_TOKEN): missing credentials → 401, not 500", async () => {
  const { APP_TOKEN: _appToken, ...jwtOnlyEnv } = hsEnv;
  expect((await authorizeRequest(chatRequest({}), jwtOnlyEnv))?.status).toBe(401);
  expect((await authorizeRequest(chatRequest({ "x-app-token": "" }), jwtOnlyEnv))?.status).toBe(401);
  const accessToken = await signHS256(validClaims());
  expect(await authorizeRequest(chatRequest({ authorization: `Bearer ${accessToken}` }), jwtOnlyEnv)).toBeNull();
});

test("no APP_TOKEN and no Supabase config → 500 without calling upstream", async () => {
  const accessToken = await signHS256(validClaims());
  const response = await worker.fetch(
    chatRequest({ "x-app-token": "", authorization: `Bearer ${accessToken}` }),
    { ...baseEnv, APP_TOKEN: "", SUPABASE_URL } as any
  );
  expect(response.status).toBe(500);
  expect(upstreamCalls.length).toBe(0);
});

test("verifySupabaseAccessToken returns the claims for a valid token", async () => {
  const accessToken = await signHS256(validClaims());
  const verifiedClaims = await verifySupabaseAccessToken(accessToken, hsEnv);
  expect(verifiedClaims?.sub).toBe("5f6c2a1e-0000-4000-8000-000000000001");
  expect(verifiedClaims?.email).toBe("me@example.com");
});
