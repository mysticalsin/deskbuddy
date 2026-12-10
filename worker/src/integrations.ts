/**
 * Third-party app integrations for the Deskbuddy agent harness, backed by Composio.
 *
 *   POST /agent/composio/session          → {url, headers}: an MCP endpoint for this user's Composio session
 *   POST /agent/composio/mcp/<url>/<sig>  → signed MCP Streamable HTTP proxy to that session (see below)
 *   GET  /agent/integrations              → supported toolkits with this user's connected accounts
 *   POST /agent/integrations/connect      → {toolkit} → {redirectUrl} (OAuth link)
 *   POST /agent/integrations/disconnect   → {accountId} → {ok:true}
 *
 * Every route runs after `authorizeRequest` in index.ts. The Composio user id is the
 * Supabase JWT `sub` when the request carries a valid access token, else "local-app-user"
 * (the request was authorised by the app token only). Without COMPOSIO_API_KEY every
 * route answers 503. Upstream failures become 502 `{error}` with only the HTTP status:
 * Composio's bodies are logged (with the key redacted) but never returned to the app.
 *
 * Why the MCP proxy: a Composio session's MCP URL only accepts the project API key
 * (`x-api-key`), which can reach every user's connected accounts. Handing it to the app
 * would leak it, so the session route returns a worker URL instead. That URL carries the
 * upstream MCP URL plus an HMAC (keyed by COMPOSIO_API_KEY) over (user id, upstream URL),
 * so a caller can only reach sessions minted for their own user id, and the worker adds
 * the key server-side. The harness calls it with the app's normal worker auth headers.
 *
 * Composio REST API v3.1 (base https://backend.composio.dev/api/v3.1, header `x-api-key`):
 *   - POST /tool_router/session
 *     https://docs.composio.dev/reference/api-reference/tool-router/postToolRouterSession
 *   - POST /tool_router/session/{session_id}/link (auto-creates a Composio-managed auth config)
 *     https://docs.composio.dev/reference/api-reference/tool-router/postToolRouterSessionBySessionIdLink
 *   - GET /connected_accounts?user_ids=…&connected_account_ids=…&limit=…&cursor=…
 *     https://docs.composio.dev/reference/api-reference/connected-accounts/getConnectedAccounts
 *   - DELETE /connected_accounts/{nanoid}
 *     https://docs.composio.dev/reference/api-reference/connected-accounts/deleteConnectedAccountsByNanoid
 *   - POST /toolkits/multi (names + logos)
 *     https://docs.composio.dev/reference/api-reference/toolkits/postToolkitsMulti
 *   - Session MCP auth (`x-api-key` only, no per-user header)
 *     https://docs.composio.dev/docs/sessions-via-mcp.md
 */

import { verifySupabaseAccessToken, type AuthEnv } from "./auth";

export interface IntegrationsEnv extends AuthEnv {
  /** Composio project API key. Optional: every integrations route returns 503 without it. */
  COMPOSIO_API_KEY?: string;
}

export const COMPOSIO_SESSION_PATH = "/agent/composio/session";
export const COMPOSIO_MCP_PROXY_PATH_PREFIX = "/agent/composio/mcp/";
export const INTEGRATIONS_LIST_PATH = "/agent/integrations";
export const INTEGRATIONS_CONNECT_PATH = "/agent/integrations/connect";
export const INTEGRATIONS_DISCONNECT_PATH = "/agent/integrations/disconnect";

export const COMPOSIO_API_BASE_URL = "https://backend.composio.dev/api/v3.1";
export const LOCAL_APP_USER_ID = "local-app-user";
export const INTEGRATIONS_NOT_CONFIGURED_MESSAGE = "Integrations are not configured.";

/** Toolkit slug → display name used when Composio's toolkit metadata is unavailable. Order = UI order. */
export const SUPPORTED_TOOLKIT_DISPLAY_NAMES: ReadonlyArray<readonly [string, string]> = [
  ["gmail", "Gmail"],
  ["outlook", "Outlook"],
  ["googledocs", "Google Docs"],
  ["googletasks", "Google Tasks"],
  ["googlecalendar", "Google Calendar"],
  ["dropbox", "Dropbox"],
  ["clickup", "ClickUp"],
  ["hubspot", "HubSpot"],
  ["jira", "Jira"],
  ["linear", "Linear"],
  ["microsoft_teams", "Microsoft Teams"],
  ["salesforce", "Salesforce"],
  ["notion", "Notion"],
  ["slack", "Slack"],
  ["github", "GitHub"],
];
export const SUPPORTED_TOOLKIT_SLUGS: string[] = SUPPORTED_TOOLKIT_DISPLAY_NAMES.map(([toolkitSlug]) => toolkitSlug);

/** Composio connected-account ids are nanoids (e.g. `ca_…`); this also keeps them safe inside a URL path. */
const CONNECTED_ACCOUNT_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
/** Statuses of an OAuth flow the user started but has not finished; not shown as accounts. */
const PENDING_CONNECTED_ACCOUNT_STATUSES = new Set(["INITIALIZING", "INITIATED"]);
const ACTIVE_CONNECTED_ACCOUNT_STATUS = "ACTIVE";
const CONNECTED_ACCOUNTS_PAGE_LIMIT = 100;
const MAXIMUM_CONNECTED_ACCOUNT_PAGES = 5;
const COMPOSIO_REST_TIMEOUT_MILLISECONDS = 15_000;
const MAXIMUM_MCP_PROXY_REQUEST_BODY_BYTES = 5 * 1024 * 1024;
const MCP_PROXY_SIGNATURE_CONTEXT = "deskbuddy-composio-mcp-v1";
/** MCP Streamable HTTP headers forwarded in each direction; nothing else (no caller credentials) crosses. */
const FORWARDED_MCP_REQUEST_HEADER_NAMES = ["content-type", "accept", "mcp-session-id", "mcp-protocol-version", "last-event-id"];
const FORWARDED_MCP_RESPONSE_HEADER_NAMES = ["content-type", "mcp-session-id"];

export interface IntegrationAccount {
  id: string;
  label?: string;
  status: string;
}

export interface IntegrationSummary {
  toolkit: string;
  name: string;
  logoUrl?: string;
  connected: boolean;
  accounts: IntegrationAccount[];
}

/** A failed Composio call; `upstreamStatus` is 0 for network errors and timeouts. */
class ComposioUpstreamError extends Error {
  constructor(readonly operationName: string, readonly upstreamStatus: number) {
    super(`${operationName} failed (${upstreamStatus === 0 ? "network error" : `HTTP ${upstreamStatus}`})`);
  }
}

function integrationsJsonError(message: string, status: number): Response {
  return Response.json({ error: message }, { status });
}

export function isIntegrationsPath(pathname: string): boolean {
  return (
    pathname === COMPOSIO_SESSION_PATH ||
    pathname === INTEGRATIONS_LIST_PATH ||
    pathname === INTEGRATIONS_CONNECT_PATH ||
    pathname === INTEGRATIONS_DISCONNECT_PATH ||
    pathname.startsWith(COMPOSIO_MCP_PROXY_PATH_PREFIX)
  );
}

/** index.ts only lets POST through, except for this one read-only route. */
export function isIntegrationsGetRoute(method: string, pathname: string): boolean {
  return method === "GET" && pathname === INTEGRATIONS_LIST_PATH;
}

// ── User id ───────────────────────────────────────────────────────────────

/**
 * The Supabase `sub` when the request carries a valid access token, else LOCAL_APP_USER_ID.
 * authorizeRequest has already admitted the request; this only decides whose Composio data it sees.
 */
export async function resolveIntegrationsUserId(request: Request, env: IntegrationsEnv): Promise<string> {
  const isSupabaseVerificationConfigured = Boolean(env.SUPABASE_JWT_SECRET) || Boolean(env.SUPABASE_JWKS_URL);
  if (!isSupabaseVerificationConfigured) return LOCAL_APP_USER_ID;

  const authorizationHeader = request.headers.get("authorization") ?? "";
  const bearerMatch = /^Bearer\s+(\S+)$/i.exec(authorizationHeader.trim());
  if (!bearerMatch) return LOCAL_APP_USER_ID;

  const verifiedClaims = await verifySupabaseAccessToken(bearerMatch[1], env);
  return verifiedClaims?.sub ?? LOCAL_APP_USER_ID;
}

// ── Router ────────────────────────────────────────────────────────────────

export async function handleIntegrationsRequest(request: Request, env: IntegrationsEnv): Promise<Response> {
  const requestPathname = new URL(request.url).pathname;
  const composioApiKey = env.COMPOSIO_API_KEY;
  if (!composioApiKey) {
    return integrationsJsonError(INTEGRATIONS_NOT_CONFIGURED_MESSAGE, 503);
  }

  const expectedMethod = requestPathname === INTEGRATIONS_LIST_PATH ? "GET" : "POST";
  if (request.method !== expectedMethod) {
    return integrationsJsonError("Method not allowed", 405);
  }

  const composioUserId = await resolveIntegrationsUserId(request, env);

  try {
    if (requestPathname === COMPOSIO_SESSION_PATH) {
      return await handleComposioSession(request, composioApiKey, composioUserId);
    }
    if (requestPathname === INTEGRATIONS_LIST_PATH) {
      return await handleListIntegrations(composioApiKey, composioUserId);
    }
    if (requestPathname === INTEGRATIONS_CONNECT_PATH) {
      return await handleConnectIntegration(request, composioApiKey, composioUserId);
    }
    if (requestPathname === INTEGRATIONS_DISCONNECT_PATH) {
      return await handleDisconnectIntegration(request, composioApiKey, composioUserId);
    }
    return await handleComposioMcpProxy(request, requestPathname, composioApiKey, composioUserId);
  } catch (error) {
    if (error instanceof ComposioUpstreamError) {
      return integrationsJsonError(`Composio ${error.message}`, 502);
    }
    throw error;
  }
}

// ── Composio REST helper ──────────────────────────────────────────────────

async function callComposio(
  operationName: string,
  composioApiKey: string,
  method: "GET" | "POST" | "DELETE",
  pathAndQuery: string,
  requestBody?: unknown
): Promise<any> {
  const requestHeaders: Record<string, string> = { "x-api-key": composioApiKey, accept: "application/json" };
  if (requestBody !== undefined) requestHeaders["content-type"] = "application/json";

  let upstreamResponse: Response;
  try {
    upstreamResponse = await fetch(`${COMPOSIO_API_BASE_URL}${pathAndQuery}`, {
      method,
      headers: requestHeaders,
      body: requestBody === undefined ? undefined : JSON.stringify(requestBody),
      signal: AbortSignal.timeout(COMPOSIO_REST_TIMEOUT_MILLISECONDS),
    });
  } catch (networkError) {
    console.error(`[integrations] ${operationName}: network error ${redactSecret(String(networkError), composioApiKey)}`);
    throw new ComposioUpstreamError(operationName, 0);
  }

  const upstreamBodyText = await upstreamResponse.text();
  if (!upstreamResponse.ok) {
    // Logged for operators only (redacted, truncated); the app gets the status alone.
    console.error(
      `[integrations] ${operationName}: Composio HTTP ${upstreamResponse.status}: ${redactSecret(upstreamBodyText.slice(0, 500), composioApiKey)}`
    );
    throw new ComposioUpstreamError(operationName, upstreamResponse.status);
  }
  if (!upstreamBodyText) return {};
  try {
    return JSON.parse(upstreamBodyText);
  } catch {
    console.error(`[integrations] ${operationName}: Composio returned non-JSON`);
    throw new ComposioUpstreamError(operationName, upstreamResponse.status);
  }
}

function redactSecret(text: string, secret: string): string {
  return secret ? text.split(secret).join("[redacted]") : text;
}

/** Creates a tool router session for this user limited to the supported toolkits. */
async function createComposioToolRouterSession(composioApiKey: string, composioUserId: string): Promise<{ sessionId: string; mcpUrl: string }> {
  const sessionResponse = await callComposio("session creation", composioApiKey, "POST", "/tool_router/session", {
    user_id: composioUserId,
    toolkits: { enable: SUPPORTED_TOOLKIT_SLUGS },
  });
  const sessionId = sessionResponse?.session_id;
  const mcpUrl = sessionResponse?.mcp?.url;
  if (typeof sessionId !== "string" || !sessionId || typeof mcpUrl !== "string" || !isComposioHostedUrl(mcpUrl)) {
    console.error("[integrations] session creation: response is missing session_id or a Composio-hosted mcp.url");
    throw new ComposioUpstreamError("session creation", 200);
  }
  return { sessionId, mcpUrl };
}

/** The proxy only ever sends the project key to Composio's own hosts. */
export function isComposioHostedUrl(candidateUrl: string): boolean {
  try {
    const parsedUrl = new URL(candidateUrl);
    const hostname = parsedUrl.hostname.toLowerCase();
    return parsedUrl.protocol === "https:" && (hostname === "composio.dev" || hostname.endsWith(".composio.dev"));
  } catch {
    return false;
  }
}

interface ComposioConnectedAccount {
  id?: unknown;
  status?: unknown;
  alias?: unknown;
  word_id?: unknown;
  is_disabled?: unknown;
  toolkit?: { slug?: unknown };
}

/** Every connected account of this user (all toolkits), following `next_cursor` for a few pages. */
async function listComposioConnectedAccounts(
  composioApiKey: string,
  composioUserId: string,
  onlyConnectedAccountId?: string
): Promise<ComposioConnectedAccount[]> {
  const collectedAccounts: ComposioConnectedAccount[] = [];
  let nextCursor: string | null = null;
  for (let pageIndex = 0; pageIndex < MAXIMUM_CONNECTED_ACCOUNT_PAGES; pageIndex++) {
    // Single-valued array filters only: the docs don't say whether arrays are repeated or comma-joined,
    // and one value reads the same either way. Toolkit filtering happens here instead.
    const queryParameters = new URLSearchParams({ user_ids: composioUserId, limit: String(CONNECTED_ACCOUNTS_PAGE_LIMIT) });
    if (onlyConnectedAccountId) queryParameters.set("connected_account_ids", onlyConnectedAccountId);
    if (nextCursor) queryParameters.set("cursor", nextCursor);

    const accountsPage = await callComposio("connected account listing", composioApiKey, "GET", `/connected_accounts?${queryParameters}`);
    const pageItems = Array.isArray(accountsPage?.items) ? (accountsPage.items as ComposioConnectedAccount[]) : [];
    collectedAccounts.push(...pageItems);

    nextCursor = typeof accountsPage?.next_cursor === "string" && accountsPage.next_cursor ? accountsPage.next_cursor : null;
    if (!nextCursor || pageItems.length === 0) break;
  }
  return collectedAccounts;
}

/** Toolkit slug → {name, logoUrl}. Cosmetic only, so a failure falls back to the built-in names. */
async function fetchSupportedToolkitMetadata(composioApiKey: string): Promise<Map<string, { name?: string; logoUrl?: string }>> {
  const metadataBySlug = new Map<string, { name?: string; logoUrl?: string }>();
  try {
    const toolkitsResponse = await callComposio("toolkit listing", composioApiKey, "POST", "/toolkits/multi", {
      toolkits: SUPPORTED_TOOLKIT_SLUGS,
      limit: SUPPORTED_TOOLKIT_SLUGS.length * 2,
    });
    const toolkitItems = Array.isArray(toolkitsResponse?.items) ? toolkitsResponse.items : [];
    for (const toolkitItem of toolkitItems) {
      if (typeof toolkitItem?.slug !== "string") continue;
      metadataBySlug.set(toolkitItem.slug, {
        name: typeof toolkitItem.name === "string" && toolkitItem.name ? toolkitItem.name : undefined,
        logoUrl: typeof toolkitItem.meta?.logo === "string" && toolkitItem.meta.logo ? toolkitItem.meta.logo : undefined,
      });
    }
  } catch (error) {
    if (!(error instanceof ComposioUpstreamError)) throw error;
  }
  return metadataBySlug;
}

// ── Routes ────────────────────────────────────────────────────────────────

async function handleComposioSession(request: Request, composioApiKey: string, composioUserId: string): Promise<Response> {
  const { mcpUrl } = await createComposioToolRouterSession(composioApiKey, composioUserId);
  const proxySignature = await signMcpProxyTarget(composioApiKey, composioUserId, mcpUrl);
  const workerOrigin = new URL(request.url).origin;
  const proxiedMcpUrl = `${workerOrigin}${COMPOSIO_MCP_PROXY_PATH_PREFIX}${base64UrlFromString(mcpUrl)}/${proxySignature}`;
  // No upstream credentials here: the app adds its own worker auth headers (same origin as WorkerBaseURL).
  return Response.json({ url: proxiedMcpUrl, headers: {} });
}

async function handleListIntegrations(composioApiKey: string, composioUserId: string): Promise<Response> {
  const [connectedAccounts, toolkitMetadataBySlug] = await Promise.all([
    listComposioConnectedAccounts(composioApiKey, composioUserId),
    fetchSupportedToolkitMetadata(composioApiKey),
  ]);

  const integrations: IntegrationSummary[] = SUPPORTED_TOOLKIT_DISPLAY_NAMES.map(([toolkitSlug, fallbackDisplayName]) => {
    const toolkitAccounts: IntegrationAccount[] = connectedAccounts
      .filter((connectedAccount) => connectedAccount.toolkit?.slug === toolkitSlug && typeof connectedAccount.id === "string")
      .filter((connectedAccount) => !PENDING_CONNECTED_ACCOUNT_STATUSES.has(String(connectedAccount.status)))
      .map((connectedAccount) => {
        const accountLabel =
          typeof connectedAccount.alias === "string" && connectedAccount.alias
            ? connectedAccount.alias
            : typeof connectedAccount.word_id === "string" && connectedAccount.word_id
              ? connectedAccount.word_id
              : undefined;
        const accountStatus = connectedAccount.is_disabled === true ? "DISABLED" : String(connectedAccount.status ?? "UNKNOWN");
        return { id: connectedAccount.id as string, ...(accountLabel ? { label: accountLabel } : {}), status: accountStatus };
      });

    const toolkitMetadata = toolkitMetadataBySlug.get(toolkitSlug);
    return {
      toolkit: toolkitSlug,
      name: toolkitMetadata?.name ?? fallbackDisplayName,
      ...(toolkitMetadata?.logoUrl ? { logoUrl: toolkitMetadata.logoUrl } : {}),
      connected: toolkitAccounts.some((toolkitAccount) => toolkitAccount.status === ACTIVE_CONNECTED_ACCOUNT_STATUS),
      accounts: toolkitAccounts,
    };
  });

  return Response.json({ integrations });
}

async function readJsonObjectBody(request: Request): Promise<Record<string, unknown> | null> {
  try {
    const parsedBody = await request.json();
    return parsedBody && typeof parsedBody === "object" && !Array.isArray(parsedBody) ? (parsedBody as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

async function handleConnectIntegration(request: Request, composioApiKey: string, composioUserId: string): Promise<Response> {
  const requestBody = await readJsonObjectBody(request);
  const requestedToolkit = requestBody?.toolkit;
  if (typeof requestedToolkit !== "string" || !SUPPORTED_TOOLKIT_SLUGS.includes(requestedToolkit)) {
    return integrationsJsonError(`\`toolkit\` must be one of: ${SUPPORTED_TOOLKIT_SLUGS.join(", ")}`, 400);
  }

  // The session link endpoint resolves (or auto-creates) the Composio-managed auth config for the toolkit.
  const { sessionId } = await createComposioToolRouterSession(composioApiKey, composioUserId);
  const linkResponse = await callComposio(
    "connection link",
    composioApiKey,
    "POST",
    `/tool_router/session/${encodeURIComponent(sessionId)}/link`,
    { toolkit: requestedToolkit }
  );
  const redirectUrl = linkResponse?.redirect_url;
  if (typeof redirectUrl !== "string" || !/^https:\/\//i.test(redirectUrl)) {
    console.error("[integrations] connection link: response has no https redirect_url");
    throw new ComposioUpstreamError("connection link", 200);
  }
  return Response.json({ redirectUrl });
}

async function handleDisconnectIntegration(request: Request, composioApiKey: string, composioUserId: string): Promise<Response> {
  const requestBody = await readJsonObjectBody(request);
  const requestedAccountId = requestBody?.accountId;
  if (typeof requestedAccountId !== "string" || !CONNECTED_ACCOUNT_ID_PATTERN.test(requestedAccountId)) {
    return integrationsJsonError("`accountId` must be a connected account id (letters, digits, _ or -)", 400);
  }

  // Ownership check: only delete an account that this user's own listing returns.
  const matchingAccounts = await listComposioConnectedAccounts(composioApiKey, composioUserId, requestedAccountId);
  const isOwnedByUser = matchingAccounts.some((connectedAccount) => connectedAccount.id === requestedAccountId);
  if (!isOwnedByUser) {
    return integrationsJsonError("Connected account not found", 404);
  }

  await callComposio("account deletion", composioApiKey, "DELETE", `/connected_accounts/${encodeURIComponent(requestedAccountId)}`);
  return Response.json({ ok: true });
}

// ── MCP proxy ─────────────────────────────────────────────────────────────

async function handleComposioMcpProxy(
  request: Request,
  requestPathname: string,
  composioApiKey: string,
  composioUserId: string
): Promise<Response> {
  const proxyPathSegments = requestPathname.slice(COMPOSIO_MCP_PROXY_PATH_PREFIX.length).split("/");
  if (proxyPathSegments.length !== 2) {
    return integrationsJsonError("Not found", 404);
  }
  const [encodedMcpUrl, providedSignature] = proxyPathSegments;

  let upstreamMcpUrl: string;
  try {
    upstreamMcpUrl = stringFromBase64Url(encodedMcpUrl);
  } catch {
    return integrationsJsonError("Not found", 404);
  }
  const expectedSignature = await signMcpProxyTarget(composioApiKey, composioUserId, upstreamMcpUrl);
  // A signature minted for another user (or a forged URL) fails here; the host check is defence in depth.
  if (!timingSafeStringEqual(providedSignature, expectedSignature) || !isComposioHostedUrl(upstreamMcpUrl)) {
    return integrationsJsonError("Forbidden", 403);
  }

  const declaredContentLength = Number(request.headers.get("content-length") ?? "0");
  if (declaredContentLength > MAXIMUM_MCP_PROXY_REQUEST_BODY_BYTES) {
    return integrationsJsonError("Request body is too large", 413);
  }
  const requestBodyBytes = new Uint8Array(await request.arrayBuffer());
  if (requestBodyBytes.byteLength > MAXIMUM_MCP_PROXY_REQUEST_BODY_BYTES) {
    return integrationsJsonError("Request body is too large", 413);
  }

  const upstreamHeaders: Record<string, string> = { "x-api-key": composioApiKey };
  for (const forwardedHeaderName of FORWARDED_MCP_REQUEST_HEADER_NAMES) {
    const headerValue = request.headers.get(forwardedHeaderName);
    if (headerValue) upstreamHeaders[forwardedHeaderName] = headerValue;
  }

  let upstreamResponse: Response;
  try {
    upstreamResponse = await fetch(upstreamMcpUrl, { method: "POST", headers: upstreamHeaders, body: requestBodyBytes });
  } catch (networkError) {
    console.error(`[integrations] MCP proxy: network error ${redactSecret(String(networkError), composioApiKey)}`);
    throw new ComposioUpstreamError("MCP request", 0);
  }
  if (!upstreamResponse.ok) {
    const upstreamBodyText = await upstreamResponse.text();
    console.error(`[integrations] MCP proxy: Composio HTTP ${upstreamResponse.status}: ${redactSecret(upstreamBodyText.slice(0, 500), composioApiKey)}`);
    throw new ComposioUpstreamError("MCP request", upstreamResponse.status);
  }

  // Stream JSON or SSE straight through, with the MCP session id so the client can continue the session.
  const responseHeaders = new Headers({ "cache-control": "no-cache" });
  for (const forwardedHeaderName of FORWARDED_MCP_RESPONSE_HEADER_NAMES) {
    const headerValue = upstreamResponse.headers.get(forwardedHeaderName);
    if (headerValue) responseHeaders.set(forwardedHeaderName, headerValue);
  }
  return new Response(upstreamResponse.body, { status: upstreamResponse.status, headers: responseHeaders });
}

/** HMAC-SHA256(COMPOSIO_API_KEY, context ‖ user id ‖ upstream MCP URL), base64url. */
async function signMcpProxyTarget(composioApiKey: string, composioUserId: string, upstreamMcpUrl: string): Promise<string> {
  const textEncoder = new TextEncoder();
  const hmacKey = await crypto.subtle.importKey("raw", textEncoder.encode(composioApiKey), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signedMessage = `${MCP_PROXY_SIGNATURE_CONTEXT}\n${composioUserId}\n${upstreamMcpUrl}`;
  const signatureBytes = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, textEncoder.encode(signedMessage)));
  return base64UrlFromBytes(signatureBytes);
}

function timingSafeStringEqual(left: string, right: string): boolean {
  const textEncoder = new TextEncoder();
  const leftBytes = textEncoder.encode(left);
  const rightBytes = textEncoder.encode(right);
  let difference = leftBytes.length ^ rightBytes.length;
  for (let index = 0; index < Math.max(leftBytes.length, rightBytes.length); index++) {
    difference |= (leftBytes[index] ?? 0) ^ (rightBytes[index] ?? 0);
  }
  return difference === 0;
}

function base64UrlFromBytes(bytes: Uint8Array): string {
  let binaryString = "";
  for (const byte of bytes) binaryString += String.fromCharCode(byte);
  return btoa(binaryString).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function base64UrlFromString(text: string): string {
  return base64UrlFromBytes(new TextEncoder().encode(text));
}

function stringFromBase64Url(base64UrlString: string): string {
  if (!/^[A-Za-z0-9_-]+$/.test(base64UrlString)) throw new Error("not base64url");
  const standardBase64 = base64UrlString.replace(/-/g, "+").replace(/_/g, "/");
  const paddedBase64 = standardBase64 + "=".repeat((4 - (standardBase64.length % 4)) % 4);
  const binaryString = atob(paddedBase64);
  const decodedBytes = Uint8Array.from(binaryString, (character) => character.charCodeAt(0));
  return new TextDecoder("utf-8", { fatal: true }).decode(decodedBytes);
}
