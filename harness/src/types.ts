/**
 * Shared types for the Deskbuddy agent harness.
 *
 * The conversation is stored in a provider-neutral shape so one job can be
 * driven by Anthropic or OpenAI models. Assistant items also keep the raw
 * provider output, because both providers require their own reasoning blocks
 * (Anthropic thinking signatures, OpenAI encrypted reasoning) to be echoed back
 * unchanged on the next request.
 */

export type UserContentPart =
  | { type: "text"; text: string }
  | { type: "image"; mediaType: string; base64Data: string };

export interface ToolCallRequest {
  callId: string;
  toolName: string;
  /** Parsed JSON input. Undefined when the model produced unparsable JSON. */
  toolInput: Record<string, unknown> | undefined;
  /** Set when the input could not be parsed, so the loop can report it back. */
  toolInputParseError?: string;
}

export interface ToolCallResult {
  callId: string;
  toolName: string;
  isError: boolean;
  contentParts: UserContentPart[];
}

export type ModelProviderName = "anthropic" | "openai";

export interface UserConversationItem {
  kind: "user";
  contentParts: UserContentPart[];
}

export interface AssistantConversationItem {
  kind: "assistant";
  /** Visible text the model wrote in this response (joined). */
  visibleText: string;
  toolCalls: ToolCallRequest[];
  /** Raw provider output to echo back verbatim when the same provider is used again. */
  rawProviderOutput?: { providerName: ModelProviderName; rawItems: unknown[] };
}

export interface ToolResultsConversationItem {
  kind: "tool_results";
  results: ToolCallResult[];
  /** User input (steering, reminders) that rides along after the tool results. */
  trailingUserContentParts: UserContentPart[];
}

export type ConversationItem = UserConversationItem | AssistantConversationItem | ToolResultsConversationItem;

export interface ToolDefinition {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
}

export interface ModelUsage {
  inputTokens: number;
  outputTokens: number;
  cacheReadInputTokens: number;
  cacheCreationInputTokens: number;
}

export type ModelStopReason = "end_turn" | "tool_use" | "max_tokens" | "refusal" | "other";

export interface ModelCallRequest {
  model: string;
  systemPrompt: string;
  tools: ToolDefinition[];
  conversation: ConversationItem[];
  /** "agent" for normal loop steps, "compaction" for the summary call. */
  purpose: "agent" | "compaction";
  abortSignal: AbortSignal;
  onThinkingText?: (thinkingText: string) => void;
  onVisibleText?: (visibleText: string) => void;
}

export interface ModelCallResult {
  assistantItem: AssistantConversationItem;
  stopReason: ModelStopReason;
  usage: ModelUsage;
  /** Model that actually served the call (can differ after a server-side fallback). */
  servedByModel?: string;
}

/** The seam tests use to inject a fake model. */
export interface ModelProvider {
  callModel(modelCallRequest: ModelCallRequest): Promise<ModelCallResult>;
}

export interface WorkerConnection {
  base: string;
  authHeaders: Record<string, string>;
}

/** An MCP server for a turn: exactly one of `url` (Streamable HTTP) or `command` (stdio). */
export interface McpServerConfiguration {
  name: string;
  url?: string;
  headers?: Record<string, string>;
  /** stdio: argv of the server process. */
  command?: string[];
  /** stdio only: merged over the stripped harness environment. */
  env?: Record<string, string>;
}

/** A skill the model may use: its SKILL.md is read on demand (progressive disclosure). */
export interface SkillReference {
  name: string;
  description: string;
  /** Absolute path of the skill's SKILL.md. */
  path: string;
}

export interface TurnRequestBody {
  job: string;
  text: string;
  images?: string[];
  workspace: string;
  model?: string;
  instructions?: string;
  mcp?: McpServerConfiguration[];
  worker: WorkerConnection;
  planTool?: boolean;
  skills?: SkillReference[];
}

export type ModelProviderFactory = (model: string, workerConnection: WorkerConnection) => ModelProvider;

export interface PlanStep {
  text: string;
  status: "pending" | "in_progress" | "done";
}
