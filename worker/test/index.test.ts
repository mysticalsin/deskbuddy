import { expect, test, beforeEach } from "bun:test";
import worker from "../src/index.ts";

const env = { APP_TOKEN: "secret-token", ANTHROPIC_API_KEY: "k", ELEVENLABS_API_KEY: "k", ELEVENLABS_VOICE_ID: "v", ASSEMBLYAI_API_KEY: "k" };
let upstreamCalls: string[] = [];
beforeEach(() => {
  upstreamCalls = [];
  globalThis.fetch = (async (input: any) => {
    upstreamCalls.push(String(input));
    return new Response('{"ok":true}', { status: 200, headers: { "content-type": "application/json" } });
  }) as any;
});
const post = (path: string, headers: Record<string, string> = {}) =>
  new Request(`https://w.example${path}`, { method: "POST", headers, body: "{}" });

test("rejects non-POST", async () => {
  const response = await worker.fetch(new Request("https://w.example/chat", { method: "HEAD" }), env as any);
  expect(response.status).toBe(405);
});
test("rejects missing token without calling upstream", async () => {
  const response = await worker.fetch(post("/chat"), env as any);
  expect(response.status).toBe(401);
  expect(upstreamCalls.length).toBe(0);
});
test("rejects wrong token", async () => {
  const response = await worker.fetch(post("/chat", { "x-app-token": "secret-tokem" }), env as any);
  expect(response.status).toBe(401);
});
test("rejects token prefix", async () => {
  const response = await worker.fetch(post("/chat", { "x-app-token": "secret" }), env as any);
  expect(response.status).toBe(401);
});
test("refuses everything when APP_TOKEN unset", async () => {
  const response = await worker.fetch(post("/chat", { "x-app-token": "" }), { ...env, APP_TOKEN: "" } as any);
  expect(response.status).toBe(500);
  expect(upstreamCalls.length).toBe(0);
});
test("valid token proxies /chat to Anthropic", async () => {
  const response = await worker.fetch(post("/chat", { "x-app-token": "secret-token" }), env as any);
  expect(response.status).toBe(200);
  expect(upstreamCalls).toEqual(["https://api.anthropic.com/v1/messages"]);
});
test("valid token proxies /tts with configured voice", async () => {
  const response = await worker.fetch(post("/tts", { "x-app-token": "secret-token" }), env as any);
  expect(response.status).toBe(200);
  expect(upstreamCalls).toEqual(["https://api.elevenlabs.io/v1/text-to-speech/v"]);
});
test("valid token proxies /transcribe-token", async () => {
  const response = await worker.fetch(post("/transcribe-token", { "x-app-token": "secret-token" }), env as any);
  expect(response.status).toBe(200);
  expect(upstreamCalls[0]).toContain("streaming.assemblyai.com/v3/token");
});
test("unknown route 404 after auth", async () => {
  const response = await worker.fetch(post("/nope", { "x-app-token": "secret-token" }), env as any);
  expect(response.status).toBe(404);
});

// --- /realtime/session -------------------------------------------------------

type CapturedUpstreamRequest = { url: string; headers: Headers; bodyJSON: any };

/** Replaces fetch with a stub that records the upstream call and returns the given response. */
function mockOpenAIClientSecretUpstream(upstreamResponse: Response): CapturedUpstreamRequest[] {
  const capturedUpstreamRequests: CapturedUpstreamRequest[] = [];
  globalThis.fetch = (async (input: any, init: any) => {
    capturedUpstreamRequests.push({
      url: String(input),
      headers: new Headers(init?.headers),
      bodyJSON: init?.body ? JSON.parse(init.body) : undefined,
    });
    return upstreamResponse;
  }) as any;
  return capturedUpstreamRequests;
}

const realtimeEnv = { ...env, OPENAI_API_KEY: "sk-openai-test" };
const postRealtimeSession = (body: string, headers: Record<string, string> = { "x-app-token": "secret-token" }) =>
  new Request("https://w.example/realtime/session", { method: "POST", headers, body });
const successfulClientSecretResponse = () =>
  new Response(JSON.stringify({ value: "ek_test_secret", expires_at: 1765000000, session: { type: "realtime", model: "gpt-realtime" } }), {
    status: 200,
    headers: { "content-type": "application/json" },
  });

test("/realtime/session posts the expected client_secrets body and returns the minted secret", async () => {
  const capturedUpstreamRequests = mockOpenAIClientSecretUpstream(successfulClientSecretResponse());
  const response = await worker.fetch(postRealtimeSession(JSON.stringify({ voice: "cedar" })), realtimeEnv as any);

  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ client_secret: "ek_test_secret", expires_at: 1765000000, model: "gpt-realtime" });
  expect(capturedUpstreamRequests.length).toBe(1);
  expect(capturedUpstreamRequests[0].url).toBe("https://api.openai.com/v1/realtime/client_secrets");
  expect(capturedUpstreamRequests[0].headers.get("authorization")).toBe("Bearer sk-openai-test");
  expect(capturedUpstreamRequests[0].bodyJSON).toEqual({
    session: { type: "realtime", model: "gpt-realtime", audio: { output: { voice: "cedar" } } },
  });
});

test("/realtime/session defaults the voice to marin and honours REALTIME_MODEL", async () => {
  const capturedUpstreamRequests = mockOpenAIClientSecretUpstream(
    new Response(JSON.stringify({ value: "ek_other", expires_at: 1 }), { status: 200 })
  );
  const response = await worker.fetch(postRealtimeSession("{}"), { ...realtimeEnv, REALTIME_MODEL: "gpt-realtime-mini" } as any);

  expect(response.status).toBe(200);
  expect(capturedUpstreamRequests[0].bodyJSON.session.audio.output.voice).toBe("marin");
  expect(capturedUpstreamRequests[0].bodyJSON.session.model).toBe("gpt-realtime-mini");
  // The upstream omitted session.model, so the worker reports the model it asked for.
  expect((await response.json()).model).toBe("gpt-realtime-mini");
});

test("/realtime/session tolerates a non-JSON body and still uses the default voice", async () => {
  const capturedUpstreamRequests = mockOpenAIClientSecretUpstream(successfulClientSecretResponse());
  const response = await worker.fetch(postRealtimeSession("not json"), realtimeEnv as any);

  expect(response.status).toBe(200);
  expect(capturedUpstreamRequests[0].bodyJSON.session.audio.output.voice).toBe("marin");
});

test("/realtime/session passes upstream errors through with their status", async () => {
  const upstreamErrorBody = JSON.stringify({ error: { message: "Invalid voice", type: "invalid_request_error" } });
  mockOpenAIClientSecretUpstream(new Response(upstreamErrorBody, { status: 400 }));
  const response = await worker.fetch(postRealtimeSession(JSON.stringify({ voice: "nope" })), realtimeEnv as any);

  expect(response.status).toBe(400);
  expect(await response.text()).toBe(upstreamErrorBody);
});

test("/realtime/session still enforces the app token", async () => {
  const capturedUpstreamRequests = mockOpenAIClientSecretUpstream(successfulClientSecretResponse());
  const missingTokenResponse = await worker.fetch(postRealtimeSession("{}", {}), realtimeEnv as any);
  const wrongTokenResponse = await worker.fetch(postRealtimeSession("{}", { "x-app-token": "wrong" }), realtimeEnv as any);

  expect(missingTokenResponse.status).toBe(401);
  expect(wrongTokenResponse.status).toBe(401);
  expect(capturedUpstreamRequests.length).toBe(0);
});
