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
