import { expect, test, beforeEach } from "bun:test";
import worker from "../src/index.ts";

const env = {
  APP_TOKEN: "secret-token",
  ANTHROPIC_API_KEY: "anthropic-key",
  ELEVENLABS_API_KEY: "k",
  ELEVENLABS_VOICE_ID: "v",
  ASSEMBLYAI_API_KEY: "k",
  OPENAI_API_KEY: "k",
};

type CapturedUpstreamCall = { url: string; init: RequestInit };
let capturedUpstreamCalls: CapturedUpstreamCall[] = [];
let nextUpstreamResponse: () => Response;

const anthropicTextResponse = (text: string, stopReason = "end_turn") =>
  new Response(
    JSON.stringify({ type: "message", content: [{ type: "text", text }], stop_reason: stopReason }),
    { status: 200, headers: { "content-type": "application/json" } }
  );

beforeEach(() => {
  capturedUpstreamCalls = [];
  nextUpstreamResponse = () => anthropicTextResponse("Hello, world.");
  globalThis.fetch = (async (input: any, init: RequestInit = {}) => {
    capturedUpstreamCalls.push({ url: String(input), init });
    return nextUpstreamResponse();
  }) as any;
});

const postCleanup = (body: unknown, headers: Record<string, string> = { "x-app-token": "secret-token" }) =>
  new Request("https://w.example/dictation/cleanup", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

const upstreamBody = (callIndex = 0) => JSON.parse(String(capturedUpstreamCalls[callIndex].init.body));

test("cleanup: rejects missing token without calling upstream", async () => {
  const response = await worker.fetch(postCleanup({ text: "hi" }, {}), env as any);
  expect(response.status).toBe(401);
  expect(capturedUpstreamCalls.length).toBe(0);
});

test("cleanup: rejects wrong token without calling upstream", async () => {
  const response = await worker.fetch(postCleanup({ text: "hi" }, { "x-app-token": "secret-tokem" }), env as any);
  expect(response.status).toBe(401);
  expect(capturedUpstreamCalls.length).toBe(0);
});

test("cleanup: sends a non-streaming Messages request with the default model", async () => {
  const response = await worker.fetch(
    postCleanup({ text: "um hello world", language: "auto", dictionary: [] }),
    env as any
  );
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ text: "Hello, world." });

  expect(capturedUpstreamCalls.length).toBe(1);
  expect(capturedUpstreamCalls[0].url).toBe("https://api.anthropic.com/v1/messages");
  const upstreamHeaders = capturedUpstreamCalls[0].init.headers as Record<string, string>;
  expect(upstreamHeaders["x-api-key"]).toBe("anthropic-key");
  expect(upstreamHeaders["anthropic-version"]).toBe("2023-06-01");

  const body = upstreamBody();
  expect(body.model).toBe("claude-haiku-4-5");
  expect(body.stream).toBeUndefined();
  expect(typeof body.max_tokens).toBe("number");
  expect(typeof body.system).toBe("string");
  expect(body.system).toContain("filler");
  expect(body.messages).toEqual([{ role: "user", content: "<transcript>\num hello world\n</transcript>" }]);
});

test("cleanup: CLEANUP_MODEL overrides the default model", async () => {
  await worker.fetch(postCleanup({ text: "hello" }), { ...env, CLEANUP_MODEL: "claude-haiku-5-5" } as any);
  expect(upstreamBody().model).toBe("claude-haiku-5-5");
});

test("cleanup: dictionary entries and language reach the system prompt, sanitized", async () => {
  await worker.fetch(
    postCleanup({
      text: "ask clawed about desk buddy",
      language: "fr",
      dictionary: ["Claude", "Deskbuddy", "claude", "multi\nline", 42, "x".repeat(200)],
    }),
    env as any
  );
  const systemPrompt: string = upstreamBody().system;
  expect(systemPrompt).toContain("- Claude");
  expect(systemPrompt).toContain("- Deskbuddy");
  expect(systemPrompt).toContain("- multi line");
  expect(systemPrompt).not.toContain("- claude");
  expect(systemPrompt).not.toContain("x".repeat(200));
  expect(systemPrompt).toContain('"fr"');
});

test("cleanup: no dictionary section and no language line when not provided", async () => {
  await worker.fetch(postCleanup({ text: "hello", language: "auto" }), env as any);
  const systemPrompt: string = upstreamBody().system;
  expect(systemPrompt).not.toContain("personal dictionary");
  expect(systemPrompt).not.toContain("dictation language");
});

test("cleanup: upstream error becomes 502 with the upstream message", async () => {
  nextUpstreamResponse = () =>
    new Response(JSON.stringify({ type: "error", error: { type: "overloaded_error", message: "Overloaded" } }), {
      status: 529,
      headers: { "content-type": "application/json" },
    });
  const response = await worker.fetch(postCleanup({ text: "hello" }), env as any);
  expect(response.status).toBe(502);
  const responseBody = (await response.json()) as { error: string };
  expect(responseBody.error).toContain("Overloaded");
  expect(responseBody.error).toContain("529");
});

test("cleanup: truncated upstream output is a 502 so the app keeps the raw text", async () => {
  nextUpstreamResponse = () => anthropicTextResponse("Hello, wor", "max_tokens");
  const response = await worker.fetch(postCleanup({ text: "hello world" }), env as any);
  expect(response.status).toBe(502);
});

test("cleanup: only text blocks are returned", async () => {
  nextUpstreamResponse = () =>
    new Response(
      JSON.stringify({
        content: [{ type: "thinking", thinking: "" }, { type: "text", text: "  Fixed text.  " }],
        stop_reason: "end_turn",
      }),
      { status: 200, headers: { "content-type": "application/json" } }
    );
  const response = await worker.fetch(postCleanup({ text: "fixed text" }), env as any);
  expect(await response.json()).toEqual({ text: "Fixed text." });
});

test("cleanup: invalid body is a 400 without calling upstream", async () => {
  const notJSONResponse = await worker.fetch(postCleanup("not json"), env as any);
  expect(notJSONResponse.status).toBe(400);
  const missingTextResponse = await worker.fetch(postCleanup({ language: "en" }), env as any);
  expect(missingTextResponse.status).toBe(400);
  expect(capturedUpstreamCalls.length).toBe(0);
});

test("cleanup: blank text short-circuits without calling upstream", async () => {
  const response = await worker.fetch(postCleanup({ text: "   " }), env as any);
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ text: "" });
  expect(capturedUpstreamCalls.length).toBe(0);
});
