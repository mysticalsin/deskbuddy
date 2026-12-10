import { expect, test } from "bun:test";
import {
  AnthropicViaWorkerProvider,
  buildAnthropicMessages,
  ModelHttpError,
  OpenAIViaWorkerProvider,
  prepareAnthropicContentForEcho,
} from "../src/modelProviders.ts";
import type { ConversationItem, ModelCallRequest } from "../src/types.ts";

interface CapturedRequest {
  url: string;
  headers: Headers;
  body: any;
}

/** A fetch stub that returns the given SSE text split into small chunks (to exercise buffering). */
function sseFetchStub(serverSentEventsText: string, capturedRequests: CapturedRequest[], httpStatus = 200): typeof fetch {
  return (async (input: any, init: any) => {
    capturedRequests.push({ url: String(input), headers: new Headers(init.headers), body: JSON.parse(init.body) });
    if (httpStatus !== 200) return new Response('{"error":{"type":"overloaded_error"}}', { status: httpStatus });
    const encodedText = new TextEncoder().encode(serverSentEventsText);
    const chunkedStream = new ReadableStream<Uint8Array>({
      start(streamController) {
        for (let chunkStart = 0; chunkStart < encodedText.length; chunkStart += 7) streamController.enqueue(encodedText.slice(chunkStart, chunkStart + 7));
        streamController.close();
      },
    });
    return new Response(chunkedStream, { status: 200, headers: { "content-type": "text/event-stream" } });
  }) as any;
}

function sseEvent(eventPayload: Record<string, unknown>): string {
  return `event: ${eventPayload.type}\ndata: ${JSON.stringify(eventPayload)}\n\n`;
}

const sampleConversation: ConversationItem[] = [
  { kind: "user", contentParts: [{ type: "text", text: "Summarise invoices" }, { type: "image", mediaType: "image/png", base64Data: "iVBORw0KGgo=" }] },
  {
    kind: "assistant",
    visibleText: "",
    toolCalls: [{ callId: "toolu_1", toolName: "bash", toolInput: { command: "ls" } }],
    rawProviderOutput: {
      providerName: "anthropic",
      rawItems: [
        { type: "thinking", thinking: "plan", signature: "sig-abc" },
        { type: "tool_use", id: "toolu_1", name: "bash", input: { command: "ls" } },
      ],
    },
  },
  { kind: "tool_results", results: [{ callId: "toolu_1", toolName: "bash", isError: false, contentParts: [{ type: "text", text: "a.pdf" }] }], trailingUserContentParts: [{ type: "text", text: "steer" }] },
];

function modelCallRequest(overrides: Partial<ModelCallRequest> = {}): ModelCallRequest {
  return {
    model: "claude-sonnet-5-5",
    systemPrompt: "SYSTEM",
    tools: [
      { name: "bash", description: "run", inputSchema: { type: "object" } },
      { name: "write", description: "write", inputSchema: { type: "object" } },
    ],
    conversation: sampleConversation,
    purpose: "agent",
    abortSignal: new AbortController().signal,
    ...overrides,
  };
}

test("Anthropic: request goes to the worker with caching, adaptive thinking and fallbacks", async () => {
  const capturedRequests: CapturedRequest[] = [];
  const anthropicProvider = new AnthropicViaWorkerProvider(
    { base: "https://worker.example/", authHeaders: { "x-app-token": "app-token" } },
    sseFetchStub(sseEvent({ type: "message_start", message: { model: "claude-sonnet-5-5", usage: { input_tokens: 5 } } }) + sseEvent({ type: "message_delta", delta: { stop_reason: "end_turn" }, usage: { output_tokens: 1 } }), capturedRequests),
  );
  await anthropicProvider.callModel(modelCallRequest());
  const [capturedRequest] = capturedRequests;
  expect(capturedRequest.url).toBe("https://worker.example/agent/anthropic/v1/messages");
  expect(capturedRequest.headers.get("x-app-token")).toBe("app-token");
  expect(capturedRequest.headers.get("anthropic-beta")).toBe("server-side-fallback-2026-07-01");
  expect(capturedRequest.headers.get("x-api-key")).toBeNull();
  const requestBody = capturedRequest.body;
  expect(requestBody.model).toBe("claude-sonnet-5-5");
  expect(requestBody.stream).toBe(true);
  expect(requestBody.system).toEqual([{ type: "text", text: "SYSTEM", cache_control: { type: "ephemeral" } }]);
  expect(requestBody.tools[1].cache_control).toEqual({ type: "ephemeral" });
  expect(requestBody.tools[0].cache_control).toBeUndefined();
  expect(requestBody.cache_control).toEqual({ type: "ephemeral" });
  expect(requestBody.thinking).toEqual({ type: "adaptive", display: "summarized" });
  expect(requestBody.output_config).toEqual({ effort: "medium" });
  expect(requestBody.fallbacks).toBe("default");
  expect(requestBody.temperature).toBeUndefined();
  expect(requestBody.tool_choice).toBeUndefined();
  // Thinking blocks are echoed unchanged; tool results and steering share one user message.
  expect(requestBody.messages[1]).toEqual({ role: "assistant", content: sampleConversation[1].kind === "assistant" ? sampleConversation[1].rawProviderOutput!.rawItems : [] });
  expect(requestBody.messages[2].content[0]).toEqual({ type: "tool_result", tool_use_id: "toolu_1", is_error: false, content: [{ type: "text", text: "a.pdf" }] });
  expect(requestBody.messages[2].content[1]).toEqual({ type: "text", text: "steer" });
  expect(requestBody.messages[0].content[1]).toEqual({ type: "image", source: { type: "base64", media_type: "image/png", data: "iVBORw0KGgo=" } });

  await anthropicProvider.callModel(modelCallRequest({ purpose: "compaction", model: "claude-haiku-4-5" }));
  const compactionBody = capturedRequests[1].body;
  expect(compactionBody.tool_choice).toEqual({ type: "none" });
  expect(compactionBody.thinking).toBeUndefined();
  expect(compactionBody.fallbacks).toBeUndefined();
  expect(capturedRequests[1].headers.get("anthropic-beta")).toBeNull();
});

test("Anthropic: parses a streamed response with thinking, text and a tool call", async () => {
  const streamText =
    sseEvent({ type: "message_start", message: { model: "claude-sonnet-5-5", usage: { input_tokens: 120, cache_read_input_tokens: 900, cache_creation_input_tokens: 30, output_tokens: 1 } } }) +
    sseEvent({ type: "content_block_start", index: 0, content_block: { type: "thinking", thinking: "" } }) +
    sseEvent({ type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "Look in " } }) +
    sseEvent({ type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "Downloads." } }) +
    sseEvent({ type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: "sig-xyz" } }) +
    sseEvent({ type: "content_block_stop", index: 0 }) +
    sseEvent({ type: "content_block_start", index: 1, content_block: { type: "text", text: "" } }) +
    sseEvent({ type: "content_block_delta", index: 1, delta: { type: "text_delta", text: "Checking your files." } }) +
    sseEvent({ type: "content_block_stop", index: 1 }) +
    sseEvent({ type: "content_block_start", index: 2, content_block: { type: "tool_use", id: "toolu_9", name: "bash", input: {} } }) +
    sseEvent({ type: "content_block_delta", index: 2, delta: { type: "input_json_delta", partial_json: '{"comm' } }) +
    sseEvent({ type: "content_block_delta", index: 2, delta: { type: "input_json_delta", partial_json: 'and":"ls ~/Downloads"}' } }) +
    sseEvent({ type: "content_block_stop", index: 2 }) +
    sseEvent({ type: "message_delta", delta: { stop_reason: "tool_use" }, usage: { output_tokens: 77 } }) +
    sseEvent({ type: "message_stop" });
  const thinkingTexts: string[] = [];
  const visibleTexts: string[] = [];
  const anthropicProvider = new AnthropicViaWorkerProvider({ base: "https://worker.example", authHeaders: {} }, sseFetchStub(streamText, []));
  const modelCallResult = await anthropicProvider.callModel(
    modelCallRequest({ onThinkingText: (thinkingText) => thinkingTexts.push(thinkingText), onVisibleText: (visibleText) => visibleTexts.push(visibleText) }),
  );
  expect(modelCallResult.stopReason).toBe("tool_use");
  expect(modelCallResult.usage).toEqual({ inputTokens: 120, outputTokens: 77, cacheReadInputTokens: 900, cacheCreationInputTokens: 30 });
  expect(modelCallResult.assistantItem.toolCalls).toEqual([{ callId: "toolu_9", toolName: "bash", toolInput: { command: "ls ~/Downloads" }, toolInputParseError: undefined }]);
  expect(modelCallResult.assistantItem.visibleText).toBe("Checking your files.");
  expect(thinkingTexts).toEqual(["Look in Downloads."]);
  expect(visibleTexts).toEqual(["Checking your files."]);
  expect(modelCallResult.assistantItem.rawProviderOutput!.rawItems).toEqual([
    { type: "thinking", thinking: "Look in Downloads.", signature: "sig-xyz" },
    { type: "text", text: "Checking your files." },
    { type: "tool_use", id: "toolu_9", name: "bash", input: { command: "ls ~/Downloads" } },
  ]);
});

test("Anthropic: HTTP errors and stream errors surface as ModelHttpError", async () => {
  const failingProvider = new AnthropicViaWorkerProvider({ base: "https://worker.example", authHeaders: {} }, sseFetchStub("", [], 529));
  await expect(failingProvider.callModel(modelCallRequest())).rejects.toBeInstanceOf(ModelHttpError);
  const streamErrorProvider = new AnthropicViaWorkerProvider(
    { base: "https://worker.example", authHeaders: {} },
    sseFetchStub(sseEvent({ type: "error", error: { type: "overloaded_error", message: "busy" } }), []),
  );
  const streamError = await streamErrorProvider.callModel(modelCallRequest()).catch((caughtError) => caughtError);
  expect(streamError).toBeInstanceOf(ModelHttpError);
  expect(streamError.httpStatus).toBe(529);
});

test("Anthropic: after a mid-output fallback only text is echoed before the boundary", () => {
  const responseBlocks = [
    { type: "thinking", thinking: "", signature: "declined-model" },
    { type: "text", text: "Partial " },
    { type: "tool_use", id: "toolu_never_ran", name: "bash", input: {} },
    { type: "fallback", from: { model: "claude-sonnet-5-5" }, to: { model: "claude-sonnet-5" } },
    { type: "thinking", thinking: "", signature: "fallback-model" },
    { type: "tool_use", id: "toolu_ok", name: "read", input: { path: "a" } },
  ];
  const { echoBlocks, blocksAfterFallbackBoundary } = prepareAnthropicContentForEcho(responseBlocks);
  expect(echoBlocks.map((contentBlock) => contentBlock.type)).toEqual(["text", "fallback", "thinking", "tool_use"]);
  expect(blocksAfterFallbackBoundary.map((contentBlock) => contentBlock.id ?? contentBlock.type)).toEqual(["thinking", "toolu_ok"]);
});

test("Anthropic: consecutive user items merge so roles alternate", () => {
  const anthropicMessages = buildAnthropicMessages([
    { kind: "user", contentParts: [{ type: "text", text: "first" }] },
    { kind: "user", contentParts: [{ type: "text", text: "second" }] },
  ]);
  expect(anthropicMessages).toEqual([{ role: "user", content: [{ type: "text", text: "first" }, { type: "text", text: "second" }] }]);
});

test("OpenAI: request goes to the worker Responses route and output items are parsed", async () => {
  const capturedRequests: CapturedRequest[] = [];
  const streamText =
    sseEvent({ type: "response.output_item.done", item: { id: "rs_1", type: "reasoning", summary: [{ type: "summary_text", text: "Thinking about files" }], encrypted_content: "enc" } }) +
    sseEvent({ type: "response.output_item.done", item: { id: "msg_1", type: "message", role: "assistant", content: [{ type: "output_text", text: "Let me look." }] } }) +
    sseEvent({ type: "response.output_item.done", item: { id: "fc_1", type: "function_call", call_id: "call_1", name: "bash", arguments: '{"command":"ls"}' } }) +
    sseEvent({ type: "response.completed", response: { model: "gpt-5.2", usage: { input_tokens: 300, output_tokens: 40, input_tokens_details: { cached_tokens: 100 } } } });
  const thinkingTexts: string[] = [];
  const openAIProvider = new OpenAIViaWorkerProvider({ base: "https://worker.example", authHeaders: { authorization: "Bearer jwt" } }, sseFetchStub(streamText, capturedRequests));
  const modelCallResult = await openAIProvider.callModel(modelCallRequest({ model: "gpt-5.2", onThinkingText: (thinkingText) => thinkingTexts.push(thinkingText) }));

  expect(capturedRequests[0].url).toBe("https://worker.example/agent/openai/v1/responses");
  expect(capturedRequests[0].headers.get("authorization")).toBe("Bearer jwt");
  const requestBody = capturedRequests[0].body;
  expect(requestBody.instructions).toBe("SYSTEM");
  expect(requestBody.store).toBe(false);
  expect(requestBody.include).toEqual(["reasoning.encrypted_content"]);
  expect(requestBody.tools[0]).toMatchObject({ type: "function", name: "bash" });
  expect(requestBody.input).toContainEqual({ type: "function_call", call_id: "toolu_1", name: "bash", arguments: '{"command":"ls"}' });
  expect(requestBody.input).toContainEqual({ type: "function_call_output", call_id: "toolu_1", output: "a.pdf" });

  expect(modelCallResult.stopReason).toBe("tool_use");
  expect(modelCallResult.assistantItem.toolCalls).toEqual([{ callId: "call_1", toolName: "bash", toolInput: { command: "ls" } }]);
  expect(modelCallResult.assistantItem.visibleText).toBe("Let me look.");
  expect(modelCallResult.usage).toEqual({ inputTokens: 200, outputTokens: 40, cacheReadInputTokens: 100, cacheCreationInputTokens: 0 });
  expect(thinkingTexts).toEqual(["Thinking about files"]);
});
