import { beforeEach, expect, test } from "bun:test";
import worker from "../src/index.ts";
import { MAXIMUM_AGENT_REQUEST_BODY_BYTES } from "../src/agentProxy.ts";

const env = {
  APP_TOKEN: "secret-token",
  ANTHROPIC_API_KEY: "sk-ant-test",
  OPENAI_API_KEY: "sk-openai-test",
  ELEVENLABS_API_KEY: "k",
  ELEVENLABS_VOICE_ID: "v",
  ASSEMBLYAI_API_KEY: "k",
};

interface CapturedUpstreamRequest {
  url: string;
  headers: Headers;
  bodyText: string;
}

const UPSTREAM_SSE_TEXT =
  'event: message_start\ndata: {"type":"message_start"}\n\n' +
  'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}\n\n' +
  'event: message_stop\ndata: {"type":"message_stop"}\n\n';

let capturedUpstreamRequests: CapturedUpstreamRequest[] = [];
let nextUpstreamResponseFactory: () => Response;

/** An upstream SSE body delivered in several chunks, like a real stream. */
function chunkedServerSentEventsResponse(serverSentEventsText: string): Response {
  const encodedText = new TextEncoder().encode(serverSentEventsText);
  const chunkedStream = new ReadableStream<Uint8Array>({
    start(streamController) {
      for (let chunkStart = 0; chunkStart < encodedText.length; chunkStart += 16) streamController.enqueue(encodedText.slice(chunkStart, chunkStart + 16));
      streamController.close();
    },
  });
  return new Response(chunkedStream, { status: 200, headers: { "content-type": "text/event-stream" } });
}

beforeEach(() => {
  capturedUpstreamRequests = [];
  nextUpstreamResponseFactory = () => chunkedServerSentEventsResponse(UPSTREAM_SSE_TEXT);
  globalThis.fetch = (async (input: any, init: any) => {
    capturedUpstreamRequests.push({
      url: String(input),
      headers: new Headers(init?.headers),
      bodyText: init?.body ? new TextDecoder().decode(init.body) : "",
    });
    return nextUpstreamResponseFactory();
  }) as any;
});

function agentRequest(routePath: string, requestBody: string, headers: Record<string, string> = { "x-app-token": "secret-token" }): Request {
  return new Request(`https://w.example${routePath}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: requestBody });
}

const anthropicBody = JSON.stringify({ model: "claude-sonnet-5-5", max_tokens: 1000, stream: true, messages: [{ role: "user", content: "hi" }] });
const openAIBody = JSON.stringify({ model: "gpt-5.2", stream: true, input: "hi" });

test("anthropic: streams the upstream SSE through with the worker's key and API version", async () => {
  const response = await worker.fetch(agentRequest("/agent/anthropic/v1/messages", anthropicBody), env as any);
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toBe("text/event-stream");
  expect(await response.text()).toBe(UPSTREAM_SSE_TEXT);

  expect(capturedUpstreamRequests.length).toBe(1);
  const [upstreamRequest] = capturedUpstreamRequests;
  expect(upstreamRequest.url).toBe("https://api.anthropic.com/v1/messages");
  expect(upstreamRequest.headers.get("x-api-key")).toBe("sk-ant-test");
  expect(upstreamRequest.headers.get("anthropic-version")).toBe("2026-10-21");
  expect(upstreamRequest.headers.get("anthropic-beta")).toBeNull();
  // The caller's credentials never go upstream; the body is forwarded unchanged.
  expect(upstreamRequest.headers.get("x-app-token")).toBeNull();
  expect(upstreamRequest.headers.get("authorization")).toBeNull();
  expect(upstreamRequest.bodyText).toBe(anthropicBody);
});

test("anthropic: only allow-listed beta flags are forwarded", async () => {
  await worker.fetch(
    agentRequest("/agent/anthropic/v1/messages", anthropicBody, { "x-app-token": "secret-token", "anthropic-beta": "server-side-fallback-2026-07-01, made-up-beta-2099-01-01,compact-2026-01-12" }),
    env as any,
  );
  expect(capturedUpstreamRequests[0].headers.get("anthropic-beta")).toBe("server-side-fallback-2026-07-01,compact-2026-01-12");

  await worker.fetch(agentRequest("/agent/anthropic/v1/messages", anthropicBody, { "x-app-token": "secret-token", "anthropic-beta": "made-up-beta-2099-01-01" }), env as any);
  expect(capturedUpstreamRequests[1].headers.get("anthropic-beta")).toBeNull();
});

test("openai: streams through to the Responses API with the worker's key", async () => {
  const response = await worker.fetch(agentRequest("/agent/openai/v1/responses", openAIBody), env as any);
  expect(response.status).toBe(200);
  expect(await response.text()).toBe(UPSTREAM_SSE_TEXT);
  expect(capturedUpstreamRequests[0].url).toBe("https://api.openai.com/v1/responses");
  expect(capturedUpstreamRequests[0].headers.get("authorization")).toBe("Bearer sk-openai-test");
  expect(capturedUpstreamRequests[0].headers.get("x-api-key")).toBeNull();
  expect(capturedUpstreamRequests[0].bodyText).toBe(openAIBody);
});

test("upstream errors pass through with their status and body", async () => {
  nextUpstreamResponseFactory = () => new Response('{"type":"error","error":{"type":"rate_limit_error"}}', { status: 429, headers: { "content-type": "application/json" } });
  const response = await worker.fetch(agentRequest("/agent/anthropic/v1/messages", anthropicBody), env as any);
  expect(response.status).toBe(429);
  expect(await response.text()).toContain("rate_limit_error");
});

test("model allow-list: defaults to claude-* and gpt-*, AGENT_ALLOWED_MODELS overrides", async () => {
  const modelBody = (model: unknown) => JSON.stringify({ model, messages: [] });

  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", modelBody("claude-haiku-5-5")), env as any)).status).toBe(200);
  expect((await worker.fetch(agentRequest("/agent/openai/v1/responses", modelBody("gpt-5.2")), env as any)).status).toBe(200);
  expect((await worker.fetch(agentRequest("/agent/openai/v1/responses", modelBody("o3")), env as any)).status).toBe(403);
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", modelBody("llama-4")), env as any)).status).toBe(403);
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", modelBody(42)), env as any)).status).toBe(400);
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", "not json"), env as any)).status).toBe(400);
  expect(capturedUpstreamRequests.length).toBe(2);

  const restrictedEnv = { ...env, AGENT_ALLOWED_MODELS: "claude-sonnet-5-5, gpt-5*" };
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", modelBody("claude-sonnet-5-5")), restrictedEnv as any)).status).toBe(200);
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", modelBody("claude-opus-5-5")), restrictedEnv as any)).status).toBe(403);
  expect((await worker.fetch(agentRequest("/agent/openai/v1/responses", modelBody("gpt-5.2-mini")), restrictedEnv as any)).status).toBe(200);
  expect((await worker.fetch(agentRequest("/agent/openai/v1/responses", modelBody("gpt-4.1")), restrictedEnv as any)).status).toBe(403);
});

test("auth is enforced before anything is forwarded", async () => {
  const missingTokenResponse = await worker.fetch(agentRequest("/agent/anthropic/v1/messages", anthropicBody, {}), env as any);
  const wrongTokenResponse = await worker.fetch(agentRequest("/agent/openai/v1/responses", openAIBody, { "x-app-token": "wrong" }), env as any);
  const unconfiguredResponse = await worker.fetch(agentRequest("/agent/anthropic/v1/messages", anthropicBody), { ...env, APP_TOKEN: "" } as any);
  expect(missingTokenResponse.status).toBe(401);
  expect(wrongTokenResponse.status).toBe(401);
  expect(unconfiguredResponse.status).toBe(500);
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("bodies over 20 MB get 413, by declared length or by actual size", async () => {
  const declaredTooLargeRequest = new Request("https://w.example/agent/anthropic/v1/messages", {
    method: "POST",
    headers: { "x-app-token": "secret-token", "content-length": String(MAXIMUM_AGENT_REQUEST_BODY_BYTES + 1) },
    body: anthropicBody,
  });
  expect((await worker.fetch(declaredTooLargeRequest, env as any)).status).toBe(413);

  const oversizedBody = JSON.stringify({ model: "claude-sonnet-5-5", padding: "x".repeat(MAXIMUM_AGENT_REQUEST_BODY_BYTES) });
  const oversizedResponse = await worker.fetch(agentRequest("/agent/anthropic/v1/messages", oversizedBody), env as any);
  expect(oversizedResponse.status).toBe(413);
  expect(capturedUpstreamRequests.length).toBe(0);

  // Just under the limit still goes through.
  const largeButAllowedBody = JSON.stringify({ model: "claude-sonnet-5-5", padding: "x".repeat(MAXIMUM_AGENT_REQUEST_BODY_BYTES - 100) });
  expect((await worker.fetch(agentRequest("/agent/anthropic/v1/messages", largeButAllowedBody), env as any)).status).toBe(200);
});

test("other /agent paths are not proxied", async () => {
  const response = await worker.fetch(agentRequest("/agent/anthropic/v1/complete", anthropicBody), env as any);
  expect(response.status).toBe(404);
  expect(capturedUpstreamRequests.length).toBe(0);
});
