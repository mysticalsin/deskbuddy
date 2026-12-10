import type { McpServerConfiguration, ToolDefinition, UserContentPart } from "./types.ts";

/**
 * Minimal MCP clients (JSON-RPC 2.0, protocol 2025-06-18).
 *
 * Covers what the agent needs: initialize, tools/list (with pagination) and
 * tools/call. `McpClientBase` holds the transport-independent part; this file
 * has the Streamable HTTP transport (servers may answer a POST with plain JSON
 * or with an SSE stream; both are handled) and `mcpStdioClient.ts` the stdio
 * one. Hand-rolled instead of the SDK to keep the compiled harness small and
 * dependency-free.
 */

export const MCP_PROTOCOL_VERSION = "2025-06-18";
export const MCP_REQUEST_TIMEOUT_MILLISECONDS = 120_000;
export const MCP_CLIENT_INFO = { name: "deskbuddy-harness", version: "0.1.0" };

export interface McpToolDescription {
  serverToolName: string;
  description: string;
  inputSchema: Record<string, unknown>;
  isReadOnly: boolean;
}

export interface JsonRpcResponse {
  jsonrpc: "2.0";
  id?: number | string | null;
  result?: any;
  error?: { code: number; message: string; data?: unknown };
}

export function extractJsonRpcMessagesFromServerSentEvents(serverSentEventsText: string): unknown[] {
  const parsedMessages: unknown[] = [];
  for (const eventBlock of serverSentEventsText.split(/\r?\n\r?\n/)) {
    const dataLines = eventBlock
      .split(/\r?\n/)
      .filter((eventLine) => eventLine.startsWith("data:"))
      .map((eventLine) => eventLine.slice(5).replace(/^ /, ""));
    if (dataLines.length === 0) continue;
    try {
      parsedMessages.push(JSON.parse(dataLines.join("\n")));
    } catch {
      // Not JSON (e.g. a keep-alive); ignore.
    }
  }
  return parsedMessages;
}

export interface McpToolCallOutcome {
  isError: boolean;
  contentParts: UserContentPart[];
}

/** Turns a `tools/call` result into the content parts the model sees. */
export function convertMcpToolCallResult(callResult: any): McpToolCallOutcome {
  const contentParts: UserContentPart[] = [];
  for (const contentItem of callResult?.content ?? []) {
    if (contentItem?.type === "text" && typeof contentItem.text === "string") {
      contentParts.push({ type: "text", text: contentItem.text });
    } else if (contentItem?.type === "image" && typeof contentItem.data === "string") {
      contentParts.push({ type: "image", mediaType: contentItem.mimeType ?? "image/png", base64Data: contentItem.data });
    } else {
      contentParts.push({ type: "text", text: JSON.stringify(contentItem) });
    }
  }
  if (contentParts.length === 0 && callResult?.structuredContent !== undefined) {
    contentParts.push({ type: "text", text: JSON.stringify(callResult.structuredContent) });
  }
  if (contentParts.length === 0) contentParts.push({ type: "text", text: "(no content)" });
  return { isError: callResult?.isError === true, contentParts };
}

/**
 * The transport-independent part of an MCP client. A transport supplies the
 * handshake (`initialize`), request/response exchange and teardown.
 */
export abstract class McpClientBase {
  readonly serverConfiguration: McpServerConfiguration;

  constructor(serverConfiguration: McpServerConfiguration) {
    this.serverConfiguration = serverConfiguration;
  }

  /** Runs the initialize handshake when it hasn't happened yet (or must happen again, e.g. after a restart). */
  abstract initialize(abortSignal: AbortSignal): Promise<void>;
  /** Sends one JSON-RPC request and resolves with its `result`; throws on an error response or transport failure. */
  protected abstract sendRequest(method: string, requestParameters: Record<string, unknown>, abortSignal: AbortSignal): Promise<any>;
  /** Releases the connection (for stdio: stops the server process). The client may be used again afterwards. */
  abstract close(): void;

  async listTools(abortSignal: AbortSignal): Promise<McpToolDescription[]> {
    await this.initialize(abortSignal);
    const listedTools: McpToolDescription[] = [];
    let pageCursor: string | undefined;
    do {
      const listResult = await this.sendRequest("tools/list", pageCursor ? { cursor: pageCursor } : {}, abortSignal);
      for (const listedTool of listResult?.tools ?? []) {
        if (typeof listedTool?.name !== "string") continue;
        listedTools.push({
          serverToolName: listedTool.name,
          description: typeof listedTool.description === "string" ? listedTool.description : "",
          inputSchema: listedTool.inputSchema && typeof listedTool.inputSchema === "object" ? listedTool.inputSchema : { type: "object" },
          isReadOnly: listedTool.annotations?.readOnlyHint === true,
        });
      }
      pageCursor = typeof listResult?.nextCursor === "string" && listResult.nextCursor ? listResult.nextCursor : undefined;
    } while (pageCursor);
    return listedTools;
  }

  async callTool(serverToolName: string, toolArguments: Record<string, unknown>, abortSignal: AbortSignal): Promise<McpToolCallOutcome> {
    await this.initialize(abortSignal);
    const callResult = await this.sendRequest("tools/call", { name: serverToolName, arguments: toolArguments }, abortSignal);
    return convertMcpToolCallResult(callResult);
  }
}

export class McpHttpClient extends McpClientBase {
  private readonly fetchImplementation: typeof fetch;
  private sessionIdentifier: string | undefined;
  private nextRequestIdentifier = 1;
  private isInitialized = false;

  constructor(serverConfiguration: McpServerConfiguration, fetchImplementation: typeof fetch = fetch) {
    super(serverConfiguration);
    if (!serverConfiguration.url) throw new Error(`MCP ${serverConfiguration.name}: an HTTP server needs a url`);
    this.fetchImplementation = fetchImplementation;
  }

  async initialize(abortSignal: AbortSignal): Promise<void> {
    if (this.isInitialized) return;
    await this.sendRequest(
      "initialize",
      {
        protocolVersion: MCP_PROTOCOL_VERSION,
        capabilities: {},
        clientInfo: MCP_CLIENT_INFO,
      },
      abortSignal,
    );
    await this.sendNotification("notifications/initialized", abortSignal);
    this.isInitialized = true;
  }

  /** HTTP holds no process or socket between requests; the session is kept so later turns reuse it. */
  close(): void {}

  private buildRequestHeaders(): Record<string, string> {
    const requestHeaders: Record<string, string> = {
      ...(this.serverConfiguration.headers ?? {}),
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
    };
    if (this.sessionIdentifier) requestHeaders["mcp-session-id"] = this.sessionIdentifier;
    if (this.isInitialized) requestHeaders["mcp-protocol-version"] = MCP_PROTOCOL_VERSION;
    return requestHeaders;
  }

  private async postJsonRpc(jsonRpcBody: Record<string, unknown>, abortSignal: AbortSignal): Promise<Response> {
    const response = await this.fetchImplementation(this.serverConfiguration.url!, {
      method: "POST",
      headers: this.buildRequestHeaders(),
      body: JSON.stringify(jsonRpcBody),
      signal: AbortSignal.any([abortSignal, AbortSignal.timeout(MCP_REQUEST_TIMEOUT_MILLISECONDS)]),
    });
    const returnedSessionIdentifier = response.headers.get("mcp-session-id");
    if (returnedSessionIdentifier) this.sessionIdentifier = returnedSessionIdentifier;
    return response;
  }

  private async sendNotification(method: string, abortSignal: AbortSignal): Promise<void> {
    const response = await this.postJsonRpc({ jsonrpc: "2.0", method }, abortSignal);
    // Servers answer notifications with 202 and no body; drain whatever came back.
    await response.text().catch(() => "");
  }

  protected async sendRequest(method: string, requestParameters: Record<string, unknown>, abortSignal: AbortSignal): Promise<any> {
    const requestIdentifier = this.nextRequestIdentifier++;
    const response = await this.postJsonRpc({ jsonrpc: "2.0", id: requestIdentifier, method, params: requestParameters }, abortSignal);
    const responseText = await response.text();
    if (!response.ok) {
      throw new Error(`MCP ${this.serverConfiguration.name} ${method} failed: HTTP ${response.status} ${responseText.slice(0, 300)}`);
    }
    const responseContentType = response.headers.get("content-type") ?? "";
    let candidateMessages: unknown[];
    if (responseContentType.includes("text/event-stream")) {
      candidateMessages = extractJsonRpcMessagesFromServerSentEvents(responseText);
    } else {
      const parsedBody = JSON.parse(responseText);
      candidateMessages = Array.isArray(parsedBody) ? parsedBody : [parsedBody];
    }
    const matchingResponse = candidateMessages.find(
      (candidateMessage) => (candidateMessage as JsonRpcResponse)?.id === requestIdentifier,
    ) as JsonRpcResponse | undefined;
    if (!matchingResponse) {
      throw new Error(`MCP ${this.serverConfiguration.name} ${method}: no response for request ${requestIdentifier}`);
    }
    if (matchingResponse.error) {
      throw new Error(`MCP ${this.serverConfiguration.name} ${method} error ${matchingResponse.error.code}: ${matchingResponse.error.message}`);
    }
    return matchingResponse.result;
  }
}

export const MAXIMUM_MODEL_TOOL_NAME_LENGTH = 64;

/** Tool names the model sees: `<server>__<tool>`, restricted to the characters both providers accept. */
export function buildMcpToolNameForModel(serverName: string, serverToolName: string): string {
  const sanitize = (namePart: string) => namePart.replace(/[^A-Za-z0-9_-]/g, "_");
  return `${sanitize(serverName)}__${sanitize(serverToolName)}`.slice(0, MAXIMUM_MODEL_TOOL_NAME_LENGTH);
}

/**
 * The model-facing name for an MCP tool, unique among `takenToolNames`.
 *
 * Sanitizing and the 64-character cap can make two tools collide (two servers
 * with the same name, `a.b` vs `a_b`, long names that share a prefix). The
 * later tool then gets `_2`, `_3`, … within the cap. Servers and their tools
 * are registered in request order, so a job sees the same names every turn.
 */
export function allocateUniqueMcpToolNameForModel(serverName: string, serverToolName: string, takenToolNames: ReadonlySet<string>): string {
  const baseToolName = buildMcpToolNameForModel(serverName, serverToolName);
  if (!takenToolNames.has(baseToolName)) return baseToolName;
  for (let collisionNumber = 2; ; collisionNumber++) {
    const collisionSuffix = `_${collisionNumber}`;
    const candidateToolName = baseToolName.slice(0, MAXIMUM_MODEL_TOOL_NAME_LENGTH - collisionSuffix.length) + collisionSuffix;
    if (!takenToolNames.has(candidateToolName)) return candidateToolName;
  }
}

export interface RegisteredMcpTool {
  modelToolName: string;
  serverToolName: string;
  mcpClient: McpClientBase;
  isReadOnly: boolean;
  toolDefinition: ToolDefinition;
}
