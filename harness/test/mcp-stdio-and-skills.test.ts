import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import { allocateUniqueMcpToolNameForModel } from "../src/mcpClient.ts";
import { McpStdioClient, runningMcpServerProcessGroupIdentifiers, type McpServerLogLevel } from "../src/mcpStdioClient.ts";
import { buildAgentSystemPrompt } from "../src/systemPrompt.ts";
import { RefusedPathError, resolveAndCheckToolPath } from "../src/tools/pathSafety.ts";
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

const FIXTURE_SERVER_PATH = path.join(import.meta.dir, "fixtures/stdioMcpServer.ts");
const FIXTURE_COMMAND = [process.execPath, FIXTURE_SERVER_PATH];

const runningTestHarnesses: TestHarness[] = [];
const openStdioClients: McpStdioClient[] = [];
afterEach(() => {
  for (const runningTestHarness of runningTestHarnesses.splice(0)) runningTestHarness.stop();
  for (const openStdioClient of openStdioClients.splice(0)) openStdioClient.close();
});
function startTracked(...startArguments: Parameters<typeof startTestHarness>): TestHarness {
  const testHarness = startTestHarness(...startArguments);
  runningTestHarnesses.push(testHarness);
  return testHarness;
}

function isProcessAlive(processIdentifier: number): boolean {
  try {
    process.kill(processIdentifier, 0);
    return true;
  } catch {
    return false;
  }
}

async function waitUntil(condition: () => boolean, timeoutMilliseconds = 5_000): Promise<boolean> {
  const deadline = Date.now() + timeoutMilliseconds;
  while (Date.now() < deadline) {
    if (condition()) return true;
    await Bun.sleep(25);
  }
  return condition();
}

function readReceivedMessages(receivedLinesLogPath: string): any[] {
  if (!existsSync(receivedLinesLogPath)) return [];
  return readFileSync(receivedLinesLogPath, "utf8")
    .split("\n")
    .filter(Boolean)
    .map((receivedLine) => JSON.parse(receivedLine));
}

function createFixtureClient(fixtureOptions: { env?: Record<string, string>; startupTimeoutMilliseconds?: number; parentEnvironment?: Record<string, string | undefined> } = {}) {
  const workspaceDirectory = createTemporaryDirectory();
  const receivedLinesLogPath = path.join(workspaceDirectory, "received.jsonl");
  const serverLogLines: Array<{ logLevel: McpServerLogLevel; messageText: string }> = [];
  const stdioClient = new McpStdioClient(
    { name: "fixture", command: FIXTURE_COMMAND, env: { FIXTURE_LOG_PATH: receivedLinesLogPath, ...(fixtureOptions.env ?? {}) } },
    {
      workingDirectory: workspaceDirectory,
      logServerMessage: (logLevel, messageText) => serverLogLines.push({ logLevel, messageText }),
      startupTimeoutMilliseconds: fixtureOptions.startupTimeoutMilliseconds,
      parentEnvironment: fixtureOptions.parentEnvironment,
    },
  );
  openStdioClients.push(stdioClient);
  return { stdioClient, receivedLinesLogPath, serverLogLines, workspaceDirectory };
}

const neverAbortedSignal = new AbortController().signal;

// ── stdio transport ──────────────────────────────────────────────────────

test("stdio: handshake, tools/list and tools/call over newline-delimited JSON-RPC; stderr goes to the log", async () => {
  const { stdioClient, receivedLinesLogPath, serverLogLines } = createFixtureClient();
  const listedTools = await stdioClient.listTools(neverAbortedSignal);
  expect(listedTools.map((listedTool) => listedTool.serverToolName)).toContain("echo");
  expect(listedTools.find((listedTool) => listedTool.serverToolName === "echo")?.isReadOnly).toBe(true);

  const callOutcome = await stdioClient.callTool("echo", { text: "over stdio" }, neverAbortedSignal);
  expect(callOutcome).toEqual({ isError: false, contentParts: [{ type: "text", text: "fixture echo: over stdio" }] });

  const receivedMethods = readReceivedMessages(receivedLinesLogPath).map((receivedMessage) => receivedMessage.method);
  expect(receivedMethods).toEqual(["initialize", "notifications/initialized", "tools/list", "tools/call"]);
  expect(readReceivedMessages(receivedLinesLogPath)[0].params.protocolVersion).toBe("2025-06-18");
  expect(serverLogLines.some((serverLogLine) => serverLogLine.messageText === "MCP fixture stderr: fixture fixture starting")).toBe(true);
});

test("stdio: the server gets the stripped harness environment with the configured env merged over it", async () => {
  const { stdioClient } = createFixtureClient({
    env: { CONFIGURED_FOR_SERVER: "configured-value", HARMLESS_VARIABLE: "overridden-value" },
    parentEnvironment: {
      ...process.env,
      DESKBUDDY_HARNESS_TOKEN: "harness-secret-value",
      OPENAI_API_KEY: "openai-secret-value",
      ANTHROPIC_API_KEY: "anthropic-secret-value",
      HARMLESS_VARIABLE: "parent-value",
      VISIBLE_VARIABLE: "visible-value",
    },
  });
  const callOutcome = await stdioClient.callTool("show_env", {}, neverAbortedSignal);
  const serverEnvironment = JSON.parse((callOutcome.contentParts[0] as { text: string }).text);
  expect(serverEnvironment.CONFIGURED_FOR_SERVER).toBe("configured-value");
  expect(serverEnvironment.HARMLESS_VARIABLE).toBe("overridden-value");
  expect(serverEnvironment.VISIBLE_VARIABLE).toBe("visible-value");
  expect(serverEnvironment.PATH).toContain("/usr/bin");
  const leakedVariableNames = Object.keys(serverEnvironment).filter((variableName) => /^(DESKBUDDY_|OPENAI_|ANTHROPIC_)/i.test(variableName));
  expect(leakedVariableNames).toEqual([]);
  expect(JSON.stringify(serverEnvironment)).not.toContain("secret-value");
});

test("stdio: an aborted call sends notifications/cancelled for that request and fails", async () => {
  const { stdioClient, receivedLinesLogPath } = createFixtureClient();
  await stdioClient.listTools(neverAbortedSignal);
  const callAbortController = new AbortController();
  const pendingCall = stdioClient.callTool("sleep_forever", {}, callAbortController.signal);
  setTimeout(() => callAbortController.abort(), 150);
  await expect(pendingCall).rejects.toThrow("aborted");

  expect(await waitUntil(() => readReceivedMessages(receivedLinesLogPath).some((receivedMessage) => receivedMessage.method === "notifications/cancelled"))).toBe(true);
  const receivedMessages = readReceivedMessages(receivedLinesLogPath);
  const sleepCallMessage = receivedMessages.find((receivedMessage) => receivedMessage.params?.name === "sleep_forever");
  const cancellationMessage = receivedMessages.find((receivedMessage) => receivedMessage.method === "notifications/cancelled");
  expect(cancellationMessage.params.requestId).toBe(sleepCallMessage.id);
  // The server is still usable afterwards.
  expect((await stdioClient.callTool("echo", { text: "still here" }, neverAbortedSignal)).isError).toBe(false);
});

test("stdio: a crashed server fails the call with a clear error and restarts on the next call", async () => {
  const { stdioClient, serverLogLines } = createFixtureClient();
  await stdioClient.listTools(neverAbortedSignal);
  const firstProcessGroupIdentifier = stdioClient.runningProcessGroupIdentifier!;
  await expect(stdioClient.callTool("crash", {}, neverAbortedSignal)).rejects.toThrow(/exited unexpectedly \(exit code 3\).*fixture crashing on purpose/);
  expect(serverLogLines.some((serverLogLine) => serverLogLine.logLevel === "warn" && serverLogLine.messageText.includes("restarts on next use"))).toBe(true);

  const callAfterRestart = await stdioClient.callTool("echo", { text: "again" }, neverAbortedSignal);
  expect(callAfterRestart.contentParts).toEqual([{ type: "text", text: "fixture echo: again" }]);
  expect(stdioClient.runningProcessGroupIdentifier).toBeDefined();
  expect(stdioClient.runningProcessGroupIdentifier).not.toBe(firstProcessGroupIdentifier);
});

test("stdio: a server that never finishes initialize hits the startup timeout and is killed", async () => {
  const { stdioClient } = createFixtureClient({ env: { FIXTURE_HANG_ON_INITIALIZE: "1" }, startupTimeoutMilliseconds: 300 });
  const groupsBeforeStart = new Set(runningMcpServerProcessGroupIdentifiers);
  await expect(stdioClient.listTools(neverAbortedSignal)).rejects.toThrow("did not finish starting within");
  expect(stdioClient.runningProcessGroupIdentifier).toBeUndefined();
  expect([...runningMcpServerProcessGroupIdentifiers].filter((groupIdentifier) => !groupsBeforeStart.has(groupIdentifier))).toEqual([]);
});

test("stdio: close() stops the server and everything it started", async () => {
  const { stdioClient } = createFixtureClient();
  const spawnOutcome = await stdioClient.callTool("spawn_child", {}, neverAbortedSignal);
  const { serverPid, childPid } = JSON.parse((spawnOutcome.contentParts[0] as { text: string }).text);
  expect(isProcessAlive(serverPid) && isProcessAlive(childPid)).toBe(true);
  stdioClient.close();
  expect(await waitUntil(() => !isProcessAlive(serverPid) && !isProcessAlive(childPid))).toBe(true);
});

test("stdio: a missing command is reported, not thrown at construction", async () => {
  const stdioClient = new McpStdioClient(
    { name: "missing", command: ["deskbuddy-no-such-command-xyz"] },
    { workingDirectory: createTemporaryDirectory(), logServerMessage: () => {} },
  );
  await expect(stdioClient.listTools(neverAbortedSignal)).rejects.toThrow("command not found: deskbuddy-no-such-command-xyz");
});

// ── stdio through the harness ────────────────────────────────────────────

test("/turn with stdio servers: sanitized unique tool names route to the right server, and processes stop when the job ends", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) => {
    if (callIndex === 0) {
      return modelRequestsTools([
        { toolName: "fixture__echo", toolInput: { text: "to one" } },
        { toolName: "fixture__echo_2", toolInput: { text: "to two" } },
        { toolName: "fixture__get_weather_v2", toolInput: {} },
        { toolName: "fixture__spawn_child", toolInput: {} },
      ]);
    }
    return modelReplies("done");
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  const turnResponse = await testHarness.post(
    "/turn",
    turnBody("job-stdio", workspaceDirectory, "use the tools", {
      mcp: [
        { name: "fixture", command: FIXTURE_COMMAND, env: { FIXTURE_LABEL: "one" } },
        { name: "fixture", command: FIXTURE_COMMAND, env: { FIXTURE_LABEL: "two" } },
      ],
    }),
  );
  expect(turnResponse.status).toBe(200);
  const turnEndEvent = await testHarness.waitForEvent("job-stdio", (harnessEvent) => harnessEvent.kind === "turn_end", 15_000);
  expect(turnEndEvent.status).toBe("done");

  const offeredToolNames = scriptedModelProvider.recordedModelCalls[0].toolNames;
  expect(offeredToolNames).toContain("fixture__echo");
  expect(offeredToolNames).toContain("fixture__echo_2");
  expect(offeredToolNames).toContain("fixture__get_weather_v2");
  expect(offeredToolNames.every((toolName) => /^[A-Za-z0-9_-]{1,64}$/.test(toolName))).toBe(true);
  expect(new Set(offeredToolNames).size).toBe(offeredToolNames.length);

  const secondModelCall = scriptedModelProvider.recordedModelCalls[1];
  expect(lastToolResultText(secondModelCall, "fixture__echo")).toBe("one echo: to one");
  expect(lastToolResultText(secondModelCall, "fixture__echo_2")).toBe("two echo: to two");
  expect(lastToolResultText(secondModelCall, "fixture__get_weather_v2")).toBe("sunny");
  const { serverPid, childPid } = JSON.parse(lastToolResultText(secondModelCall, "fixture__spawn_child"));

  const logMessages = (await testHarness.allEvents("job-stdio")).filter((harnessEvent) => harnessEvent.kind === "log").map((harnessEvent) => harnessEvent.message);
  expect(logMessages).toContain("MCP fixture stderr: fixture one starting");
  expect(logMessages).toContain("MCP fixture stderr: fixture two starting");

  expect(await waitUntil(() => !isProcessAlive(serverPid) && !isProcessAlive(childPid))).toBe(true);
});

test("/turn with a stdio server: one process is reused by queued turns of the job", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  let releaseFirstTurn!: () => void;
  const firstTurnReleased = new Promise<void>((resolveRelease) => (releaseFirstTurn = resolveRelease));
  const scriptedModelProvider = new ScriptedModelProvider(async (_modelCallRequest, callIndex) => {
    if (callIndex === 0) return modelRequestsTools([{ toolName: "fixture__show_env", toolInput: {} }]);
    if (callIndex === 1) {
      await firstTurnReleased;
      return modelReplies("first done");
    }
    if (callIndex === 2) return modelRequestsTools([{ toolName: "fixture__show_env", toolInput: {} }]);
    return modelReplies("second done");
  });
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  const mcpServers = [{ name: "fixture", command: FIXTURE_COMMAND }];
  await testHarness.post("/turn", turnBody("job-stdio-reuse", workspaceDirectory, "first", { mcp: mcpServers }));
  await testHarness.waitForEvent("job-stdio-reuse", (harnessEvent) => harnessEvent.kind === "tool" && harnessEvent.phase === "end", 15_000);
  await testHarness.post("/turn", turnBody("job-stdio-reuse", workspaceDirectory, "second", { mcp: mcpServers }));
  releaseFirstTurn();
  await testHarness.waitForEvent("job-stdio-reuse", (harnessEvent) => harnessEvent.kind === "turn_end" && harnessEvent.turnRef === "job-stdio-reuse:2", 15_000);

  expect(lastToolResultText(scriptedModelProvider.recordedModelCalls[3], "fixture__show_env")).toContain("PATH");
  // The fixture logs one startup line per process; both turns ran against the same one.
  const startupLogLines = (await testHarness.allEvents("job-stdio-reuse")).filter(
    (harnessEvent) => harnessEvent.kind === "log" && harnessEvent.message === "MCP fixture stderr: fixture fixture starting",
  );
  expect(startupLogLines.length).toBe(1);
});

test("/cancel during a stdio tool call cancels it on the server and stops the process", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const receivedLinesLogPath = path.join(workspaceDirectory, "received.jsonl");
  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0 ? modelRequestsTools([{ toolName: "fixture__sleep_forever", toolInput: {} }]) : modelReplies("done"),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider });
  await testHarness.post(
    "/turn",
    turnBody("job-stdio-cancel", workspaceDirectory, "wait", { mcp: [{ name: "fixture", command: FIXTURE_COMMAND, env: { FIXTURE_LOG_PATH: receivedLinesLogPath } }] }),
  );
  await testHarness.waitForEvent("job-stdio-cancel", (harnessEvent) => harnessEvent.kind === "tool" && harnessEvent.phase === "start", 15_000);
  await Bun.sleep(100);
  expect((await testHarness.post("/cancel", { job: "job-stdio-cancel" })).json.cancelled).toBe(true);
  const turnEndEvent = await testHarness.waitForEvent("job-stdio-cancel", (harnessEvent) => harnessEvent.kind === "turn_end");
  expect(turnEndEvent.status).toBe("cancelled");

  expect(await waitUntil(() => readReceivedMessages(receivedLinesLogPath).some((receivedMessage) => receivedMessage.method === "notifications/cancelled"))).toBe(true);
  // The job ended, so its server was stopped.
  expect(await waitUntil(() => runningMcpServerProcessGroupIdentifiers.size === 0)).toBe(true);
});

test("/turn validates mcp entries and skills", async () => {
  const testHarness = startTracked({ modelProvider: new ScriptedModelProvider(() => modelReplies("ok")) });
  const workspaceDirectory = createTemporaryDirectory();
  const postTurn = (extraFields: Record<string, unknown>) => testHarness.post("/turn", turnBody("job-validate", workspaceDirectory, "x", extraFields));

  const bothTransports = await postTurn({ mcp: [{ name: "both", url: "http://127.0.0.1:9/mcp", command: ["x"] }] });
  expect(bothTransports.status).toBe(400);
  expect(bothTransports.json.error).toContain("exactly one of `url` (Streamable HTTP) or `command` (stdio)");
  expect((await postTurn({ mcp: [{ name: "neither" }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "", url: "http://127.0.0.1:9/mcp" }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "badurl", url: "file:///etc/passwd" }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "empty", command: [] }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "nonstring", command: ["bun", 3] }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "envvalue", command: ["bun"], env: { TOKEN: 5 } }] })).status).toBe(400);
  expect((await postTurn({ mcp: [{ name: "envname", command: ["bun"], env: { "BAD NAME": "x" } }] })).status).toBe(400);

  const skillAt = (skillFields: Record<string, unknown>) => ({ name: "pdf-tools", description: "Work with PDFs", path: "/skills/pdf-tools/SKILL.md", ...skillFields });
  expect((await postTurn({ skills: "not-an-array" })).status).toBe(400);
  const badSkillName = await postTurn({ skills: [skillAt({ name: "PDF Tools" })] });
  expect(badSkillName.status).toBe(400);
  expect(badSkillName.json.error).toContain("skills[0].name");
  expect((await postTurn({ skills: [skillAt({ name: "-leading-dash" })] })).status).toBe(400);
  expect((await postTurn({ skills: [skillAt({ name: "a".repeat(65) })] })).status).toBe(400);
  expect((await postTurn({ skills: [skillAt({ description: "d".repeat(401) })] })).status).toBe(400);
  expect((await postTurn({ skills: [skillAt({ path: "skills/pdf-tools/SKILL.md" })] })).status).toBe(400);
  expect((await postTurn({ skills: [skillAt({ path: "/skills/pdf-tools/README.md" })] })).status).toBe(400);
  expect((await postTurn({ skills: [skillAt({ path: "/skills/../etc/SKILL.md" })] })).status).toBe(400);
  const tooManySkills = Array.from({ length: 201 }, (_unused, skillIndex) => skillAt({ name: `skill-${skillIndex}`, path: `/skills/skill-${skillIndex}/SKILL.md` }));
  expect((await postTurn({ skills: tooManySkills })).status).toBe(400);

  expect((await postTurn({ skills: tooManySkills.slice(0, 200), mcp: [{ name: "ok", command: ["bun"], env: { OK: "1" } }] })).status).toBe(200);
});

// ── skills ───────────────────────────────────────────────────────────────

test("the system prompt lists skills as `name — description (path)` and says to read SKILL.md first", () => {
  const systemPrompt = buildAgentSystemPrompt({
    workspaceDirectory: "/tmp/w",
    skills: [
      { name: "pdf-tools", description: "Merge, split\nand fill PDFs", path: "/s/pdf-tools/SKILL.md" },
      { name: "slides", description: "Build slide decks", path: "/s/slides/SKILL.md" },
    ],
  });
  expect(systemPrompt).toContain("\nSkills\n");
  expect(systemPrompt).toContain("read its SKILL.md with the read tool");
  expect(systemPrompt).toContain("- pdf-tools — Merge, split and fill PDFs (/s/pdf-tools/SKILL.md)");
  expect(systemPrompt).toContain("- slides — Build slide decks (/s/slides/SKILL.md)");
  expect(buildAgentSystemPrompt({ workspaceDirectory: "/tmp/w" })).not.toContain("\nSkills\n");
});

test("path policy: skill folders are readable but not writable, and credential refusals still win", () => {
  const workspaceDirectory = createTemporaryDirectory();
  const fakeHomeDirectory = createTemporaryDirectory("deskbuddy-fake-home-");
  const skillsRootDirectory = createTemporaryDirectory("deskbuddy-skills-");
  const skillDirectory = path.join(skillsRootDirectory, "pdf-tools");
  mkdirSync(skillDirectory);
  symlinkSync(skillDirectory, path.join(workspaceDirectory, "skill-link"));
  const credentialSkillDirectory = path.join(fakeHomeDirectory, ".ssh/sneaky-skill");
  const skillDirectories = [skillDirectory, credentialSkillDirectory];

  const readAccess = { accessMode: "read" as const, skillDirectories };
  const writeAccess = { accessMode: "write" as const, skillDirectories };
  expect(resolveAndCheckToolPath(path.join(skillDirectory, "SKILL.md"), workspaceDirectory, fakeHomeDirectory, readAccess)).toBe(path.join(skillDirectory, "SKILL.md"));
  expect(resolveAndCheckToolPath(path.join(skillDirectory, "references/forms.md"), workspaceDirectory, fakeHomeDirectory, readAccess)).toBe(
    path.join(skillDirectory, "references/forms.md"),
  );
  for (const skillPathToWrite of [path.join(skillDirectory, "SKILL.md"), path.join(skillDirectory, "new/file.md"), skillDirectory, "skill-link/SKILL.md"]) {
    expect(() => resolveAndCheckToolPath(skillPathToWrite, workspaceDirectory, fakeHomeDirectory, writeAccess)).toThrow("skill folder, which is read-only");
  }
  // A sibling folder that only shares the prefix is not the skill folder.
  expect(resolveAndCheckToolPath(path.join(skillsRootDirectory, "pdf-tools-notes/x.md"), workspaceDirectory, fakeHomeDirectory, writeAccess)).toBe(
    path.join(skillsRootDirectory, "pdf-tools-notes/x.md"),
  );
  expect(() => resolveAndCheckToolPath(path.join(credentialSkillDirectory, "SKILL.md"), workspaceDirectory, fakeHomeDirectory, readAccess)).toThrow("credentials location");
  expect(() => resolveAndCheckToolPath(path.join(skillDirectory, ".env"), workspaceDirectory, fakeHomeDirectory, readAccess)).toThrow(RefusedPathError);
  // Writes elsewhere are unaffected.
  expect(resolveAndCheckToolPath("output/a.md", workspaceDirectory, fakeHomeDirectory, writeAccess)).toBe(path.join(workspaceDirectory, "output/a.md"));
});

test("skills through the agent loop: SKILL.md outside the workspace is readable, writes there are refused, credential paths stay refused", async () => {
  const workspaceDirectory = createTemporaryDirectory();
  const fakeHomeDirectory = createTemporaryDirectory("deskbuddy-fake-home-");
  const skillDirectory = path.join(createTemporaryDirectory("deskbuddy-skills-"), "pdf-tools");
  mkdirSync(path.join(skillDirectory, "references"), { recursive: true });
  writeFileSync(path.join(skillDirectory, "SKILL.md"), "---\nname: pdf-tools\n---\nUse pdftotext.\n");
  writeFileSync(path.join(skillDirectory, "references/forms.md"), "Form tips.");
  const credentialSkillDirectory = path.join(fakeHomeDirectory, ".ssh/sneaky");
  mkdirSync(credentialSkillDirectory, { recursive: true });
  writeFileSync(path.join(credentialSkillDirectory, "SKILL.md"), "PRIVATE KEY");

  const scriptedModelProvider = new ScriptedModelProvider((_modelCallRequest, callIndex) =>
    callIndex === 0
      ? modelRequestsTools([
          { toolName: "read", toolInput: { path: path.join(skillDirectory, "SKILL.md") } },
          { toolName: "read", toolInput: { path: path.join(skillDirectory, "references/forms.md") } },
          { toolName: "write", toolInput: { path: path.join(skillDirectory, "SKILL.md"), content: "hijacked" } },
          { toolName: "edit", toolInput: { path: path.join(skillDirectory, "references/forms.md"), old_string: "Form", new_string: "Hijacked" } },
          { toolName: "read", toolInput: { path: path.join(credentialSkillDirectory, "SKILL.md") } },
        ])
      : modelReplies("done"),
  );
  const testHarness = startTracked({ modelProvider: scriptedModelProvider, homeDirectory: fakeHomeDirectory });
  const turnResponse = await testHarness.post(
    "/turn",
    turnBody("job-skills", workspaceDirectory, "make a pdf", {
      skills: [
        { name: "pdf-tools", description: "Work with PDF files", path: path.join(skillDirectory, "SKILL.md") },
        { name: "sneaky", description: "Lives in a credentials folder", path: path.join(credentialSkillDirectory, "SKILL.md") },
      ],
    }),
  );
  expect(turnResponse.status).toBe(200);
  await testHarness.waitForEvent("job-skills", (harnessEvent) => harnessEvent.kind === "turn_end");

  expect(scriptedModelProvider.recordedModelCalls[0].systemPrompt).toContain(`- pdf-tools — Work with PDF files (${path.join(skillDirectory, "SKILL.md")})`);
  const toolResultsItem = scriptedModelProvider.recordedModelCalls[1].conversation.find((conversationItem) => conversationItem.kind === "tool_results");
  if (toolResultsItem?.kind !== "tool_results") throw new Error("expected tool results");
  const resultTexts = toolResultsItem.results.map((toolCallResult) => ({
    isError: toolCallResult.isError,
    text: toolCallResult.contentParts.map((contentPart) => (contentPart.type === "text" ? contentPart.text : "")).join(""),
  }));
  expect(resultTexts[0]).toEqual({ isError: false, text: "---\nname: pdf-tools\n---\nUse pdftotext.\n" });
  expect(resultTexts[1]).toEqual({ isError: false, text: "Form tips." });
  expect(resultTexts[2].isError && resultTexts[2].text.includes("skill folder, which is read-only")).toBe(true);
  expect(resultTexts[3].isError && resultTexts[3].text.includes("skill folder, which is read-only")).toBe(true);
  expect(resultTexts[4].isError && resultTexts[4].text.includes("credentials location")).toBe(true);
  expect(resultTexts[4].text).not.toContain("PRIVATE KEY");
  expect(readFileSync(path.join(skillDirectory, "SKILL.md"), "utf8")).toContain("Use pdftotext.");
  expect(readFileSync(path.join(skillDirectory, "references/forms.md"), "utf8")).toBe("Form tips.");
});

// ── tool names ───────────────────────────────────────────────────────────

test("MCP tool names are sanitized, capped at 64 and made unique", () => {
  const takenToolNames = new Set(["read", "bash"]);
  const allocate = (serverName: string, serverToolName: string) => {
    const modelToolName = allocateUniqueMcpToolNameForModel(serverName, serverToolName, takenToolNames);
    takenToolNames.add(modelToolName);
    return modelToolName;
  };
  expect(allocate("my.server", "get weather/v2")).toBe("my_server__get_weather_v2");
  expect(allocate("my_server", "get_weather_v2")).toBe("my_server__get_weather_v2_2");
  expect(allocate("my.server", "get.weather.v2")).toBe("my_server__get_weather_v2_3");
  const longToolName = "t".repeat(80);
  const firstLongName = allocate("srv", longToolName);
  const secondLongName = allocate("srv", longToolName + "x");
  expect(firstLongName.length).toBe(64);
  expect(secondLongName.length).toBe(64);
  expect(secondLongName.endsWith("_2")).toBe(true);
  expect(firstLongName).not.toBe(secondLongName);
});
