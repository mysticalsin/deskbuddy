/**
 * Model proxy for the Deskbuddy background agent runner (the harness).
 *
 *   POST /agent/anthropic/v1/messages → api.anthropic.com/v1/messages  (streams through)
 *   POST /agent/openai/v1/responses   → api.openai.com/v1/responses    (streams through)
 *
 * The caller is already authenticated by index.ts (app token or Supabase JWT)
 * before these handlers run. The request body is forwarded byte-for-byte after
 * three checks: size (≤ 20 MB, else 413), JSON with a string `model` (else 400)
 * and the model allow-list (else 403). Only allow-listed `anthropic-beta` flags
 * are forwarded; the caller's own auth headers never go upstream.
 */

export interface AgentProxyEnv {
  ANTHROPIC_API_KEY: string;
  OPENAI_API_KEY: string;
  /** Optional comma list of allowed models; `*` at the end of an entry matches a prefix. Default: claude-*, gpt-*. */
  AGENT_ALLOWED_MODELS?: string;
}

export const AGENT_ANTHROPIC_MESSAGES_PATH = "/agent/anthropic/v1/messages";
export const AGENT_OPENAI_RESPONSES_PATH = "/agent/openai/v1/responses";
export const MAXIMUM_AGENT_REQUEST_BODY_BYTES = 20 * 1024 * 1024;
export const AGENT_ANTHROPIC_API_VERSION = "2026-10-21";
const DEFAULT_ALLOWED_AGENT_MODEL_PATTERNS = ["claude-*", "gpt-*"];

/** Beta flags the harness may use; anything else the caller sends is dropped. */
export const ALLOWED_ANTHROPIC_BETA_FLAGS = new Set([
  "server-side-fallback-2026-07-01",
  "fallback-credit-2026-07-01",
  "context-management-2025-06-27",
  "compact-2026-01-12",
  "thinking-display-updates-2026-08-18",
  "thinking-binding-controls-2026-08-01",
  "mid-conversation-system-clear-at-2026-08-21",
  "mid-conversation-output-config-2026-07-01",
  "task-budgets-2026-03-13",
]);

function agentProxyJsonError(message: string, status: number): Response {
  return new Response(JSON.stringify({ error: message }), { status, headers: { "content-type": "application/json" } });
}

export function isAgentProxyPath(pathname: string): boolean {
  return pathname === AGENT_ANTHROPIC_MESSAGES_PATH || pathname === AGENT_OPENAI_RESPONSES_PATH;
}

export function isAgentModelAllowed(model: string, env: AgentProxyEnv): boolean {
  const configuredPatterns = (env.AGENT_ALLOWED_MODELS ?? "")
    .split(",")
    .map((configuredPattern) => configuredPattern.trim())
    .filter(Boolean);
  const allowedModelPatterns = configuredPatterns.length > 0 ? configuredPatterns : DEFAULT_ALLOWED_AGENT_MODEL_PATTERNS;
  return allowedModelPatterns.some((allowedModelPattern) =>
    allowedModelPattern.endsWith("*") ? model.startsWith(allowedModelPattern.slice(0, -1)) : model === allowedModelPattern
  );
}

export function filterAnthropicBetaHeader(requestedBetaHeader: string | null): string | undefined {
  if (!requestedBetaHeader) return undefined;
  const forwardedBetaFlags = requestedBetaHeader
    .split(",")
    .map((requestedBetaFlag) => requestedBetaFlag.trim())
    .filter((requestedBetaFlag) => ALLOWED_ANTHROPIC_BETA_FLAGS.has(requestedBetaFlag));
  return forwardedBetaFlags.length > 0 ? [...new Set(forwardedBetaFlags)].join(",") : undefined;
}

/** Reads the body, giving up as soon as it passes the limit (so a missing or false Content-Length can't bypass it). */
async function readRequestBodyWithinLimit(request: Request): Promise<Uint8Array | null> {
  const declaredContentLength = Number(request.headers.get("content-length") ?? "0");
  if (declaredContentLength > MAXIMUM_AGENT_REQUEST_BODY_BYTES) return null;
  if (!request.body) return new Uint8Array();

  const bodyReader = request.body.getReader();
  const receivedChunks: Uint8Array[] = [];
  let receivedByteCount = 0;
  while (true) {
    const { value: receivedChunk, done: bodyFinished } = await bodyReader.read();
    if (bodyFinished) break;
    receivedByteCount += receivedChunk.byteLength;
    if (receivedByteCount > MAXIMUM_AGENT_REQUEST_BODY_BYTES) {
      await bodyReader.cancel();
      return null;
    }
    receivedChunks.push(receivedChunk);
  }
  const requestBodyBytes = new Uint8Array(receivedByteCount);
  let writeOffset = 0;
  for (const receivedChunk of receivedChunks) {
    requestBodyBytes.set(receivedChunk, writeOffset);
    writeOffset += receivedChunk.byteLength;
  }
  return requestBodyBytes;
}

export async function handleAgentProxyRequest(request: Request, env: AgentProxyEnv): Promise<Response> {
  const requestPath = new URL(request.url).pathname;

  const requestBodyBytes = await readRequestBodyWithinLimit(request);
  if (requestBodyBytes === null) {
    return agentProxyJsonError(`Request body is larger than ${MAXIMUM_AGENT_REQUEST_BODY_BYTES} bytes`, 413);
  }

  let requestedModel: unknown;
  try {
    requestedModel = (JSON.parse(new TextDecoder().decode(requestBodyBytes)) as { model?: unknown })?.model;
  } catch {
    return agentProxyJsonError("Request body must be JSON", 400);
  }
  if (typeof requestedModel !== "string" || requestedModel === "") {
    return agentProxyJsonError("`model` must be a non-empty string", 400);
  }
  if (!isAgentModelAllowed(requestedModel, env)) {
    return agentProxyJsonError(`Model "${requestedModel}" is not allowed`, 403);
  }

  let upstreamUrl: string;
  const upstreamHeaders: Record<string, string> = { "content-type": "application/json" };
  if (requestPath === AGENT_ANTHROPIC_MESSAGES_PATH) {
    if (!env.ANTHROPIC_API_KEY) return agentProxyJsonError("ANTHROPIC_API_KEY is not configured", 500);
    upstreamUrl = "https://api.anthropic.com/v1/messages";
    upstreamHeaders["x-api-key"] = env.ANTHROPIC_API_KEY;
    upstreamHeaders["anthropic-version"] = AGENT_ANTHROPIC_API_VERSION;
    const forwardedBetaHeader = filterAnthropicBetaHeader(request.headers.get("anthropic-beta"));
    if (forwardedBetaHeader) upstreamHeaders["anthropic-beta"] = forwardedBetaHeader;
  } else {
    if (!env.OPENAI_API_KEY) return agentProxyJsonError("OPENAI_API_KEY is not configured", 500);
    upstreamUrl = "https://api.openai.com/v1/responses";
    upstreamHeaders.authorization = `Bearer ${env.OPENAI_API_KEY}`;
  }

  const upstreamResponse = await fetch(upstreamUrl, { method: "POST", headers: upstreamHeaders, body: requestBodyBytes });
  if (!upstreamResponse.ok) {
    console.error(`[${requestPath}] upstream error ${upstreamResponse.status} for model ${requestedModel}`);
  }

  // Stream the upstream body straight through (SSE on success, JSON error otherwise), keeping its status.
  return new Response(upstreamResponse.body, {
    status: upstreamResponse.status,
    headers: {
      "content-type": upstreamResponse.headers.get("content-type") || "text/event-stream",
      "cache-control": "no-cache",
    },
  });
}
