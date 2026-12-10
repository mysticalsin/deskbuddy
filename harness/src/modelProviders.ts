import type {
  AssistantConversationItem,
  ConversationItem,
  ModelCallRequest,
  ModelCallResult,
  ModelProvider,
  ModelStopReason,
  ModelUsage,
  ToolCallRequest,
  UserContentPart,
  WorkerConnection,
} from "./types.ts";

/**
 * Model providers. Both talk to the Deskbuddy worker, which holds the real API
 * keys and forwards to the vendor:
 *   claude-*        → POST {worker}/agent/anthropic/v1/messages  (Anthropic Messages, SSE)
 *   gpt-* / o<N>*   → POST {worker}/agent/openai/v1/responses    (OpenAI Responses, SSE)
 *
 * Raw HTTP rather than a vendor SDK: the harness never holds an API key (the
 * worker adds it and the `anthropic-version` header), it authenticates to the
 * worker with app-supplied headers, and it ships as one small compiled binary.
 */

export class ModelHttpError extends Error {
  readonly httpStatus: number;
  constructor(httpStatus: number, message: string) {
    super(message);
    this.httpStatus = httpStatus;
  }
}

const AGENT_MAXIMUM_OUTPUT_TOKENS = 64_000;
const COMPACTION_MAXIMUM_OUTPUT_TOKENS = 16_000;
/** Medium effort: the documented starting point for multistep agentic tool use. */
const AGENT_REASONING_EFFORT = "medium";
const SERVER_SIDE_FALLBACK_BETA = "server-side-fallback-2026-07-01";

// ── Server-sent events ─────────────────────────────────────────────────────

export interface ServerSentEvent {
  eventName: string;
  eventData: string;
}

export async function* readServerSentEvents(responseBody: ReadableStream<Uint8Array>): AsyncGenerator<ServerSentEvent> {
  const textDecoder = new TextDecoder();
  const streamReader = responseBody.getReader();
  let bufferedText = "";
  const parseEventBlock = (eventBlock: string): ServerSentEvent | undefined => {
    let eventName = "message";
    const dataLines: string[] = [];
    for (const eventLine of eventBlock.split(/\r?\n/)) {
      if (eventLine.startsWith("event:")) eventName = eventLine.slice(6).trim();
      else if (eventLine.startsWith("data:")) dataLines.push(eventLine.slice(5).replace(/^ /, ""));
    }
    return dataLines.length > 0 ? { eventName, eventData: dataLines.join("\n") } : undefined;
  };
  while (true) {
    const { value: receivedChunk, done: streamFinished } = await streamReader.read();
    if (streamFinished) break;
    bufferedText += textDecoder.decode(receivedChunk, { stream: true });
    let eventSeparatorMatch: RegExpMatchArray | null;
    while ((eventSeparatorMatch = bufferedText.match(/\r?\n\r?\n/)) && eventSeparatorMatch.index !== undefined) {
      const eventBlock = bufferedText.slice(0, eventSeparatorMatch.index);
      bufferedText = bufferedText.slice(eventSeparatorMatch.index + eventSeparatorMatch[0].length);
      const parsedEvent = parseEventBlock(eventBlock);
      if (parsedEvent) yield parsedEvent;
    }
  }
  const trailingEvent = parseEventBlock(bufferedText);
  if (trailingEvent) yield trailingEvent;
}

async function postToWorker(
  workerConnection: WorkerConnection,
  workerPath: string,
  requestBody: unknown,
  extraHeaders: Record<string, string>,
  abortSignal: AbortSignal,
  fetchImplementation: typeof fetch,
): Promise<Response> {
  const workerUrl = workerConnection.base.replace(/\/+$/, "") + workerPath;
  const response = await fetchImplementation(workerUrl, {
    method: "POST",
    headers: { ...workerConnection.authHeaders, ...extraHeaders, "content-type": "application/json", accept: "text/event-stream" },
    body: JSON.stringify(requestBody),
    signal: abortSignal,
  });
  if (!response.ok || !response.body) {
    const errorBody = await response.text().catch(() => "");
    throw new ModelHttpError(response.status, `Model request failed: HTTP ${response.status} ${errorBody.slice(0, 500)}`);
  }
  return response;
}

function parseToolInputJson(rawJsonText: string): Pick<ToolCallRequest, "toolInput" | "toolInputParseError"> {
  if (rawJsonText.trim() === "") return { toolInput: {} };
  try {
    const parsedInput = JSON.parse(rawJsonText);
    if (parsedInput && typeof parsedInput === "object" && !Array.isArray(parsedInput)) return { toolInput: parsedInput };
    return { toolInput: undefined, toolInputParseError: "Tool input must be a JSON object." };
  } catch (parseError) {
    return { toolInput: undefined, toolInputParseError: `Tool input was not valid JSON: ${String(parseError)}` };
  }
}

function emptyUsage(): ModelUsage {
  return { inputTokens: 0, outputTokens: 0, cacheReadInputTokens: 0, cacheCreationInputTokens: 0 };
}

// ── Anthropic ──────────────────────────────────────────────────────────────

/** Claude 4.6 and later take adaptive thinking and `output_config.effort`. */
export function claudeModelSupportsAdaptiveThinking(model: string): boolean {
  return /^claude-(fable|mythos|opus|sonnet|haiku)-(5|4-[6-9])/.test(model);
}

/** Models that accept server-side refusal fallbacks (`fallbacks: "default"`). */
export function claudeModelSupportsServerSideFallbacks(model: string): boolean {
  return ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"].includes(model);
}

function toAnthropicContentBlocks(contentParts: UserContentPart[]): unknown[] {
  return contentParts.map((contentPart) =>
    contentPart.type === "text"
      ? { type: "text", text: contentPart.text }
      : { type: "image", source: { type: "base64", media_type: contentPart.mediaType, data: contentPart.base64Data } },
  );
}

export function buildAnthropicMessages(conversation: ConversationItem[]): Array<{ role: "user" | "assistant"; content: unknown[] }> {
  const anthropicMessages: Array<{ role: "user" | "assistant"; content: unknown[] }> = [];
  const appendMessage = (role: "user" | "assistant", content: unknown[]) => {
    const previousMessage = anthropicMessages[anthropicMessages.length - 1];
    // Merge consecutive same-role messages (e.g. a new turn after a cancelled one) so roles alternate.
    if (previousMessage && previousMessage.role === role) previousMessage.content.push(...content);
    else anthropicMessages.push({ role, content: [...content] });
  };
  for (const conversationItem of conversation) {
    if (conversationItem.kind === "user") {
      appendMessage("user", toAnthropicContentBlocks(conversationItem.contentParts));
    } else if (conversationItem.kind === "assistant") {
      if (conversationItem.rawProviderOutput?.providerName === "anthropic" && conversationItem.rawProviderOutput.rawItems.length > 0) {
        appendMessage("assistant", conversationItem.rawProviderOutput.rawItems);
      } else {
        const synthesizedBlocks: unknown[] = [];
        if (conversationItem.visibleText) synthesizedBlocks.push({ type: "text", text: conversationItem.visibleText });
        for (const toolCall of conversationItem.toolCalls) {
          synthesizedBlocks.push({ type: "tool_use", id: toolCall.callId, name: toolCall.toolName, input: toolCall.toolInput ?? {} });
        }
        if (synthesizedBlocks.length === 0) synthesizedBlocks.push({ type: "text", text: "(no output)" });
        appendMessage("assistant", synthesizedBlocks);
      }
    } else {
      const toolResultBlocks = conversationItem.results.map((toolCallResult) => ({
        type: "tool_result",
        tool_use_id: toolCallResult.callId,
        is_error: toolCallResult.isError,
        content: toAnthropicContentBlocks(toolCallResult.contentParts),
      }));
      appendMessage("user", [...toolResultBlocks, ...toAnthropicContentBlocks(conversationItem.trailingUserContentParts)]);
    }
  }
  return anthropicMessages;
}

/**
 * After a mid-output server-side fallback, the blocks the declining model wrote
 * before the final `fallback` block must not be echoed (except text), and the
 * `fallback` block must stay where it is. Tool calls before the boundary never ran.
 */
export function prepareAnthropicContentForEcho(responseContentBlocks: any[]): { echoBlocks: any[]; blocksAfterFallbackBoundary: any[] } {
  let lastFallbackBlockIndex = -1;
  responseContentBlocks.forEach((contentBlock, blockIndex) => {
    if (contentBlock?.type === "fallback") lastFallbackBlockIndex = blockIndex;
  });
  if (lastFallbackBlockIndex < 0) return { echoBlocks: responseContentBlocks, blocksAfterFallbackBoundary: responseContentBlocks };
  const echoBlocks = responseContentBlocks.filter((contentBlock, blockIndex) => {
    if (blockIndex >= lastFallbackBlockIndex) return true;
    return contentBlock?.type === "text";
  });
  return { echoBlocks, blocksAfterFallbackBoundary: responseContentBlocks.slice(lastFallbackBlockIndex + 1) };
}

function mapAnthropicStopReason(rawStopReason: string | undefined): ModelStopReason {
  if (rawStopReason === "end_turn" || rawStopReason === "tool_use" || rawStopReason === "max_tokens" || rawStopReason === "refusal") return rawStopReason;
  if (rawStopReason === "stop_sequence" || rawStopReason === "pause_turn") return "end_turn";
  return "other";
}

export class AnthropicViaWorkerProvider implements ModelProvider {
  private readonly workerConnection: WorkerConnection;
  private readonly fetchImplementation: typeof fetch;

  constructor(workerConnection: WorkerConnection, fetchImplementation: typeof fetch = fetch) {
    this.workerConnection = workerConnection;
    this.fetchImplementation = fetchImplementation;
  }

  buildRequestBody(modelCallRequest: ModelCallRequest): Record<string, unknown> {
    const isCompactionCall = modelCallRequest.purpose === "compaction";
    const anthropicTools = modelCallRequest.tools.map((toolDefinition) => ({
      name: toolDefinition.name,
      description: toolDefinition.description,
      input_schema: toolDefinition.inputSchema,
    }));
    // Cache breakpoint on the last tool: tools render first, so this caches the whole tool list.
    if (anthropicTools.length > 0) (anthropicTools[anthropicTools.length - 1] as any).cache_control = { type: "ephemeral" };

    const requestBody: Record<string, unknown> = {
      model: modelCallRequest.model,
      max_tokens: isCompactionCall ? COMPACTION_MAXIMUM_OUTPUT_TOKENS : AGENT_MAXIMUM_OUTPUT_TOKENS,
      stream: true,
      // Explicit breakpoint on the static system prompt (tools + system prefix)…
      system: [{ type: "text", text: modelCallRequest.systemPrompt, cache_control: { type: "ephemeral" } }],
      tools: anthropicTools,
      messages: buildAnthropicMessages(modelCallRequest.conversation),
      // …plus automatic caching for the growing conversation tail.
      cache_control: { type: "ephemeral" },
    };
    // The compaction call keeps the same tools (so the cached prefix is reused) but must not call them.
    if (isCompactionCall && anthropicTools.length > 0) requestBody.tool_choice = { type: "none" };
    if (claudeModelSupportsAdaptiveThinking(modelCallRequest.model)) {
      requestBody.thinking = { type: "adaptive", display: "summarized" };
      requestBody.output_config = { effort: AGENT_REASONING_EFFORT };
    }
    if (claudeModelSupportsServerSideFallbacks(modelCallRequest.model)) requestBody.fallbacks = "default";
    return requestBody;
  }

  async callModel(modelCallRequest: ModelCallRequest): Promise<ModelCallResult> {
    const requestBody = this.buildRequestBody(modelCallRequest);
    const extraHeaders: Record<string, string> = {};
    if (requestBody.fallbacks) extraHeaders["anthropic-beta"] = SERVER_SIDE_FALLBACK_BETA;
    const response = await postToWorker(
      this.workerConnection,
      "/agent/anthropic/v1/messages",
      requestBody,
      extraHeaders,
      modelCallRequest.abortSignal,
      this.fetchImplementation,
    );

    const contentBlocksByIndex = new Map<number, any>();
    const partialToolInputJsonByIndex = new Map<number, string>();
    const usage = emptyUsage();
    let rawStopReason: string | undefined;
    let servedByModel: string | undefined;

    for await (const serverSentEvent of readServerSentEvents(response.body!)) {
      let eventPayload: any;
      try {
        eventPayload = JSON.parse(serverSentEvent.eventData);
      } catch {
        continue;
      }
      switch (eventPayload.type) {
        case "message_start": {
          servedByModel = eventPayload.message?.model;
          const startUsage = eventPayload.message?.usage ?? {};
          usage.inputTokens = startUsage.input_tokens ?? 0;
          usage.cacheReadInputTokens = startUsage.cache_read_input_tokens ?? 0;
          usage.cacheCreationInputTokens = startUsage.cache_creation_input_tokens ?? 0;
          usage.outputTokens = startUsage.output_tokens ?? 0;
          break;
        }
        case "content_block_start": {
          const startedBlock = structuredClone(eventPayload.content_block ?? {});
          if (startedBlock.type === "tool_use") partialToolInputJsonByIndex.set(eventPayload.index, "");
          contentBlocksByIndex.set(eventPayload.index, startedBlock);
          break;
        }
        case "content_block_delta": {
          const targetBlock = contentBlocksByIndex.get(eventPayload.index);
          const blockDelta = eventPayload.delta ?? {};
          if (!targetBlock) break;
          if (blockDelta.type === "text_delta") targetBlock.text = (targetBlock.text ?? "") + blockDelta.text;
          else if (blockDelta.type === "thinking_delta") targetBlock.thinking = (targetBlock.thinking ?? "") + blockDelta.thinking;
          else if (blockDelta.type === "signature_delta") targetBlock.signature = (targetBlock.signature ?? "") + blockDelta.signature;
          else if (blockDelta.type === "input_json_delta") {
            partialToolInputJsonByIndex.set(eventPayload.index, (partialToolInputJsonByIndex.get(eventPayload.index) ?? "") + blockDelta.partial_json);
          } else if (blockDelta.type === "citations_delta") {
            targetBlock.citations = [...(targetBlock.citations ?? []), blockDelta.citation];
          }
          break;
        }
        case "content_block_stop": {
          const finishedBlock = contentBlocksByIndex.get(eventPayload.index);
          if (!finishedBlock) break;
          if (finishedBlock.type === "tool_use") {
            const parsedInput = parseToolInputJson(partialToolInputJsonByIndex.get(eventPayload.index) ?? "");
            finishedBlock.input = parsedInput.toolInput ?? {};
            if (parsedInput.toolInputParseError) finishedBlock.__toolInputParseError = parsedInput.toolInputParseError;
          } else if (finishedBlock.type === "thinking" && finishedBlock.thinking) {
            modelCallRequest.onThinkingText?.(finishedBlock.thinking);
          } else if (finishedBlock.type === "text" && finishedBlock.text) {
            modelCallRequest.onVisibleText?.(finishedBlock.text);
          }
          break;
        }
        case "message_delta": {
          rawStopReason = eventPayload.delta?.stop_reason ?? rawStopReason;
          if (typeof eventPayload.usage?.output_tokens === "number") usage.outputTokens = eventPayload.usage.output_tokens;
          if (typeof eventPayload.usage?.input_tokens === "number") usage.inputTokens = eventPayload.usage.input_tokens;
          break;
        }
        case "error": {
          const streamErrorType = eventPayload.error?.type ?? "error";
          const pseudoHttpStatus = streamErrorType === "overloaded_error" ? 529 : streamErrorType === "rate_limit_error" ? 429 : 500;
          throw new ModelHttpError(pseudoHttpStatus, `Model stream error (${streamErrorType}): ${eventPayload.error?.message ?? ""}`);
        }
      }
    }

    const orderedContentBlocks = [...contentBlocksByIndex.entries()].sort(([leftIndex], [rightIndex]) => leftIndex - rightIndex).map(([, contentBlock]) => contentBlock);
    const toolCalls: ToolCallRequest[] = [];
    const { echoBlocks, blocksAfterFallbackBoundary } = prepareAnthropicContentForEcho(orderedContentBlocks);
    for (const contentBlock of blocksAfterFallbackBoundary) {
      if (contentBlock.type !== "tool_use") continue;
      toolCalls.push({
        callId: contentBlock.id,
        toolName: contentBlock.name,
        toolInput: contentBlock.__toolInputParseError ? undefined : contentBlock.input,
        toolInputParseError: contentBlock.__toolInputParseError,
      });
    }
    for (const contentBlock of orderedContentBlocks) delete contentBlock.__toolInputParseError;
    const visibleText = echoBlocks
      .filter((contentBlock) => contentBlock.type === "text")
      .map((contentBlock) => contentBlock.text ?? "")
      .join("\n")
      .trim();

    const assistantItem: AssistantConversationItem = {
      kind: "assistant",
      visibleText,
      toolCalls,
      rawProviderOutput: { providerName: "anthropic", rawItems: echoBlocks },
    };
    const stopReason = toolCalls.length > 0 && rawStopReason !== "refusal" ? "tool_use" : mapAnthropicStopReason(rawStopReason);
    return { assistantItem, stopReason, usage, servedByModel };
  }
}

// ── OpenAI Responses ───────────────────────────────────────────────────────

export function openAIModelIsReasoningModel(model: string): boolean {
  return /^o\d/.test(model) || /^gpt-5/.test(model);
}

function toOpenAIInputContent(contentParts: UserContentPart[]): unknown[] {
  return contentParts.map((contentPart) =>
    contentPart.type === "text"
      ? { type: "input_text", text: contentPart.text }
      : { type: "input_image", image_url: `data:${contentPart.mediaType};base64,${contentPart.base64Data}` },
  );
}

export function buildOpenAIInputItems(conversation: ConversationItem[]): unknown[] {
  const inputItems: unknown[] = [];
  for (const conversationItem of conversation) {
    if (conversationItem.kind === "user") {
      inputItems.push({ role: "user", content: toOpenAIInputContent(conversationItem.contentParts) });
    } else if (conversationItem.kind === "assistant") {
      if (conversationItem.rawProviderOutput?.providerName === "openai") {
        inputItems.push(...conversationItem.rawProviderOutput.rawItems);
      } else {
        if (conversationItem.visibleText) inputItems.push({ role: "assistant", content: conversationItem.visibleText });
        for (const toolCall of conversationItem.toolCalls) {
          inputItems.push({ type: "function_call", call_id: toolCall.callId, name: toolCall.toolName, arguments: JSON.stringify(toolCall.toolInput ?? {}) });
        }
      }
    } else {
      const imagePartsFromTools: UserContentPart[] = [];
      for (const toolCallResult of conversationItem.results) {
        const resultText = toolCallResult.contentParts
          .filter((contentPart): contentPart is Extract<UserContentPart, { type: "text" }> => contentPart.type === "text")
          .map((contentPart) => contentPart.text)
          .join("\n");
        const resultImages = toolCallResult.contentParts.filter((contentPart) => contentPart.type === "image");
        imagePartsFromTools.push(...resultImages);
        const outputText = (toolCallResult.isError ? "[error] " : "") + (resultText || (resultImages.length > 0 ? "(image attached below)" : "(no output)"));
        inputItems.push({ type: "function_call_output", call_id: toolCallResult.callId, output: outputText });
      }
      const followUpUserParts: UserContentPart[] = [...imagePartsFromTools, ...conversationItem.trailingUserContentParts];
      if (followUpUserParts.length > 0) inputItems.push({ role: "user", content: toOpenAIInputContent(followUpUserParts) });
    }
  }
  return inputItems;
}

export class OpenAIViaWorkerProvider implements ModelProvider {
  private readonly workerConnection: WorkerConnection;
  private readonly fetchImplementation: typeof fetch;

  constructor(workerConnection: WorkerConnection, fetchImplementation: typeof fetch = fetch) {
    this.workerConnection = workerConnection;
    this.fetchImplementation = fetchImplementation;
  }

  buildRequestBody(modelCallRequest: ModelCallRequest): Record<string, unknown> {
    const requestBody: Record<string, unknown> = {
      model: modelCallRequest.model,
      instructions: modelCallRequest.systemPrompt,
      input: buildOpenAIInputItems(modelCallRequest.conversation),
      tools: modelCallRequest.tools.map((toolDefinition) => ({
        type: "function",
        name: toolDefinition.name,
        description: toolDefinition.description,
        parameters: toolDefinition.inputSchema,
        strict: false,
      })),
      tool_choice: modelCallRequest.purpose === "compaction" ? "none" : "auto",
      stream: true,
      // Nothing is stored server-side; reasoning is carried forward as encrypted content instead.
      store: false,
      max_output_tokens: modelCallRequest.purpose === "compaction" ? COMPACTION_MAXIMUM_OUTPUT_TOKENS : AGENT_MAXIMUM_OUTPUT_TOKENS,
    };
    if (openAIModelIsReasoningModel(modelCallRequest.model)) {
      requestBody.reasoning = { effort: AGENT_REASONING_EFFORT, summary: "auto" };
      requestBody.include = ["reasoning.encrypted_content"];
    }
    return requestBody;
  }

  async callModel(modelCallRequest: ModelCallRequest): Promise<ModelCallResult> {
    const response = await postToWorker(
      this.workerConnection,
      "/agent/openai/v1/responses",
      this.buildRequestBody(modelCallRequest),
      {},
      modelCallRequest.abortSignal,
      this.fetchImplementation,
    );
    const outputItems: any[] = [];
    const usage = emptyUsage();
    let responseWasIncomplete = false;
    let servedByModel: string | undefined;

    for await (const serverSentEvent of readServerSentEvents(response.body!)) {
      let eventPayload: any;
      try {
        eventPayload = JSON.parse(serverSentEvent.eventData);
      } catch {
        continue;
      }
      if (eventPayload.type === "response.output_item.done") {
        const finishedItem = eventPayload.item ?? {};
        outputItems.push(finishedItem);
        if (finishedItem.type === "message") {
          const messageText = (finishedItem.content ?? []).filter((contentPart: any) => contentPart.type === "output_text").map((contentPart: any) => contentPart.text).join("");
          if (messageText) modelCallRequest.onVisibleText?.(messageText);
        } else if (finishedItem.type === "reasoning") {
          const summaryText = (finishedItem.summary ?? []).map((summaryPart: any) => summaryPart.text ?? "").join("\n").trim();
          if (summaryText) modelCallRequest.onThinkingText?.(summaryText);
        }
      } else if (eventPayload.type === "response.completed" || eventPayload.type === "response.incomplete") {
        responseWasIncomplete = eventPayload.type === "response.incomplete";
        const completedResponse = eventPayload.response ?? {};
        servedByModel = completedResponse.model;
        const cachedInputTokens = completedResponse.usage?.input_tokens_details?.cached_tokens ?? 0;
        usage.inputTokens = (completedResponse.usage?.input_tokens ?? 0) - cachedInputTokens;
        usage.cacheReadInputTokens = cachedInputTokens;
        usage.outputTokens = completedResponse.usage?.output_tokens ?? 0;
      } else if (eventPayload.type === "response.failed" || eventPayload.type === "error") {
        const failureMessage = eventPayload.response?.error?.message ?? eventPayload.message ?? "unknown error";
        throw new ModelHttpError(500, `Model stream error: ${failureMessage}`);
      }
    }

    const toolCalls: ToolCallRequest[] = outputItems
      .filter((outputItem) => outputItem.type === "function_call")
      .map((outputItem) => ({ callId: outputItem.call_id, toolName: outputItem.name, ...parseToolInputJson(outputItem.arguments ?? "") }));
    const visibleText = outputItems
      .filter((outputItem) => outputItem.type === "message")
      .flatMap((outputItem) => outputItem.content ?? [])
      .filter((contentPart: any) => contentPart.type === "output_text")
      .map((contentPart: any) => contentPart.text)
      .join("\n")
      .trim();
    const refused = outputItems.some((outputItem) => outputItem.type === "message" && (outputItem.content ?? []).some((contentPart: any) => contentPart.type === "refusal"));
    // Echo everything back except server item ids, which are meaningless with store:false (reasoning ids stay; encrypted reasoning needs them).
    const echoItems = outputItems.map((outputItem) => {
      if (outputItem.type === "reasoning") return outputItem;
      const { id: _unusedServerItemIdentifier, ...itemWithoutServerIdentifier } = outputItem;
      return itemWithoutServerIdentifier;
    });

    let stopReason: ModelStopReason = "end_turn";
    if (toolCalls.length > 0) stopReason = "tool_use";
    else if (refused) stopReason = "refusal";
    else if (responseWasIncomplete) stopReason = "max_tokens";

    return {
      assistantItem: { kind: "assistant", visibleText, toolCalls, rawProviderOutput: { providerName: "openai", rawItems: echoItems } },
      stopReason,
      usage,
      servedByModel,
    };
  }
}

// ── Routing ────────────────────────────────────────────────────────────────

export function isSupportedModelName(model: string): boolean {
  return model.startsWith("claude-") || model.startsWith("gpt-") || /^o\d/.test(model);
}

export function createModelProviderViaWorker(model: string, workerConnection: WorkerConnection): ModelProvider {
  if (model.startsWith("claude-")) return new AnthropicViaWorkerProvider(workerConnection);
  if (model.startsWith("gpt-") || /^o\d/.test(model)) return new OpenAIViaWorkerProvider(workerConnection);
  throw new Error(`Unsupported model "${model}": expected claude-*, gpt-* or o*`);
}
