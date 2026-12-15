// Local stand-in for the Deskbuddy worker, for development without API keys.
//
//   bun tools/dev-worker/main.ts            # listens on http://localhost:8788
//   defaults write com.deskbuddy.app WorkerBaseURL http://localhost:8788
//
// - POST /chat and POST /agent/anthropic/v1/messages: forwarded to the local
//   `claude` CLI (your own Claude login), with tools, hooks, settings and MCP
//   off. The CLI's stream events are raw Anthropic Messages events, so they are
//   relayed unchanged as SSE. `tools` and thinking are not supported, so agent
//   jobs and screen takeover do not work through it.
// - POST /images/search: the real worker handler (Wikimedia fallback, no key).
// - POST /tts: macOS `say`, returned as AAC in an m4a container.
// Every other route answers 404. Local development only; never deploy it.
import { spawnSync } from "bun";
import { mkdtempSync, readFileSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";
import { handleImagesRequest } from "../../worker/src/images";

const PORT = Number(process.env.DEV_WORKER_PORT ?? 8788);
const workDirectory = mkdtempSync(join(tmpdir(), "deskbuddy-dev-worker-"));

// ---- Claude CLI bridge: stands in for api.anthropic.com while no API key exists.
// The CLI's `stream_event` lines are raw Anthropic Messages stream events, so they
// are relayed unchanged as SSE. Tools, hooks, settings and MCP are all off.
function textOfContent(content: any): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content.map((block: any) => (block?.type === "text" ? block.text : block?.type === "image" ? "[image]" : "")).join("\n");
}

function cliModelAlias(model: string): string {
  if (/haiku/i.test(model)) return "haiku";
  if (/opus/i.test(model)) return "opus";
  return "sonnet";
}

function buildCLIUserMessage(body: any): object {
  const messages: any[] = Array.isArray(body.messages) ? body.messages : [];
  const lastMessage = messages[messages.length - 1] ?? { role: "user", content: "" };
  const earlierTurns = messages.slice(0, -1).map((m) => `${m.role}: ${textOfContent(m.content)}`).join("\n\n");
  const lastBlocks = typeof lastMessage.content === "string" ? [{ type: "text", text: lastMessage.content }] : (lastMessage.content ?? []);
  const blocks = earlierTurns ? [{ type: "text", text: `Earlier conversation:\n${earlierTurns}\n\nNow:` }, ...lastBlocks] : lastBlocks;
  return { type: "user", message: { role: "user", content: blocks } };
}

function spawnClaudeCLI(body: any) {
  const systemText = typeof body.system === "string" ? body.system : textOfContent(body.system);
  const cliProcess = Bun.spawn(
    [
      "claude", "-p", "--model", cliModelAlias(String(body.model ?? "")),
      "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence", "--tools", "",
      "--system-prompt", systemText || "You are a helpful assistant.",
      "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
    ],
    { cwd: workDirectory, stdin: "pipe", stdout: "pipe", stderr: "pipe" },
  );
  cliProcess.stdin.write(JSON.stringify(buildCLIUserMessage(body)) + "\n");
  cliProcess.stdin.end();
  return cliProcess;
}

async function* cliLines(cliProcess: ReturnType<typeof spawnClaudeCLI>) {
  const decoder = new TextDecoder();
  let pending = "";
  for await (const chunk of cliProcess.stdout as any) {
    pending += decoder.decode(chunk, { stream: true });
    let newline: number;
    while ((newline = pending.indexOf("\n")) >= 0) {
      const line = pending.slice(0, newline).trim();
      pending = pending.slice(newline + 1);
      if (!line) continue;
      try { yield JSON.parse(line); } catch { /* not JSON: skip */ }
    }
  }
}

function claudeCLIResponse(body: any, label: string): Response {
  const encoder = new TextEncoder();
  const startedAt = Date.now();
  if (body.stream === false) {
    return new Response(
      (async () => {
        let text = "";
        for await (const line of cliLines(spawnClaudeCLI(body))) {
          if (line.type === "stream_event" && line.event?.delta?.type === "text_delta") text += line.event.delta.text;
        }
        console.log(`   ${label} CLI done in ${Date.now() - startedAt} ms (${text.length} chars)`);
        return JSON.stringify({ id: "msg_cli", type: "message", role: "assistant", content: [{ type: "text", text }], stop_reason: "end_turn" });
      })() as any,
      { headers: { "content-type": "application/json" } },
    );
  }
  const stream = new ReadableStream({
    async start(controller) {
      let firstTextLogged = false;
      const cliProcess = spawnClaudeCLI(body);
      try {
      for await (const line of cliLines(cliProcess)) {
        if (line.type === "stream_event" && line.event?.type) {
          if (!firstTextLogged && line.event.type === "content_block_delta") {
            firstTextLogged = true;
            console.log(`   ${label} first token after ${Date.now() - startedAt} ms`);
          }
          controller.enqueue(encoder.encode(`event: ${line.event.type}\ndata: ${JSON.stringify(line.event)}\n\n`));
        } else if (line.type === "result" && line.is_error) {
          console.log(`   ${label} CLI error: ${String(line.result ?? "").slice(0, 160)}`);
          controller.enqueue(encoder.encode(`event: error\ndata: ${JSON.stringify({ type: "error", error: { type: "api_error", message: String(line.result ?? "claude CLI failed") } })}\n\n`));
        }
      }
      } catch (error) {
        console.log(`   ${label} stream failed after ${Date.now() - startedAt} ms: ${error}`);
      }
      const exitCode = await cliProcess.exited;
      const stderrTail = (await new Response(cliProcess.stderr).text()).trim().slice(-300);
      console.log(`   ${label} CLI done in ${Date.now() - startedAt} ms, exit ${exitCode}${stderrTail ? `, stderr: ${stderrTail}` : ""}`);
      try { controller.close(); } catch { /* client already gone */ }
    },
  });
  return new Response(stream, { headers: { "content-type": "text/event-stream" } });
}

let ttsCounter = 0;
function speak(text: string): Response {
  const aiffPath = join(workDirectory, `speech-${++ttsCounter}.aiff`);
  const m4aPath = aiffPath.replace(".aiff", ".m4a");
  spawnSync(["say", "-o", aiffPath, text]);
  spawnSync(["afconvert", "-f", "m4af", "-d", "aac", aiffPath, m4aPath]);
  return new Response(readFileSync(m4aPath), { headers: { "content-type": "audio/mp4" } });
}

Bun.serve({
  port: PORT,
  async fetch(request) {
    const path = new URL(request.url).pathname;
    const time = new Date().toISOString().slice(11, 19);
    if (request.method === "POST" && (path === "/chat" || path === "/agent/anthropic/v1/messages")) {
      const body: any = await request.json().catch(() => ({}));
      console.log(`${time} ${path} -> claude CLI (${body.model}, stream=${body.stream !== false})`);
      return claudeCLIResponse(body, path);
    }
    if (request.method === "POST" && path === "/images/search") {
      console.log(`${time} /images/search`);
      return handleImagesRequest(request, {} as any);
    }
    if (request.method === "POST" && path === "/tts") {
      const body: any = await request.json().catch(() => ({}));
      console.log(`${time} /tts "${String(body.text ?? "").slice(0, 60)}"`);
      return speak(String(body.text ?? ""));
    }
    console.log(`${time} ${request.method} ${path} -> 404`);
    return new Response(JSON.stringify({ error: "not served by the dev worker" }), { status: 404, headers: { "content-type": "application/json" } });
  },
});
console.log(`deskbuddy dev worker on http://localhost:${PORT}`);
