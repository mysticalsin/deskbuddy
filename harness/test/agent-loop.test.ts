import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import type { ModelCallResult } from "../src/types.ts";
import {
  createTemporaryDirectory,
  lastToolResultText,
  modelReplies,
  modelRequestsTools,
  ScriptedModelProvider,
  startTestHarness,
  turnBody,
  type TestHarness,
} from "./helpers.ts";

const runningTestHarnesses: TestHarness[] = [];
afterEach(() => {
  for (const runningTestHarness of runningTestHarnesses.splice(0)) runningTestHarness.stop();
});
function startTracked(...startArguments: Parameters<typeof startTestHarness>): TestHarness {
  const testHarness = startTestHarness(...startArguments);
  runningTestHarnesses.push(testHarness);
  return testHarness;
}

test("full loop: model writes a deliverable into output/ and the turn ends done", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0
      ? modelRequestsTools([{ toolName: "write", toolInput: { path: "output/summary.md", content: "# Invoices\nTotal: 42\n" } }])
      : modelReplies("Done. The summary is in output/summary.md."),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });

  const turnResponse = await testHarness.post("/turn", turnBody("job-full", workspaceDirectory, "Summarise my invoices"));
  expect(turnResponse.status).toBe(200);
  expect(turnResponse.json).toEqual({ ok: true, after: 0, turnRef: "job-full:1" });

  const turnEndEvent = await testHarness.waitForEvent("job-full", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(turnEndEvent.status).toBe("done");
  expect(turnEndEvent.turnRef).toBe("job-full:1");
  expect(readFileSync(path.join(workspaceDirectory, "output/summary.md"), "utf8")).toContain("Total: 42");
  for (const expectedWorkspaceEntry of ["output", "tmp", "report.md", ".deskbuddy/memory.md"]) {
    expect(existsSync(path.join(workspaceDirectory, expectedWorkspaceEntry))).toBe(true);
  }

  const allEvents = await testHarness.allEvents("job-full");
  const eventKinds = allEvents.map((harnessEvent) => harnessEvent.kind);
  expect(eventKinds).toContain("tool");
  expect(eventKinds).toContain("stats");
  expect(eventKinds).toContain("commentary");
  expect(allEvents.find((harnessEvent) => harnessEvent.kind === "tool" && harnessEvent.phase === "start")).toMatchObject({ name: "write", summary: "output/summary.md" });
  expect(allEvents.every((harnessEvent, eventIndex) => harnessEvent.seq === eventIndex + 1 && harnessEvent.job === "job-full" && typeof harnessEvent.ts === "number")).toBe(true);
  // Events are persisted as they happen.
  const persistedEventLines = readFileSync(path.join(testHarness.stateDirectory, "job-full", "events.jsonl"), "utf8").trim().split("\n");
  expect(persistedEventLines.length).toBe(allEvents.length);
  expect(JSON.parse(readFileSync(path.join(testHarness.stateDirectory, "job-full", "job.json"), "utf8")).status).toBe("done");

  // The model saw the tool definitions and the user's text.
  expect(scriptedModelProvider.recordedModelCalls[0].toolNames).toEqual(
    expect.arrayContaining(["bash", "read", "write", "edit", "view_image", "fetch_url", "ask_user", "progress", "note", "update_plan"]),
  );
  expect(scriptedModelProvider.recordedModelCalls[0].systemPrompt).toContain(workspaceDirectory);
});

test("a second turn on a running job is queued and runs after the first", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  let releaseFirstModelCall!: () => void;
  const firstModelCallReleased = new Promise<void>((resolveRelease) => (releaseFirstModelCall = resolveRelease));
  const scriptedModelProvider = new ScriptedModelProvider(async (_modelCallRequest, callIndex) => {
    if (callIndex === 0) await firstModelCallReleased;
    return modelReplies(`reply ${callIndex}`);
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-queue", workspaceDirectory, "first"));
  const secondTurnResponse = await testHarness.post("/turn", turnBody("job-queue", workspaceDirectory, "second"));
  expect(secondTurnResponse.json.turnRef).toBe("job-queue:2");
  expect(scriptedModelProvider.recordedModelCalls.length).toBe(1);
  releaseFirstModelCall();
  await testHarness.waitForEvent("job-queue", (harnessEvent) => harnessEvent.kind === "turn_end" && harnessEvent.turnRef === "job-queue:2");
  const secondTurnConversation = scriptedModelProvider.recordedModelCalls[1].conversation;
  // The second turn sees the first turn's exchange.
  expect(secondTurnConversation.map((conversationItem) => conversationItem.kind)).toEqual(["user", "assistant", "user"]);
});

test("ask_user blocks until /answer, then the loop continues with the answer", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0 ? modelRequestsTools([{ toolName: "ask_user", toolInput: { question: "Delete the old drafts?", choices: ["yes", "no"] } }]) : modelReplies("ok"),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-ask", workspaceDirectory));

  const questionEvent = await testHarness.waitForEvent("job-ask", (harnessEvent) => harnessEvent.kind === "question");
  expect(questionEvent.text).toBe("Delete the old drafts?");
  expect(questionEvent.choices).toEqual(["yes", "no"]);
  await Bun.sleep(150);
  // Still blocked: no second model call and no turn_end yet.
  expect(scriptedModelProvider.recordedModelCalls.length).toBe(1);
  expect((await testHarness.allEvents("job-ask")).some((harnessEvent) => harnessEvent.kind === "turn_end")).toBe(false);

  expect((await testHarness.post("/answer", { job: "job-ask", questionId: "nope", text: "x" })).status).toBe(404);
  expect((await testHarness.post("/answer", { job: "job-ask", questionId: questionEvent.questionId, text: "no, keep them" })).json).toEqual({ ok: true });

  const turnEndEvent = await testHarness.waitForEvent("job-ask", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(turnEndEvent.status).toBe("done");
  expect(lastToolResultText(scriptedModelProvider.recordedModelCalls[1], "ask_user")).toContain("no, keep them");
  const answerEvent = (await testHarness.allEvents("job-ask")).find((harnessEvent) => harnessEvent.kind === "answer");
  expect(answerEvent).toMatchObject({ questionId: questionEvent.questionId, text: "no, keep them" });
});

test("/cancel kills a sleeping bash command and ends the turn as cancelled", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const scriptedModelProvider = new ScriptedModelProvider(() =>
    modelRequestsTools([{ toolName: "bash", toolInput: { command: "echo $$ > tmp/bash.pid; sleep 30; echo finished" } }]),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-cancel", workspaceDirectory));
  await testHarness.waitForEvent("job-cancel", (harnessEvent) => harnessEvent.kind === "tool" && harnessEvent.phase === "start");

  const pidFilePath = path.join(workspaceDirectory, "tmp/bash.pid");
  for (let attempt = 0; attempt < 100 && !existsSync(pidFilePath); attempt++) await Bun.sleep(20);
  const bashProcessIdentifier = Number(readFileSync(pidFilePath, "utf8").trim());
  expect(bashProcessIdentifier).toBeGreaterThan(0);

  const cancelStartTime = Date.now();
  expect((await testHarness.post("/cancel", { job: "job-cancel" })).json).toEqual({ ok: true, cancelled: true });
  const turnEndEvent = await testHarness.waitForEvent("job-cancel", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(turnEndEvent.status).toBe("cancelled");
  expect(Date.now() - cancelStartTime).toBeLessThan(3_000);
  await Bun.sleep(100);
  expect(() => process.kill(bashProcessIdentifier, 0)).toThrow();
  expect(scriptedModelProvider.recordedModelCalls.length).toBe(1);
});

test("/steer is injected into the running loop at the next step boundary", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  let releaseFirstModelCall!: () => void;
  const firstModelCallReleased = new Promise<void>((resolveRelease) => (releaseFirstModelCall = resolveRelease));
  const scriptedModelProvider = new ScriptedModelProvider(async (_modelCallRequest, callIndex) => {
    if (callIndex === 0) {
      await firstModelCallReleased;
      return modelRequestsTools([{ toolName: "progress", toolInput: { message: "Collecting invoices" } }]);
    }
    return modelReplies("done");
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-steer", workspaceDirectory));
  for (let attempt = 0; attempt < 100 && scriptedModelProvider.recordedModelCalls.length === 0; attempt++) await Bun.sleep(10);

  const steerResponse = await testHarness.post("/steer", { job: "job-steer", text: "Only include invoices from March" });
  expect(steerResponse.status).toBe(200);
  expect(steerResponse.json.ok).toBe(true);
  releaseFirstModelCall();
  await testHarness.waitForEvent("job-steer", (harnessEvent) => harnessEvent.kind === "turn_end");

  const secondCallConversation = scriptedModelProvider.recordedModelCalls[1].conversation;
  const newestItem = secondCallConversation[secondCallConversation.length - 1];
  expect(newestItem.kind).toBe("tool_results");
  if (newestItem.kind !== "tool_results") return;
  expect(newestItem.trailingUserContentParts).toEqual([{ type: "text", text: "The user added while you were working: Only include invoices from March" }]);
  const commentaryEvent = (await testHarness.allEvents("job-steer")).find((harnessEvent) => harnessEvent.kind === "commentary");
  expect(commentaryEvent.text).toBe("Collecting invoices");
});

test("file tools refuse credential locations, .env files and symlinks into ~/.ssh", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const fakeHomeDirectory = createTemporaryDirectory("deskbuddy-fake-home-");
  mkdirSync(path.join(fakeHomeDirectory, ".ssh"));
  writeFileSync(path.join(fakeHomeDirectory, ".ssh/id_ed25519"), "PRIVATE KEY");
  symlinkSync(path.join(fakeHomeDirectory, ".ssh"), path.join(workspaceDirectory, "innocent-link"));
  writeFileSync(path.join(workspaceDirectory, ".env.local"), "SECRET=1");

  const refusedToolCalls = [
    { toolName: "read", toolInput: { path: "innocent-link/id_ed25519" } },
    { toolName: "read", toolInput: { path: "~/.ssh/id_ed25519" } },
    { toolName: "read", toolInput: { path: ".env.local" } },
    { toolName: "write", toolInput: { path: "~/.aws/credentials", content: "x" } },
    { toolName: "edit", toolInput: { path: "~/.config/gh/hosts.yml", old_string: "a", new_string: "b" } },
    { toolName: "view_image", toolInput: { path: "~/Library/Keychains/login.png" } },
    { toolName: "write", toolInput: { path: "~/.gnupg/x", content: "x" } },
  ];
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0 ? modelRequestsTools(refusedToolCalls) : modelReplies("done"),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider, homeDirectory: fakeHomeDirectory });
  await testHarness.post("/turn", turnBody("job-paths", workspaceDirectory));
  await testHarness.waitForEvent("job-paths", (harnessEvent) => harnessEvent.kind === "turn_end");

  const toolResultsItem = scriptedModelProvider.recordedModelCalls[1].conversation.find((conversationItem) => conversationItem.kind === "tool_results");
  if (toolResultsItem?.kind !== "tool_results") throw new Error("expected tool results");
  expect(toolResultsItem.results.length).toBe(refusedToolCalls.length);
  for (const toolCallResult of toolResultsItem.results) {
    expect(toolCallResult.isError).toBe(true);
    const resultText = toolCallResult.contentParts.map((contentPart) => (contentPart.type === "text" ? contentPart.text : "")).join("");
    expect(resultText).toContain("Refused");
    expect(resultText).not.toContain("PRIVATE KEY");
  }
  expect(existsSync(path.join(fakeHomeDirectory, ".aws/credentials"))).toBe(false);
});

test("bash children don't inherit DESKBUDDY_*, OPENAI_* or ANTHROPIC_* variables", async () => {
  process.env.DESKBUDDY_HARNESS_TOKEN_FOR_TEST = "harness-secret-value";
  process.env.OPENAI_API_KEY_FOR_TEST = "openai-secret-value";
  process.env.ANTHROPIC_API_KEY_FOR_TEST = "anthropic-secret-value";
  process.env.HARMLESS_VARIABLE_FOR_TEST = "visible-value";
  try {
    const workspaceDirectory = createTemporaryDirectory();
    const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
      callIndex === 0 ? modelRequestsTools([{ toolName: "bash", toolInput: { command: "env; pwd" } }]) : modelReplies("done"),
    );
    const testHarness = startTracked({ modelProvider: scriptedModelProvider });
    await testHarness.post("/turn", turnBody("job-env", workspaceDirectory));
    await testHarness.waitForEvent("job-env", (harnessEvent) => harnessEvent.kind === "turn_end");
    const bashOutput = lastToolResultText(scriptedModelProvider.recordedModelCalls[1], "bash");
    expect(bashOutput).toContain("HARMLESS_VARIABLE_FOR_TEST=visible-value");
    expect(bashOutput).toContain(workspaceDirectory);
    expect(bashOutput).not.toContain("harness-secret-value");
    expect(bashOutput).not.toContain("openai-secret-value");
    expect(bashOutput).not.toContain("anthropic-secret-value");
    expect(bashOutput).not.toMatch(/^(DESKBUDDY_|OPENAI_|ANTHROPIC_)/m);
  } finally {
    delete process.env.DESKBUDDY_HARNESS_TOKEN_FOR_TEST;
    delete process.env.OPENAI_API_KEY_FOR_TEST;
    delete process.env.ANTHROPIC_API_KEY_FOR_TEST;
    delete process.env.HARMLESS_VARIABLE_FOR_TEST;
  }
});

test("/events long-polls: waits for new events, honours `after`, and times out empty", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  let releaseModelCall!: () => void;
  const modelCallReleased = new Promise<void>((resolveRelease) => (releaseModelCall = resolveRelease));
  const scriptedModelProvider = new ScriptedModelProvider(async () => {
    await modelCallReleased;
    return modelReplies("finished");
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  const turnResponse = await testHarness.post("/turn", turnBody("job-poll", workspaceDirectory));
  for (let attempt = 0; attempt < 100 && scriptedModelProvider.recordedModelCalls.length === 0; attempt++) await Bun.sleep(10);

  const latestBeforeRelease = (await testHarness.getEvents("job-poll")).json.latest;
  const emptyPollStart = Date.now();
  const emptyPoll = await testHarness.getEvents("job-poll", latestBeforeRelease, 300);
  expect(Date.now() - emptyPollStart).toBeGreaterThanOrEqual(250);
  expect(emptyPoll.json).toEqual({ events: [], latest: latestBeforeRelease });

  const longPollStart = Date.now();
  const longPollPromise = testHarness.getEvents("job-poll", latestBeforeRelease, 10_000);
  await Bun.sleep(200);
  releaseModelCall();
  const longPoll = await longPollPromise;
  expect(Date.now() - longPollStart).toBeLessThan(5_000);
  expect(longPoll.json.events.length).toBeGreaterThan(0);
  expect(longPoll.json.events.every((harnessEvent: any) => harnessEvent.seq > latestBeforeRelease)).toBe(true);

  await testHarness.waitForEvent("job-poll", (harnessEvent) => harnessEvent.kind === "turn_end");
  const everythingAfterTurnStart = (await testHarness.getEvents("job-poll", turnResponse.json.after)).json;
  expect(everythingAfterTurnStart.events[0].seq).toBe(turnResponse.json.after + 1);
  expect(everythingAfterTurnStart.latest).toBe(everythingAfterTurnStart.events[everythingAfterTurnStart.events.length - 1].seq);
  expect((await testHarness.getEvents("no-such-job")).status).toBe(404);
});

test("a job that was running when the process died resumes as <job>-r1", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const sharedStateDirectory = createTemporaryDirectory("deskbuddy-crash-state-");

  // First process: one finished turn, then a second turn that never returns from the model.
  const hangingModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0 ? modelReplies("first answer") : new Promise<ModelCallResult>(() => {}),
  );
  const firstHarness = startTestHarness({ modelProvider: hangingModelProvider, stateDirectory: sharedStateDirectory });
  await firstHarness.post("/turn", turnBody("job-crash", workspaceDirectory, "first request"));
  await firstHarness.waitForEvent("job-crash", (harnessEvent) => harnessEvent.kind === "turn_end");
  await firstHarness.post("/turn", turnBody("job-crash", workspaceDirectory, "second request"));
  for (let attempt = 0; attempt < 100 && hangingModelProvider.recordedModelCalls.length < 2; attempt++) await Bun.sleep(10);
  // Simulated crash: the server goes away without finishing the turn (nothing marks it done).
  firstHarness.runningHarnessServer.stop();
  expect(JSON.parse(readFileSync(path.join(sharedStateDirectory, "job-crash/job.json"), "utf8")).status).toBe("running");

  // Second process on the same state directory.
  const resumedModelProvider = new ScriptedModelProvider(() => modelReplies("second answer after restart"));
  const secondHarness = startTracked({ modelProvider: resumedModelProvider, stateDirectory: sharedStateDirectory });
  const resumedTurnEnd = await secondHarness.waitForEvent("job-crash-r1", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(resumedTurnEnd.status).toBe("done");

  // Only the interrupted turn ran again; the finished one came back as context.
  expect(resumedModelProvider.recordedModelCalls.length).toBe(1);
  const replayedConversation = resumedModelProvider.recordedModelCalls[0].conversation;
  expect(replayedConversation.length).toBe(3);
  expect(JSON.stringify(replayedConversation[0])).toContain("first request");
  expect(JSON.stringify(replayedConversation[1])).toContain("first answer");
  expect(JSON.stringify(replayedConversation[2])).toContain("second request");
  expect(JSON.stringify(replayedConversation[2])).toContain("interrupted");

  const oldJobEvents = await secondHarness.allEvents("job-crash");
  expect(oldJobEvents.some((harnessEvent) => harnessEvent.restartedAs === "job-crash-r1")).toBe(true);
  expect(JSON.parse(readFileSync(path.join(sharedStateDirectory, "job-crash/job.json"), "utf8"))).toMatchObject({ status: "restarted", restartedAs: "job-crash-r1" });
  expect(JSON.parse(readFileSync(path.join(sharedStateDirectory, "job-crash-r1/job.json"), "utf8"))).toMatchObject({ status: "done", restartedFrom: "job-crash" });
});

test("a new turn on a finished job from an earlier run keeps its events and context", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const sharedStateDirectory = createTemporaryDirectory("deskbuddy-followup-state-");
  const firstHarness = startTestHarness({ modelProvider: new ScriptedModelProvider(() => modelReplies("first answer")), stateDirectory: sharedStateDirectory });
  await firstHarness.post("/turn", turnBody("job-followup", workspaceDirectory, "first request"));
  await firstHarness.waitForEvent("job-followup", (harnessEvent) => harnessEvent.kind === "turn_end");
  const latestBeforeRestart = (await firstHarness.getEvents("job-followup")).json.latest;
  firstHarness.stop();

  const followUpModelProvider = new ScriptedModelProvider(() => modelReplies("second answer"));
  const secondHarness = startTracked({ modelProvider: followUpModelProvider, stateDirectory: sharedStateDirectory });
  // Old events are still served after the restart.
  expect((await secondHarness.getEvents("job-followup")).json.latest).toBe(latestBeforeRestart);
  const followUpTurn = await secondHarness.post("/turn", turnBody("job-followup", workspaceDirectory, "follow-up request"));
  expect(followUpTurn.json.after).toBe(latestBeforeRestart);
  expect(followUpTurn.json.turnRef).toBe("job-followup:2");
  await secondHarness.waitForEvent("job-followup", (harnessEvent) => harnessEvent.kind === "turn_end" && harnessEvent.turnRef === "job-followup:2");
  const followUpConversation = JSON.stringify(followUpModelProvider.recordedModelCalls[0].conversation);
  expect(followUpConversation).toContain("first answer");
  expect(followUpConversation).toContain("follow-up request");
});

test("state older than 30 days is pruned on startup", async () => {
  const sharedStateDirectory = createTemporaryDirectory("deskbuddy-prune-state-");
  mkdirSync(path.join(sharedStateDirectory, "ancient-job"));
  const fortyDaysAgo = Date.now() - 40 * 24 * 60 * 60_000;
  writeFileSync(
    path.join(sharedStateDirectory, "ancient-job/job.json"),
    JSON.stringify({ job: "ancient-job", status: "done", workspace: "/tmp", createdAt: fortyDaysAgo, updatedAt: fortyDaysAgo }),
  );
  mkdirSync(path.join(sharedStateDirectory, "recent-job"));
  writeFileSync(
    path.join(sharedStateDirectory, "recent-job/job.json"),
    JSON.stringify({ job: "recent-job", status: "done", workspace: "/tmp", createdAt: Date.now(), updatedAt: Date.now() }),
  );
  startTracked({ modelProvider: new ScriptedModelProvider(() => modelReplies("x")), stateDirectory: sharedStateDirectory });
  expect(existsSync(path.join(sharedStateDirectory, "ancient-job"))).toBe(false);
  expect(existsSync(path.join(sharedStateDirectory, "recent-job"))).toBe(true);
});

test("compaction triggers past the token threshold and keeps plan, memory and tracked files", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const scriptedModelProvider = new ScriptedModelProvider((modelCallRequest, callIndex) => {
    if (modelCallRequest.purpose === "compaction") {
      return modelReplies("## Task\nSummarise invoices\n## Progress\nPlan written, notes saved.");
    }
    if (callIndex === 0) {
      // Report a huge prompt so the next step crosses the 160k threshold.
      return modelRequestsTools(
        [
          { toolName: "update_plan", toolInput: { steps: [{ text: "Find invoices", status: "done" }, { text: "Write PDF", status: "in_progress" }] } },
          { toolName: "note", toolInput: { action: "append", text: "Invoices live in ~/Downloads/2026" } },
          { toolName: "write", toolInput: { path: "output/draft.md", content: "draft" } },
        ],
        170_000,
      );
    }
    return modelReplies("finished");
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-compact", workspaceDirectory));
  const turnEndEvent = await testHarness.waitForEvent("job-compact", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(turnEndEvent.status).toBe("done");

  const allEvents = await testHarness.allEvents("job-compact");
  const compactedEvent = allEvents.find((harnessEvent) => harnessEvent.kind === "compacted");
  expect(compactedEvent).toBeDefined();
  expect(compactedEvent.tokensBefore).toBeGreaterThan(160_000);
  expect(compactedEvent.tokensAfter).toBeLessThan(10_000);
  expect(allEvents.find((harnessEvent) => harnessEvent.kind === "plan").steps).toEqual([
    { text: "Find invoices", status: "done" },
    { text: "Write PDF", status: "in_progress" },
  ]);

  expect(scriptedModelProvider.recordedModelCalls.map((recordedModelCall) => recordedModelCall.purpose)).toEqual(["agent", "compaction", "agent"]);
  const conversationAfterCompaction = scriptedModelProvider.recordedModelCalls[2].conversation;
  expect(conversationAfterCompaction.length).toBe(1);
  const compactedText = JSON.stringify(conversationAfterCompaction[0]);
  expect(compactedText).toContain("Summarise invoices");
  expect(compactedText).toContain("[in_progress] Write PDF");
  expect(compactedText).toContain("Invoices live in ~/Downloads/2026");
  expect(compactedText).toContain(path.join(workspaceDirectory, "output/draft.md"));
});

test("MCP tools are listed as <server>__<tool> and called over Streamable HTTP", async () => {
  const receivedMcpMethods: string[] = [];
  let receivedAuthorization = "";
  const mcpServer = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const jsonRpcMessage: any = await request.json();
      receivedMcpMethods.push(jsonRpcMessage.method);
      receivedAuthorization = request.headers.get("authorization") ?? "";
      const sessionHeaders = { "mcp-session-id": "session-123" };
      if (jsonRpcMessage.method === "notifications/initialized") return new Response(null, { status: 202, headers: sessionHeaders });
      if (jsonRpcMessage.method !== "initialize" && request.headers.get("mcp-session-id") !== "session-123") return new Response("no session", { status: 400 });
      if (jsonRpcMessage.method === "initialize") {
        return Response.json(
          { jsonrpc: "2.0", id: jsonRpcMessage.id, result: { protocolVersion: jsonRpcMessage.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "demo", version: "1" } } },
          { headers: sessionHeaders },
        );
      }
      if (jsonRpcMessage.method === "tools/list") {
        return Response.json({
          jsonrpc: "2.0",
          id: jsonRpcMessage.id,
          result: { tools: [{ name: "echo", description: "Echo text back", inputSchema: { type: "object", properties: { text: { type: "string" } } }, annotations: { readOnlyHint: true } }] },
        });
      }
      if (jsonRpcMessage.method === "tools/call") {
        // Answer as an SSE stream to exercise that path.
        const sseBody = `event: message\ndata: ${JSON.stringify({ jsonrpc: "2.0", id: jsonRpcMessage.id, result: { content: [{ type: "text", text: `echo: ${jsonRpcMessage.params.arguments.text}` }] } })}\n\n`;
        return new Response(sseBody, { headers: { "content-type": "text/event-stream" } });
      }
      return Response.json({ jsonrpc: "2.0", id: jsonRpcMessage.id, error: { code: -32601, message: "no such method" } });
    },
  });
  try {
    const workspaceDirectory = createTemporaryDirectory();
    const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
      callIndex === 0 ? modelRequestsTools([{ toolName: "demo__echo", toolInput: { text: "hello mcp" } }]) : modelReplies("done"),
    );
    const testHarness = startTracked({ modelProvider: scriptedModelProvider });
    await testHarness.post(
      "/turn",
      turnBody("job-mcp", workspaceDirectory, "use the tool", {
        mcp: [
          { name: "demo", url: `http://127.0.0.1:${mcpServer.port}/mcp`, headers: { authorization: "Bearer connector-token" } },
          { name: "down", url: "http://127.0.0.1:9/mcp" },
        ],
      }),
    );
    await testHarness.waitForEvent("job-mcp", (harnessEvent) => harnessEvent.kind === "turn_end");

    expect(scriptedModelProvider.recordedModelCalls[0].toolNames).toContain("demo__echo");
    expect(lastToolResultText(scriptedModelProvider.recordedModelCalls[1], "demo__echo")).toBe("echo: hello mcp");
    expect(receivedMcpMethods).toEqual(["initialize", "notifications/initialized", "tools/list", "tools/call"]);
    expect(receivedAuthorization).toBe("Bearer connector-token");
    const logMessages = (await testHarness.allEvents("job-mcp")).filter((harnessEvent) => harnessEvent.kind === "log").map((harnessEvent) => harnessEvent.message);
    expect(logMessages.some((logMessage) => logMessage.startsWith("MCP down unreachable"))).toBe(true);
  } finally {
    mcpServer.stop(true);
  }
});

test("read-only tool calls run in parallel, mutating calls run one at a time", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  writeFileSync(path.join(workspaceDirectory, "a.txt"), "alpha");
  writeFileSync(path.join(workspaceDirectory, "b.txt"), "beta");
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0
      ? modelRequestsTools([
          { toolName: "read", toolInput: { path: "a.txt" } },
          { toolName: "read", toolInput: { path: "b.txt" } },
          { toolName: "bash", toolInput: { command: "sleep 0.2; echo one" } },
          { toolName: "bash", toolInput: { command: "echo two" } },
        ])
      : modelReplies("done"),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post("/turn", turnBody("job-parallel", workspaceDirectory));
  await testHarness.waitForEvent("job-parallel", (harnessEvent) => harnessEvent.kind === "turn_end");
  const toolEvents = (await testHarness.allEvents("job-parallel")).filter((harnessEvent) => harnessEvent.kind === "tool");
  const phaseSequence = toolEvents.map((harnessEvent) => `${harnessEvent.phase}:${harnessEvent.name}:${harnessEvent.summary}`);
  // Both reads start before either ends; the bash calls never overlap.
  expect(phaseSequence.slice(0, 2)).toEqual(["start:read:a.txt", "start:read:b.txt"]);
  expect(phaseSequence.slice(4)).toEqual(["start:bash:sleep 0.2; echo one", "end:bash:sleep 0.2; echo one", "start:bash:echo two", "end:bash:echo two"]);
});

test("bad requests are rejected with 4xx", async () => {
  const testHarness = startTracked({ modelProvider: new ScriptedModelProvider(() => modelReplies("x")) });
  const workspaceDirectory = createTemporaryDirectory();
  expect((await testHarness.post("/turn", turnBody("../escape", workspaceDirectory))).status).toBe(400);
  expect((await testHarness.post("/turn", turnBody("job-bad", "relative/path"))).status).toBe(400);
  expect((await testHarness.post("/turn", turnBody("job-bad", workspaceDirectory, "x", { model: "llama-3" }))).status).toBe(400);
  expect((await testHarness.post("/turn", turnBody("job-bad", workspaceDirectory, "x", { images: ["not-a-data-url"] }))).status).toBe(400);
  expect((await testHarness.post("/steer", { job: "unknown-job", text: "hi" })).status).toBe(404);
  expect((await testHarness.post("/cancel", { job: "unknown-job" })).status).toBe(404);
  expect((await testHarness.post("/prewarm", {})).json).toEqual({ ok: true });
});
