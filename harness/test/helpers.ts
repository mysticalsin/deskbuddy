import { mkdtempSync, realpathSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { startHarnessServer, type RunningHarnessServer } from "../src/server.ts";
import type { AgentLoopLimits } from "../src/agentJob.ts";
import type { ModelCallRequest, ModelCallResult, ModelProvider, ToolCallRequest } from "../src/types.ts";

export const TEST_HARNESS_TOKEN = "test-harness-token";

export function createTemporaryDirectory(namePrefix = "deskbuddy-harness-test-"): string {
  return realpathSync(mkdtempSync(path.join(os.tmpdir(), namePrefix)));
}

/** A copy of what the provider was asked, safe to inspect after the loop mutates its conversation. */
export interface RecordedModelCall {
  model: string;
  purpose: ModelCallRequest["purpose"];
  systemPrompt: string;
  toolNames: string[];
  conversation: ModelCallRequest["conversation"];
}

export type ScriptedModelHandler = (modelCallRequest: ModelCallRequest, callIndex: number) => Promise<ModelCallResult> | ModelCallResult;

export class ScriptedModelProvider implements ModelProvider {
  readonly recordedModelCalls: RecordedModelCall[] = [];
  private readonly scriptedModelHandler: ScriptedModelHandler;

  constructor(scriptedModelHandler: ScriptedModelHandler) {
    this.scriptedModelHandler = scriptedModelHandler;
  }

  async callModel(modelCallRequest: ModelCallRequest): Promise<ModelCallResult> {
    const callIndex = this.recordedModelCalls.length;
    this.recordedModelCalls.push({
      model: modelCallRequest.model,
      purpose: modelCallRequest.purpose,
      systemPrompt: modelCallRequest.systemPrompt,
      toolNames: modelCallRequest.tools.map((toolDefinition) => toolDefinition.name),
      conversation: structuredClone(modelCallRequest.conversation),
    });
    const modelCallResult = await this.scriptedModelHandler(modelCallRequest, callIndex);
    // Real providers report visible text as it streams; mirror that.
    if (modelCallResult.assistantItem.visibleText) modelCallRequest.onVisibleText?.(modelCallResult.assistantItem.visibleText);
    return modelCallResult;
  }
}

let toolCallCounter = 0;

export function modelRequestsTools(toolCalls: Array<{ toolName: string; toolInput: Record<string, unknown> }>, inputTokens = 1_000): ModelCallResult {
  const toolCallRequests: ToolCallRequest[] = toolCalls.map((toolCall) => ({
    callId: `call_${++toolCallCounter}`,
    toolName: toolCall.toolName,
    toolInput: toolCall.toolInput,
  }));
  return {
    assistantItem: { kind: "assistant", visibleText: "", toolCalls: toolCallRequests },
    stopReason: "tool_use",
    usage: { inputTokens, outputTokens: 50, cacheReadInputTokens: 0, cacheCreationInputTokens: 0 },
  };
}

export function modelReplies(replyText: string): ModelCallResult {
  return {
    assistantItem: { kind: "assistant", visibleText: replyText, toolCalls: [] },
    stopReason: "end_turn",
    usage: { inputTokens: 1_000, outputTokens: 20, cacheReadInputTokens: 0, cacheCreationInputTokens: 0 },
  };
}

/** Text of the tool result with this tool name in the newest tool_results item of a recorded call. */
export function lastToolResultText(recordedModelCall: RecordedModelCall, toolName?: string): string {
  const toolResultsItems = recordedModelCall.conversation.filter((conversationItem) => conversationItem.kind === "tool_results");
  const newestToolResultsItem = toolResultsItems[toolResultsItems.length - 1];
  if (!newestToolResultsItem || newestToolResultsItem.kind !== "tool_results") return "";
  const matchingResult = newestToolResultsItem.results.find((toolCallResult) => !toolName || toolCallResult.toolName === toolName);
  return (matchingResult?.contentParts ?? []).map((contentPart) => (contentPart.type === "text" ? contentPart.text : "[image]")).join("\n");
}

export interface TestHarness {
  baseUrl: string;
  runningHarnessServer: RunningHarnessServer;
  stateDirectory: string;
  post: (routePath: string, requestBody: unknown) => Promise<{ status: number; json: any }>;
  getEvents: (jobIdentifier: string, afterSequenceNumber?: number, waitMilliseconds?: number) => Promise<{ status: number; json: any }>;
  waitForEvent: (jobIdentifier: string, eventPredicate: (harnessEvent: any) => boolean, timeoutMilliseconds?: number) => Promise<any>;
  allEvents: (jobIdentifier: string) => Promise<any[]>;
  stop: () => void;
}

export function startTestHarness(testHarnessOptions: {
  modelProvider: ModelProvider;
  stateDirectory?: string;
  homeDirectory?: string;
  agentLoopLimits?: Partial<AgentLoopLimits>;
}): TestHarness {
  const stateDirectory = testHarnessOptions.stateDirectory ?? createTemporaryDirectory("deskbuddy-state-");
  const runningHarnessServer = startHarnessServer({
    authToken: TEST_HARNESS_TOKEN,
    stateDirectory,
    homeDirectory: testHarnessOptions.homeDirectory ?? createTemporaryDirectory("deskbuddy-home-"),
    modelProviderFactory: () => testHarnessOptions.modelProvider,
    agentLoopLimits: testHarnessOptions.agentLoopLimits,
  });
  const baseUrl = `http://127.0.0.1:${runningHarnessServer.port}`;
  const authorizationHeaders = { authorization: `Bearer ${TEST_HARNESS_TOKEN}` };

  const post = async (routePath: string, requestBody: unknown) => {
    const response = await fetch(baseUrl + routePath, {
      method: "POST",
      headers: { ...authorizationHeaders, "content-type": "application/json" },
      body: JSON.stringify(requestBody),
    });
    return { status: response.status, json: await response.json() };
  };
  const getEvents = async (jobIdentifier: string, afterSequenceNumber = 0, waitMilliseconds = 0) => {
    const response = await fetch(`${baseUrl}/events?job=${encodeURIComponent(jobIdentifier)}&after=${afterSequenceNumber}&wait=${waitMilliseconds}`, {
      headers: authorizationHeaders,
    });
    return { status: response.status, json: await response.json() };
  };
  const waitForEvent = async (jobIdentifier: string, eventPredicate: (harnessEvent: any) => boolean, timeoutMilliseconds = 8_000) => {
    const deadline = Date.now() + timeoutMilliseconds;
    let afterSequenceNumber = 0;
    while (Date.now() < deadline) {
      const { status, json } = await getEvents(jobIdentifier, afterSequenceNumber, Math.min(1_000, Math.max(1, deadline - Date.now())));
      if (status === 200) {
        for (const harnessEvent of json.events) {
          if (eventPredicate(harnessEvent)) return harnessEvent;
          afterSequenceNumber = harnessEvent.seq;
        }
      } else {
        await Bun.sleep(20);
      }
    }
    throw new Error(`Timed out waiting for an event on ${jobIdentifier}`);
  };
  const allEvents = async (jobIdentifier: string) => (await getEvents(jobIdentifier, 0, 0)).json.events as any[];

  return { baseUrl, runningHarnessServer, stateDirectory, post, getEvents, waitForEvent, allEvents, stop: runningHarnessServer.stop };
}

export function turnBody(jobIdentifier: string, workspaceDirectory: string, turnText = "Do the task.", extraFields: Record<string, unknown> = {}) {
  return {
    job: jobIdentifier,
    text: turnText,
    images: [],
    workspace: workspaceDirectory,
    model: "claude-sonnet-5-5",
    worker: { base: "http://127.0.0.1:9", authHeaders: { "x-app-token": "unused-in-tests" } },
    ...extraFields,
  };
}
