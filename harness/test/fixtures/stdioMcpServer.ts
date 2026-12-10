import { appendFileSync } from "node:fs";

/**
 * A small MCP server speaking the stdio transport, for the harness tests.
 * Run with `bun test/fixtures/stdioMcpServer.ts`.
 *
 * Env: FIXTURE_LABEL (shown in echo replies), FIXTURE_LOG_PATH (every line
 * received on stdin is appended there), FIXTURE_HANG_ON_INITIALIZE=1 (never
 * answers initialize, for the startup timeout).
 */

const fixtureLabel = process.env.FIXTURE_LABEL ?? "fixture";
const receivedLinesLogPath = process.env.FIXTURE_LOG_PATH;
const hangsOnInitialize = process.env.FIXTURE_HANG_ON_INITIALIZE === "1";

function sendMessage(jsonRpcMessage: Record<string, unknown>): void {
  process.stdout.write(JSON.stringify(jsonRpcMessage) + "\n");
}

function textResult(requestIdentifier: unknown, resultText: string, isError = false): void {
  sendMessage({ jsonrpc: "2.0", id: requestIdentifier, result: { content: [{ type: "text", text: resultText }], ...(isError ? { isError: true } : {}) } });
}

const fixtureTools = [
  { name: "echo", description: "Echo text back", inputSchema: { type: "object", properties: { text: { type: "string" } } }, annotations: { readOnlyHint: true } },
  { name: "get.weather/v2", description: "A tool whose name has characters model APIs reject", inputSchema: { type: "object" } },
  { name: "show_env", description: "Return the server's environment as JSON", inputSchema: { type: "object" } },
  { name: "sleep_forever", description: "Never answers (until cancelled)", inputSchema: { type: "object" } },
  { name: "crash", description: "Exit with code 3 without answering", inputSchema: { type: "object" } },
  { name: "spawn_child", description: "Start a long sleep child and return both pids", inputSchema: { type: "object" } },
];

function handleMessage(jsonRpcMessage: any): void {
  const { id: requestIdentifier, method } = jsonRpcMessage;
  if (method === "initialize") {
    if (hangsOnInitialize) return;
    sendMessage({
      jsonrpc: "2.0",
      id: requestIdentifier,
      result: { protocolVersion: jsonRpcMessage.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: fixtureLabel, version: "1" } },
    });
    return;
  }
  if (requestIdentifier === undefined) return; // notifications (initialized, cancelled) are only logged
  if (method === "tools/list") {
    sendMessage({ jsonrpc: "2.0", id: requestIdentifier, result: { tools: fixtureTools } });
    return;
  }
  if (method === "tools/call") {
    const toolName = jsonRpcMessage.params?.name;
    const toolArguments = jsonRpcMessage.params?.arguments ?? {};
    if (toolName === "echo") return textResult(requestIdentifier, `${fixtureLabel} echo: ${toolArguments.text}`);
    if (toolName === "get.weather/v2") return textResult(requestIdentifier, "sunny");
    if (toolName === "show_env") return textResult(requestIdentifier, JSON.stringify(process.env));
    if (toolName === "sleep_forever") return;
    if (toolName === "crash") {
      process.stderr.write("fixture crashing on purpose\n");
      process.exit(3);
    }
    if (toolName === "spawn_child") {
      const sleepingChild = Bun.spawn(["/bin/sleep", "60"], { stdio: ["ignore", "ignore", "ignore"] });
      return textResult(requestIdentifier, JSON.stringify({ serverPid: process.pid, childPid: sleepingChild.pid }));
    }
    return sendMessage({ jsonrpc: "2.0", id: requestIdentifier, error: { code: -32602, message: `unknown tool ${toolName}` } });
  }
  sendMessage({ jsonrpc: "2.0", id: requestIdentifier, error: { code: -32601, message: `no such method ${method}` } });
}

process.stderr.write(`fixture ${fixtureLabel} starting\n`);

const stdinReader = Bun.stdin.stream().getReader();
const textDecoder = new TextDecoder();
let bufferedText = "";
while (true) {
  const { value: stdinChunk, done: stdinFinished } = await stdinReader.read();
  if (stdinFinished) break;
  bufferedText += textDecoder.decode(stdinChunk, { stream: true });
  let newlineIndex: number;
  while ((newlineIndex = bufferedText.indexOf("\n")) >= 0) {
    const receivedLine = bufferedText.slice(0, newlineIndex);
    bufferedText = bufferedText.slice(newlineIndex + 1);
    if (!receivedLine.trim()) continue;
    if (receivedLinesLogPath) appendFileSync(receivedLinesLogPath, receivedLine + "\n");
    handleMessage(JSON.parse(receivedLine));
  }
}
process.exit(0);
