import { beforeEach, expect, test } from "bun:test";
import worker from "../src/index.ts";
import { resetAuthCachesForTests } from "../src/auth.ts";
import { COMPOSIO_API_BASE_URL, SUPPORTED_TOOLKIT_SLUGS } from "../src/integrations.ts";

const COMPOSIO_TEST_KEY = "ak_test_composio_key_123";
const JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long";
const SUPABASE_USER_ID = "5f6c2a1e-0000-4000-8000-000000000001";
const UPSTREAM_MCP_URL = "https://backend.composio.dev/tool_router/trs_abc/mcp";

const env = {
  APP_TOKEN: "secret-token",
  ANTHROPIC_API_KEY: "k",
  ELEVENLABS_API_KEY: "k",
  ELEVENLABS_VOICE_ID: "v",
  ASSEMBLYAI_API_KEY: "k",
  COMPOSIO_API_KEY: COMPOSIO_TEST_KEY,
  SUPABASE_JWT_SECRET: JWT_SECRET,
};

interface CapturedUpstreamRequest {
  url: string;
  method: string;
  headers: Headers;
  bodyText: string;
}

let capturedUpstreamRequests: CapturedUpstreamRequest[] = [];
/** Answers each upstream call; tests replace it to script Composio's responses. */
let upstreamResponder: (upstreamRequest: CapturedUpstreamRequest) => Response;

const jsonResponse = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

function defaultComposioResponder(upstreamRequest: CapturedUpstreamRequest): Response {
  if (upstreamRequest.url === `${COMPOSIO_API_BASE_URL}/tool_router/session`) {
    return jsonResponse({ session_id: "trs_abc", mcp: { type: "http", url: UPSTREAM_MCP_URL }, tool_router_tools: [] }, 201);
  }
  if (upstreamRequest.url === `${COMPOSIO_API_BASE_URL}/tool_router/session/trs_abc/link`) {
    return jsonResponse({ link_token: "lt_1", redirect_url: "https://connect.composio.dev/link/lt_1", connected_account_id: "ca_new" }, 201);
  }
  if (upstreamRequest.url.startsWith(`${COMPOSIO_API_BASE_URL}/connected_accounts?`)) {
    return jsonResponse({ items: [], next_cursor: null, total_pages: 1, current_page: 1, total_items: 0 });
  }
  if (upstreamRequest.url === `${COMPOSIO_API_BASE_URL}/toolkits/multi`) {
    return jsonResponse({ items: [], next_cursor: null, total_pages: 1, current_page: 1, total_items: 0 });
  }
  return jsonResponse({ success: true });
}

beforeEach(() => {
  resetAuthCachesForTests();
  capturedUpstreamRequests = [];
  upstreamResponder = defaultComposioResponder;
  globalThis.fetch = (async (input: any, init: any) => {
    const capturedRequest: CapturedUpstreamRequest = {
      url: String(input),
      method: init?.method ?? "GET",
      headers: new Headers(init?.headers),
      bodyText: init?.body === undefined ? "" : typeof init.body === "string" ? init.body : new TextDecoder().decode(init.body),
    };
    capturedUpstreamRequests.push(capturedRequest);
    return upstreamResponder(capturedRequest);
  }) as any;
});

// ── helpers ───────────────────────────────────────────────────────────────

const textEncoder = new TextEncoder();
function base64UrlFromBytes(bytes: Uint8Array): string {
  let binaryString = "";
  for (const byte of bytes) binaryString += String.fromCharCode(byte);
  return btoa(binaryString).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
const base64UrlFromJSON = (value: unknown) => base64UrlFromBytes(textEncoder.encode(JSON.stringify(value)));

async function signedSupabaseAccessToken(subject: string = SUPABASE_USER_ID): Promise<string> {
  const nowSeconds = Math.floor(Date.now() / 1000);
  const claims = { sub: subject, aud: "authenticated", role: "authenticated", iat: nowSeconds, exp: nowSeconds + 3600 };
  const signingInput = `${base64UrlFromJSON({ alg: "HS256", typ: "JWT" })}.${base64UrlFromJSON(claims)}`;
  const hmacKey = await crypto.subtle.importKey("raw", textEncoder.encode(JWT_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, textEncoder.encode(signingInput)));
  return `${signingInput}.${base64UrlFromBytes(signature)}`;
}

const appTokenHeaders = { "x-app-token": "secret-token" };

function workerRequest(routePath: string, method: "GET" | "POST", headers: Record<string, string> = appTokenHeaders, requestBody?: unknown): Request {
  return new Request(`https://w.example${routePath}`, {
    method,
    headers: { "content-type": "application/json", ...headers },
    body: method === "POST" ? (typeof requestBody === "string" ? requestBody : JSON.stringify(requestBody ?? {})) : undefined,
  });
}

const composioCalls = () => capturedUpstreamRequests.filter((upstreamRequest) => upstreamRequest.url.includes("composio.dev"));

// ── auth + configuration ──────────────────────────────────────────────────

test("every integrations route requires worker auth before calling Composio", async () => {
  const routes: Array<[string, "GET" | "POST"]> = [
    ["/agent/composio/session", "POST"],
    ["/agent/integrations", "GET"],
    ["/agent/integrations/connect", "POST"],
    ["/agent/integrations/disconnect", "POST"],
    ["/agent/composio/mcp/abc/def", "POST"],
  ];
  for (const [routePath, method] of routes) {
    const response = await worker.fetch(workerRequest(routePath, method, {}), env as any);
    expect(response.status).toBe(401);
  }
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("without COMPOSIO_API_KEY every route answers 503 with the contract message", async () => {
  const unconfiguredEnv = { ...env, COMPOSIO_API_KEY: "" };
  for (const [routePath, method] of [
    ["/agent/composio/session", "POST"],
    ["/agent/integrations", "GET"],
    ["/agent/integrations/connect", "POST"],
    ["/agent/integrations/disconnect", "POST"],
  ] as Array<[string, "GET" | "POST"]>) {
    const response = await worker.fetch(workerRequest(routePath, method), unconfiguredEnv as any);
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "Integrations are not configured." });
  }
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("GET is only allowed on /agent/integrations; wrong methods are refused", async () => {
  expect((await worker.fetch(workerRequest("/agent/integrations/connect", "GET"), env as any)).status).toBe(405);
  expect((await worker.fetch(workerRequest("/agent/composio/session", "GET"), env as any)).status).toBe(405);
  expect((await worker.fetch(workerRequest("/agent/integrations", "POST"), env as any)).status).toBe(405);
  expect((await worker.fetch(workerRequest("/chat", "GET"), env as any)).status).toBe(405);
  expect(capturedUpstreamRequests.length).toBe(0);
});

// ── user id derivation ────────────────────────────────────────────────────

test("user id: JWT sub when a valid Supabase token is present, else local-app-user", async () => {
  const accessToken = await signedSupabaseAccessToken();

  await worker.fetch(workerRequest("/agent/integrations", "GET", { authorization: `Bearer ${accessToken}` }), env as any);
  const signedInListing = composioCalls().find((upstreamRequest) => upstreamRequest.url.includes("/connected_accounts?"));
  expect(new URL(signedInListing!.url).searchParams.get("user_ids")).toBe(SUPABASE_USER_ID);

  // App token plus a valid JWT (what the app sends when signed in) still uses the JWT subject.
  capturedUpstreamRequests = [];
  await worker.fetch(workerRequest("/agent/integrations", "GET", { ...appTokenHeaders, authorization: `Bearer ${accessToken}` }), env as any);
  expect(new URL(composioCalls().find((upstreamRequest) => upstreamRequest.url.includes("/connected_accounts?"))!.url).searchParams.get("user_ids")).toBe(SUPABASE_USER_ID);

  capturedUpstreamRequests = [];
  await worker.fetch(workerRequest("/agent/integrations", "GET", appTokenHeaders), env as any);
  expect(new URL(composioCalls().find((upstreamRequest) => upstreamRequest.url.includes("/connected_accounts?"))!.url).searchParams.get("user_ids")).toBe("local-app-user");

  // An invalid token next to a valid app token is admitted by the app token, so it is the local user.
  capturedUpstreamRequests = [];
  await worker.fetch(workerRequest("/agent/integrations", "GET", { ...appTokenHeaders, authorization: "Bearer not.a.jwt" }), env as any);
  expect(new URL(composioCalls().find((upstreamRequest) => upstreamRequest.url.includes("/connected_accounts?"))!.url).searchParams.get("user_ids")).toBe("local-app-user");
});

// ── POST /agent/composio/session ──────────────────────────────────────────

test("session: creates a Composio session for the user and returns a signed worker MCP URL without the key", async () => {
  const response = await worker.fetch(workerRequest("/agent/composio/session", "POST"), env as any);
  expect(response.status).toBe(200);
  const responseText = await response.text();
  expect(responseText).not.toContain(COMPOSIO_TEST_KEY);
  const sessionBody = JSON.parse(responseText) as { url: string; headers: Record<string, string> };
  expect(sessionBody.headers).toEqual({});
  expect(sessionBody.url.startsWith("https://w.example/agent/composio/mcp/")).toBe(true);

  const [sessionRequest] = composioCalls();
  expect(sessionRequest.url).toBe(`${COMPOSIO_API_BASE_URL}/tool_router/session`);
  expect(sessionRequest.method).toBe("POST");
  expect(sessionRequest.headers.get("x-api-key")).toBe(COMPOSIO_TEST_KEY);
  expect(sessionRequest.headers.get("x-app-token")).toBeNull();
  expect(JSON.parse(sessionRequest.bodyText)).toEqual({ user_id: "local-app-user", toolkits: { enable: SUPPORTED_TOOLKIT_SLUGS } });
});

test("session: a non-Composio mcp.url from upstream is refused with 502", async () => {
  upstreamResponder = () => jsonResponse({ session_id: "trs_abc", mcp: { type: "http", url: "https://evil.example/mcp" } }, 201);
  const response = await worker.fetch(workerRequest("/agent/composio/session", "POST"), env as any);
  expect(response.status).toBe(502);
});

// ── MCP proxy ─────────────────────────────────────────────────────────────

async function mintProxiedMcpUrl(headers: Record<string, string> = appTokenHeaders): Promise<string> {
  const response = await worker.fetch(workerRequest("/agent/composio/session", "POST", headers), env as any);
  return ((await response.json()) as { url: string }).url;
}

test("MCP proxy: forwards MCP POSTs to the session URL with the key and streams the reply back", async () => {
  const proxiedMcpUrl = await mintProxiedMcpUrl();
  capturedUpstreamRequests = [];
  upstreamResponder = () =>
    new Response('event: message\ndata: {"jsonrpc":"2.0","id":1,"result":{}}\n\n', {
      status: 200,
      headers: { "content-type": "text/event-stream", "mcp-session-id": "mcp-sess-1", "set-cookie": "nope=1" },
    });

  const rpcBody = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} });
  const response = await worker.fetch(
    new Request(proxiedMcpUrl, {
      method: "POST",
      headers: { ...appTokenHeaders, "content-type": "application/json", accept: "application/json, text/event-stream", "mcp-session-id": "mcp-sess-1", "mcp-protocol-version": "2025-06-18" },
      body: rpcBody,
    }),
    env as any
  );
  expect(response.status).toBe(200);
  expect(response.headers.get("mcp-session-id")).toBe("mcp-sess-1");
  expect(response.headers.get("content-type")).toBe("text/event-stream");
  expect(response.headers.get("set-cookie")).toBeNull();
  expect(await response.text()).toContain('"result"');

  const [mcpRequest] = capturedUpstreamRequests;
  expect(mcpRequest.url).toBe(UPSTREAM_MCP_URL);
  expect(mcpRequest.headers.get("x-api-key")).toBe(COMPOSIO_TEST_KEY);
  expect(mcpRequest.headers.get("mcp-session-id")).toBe("mcp-sess-1");
  expect(mcpRequest.headers.get("mcp-protocol-version")).toBe("2025-06-18");
  expect(mcpRequest.headers.get("x-app-token")).toBeNull();
  expect(mcpRequest.headers.get("authorization")).toBeNull();
  expect(mcpRequest.bodyText).toBe(rpcBody);
});

test("MCP proxy: a URL minted for one user is refused for another, and forged URLs are refused", async () => {
  const accessToken = await signedSupabaseAccessToken();
  const signedInUsersUrl = await mintProxiedMcpUrl({ authorization: `Bearer ${accessToken}` });
  capturedUpstreamRequests = [];

  const otherUserResponse = await worker.fetch(new Request(signedInUsersUrl, { method: "POST", headers: appTokenHeaders, body: "{}" }), env as any);
  expect(otherUserResponse.status).toBe(403);

  const sameUserResponse = await worker.fetch(new Request(signedInUsersUrl, { method: "POST", headers: { authorization: `Bearer ${accessToken}` }, body: "{}" }), env as any);
  expect(sameUserResponse.status).toBe(200);

  const forgedTargetUrl = signedInUsersUrl.replace(/\/mcp\/[^/]+\//, `/mcp/${base64UrlFromBytes(textEncoder.encode("https://evil.example/mcp"))}/`);
  expect((await worker.fetch(new Request(forgedTargetUrl, { method: "POST", headers: { authorization: `Bearer ${accessToken}` }, body: "{}" }), env as any)).status).toBe(403);
  expect((await worker.fetch(new Request("https://w.example/agent/composio/mcp/only-one-segment", { method: "POST", headers: appTokenHeaders, body: "{}" }), env as any)).status).toBe(404);

  expect(capturedUpstreamRequests.length).toBe(1);
});

test("MCP proxy: upstream errors become 502 without the upstream body", async () => {
  const proxiedMcpUrl = await mintProxiedMcpUrl();
  upstreamResponder = () => jsonResponse({ error: { message: `bad key ${COMPOSIO_TEST_KEY}` } }, 401);
  const response = await worker.fetch(new Request(proxiedMcpUrl, { method: "POST", headers: appTokenHeaders, body: "{}" }), env as any);
  expect(response.status).toBe(502);
  const responseText = await response.text();
  expect(responseText).not.toContain(COMPOSIO_TEST_KEY);
  expect(responseText).not.toContain("bad key");
});

// ── GET /agent/integrations ───────────────────────────────────────────────

test("integrations: maps toolkits and accounts, hides pending links, connected = any ACTIVE account", async () => {
  upstreamResponder = (upstreamRequest) => {
    if (upstreamRequest.url.startsWith(`${COMPOSIO_API_BASE_URL}/connected_accounts?`)) {
      return jsonResponse({
        items: [
          { id: "ca_gmail1", status: "ACTIVE", alias: "Work mail", word_id: "gmail_red-castle", is_disabled: false, toolkit: { slug: "gmail" } },
          { id: "ca_gmail2", status: "EXPIRED", alias: null, word_id: "gmail_blue-river", is_disabled: false, toolkit: { slug: "gmail" } },
          { id: "ca_slack1", status: "INITIATED", alias: null, word_id: null, is_disabled: false, toolkit: { slug: "slack" } },
          { id: "ca_github1", status: "ACTIVE", alias: null, word_id: null, is_disabled: true, toolkit: { slug: "github" } },
          { id: "ca_other", status: "ACTIVE", toolkit: { slug: "unsupported_toolkit" } },
        ],
        next_cursor: null,
        total_pages: 1,
        current_page: 1,
        total_items: 5,
      });
    }
    if (upstreamRequest.url === `${COMPOSIO_API_BASE_URL}/toolkits/multi`) {
      return jsonResponse({ items: [{ slug: "gmail", name: "Gmail (Composio)", meta: { logo: "https://logos.composio.dev/gmail.png" } }], total_pages: 1, current_page: 1, total_items: 1 });
    }
    return defaultComposioResponder(upstreamRequest);
  };

  const response = await worker.fetch(workerRequest("/agent/integrations", "GET"), env as any);
  expect(response.status).toBe(200);
  const { integrations } = (await response.json()) as { integrations: any[] };
  expect(integrations.map((integration) => integration.toolkit)).toEqual(SUPPORTED_TOOLKIT_SLUGS);

  const gmail = integrations.find((integration) => integration.toolkit === "gmail");
  expect(gmail).toEqual({
    toolkit: "gmail",
    name: "Gmail (Composio)",
    logoUrl: "https://logos.composio.dev/gmail.png",
    connected: true,
    accounts: [
      { id: "ca_gmail1", label: "Work mail", status: "ACTIVE" },
      { id: "ca_gmail2", label: "gmail_blue-river", status: "EXPIRED" },
    ],
  });
  expect(integrations.find((integration) => integration.toolkit === "slack")).toEqual({ toolkit: "slack", name: "Slack", connected: false, accounts: [] });
  expect(integrations.find((integration) => integration.toolkit === "github")).toEqual({
    toolkit: "github",
    name: "GitHub",
    connected: false,
    accounts: [{ id: "ca_github1", status: "DISABLED" }],
  });

  const listingRequest = composioCalls().find((upstreamRequest) => upstreamRequest.url.includes("/connected_accounts?"))!;
  expect(listingRequest.method).toBe("GET");
  expect(listingRequest.headers.get("x-api-key")).toBe(COMPOSIO_TEST_KEY);
  expect(new URL(listingRequest.url).searchParams.get("limit")).toBe("100");

  const toolkitsRequest = composioCalls().find((upstreamRequest) => upstreamRequest.url.endsWith("/toolkits/multi"))!;
  expect(toolkitsRequest.method).toBe("POST");
  expect(JSON.parse(toolkitsRequest.bodyText).toolkits).toEqual(SUPPORTED_TOOLKIT_SLUGS);
});

test("integrations: follows next_cursor across pages", async () => {
  upstreamResponder = (upstreamRequest) => {
    if (upstreamRequest.url.startsWith(`${COMPOSIO_API_BASE_URL}/connected_accounts?`)) {
      const requestedCursor = new URL(upstreamRequest.url).searchParams.get("cursor");
      return requestedCursor === "page2"
        ? jsonResponse({ items: [{ id: "ca_notion", status: "ACTIVE", toolkit: { slug: "notion" } }], next_cursor: null })
        : jsonResponse({ items: [{ id: "ca_jira", status: "ACTIVE", toolkit: { slug: "jira" } }], next_cursor: "page2" });
    }
    return defaultComposioResponder(upstreamRequest);
  };
  const { integrations } = (await (await worker.fetch(workerRequest("/agent/integrations", "GET"), env as any)).json()) as { integrations: any[] };
  expect(integrations.filter((integration) => integration.connected).map((integration) => integration.toolkit)).toEqual(["jira", "notion"]);
});

test("integrations: toolkit metadata failure falls back to built-in names; account listing failure is 502 without the body", async () => {
  upstreamResponder = (upstreamRequest) =>
    upstreamRequest.url.endsWith("/toolkits/multi") ? jsonResponse({ error: { message: "boom" } }, 500) : defaultComposioResponder(upstreamRequest);
  const fallbackResponse = await worker.fetch(workerRequest("/agent/integrations", "GET"), env as any);
  expect(fallbackResponse.status).toBe(200);
  const { integrations } = (await fallbackResponse.json()) as { integrations: any[] };
  expect(integrations[0]).toEqual({ toolkit: "gmail", name: "Gmail", connected: false, accounts: [] });

  upstreamResponder = (upstreamRequest) =>
    upstreamRequest.url.includes("/connected_accounts?")
      ? jsonResponse({ error: { message: `invalid key ${COMPOSIO_TEST_KEY}` } }, 401)
      : defaultComposioResponder(upstreamRequest);
  const failedResponse = await worker.fetch(workerRequest("/agent/integrations", "GET"), env as any);
  expect(failedResponse.status).toBe(502);
  const failedBody = (await failedResponse.json()) as { error: string };
  expect(failedBody.error).toContain("HTTP 401");
  expect(failedBody.error).not.toContain(COMPOSIO_TEST_KEY);
  expect(failedBody.error).not.toContain("invalid key");
});

test("integrations: network errors become 502", async () => {
  globalThis.fetch = (async () => {
    throw new TypeError("fetch failed");
  }) as any;
  const response = await worker.fetch(workerRequest("/agent/integrations", "GET"), env as any);
  expect(response.status).toBe(502);
  expect(((await response.json()) as { error: string }).error).toContain("network error");
});

// ── POST /agent/integrations/connect ──────────────────────────────────────

test("connect: creates a session for the user, asks for a link for the toolkit, returns redirectUrl", async () => {
  const accessToken = await signedSupabaseAccessToken();
  const response = await worker.fetch(workerRequest("/agent/integrations/connect", "POST", { authorization: `Bearer ${accessToken}` }, { toolkit: "notion" }), env as any);
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ redirectUrl: "https://connect.composio.dev/link/lt_1" });

  const [sessionRequest, linkRequest] = composioCalls();
  expect(JSON.parse(sessionRequest.bodyText).user_id).toBe(SUPABASE_USER_ID);
  expect(linkRequest.url).toBe(`${COMPOSIO_API_BASE_URL}/tool_router/session/trs_abc/link`);
  expect(linkRequest.method).toBe("POST");
  expect(linkRequest.headers.get("x-api-key")).toBe(COMPOSIO_TEST_KEY);
  expect(JSON.parse(linkRequest.bodyText)).toEqual({ toolkit: "notion" });
});

test("connect: rejects unsupported or missing toolkits without calling Composio", async () => {
  for (const invalidBody of [{ toolkit: "myspace" }, { toolkit: 7 }, {}, "not json", ["gmail"]]) {
    const response = await worker.fetch(workerRequest("/agent/integrations/connect", "POST", appTokenHeaders, invalidBody), env as any);
    expect(response.status).toBe(400);
  }
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("connect: a link error from Composio becomes 502", async () => {
  upstreamResponder = (upstreamRequest) =>
    upstreamRequest.url.endsWith("/link") ? jsonResponse({ error: { message: "no auth config" } }, 404) : defaultComposioResponder(upstreamRequest);
  const response = await worker.fetch(workerRequest("/agent/integrations/connect", "POST", appTokenHeaders, { toolkit: "gmail" }), env as any);
  expect(response.status).toBe(502);
  expect(((await response.json()) as { error: string }).error).not.toContain("no auth config");
});

// ── POST /agent/integrations/disconnect ───────────────────────────────────

test("disconnect: checks the account belongs to the user, then deletes it", async () => {
  upstreamResponder = (upstreamRequest) => {
    if (upstreamRequest.url.includes("/connected_accounts?")) {
      return jsonResponse({ items: [{ id: "ca_gmail1", status: "ACTIVE", toolkit: { slug: "gmail" } }], next_cursor: null });
    }
    return defaultComposioResponder(upstreamRequest);
  };
  const response = await worker.fetch(workerRequest("/agent/integrations/disconnect", "POST", appTokenHeaders, { accountId: "ca_gmail1" }), env as any);
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ ok: true });

  const [ownershipRequest, deleteRequest] = composioCalls();
  const ownershipQuery = new URL(ownershipRequest.url).searchParams;
  expect(ownershipQuery.get("user_ids")).toBe("local-app-user");
  expect(ownershipQuery.get("connected_account_ids")).toBe("ca_gmail1");
  expect(deleteRequest.url).toBe(`${COMPOSIO_API_BASE_URL}/connected_accounts/ca_gmail1`);
  expect(deleteRequest.method).toBe("DELETE");
  expect(deleteRequest.headers.get("x-api-key")).toBe(COMPOSIO_TEST_KEY);
});

test("disconnect: someone else's account is 404 and never deleted", async () => {
  // Composio ignoring the id filter and returning another account must not authorise the delete.
  upstreamResponder = (upstreamRequest) =>
    upstreamRequest.url.includes("/connected_accounts?")
      ? jsonResponse({ items: [{ id: "ca_mine", status: "ACTIVE", toolkit: { slug: "gmail" } }], next_cursor: null })
      : defaultComposioResponder(upstreamRequest);
  const response = await worker.fetch(workerRequest("/agent/integrations/disconnect", "POST", appTokenHeaders, { accountId: "ca_theirs" }), env as any);
  expect(response.status).toBe(404);
  expect(composioCalls().some((upstreamRequest) => upstreamRequest.method === "DELETE")).toBe(false);
});

test("disconnect: invalid account ids are rejected without calling Composio", async () => {
  for (const invalidBody of [{ accountId: "../toolkits" }, { accountId: "ca/1" }, { accountId: "" }, { accountId: "a".repeat(65) }, { accountId: 12 }, {}]) {
    const response = await worker.fetch(workerRequest("/agent/integrations/disconnect", "POST", appTokenHeaders, invalidBody), env as any);
    expect(response.status).toBe(400);
  }
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("disconnect: a delete failure becomes 502", async () => {
  upstreamResponder = (upstreamRequest) => {
    if (upstreamRequest.url.includes("/connected_accounts?")) return jsonResponse({ items: [{ id: "ca_gmail1", status: "ACTIVE", toolkit: { slug: "gmail" } }] });
    if (upstreamRequest.method === "DELETE") return jsonResponse({ error: { message: "internal" } }, 500);
    return defaultComposioResponder(upstreamRequest);
  };
  const response = await worker.fetch(workerRequest("/agent/integrations/disconnect", "POST", appTokenHeaders, { accountId: "ca_gmail1" }), env as any);
  expect(response.status).toBe(502);
});
