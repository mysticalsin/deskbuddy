import { beforeEach, expect, test } from "bun:test";
import worker from "../src/index.ts";
import { resetAuthCachesForTests } from "../src/auth.ts";
import { PLAN_CATALOG, UPGRADE_URL, readUsage, recordUsage, type BillingKeyValueStore } from "../src/billing.ts";

const JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long";
const USER_ID = "5f6c2a1e-0000-4000-8000-0000000000cc";
const SUPABASE_URL = "https://abcd.supabase.co";

class InMemoryKeyValueStore implements BillingKeyValueStore {
  readonly values = new Map<string, string>();
  async get(key: string) {
    return this.values.get(key) ?? null;
  }
  async put(key: string, value: string) {
    this.values.set(key, value);
  }
  async delete(key: string) {
    this.values.delete(key);
  }
}

let keyValueStore: InMemoryKeyValueStore;
let upstreamCalls: string[];

function makeEnv(overrides: Record<string, unknown> = {}): any {
  return {
    APP_TOKEN: "secret-token",
    ANTHROPIC_API_KEY: "k",
    OPENAI_API_KEY: "k",
    ELEVENLABS_API_KEY: "k",
    ELEVENLABS_VOICE_ID: "v",
    ASSEMBLYAI_API_KEY: "k",
    SUPABASE_JWT_SECRET: JWT_SECRET,
    SUPABASE_URL,
    STRIPE_SECRET_KEY: "sk_test_placeholder_not_a_real_key",
    DESKBUDDY_STATE: keyValueStore,
    ...overrides,
  };
}

beforeEach(() => {
  resetAuthCachesForTests();
  keyValueStore = new InMemoryKeyValueStore();
  upstreamCalls = [];
  globalThis.fetch = (async (input: any) => {
    upstreamCalls.push(String(input));
    return new Response('{"ok":true,"value":"v"}', { status: 200, headers: { "content-type": "application/json" } });
  }) as any;
});

const textEncoder = new TextEncoder();
function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
const base64UrlJSON = (value: unknown) => base64Url(textEncoder.encode(JSON.stringify(value)));

async function userToken(): Promise<string> {
  const nowSeconds = Math.floor(Date.now() / 1000);
  const claims = { sub: USER_ID, aud: "authenticated", role: "authenticated", iss: `${SUPABASE_URL}/auth/v1`, iat: nowSeconds, exp: nowSeconds + 3600 };
  const signingInput = `${base64UrlJSON({ alg: "HS256", typ: "JWT" })}.${base64UrlJSON(claims)}`;
  const key = await crypto.subtle.importKey("raw", textEncoder.encode(JWT_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return `${signingInput}.${base64Url(new Uint8Array(await crypto.subtle.sign("HMAC", key, textEncoder.encode(signingInput))))}`;
}

const AGENT_PATH = "/agent/anthropic/v1/messages";
const METERED_PATHS = ["/chat", "/realtime/session", AGENT_PATH, "/agent/openai/v1/responses"];

async function callAsUser(path: string, env = makeEnv()) {
  const request = new Request(`https://w.example${path}`, {
    method: "POST",
    headers: { authorization: `Bearer ${await userToken()}`, "content-type": "application/json" },
    body: JSON.stringify({ model: "claude-sonnet-5-5", max_tokens: 10, stream: true, messages: [{ role: "user", content: "hi" }], input: "hi" }),
  });
  return worker.fetch(request, env);
}

const callWithAppToken = (path: string, env = makeEnv()) =>
  worker.fetch(
    new Request(`https://w.example${path}`, { method: "POST", headers: { "x-app-token": "secret-token", "content-type": "application/json" }, body: "{}" }),
    env
  );

async function exhaustFreeAllowance(env: any) {
  await recordUsage(env, USER_ID, PLAN_CATALOG.free.includedCredits);
}

test("every metered route costs a signed-in user one credit", async () => {
  const env = makeEnv();
  for (const [index, path] of METERED_PATHS.entries()) {
    await callAsUser(path, env);
    expect((await readUsage(env, USER_ID)).usedCredits).toBe(index + 1);
  }
});

test("free user over the allowance gets 402 {error, upgradeUrl} on /agent/* and /realtime/session before any upstream call", async () => {
  const env = makeEnv();
  await exhaustFreeAllowance(env);
  for (const path of ["/realtime/session", AGENT_PATH, "/agent/openai/v1/responses"]) {
    const response = await callAsUser(path, env);
    expect(response.status).toBe(402);
    const body = (await response.json()) as any;
    expect(body.upgradeUrl).toBe(UPGRADE_URL);
    expect(typeof body.error).toBe("string");
  }
  expect(upstreamCalls).toEqual([]);
});

test("free user over the allowance is still served on /chat, and the call is metered", async () => {
  const env = makeEnv();
  await exhaustFreeAllowance(env);
  const response = await callAsUser("/chat", env);
  expect(response.status).toBe(200);
  expect(upstreamCalls).toEqual(["https://api.anthropic.com/v1/messages"]);
  expect((await readUsage(env, USER_ID)).usedCredits).toBe(PLAN_CATALOG.free.includedCredits + 1);
});

test("pro user past the free allowance is not blocked", async () => {
  const env = makeEnv();
  await keyValueStore.put(
    `plan:${USER_ID}`,
    JSON.stringify({ plan: "pro", status: "active", cancelAtPeriodEnd: false, bonusCredits: 0 })
  );
  await recordUsage(env, USER_ID, PLAN_CATALOG.free.includedCredits + 10);
  expect((await callAsUser("/realtime/session", env)).status).toBe(200);
  expect((await callAsUser(AGENT_PATH, env)).status).toBe(200);
});

test("app-token-only calls are never metered or blocked", async () => {
  const env = makeEnv();
  for (const path of METERED_PATHS) {
    expect((await callWithAppToken(path, env)).status).not.toBe(402);
  }
  expect([...keyValueStore.values.keys()]).toEqual([]);
});

test("missing KV binding does not fail the request", async () => {
  const env = makeEnv({ DESKBUDDY_STATE: undefined });
  for (const path of METERED_PATHS) {
    expect((await callAsUser(path, env)).status).toBe(200);
  }
});

test("a throwing KV does not fail the request", async () => {
  const brokenStore: BillingKeyValueStore = {
    get: async () => {
      throw new Error("kv down");
    },
    put: async () => {
      throw new Error("kv down");
    },
    delete: async () => {
      throw new Error("kv down");
    },
  };
  const env = makeEnv({ DESKBUDDY_STATE: brokenStore });
  for (const path of METERED_PATHS) {
    expect((await callAsUser(path, env)).status).toBe(200);
  }
});

test("integration and Composio MCP routes under /agent/ are neither metered nor gated", async () => {
  const env = makeEnv();
  await exhaustFreeAllowance(env);
  const before = (await readUsage(env, USER_ID)).usedCredits;
  for (const path of ["/agent/integrations", "/agent/integrations/connect", "/agent/composio/session", "/agent/composio/mcp/x"]) {
    const response = await callAsUser(path, env);
    expect(response.status).not.toBe(402);
  }
  expect((await readUsage(env, USER_ID)).usedCredits).toBe(before);
});
