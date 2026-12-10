import { randomUUID } from "node:crypto";
import path from "node:path";
import { JobEventLog } from "./eventLog.ts";
import {
  EVENTS_FILE_NAME,
  ensureJobDirectory,
  type JobStatus,
  type PersistedJobRecord,
  type PersistedTurnRecord,
  writeJobRecord,
  writeTurnRecords,
} from "./jobPersistence.ts";
import { allocateUniqueMcpToolNameForModel, McpHttpClient, type McpClientBase, type RegisteredMcpTool } from "./mcpClient.ts";
import { McpStdioClient } from "./mcpStdioClient.ts";
import { ModelHttpError } from "./modelProviders.ts";
import { buildAgentSystemPrompt, COMPACTION_INSTRUCTION } from "./systemPrompt.ts";
import { buildBuiltinTools, createEmptyWorkingMemory, type BuiltinTool, type JobWorkingMemory, type ToolExecutionContext } from "./tools/builtinTools.ts";
import type {
  ConversationItem,
  McpServerConfiguration,
  ModelCallResult,
  ModelProvider,
  ModelProviderFactory,
  PlanStep,
  ToolCallRequest,
  ToolCallResult,
  ToolDefinition,
  UserContentPart,
} from "./types.ts";
import { prepareJobWorkspace, readJobMemoryNote, readWorkspaceAgentInstructions } from "./workspace.ts";

/**
 * One agent job: its conversation, turn queue, event log and on-disk state,
 * plus the agent loop that runs each turn.
 */

export interface AgentLoopLimits {
  maximumStepsPerTurn: number;
  turnWallClockMilliseconds: number;
  modelCallTimeoutMilliseconds: number;
  compactionThresholdTokens: number;
}

export const DEFAULT_AGENT_LOOP_LIMITS: AgentLoopLimits = {
  maximumStepsPerTurn: 120,
  turnWallClockMilliseconds: 30 * 60_000,
  modelCallTimeoutMilliseconds: 10 * 60_000,
  compactionThresholdTokens: 160_000,
};

export interface AgentJobDependencies {
  stateDirectory: string;
  homeDirectory: string;
  modelProviderFactory: ModelProviderFactory;
  fetchImplementation: typeof fetch;
  agentLoopLimits: AgentLoopLimits;
}

const RETRYABLE_MODEL_HTTP_STATUSES = new Set([408, 409, 429, 500, 502, 503, 504, 529]);
const MODEL_RETRY_DELAYS_MILLISECONDS = [2_000, 8_000];
const APPROXIMATE_TOKENS_PER_IMAGE = 1_600;
const INTERRUPTED_TURN_PREFIX =
  "Note: this task was interrupted when the Deskbuddy agent runner restarted. Check the workspace (output/, tmp/, report.md, .deskbuddy/memory.md) for work already done before repeating anything.\n\n";

class TurnAbortedError extends Error {}

interface PendingQuestion {
  questionText: string;
  resolveAnswer: (answerText: string) => void;
  rejectAnswer: (abortError: Error) => void;
}

type AbortReason = "cancelled" | "wall_clock" | "shutdown";

function estimateTokensForContentParts(contentParts: UserContentPart[]): number {
  let estimatedTokens = 0;
  for (const contentPart of contentParts) {
    estimatedTokens += contentPart.type === "text" ? Math.ceil(contentPart.text.length / 4) : APPROXIMATE_TOKENS_PER_IMAGE;
  }
  return estimatedTokens;
}

export function estimateConversationTokens(conversation: ConversationItem[]): number {
  let estimatedTokens = 0;
  for (const conversationItem of conversation) {
    if (conversationItem.kind === "user") estimatedTokens += estimateTokensForContentParts(conversationItem.contentParts);
    else if (conversationItem.kind === "assistant") estimatedTokens += Math.ceil(JSON.stringify(conversationItem.rawProviderOutput?.rawItems ?? conversationItem).length / 4);
    else {
      for (const toolCallResult of conversationItem.results) estimatedTokens += estimateTokensForContentParts(toolCallResult.contentParts);
      estimatedTokens += estimateTokensForContentParts(conversationItem.trailingUserContentParts);
    }
  }
  return estimatedTokens;
}

export function parseImageDataUrl(imageDataUrl: string): UserContentPart | undefined {
  const dataUrlMatch = /^data:(image\/[A-Za-z0-9.+-]+);base64,([A-Za-z0-9+/=\s]+)$/.exec(imageDataUrl);
  if (!dataUrlMatch) return undefined;
  return { type: "image", mediaType: dataUrlMatch[1].toLowerCase(), base64Data: dataUrlMatch[2].replace(/\s/g, "") };
}

function sleepUnlessAborted(sleepMilliseconds: number, abortSignal: AbortSignal): Promise<void> {
  return new Promise((resolveSleep, rejectSleep) => {
    if (abortSignal.aborted) return rejectSleep(new TurnAbortedError("aborted"));
    const sleepTimeout = setTimeout(() => {
      abortSignal.removeEventListener("abort", handleAbort);
      resolveSleep();
    }, sleepMilliseconds);
    const handleAbort = () => {
      clearTimeout(sleepTimeout);
      rejectSleep(new TurnAbortedError("aborted"));
    };
    abortSignal.addEventListener("abort", handleAbort, { once: true });
  });
}

export class AgentJob {
  readonly jobIdentifier: string;
  readonly jobDirectory: string;
  readonly eventLog: JobEventLog;
  readonly turnRecords: PersistedTurnRecord[] = [];
  conversation: ConversationItem[] = [];

  private readonly dependencies: AgentJobDependencies;
  private jobRecord: PersistedJobRecord;
  private systemPrompt: string | undefined;
  private readonly workingMemory: JobWorkingMemory = createEmptyWorkingMemory();
  private planSteps: PlanStep[] = [];
  private pendingSteerContentParts: UserContentPart[] = [];
  private readonly pendingQuestionsByIdentifier = new Map<string, PendingQuestion>();
  /** One client per MCP server configuration; a stdio client owns at most one server process. */
  private readonly mcpClientsByKey = new Map<string, McpClientBase>();
  /** Folders of every skill listed for this job: readable by the file tools, never writable. */
  private readonly skillDirectories = new Set<string>();
  private currentTurnAbortController: AbortController | undefined;
  private isProcessingTurnQueue = false;
  private estimatedContextTokens = 0;

  constructor(jobIdentifier: string, workspaceDirectory: string, dependencies: AgentJobDependencies, restartedFrom?: string) {
    this.jobIdentifier = jobIdentifier;
    this.dependencies = dependencies;
    this.jobDirectory = ensureJobDirectory(dependencies.stateDirectory, jobIdentifier);
    this.eventLog = new JobEventLog(jobIdentifier, path.join(this.jobDirectory, EVENTS_FILE_NAME));
    const creationTime = Date.now();
    this.jobRecord = { job: jobIdentifier, status: "idle", workspace: workspaceDirectory, createdAt: creationTime, updatedAt: creationTime, restartedFrom };
    this.persistJobRecord();
  }

  get isRunning(): boolean {
    return this.turnRecords.some((turnRecord) => turnRecord.status === "running" || turnRecord.status === "queued");
  }

  get lastTurnRecord(): PersistedTurnRecord | undefined {
    return this.turnRecords[this.turnRecords.length - 1];
  }

  // ── Public operations (called by the HTTP layer) ───────────────────────

  enqueueTurn(turnRecordWithoutReference: Omit<PersistedTurnRecord, "turnRef" | "status" | "createdAt">): PersistedTurnRecord {
    const turnRecord: PersistedTurnRecord = {
      ...turnRecordWithoutReference,
      turnRef: `${this.jobIdentifier}:${this.turnRecords.length + 1}`,
      status: "queued",
      createdAt: Date.now(),
    };
    this.turnRecords.push(turnRecord);
    this.jobRecord.workspace = turnRecord.workspace;
    this.persistTurnsAndJob();
    void this.processTurnQueue();
    return turnRecord;
  }

  /** Restores a finished turn (from a crashed job) as context without running it again. */
  restoreCompletedTurnAsContext(completedTurnRecord: PersistedTurnRecord): void {
    this.turnRecords.push({ ...completedTurnRecord, turnRef: `${this.jobIdentifier}:${this.turnRecords.length + 1}` });
    this.conversation.push({ kind: "user", contentParts: [{ type: "text", text: completedTurnRecord.text }] });
    this.conversation.push({ kind: "assistant", visibleText: completedTurnRecord.finalText || "(done)", toolCalls: [] });
    this.persistTurnsAndJob();
  }

  enqueueInterruptedTurn(interruptedTurnRecord: PersistedTurnRecord): PersistedTurnRecord {
    const { turnRef: _previousTurnReference, status: _previousStatus, createdAt: _previousCreationTime, error: _previousError, finishedAt: _previousFinishTime, ...replayableFields } =
      interruptedTurnRecord;
    return this.enqueueTurn({ ...replayableFields, text: INTERRUPTED_TURN_PREFIX + interruptedTurnRecord.text });
  }

  steer(steerText: string, steerImageParts: UserContentPart[]): void {
    const steerContentParts: UserContentPart[] = [];
    if (steerText.trim()) steerContentParts.push({ type: "text", text: `The user added while you were working: ${steerText}` });
    steerContentParts.push(...steerImageParts);
    this.pendingSteerContentParts.push(...steerContentParts);
    this.eventLog.append("log", { level: "info", message: "steer received; applied at the next step" });
  }

  cancel(): boolean {
    let cancelledSomething = false;
    for (const turnRecord of this.turnRecords) {
      if (turnRecord.status === "queued") {
        turnRecord.status = "cancelled";
        turnRecord.finishedAt = Date.now();
        this.eventLog.append("turn_end", { turnRef: turnRecord.turnRef, status: "cancelled" });
        cancelledSomething = true;
      }
    }
    if (this.currentTurnAbortController && !this.currentTurnAbortController.signal.aborted) {
      this.currentTurnAbortController.abort("cancelled" satisfies AbortReason);
      cancelledSomething = true;
    }
    this.persistTurnsAndJob();
    return cancelledSomething;
  }

  answerQuestion(questionIdentifier: string, answerText: string): boolean {
    const pendingQuestion = this.pendingQuestionsByIdentifier.get(questionIdentifier);
    if (!pendingQuestion) return false;
    this.pendingQuestionsByIdentifier.delete(questionIdentifier);
    this.eventLog.append("answer", { questionId: questionIdentifier, text: answerText });
    pendingQuestion.resolveAnswer(answerText);
    return true;
  }

  /** Stops the job's stdio MCP server processes (they restart on next use). */
  closeMcpConnections(): void {
    for (const mcpClient of this.mcpClientsByKey.values()) mcpClient.close();
  }

  /** Stops the running turn because the harness is shutting down; state stays "running" so it resumes on next launch. */
  abortForShutdown(): void {
    this.currentTurnAbortController?.abort("shutdown" satisfies AbortReason);
  }

  markRestartedAs(newJobIdentifier: string): void {
    this.jobRecord.status = "restarted";
    this.jobRecord.restartedAs = newJobIdentifier;
    this.persistJobRecord();
  }

  // ── Persistence ────────────────────────────────────────────────────────

  private persistJobRecord(): void {
    this.jobRecord.updatedAt = Date.now();
    writeJobRecord(this.jobDirectory, this.jobRecord);
  }

  private persistTurnsAndJob(): void {
    if (this.jobRecord.status !== "restarted") {
      const lastFinishedTurn = [...this.turnRecords].reverse().find((turnRecord) => turnRecord.status !== "queued" && turnRecord.status !== "running");
      const derivedStatus: JobStatus = this.isRunning ? "running" : ((lastFinishedTurn?.status as JobStatus | undefined) ?? "idle");
      this.jobRecord.status = derivedStatus;
    }
    writeTurnRecords(this.jobDirectory, this.turnRecords);
    this.persistJobRecord();
  }

  // ── Turn queue ─────────────────────────────────────────────────────────

  private async processTurnQueue(): Promise<void> {
    if (this.isProcessingTurnQueue) return;
    this.isProcessingTurnQueue = true;
    try {
      let nextQueuedTurn: PersistedTurnRecord | undefined;
      while ((nextQueuedTurn = this.turnRecords.find((turnRecord) => turnRecord.status === "queued"))) {
        const shutdownRequested = await this.runTurn(nextQueuedTurn);
        if (shutdownRequested) return;
      }
      // The job has nothing left to run (done, failed or cancelled): stop its MCP server processes.
      // A follow-up turn starts them again.
      this.closeMcpConnections();
    } finally {
      this.isProcessingTurnQueue = false;
    }
  }

  /** Runs one turn to completion. Returns true when it stopped because the harness is shutting down. */
  private async runTurn(turnRecord: PersistedTurnRecord): Promise<boolean> {
    turnRecord.status = "running";
    this.persistTurnsAndJob();

    const turnAbortController = new AbortController();
    this.currentTurnAbortController = turnAbortController;
    const wallClockTimeout = setTimeout(() => turnAbortController.abort("wall_clock" satisfies AbortReason), this.dependencies.agentLoopLimits.turnWallClockMilliseconds);

    let finalStatus: "done" | "failed" | "cancelled" = "done";
    let failureMessage: string | undefined;
    try {
      turnRecord.finalText = await this.runAgentLoop(turnRecord, turnAbortController.signal);
    } catch (turnError) {
      const abortReason = turnAbortController.signal.reason as AbortReason | undefined;
      if (turnAbortController.signal.aborted && abortReason === "shutdown") {
        clearTimeout(wallClockTimeout);
        return true;
      }
      if (turnAbortController.signal.aborted && abortReason === "cancelled") {
        finalStatus = "cancelled";
      } else if (turnAbortController.signal.aborted && abortReason === "wall_clock") {
        finalStatus = "failed";
        failureMessage = "The turn hit the 30 minute time limit.";
      } else {
        finalStatus = "failed";
        failureMessage = turnError instanceof Error ? turnError.message : String(turnError);
      }
      this.repairConversationAfterInterruption();
    } finally {
      clearTimeout(wallClockTimeout);
      if (this.currentTurnAbortController === turnAbortController) this.currentTurnAbortController = undefined;
      for (const [questionIdentifier, pendingQuestion] of this.pendingQuestionsByIdentifier) {
        pendingQuestion.rejectAnswer(new TurnAbortedError("turn ended"));
        this.pendingQuestionsByIdentifier.delete(questionIdentifier);
      }
    }

    turnRecord.status = finalStatus;
    turnRecord.error = failureMessage;
    turnRecord.finishedAt = Date.now();
    this.persistTurnsAndJob();
    this.eventLog.append("turn_end", { turnRef: turnRecord.turnRef, status: finalStatus, ...(failureMessage ? { error: failureMessage } : {}) });
    return false;
  }

  /** Keeps the conversation valid for the next turn: every tool call needs a result. */
  private repairConversationAfterInterruption(): void {
    const lastConversationItem = this.conversation[this.conversation.length - 1];
    if (lastConversationItem?.kind === "assistant" && lastConversationItem.toolCalls.length > 0) {
      this.conversation.push({
        kind: "tool_results",
        results: lastConversationItem.toolCalls.map((toolCall) => ({
          callId: toolCall.callId,
          toolName: toolCall.toolName,
          isError: true,
          contentParts: [{ type: "text", text: "Interrupted before this tool finished." }],
        })),
        trailingUserContentParts: [],
      });
    }
    this.pendingSteerContentParts = [];
  }

  // ── Agent loop ─────────────────────────────────────────────────────────

  private async runAgentLoop(turnRecord: PersistedTurnRecord, turnAbortSignal: AbortSignal): Promise<string> {
    const workspaceDirectory = turnRecord.workspace;
    prepareJobWorkspace(workspaceDirectory);
    if (this.systemPrompt === undefined) {
      this.systemPrompt = buildAgentSystemPrompt({
        workspaceDirectory,
        workspaceAgentInstructions: readWorkspaceAgentInstructions(workspaceDirectory),
        jobInstructions: turnRecord.instructions,
        skills: turnRecord.skills,
      });
    }
    for (const skill of turnRecord.skills ?? []) this.skillDirectories.add(path.dirname(skill.path));
    const builtinTools = buildBuiltinTools(turnRecord.planTool);
    const registeredMcpTools = await this.connectMcpServers(turnRecord, builtinTools, turnAbortSignal);
    const toolDefinitions: ToolDefinition[] = [...builtinTools.map((builtinTool) => builtinTool.definition), ...registeredMcpTools.map((mcpTool) => mcpTool.toolDefinition)];
    const modelProvider = this.dependencies.modelProviderFactory(turnRecord.model, turnRecord.worker);

    const firstTurnInstructions = this.turnRecords[0]?.instructions;
    const turnContentParts: UserContentPart[] = [];
    let turnText = turnRecord.text;
    if (turnRecord.instructions && turnRecord.instructions !== firstTurnInstructions) {
      turnText = `${turnText}\n\nAdditional instructions for this request:\n${turnRecord.instructions}`;
    }
    turnContentParts.push({ type: "text", text: turnText });
    for (const imageDataUrl of turnRecord.images) {
      const imagePart = parseImageDataUrl(imageDataUrl);
      if (imagePart) turnContentParts.push(imagePart);
    }
    turnContentParts.push(...this.pendingSteerContentParts.splice(0));
    this.conversation.push({ kind: "user", contentParts: turnContentParts });
    this.estimatedContextTokens += estimateTokensForContentParts(turnContentParts);

    const toolExecutionContext: ToolExecutionContext = {
      workspaceDirectory,
      homeDirectory: this.dependencies.homeDirectory,
      abortSignal: turnAbortSignal,
      workingMemory: this.workingMemory,
      emitCommentary: (commentaryText) => this.eventLog.append("commentary", { text: commentaryText }),
      askUser: (questionText, answerChoices) => this.askUser(questionText, answerChoices, turnAbortSignal),
      updatePlan: (planSteps) => {
        this.planSteps = planSteps;
        this.eventLog.append("plan", { steps: planSteps });
      },
      fetchImplementation: this.dependencies.fetchImplementation,
      skillDirectories: [...this.skillDirectories],
    };

    let lastVisibleText = "";
    const { maximumStepsPerTurn, compactionThresholdTokens } = this.dependencies.agentLoopLimits;
    for (let stepNumber = 1; stepNumber <= maximumStepsPerTurn; stepNumber++) {
      if (turnAbortSignal.aborted) throw new TurnAbortedError("aborted");

      if (this.estimatedContextTokens > compactionThresholdTokens) {
        await this.compactConversation(modelProvider, turnRecord.model, toolDefinitions, workspaceDirectory, turnAbortSignal);
      }

      const modelCallResult = await this.callModelWithRetries(modelProvider, {
        model: turnRecord.model,
        toolDefinitions,
        turnAbortSignal,
        purpose: "agent",
        conversation: this.conversation,
      });
      this.conversation.push(modelCallResult.assistantItem);
      const usage = modelCallResult.usage;
      this.estimatedContextTokens = usage.inputTokens + usage.cacheReadInputTokens + usage.cacheCreationInputTokens + usage.outputTokens;
      this.eventLog.append("stats", {
        step: stepNumber,
        model: turnRecord.model,
        servedByModel: modelCallResult.servedByModel,
        inputTokens: usage.inputTokens,
        outputTokens: usage.outputTokens,
        cacheReadInputTokens: usage.cacheReadInputTokens,
        cacheCreationInputTokens: usage.cacheCreationInputTokens,
        contextTokens: this.estimatedContextTokens,
      });
      if (modelCallResult.assistantItem.visibleText) lastVisibleText = modelCallResult.assistantItem.visibleText;

      if (modelCallResult.stopReason === "refusal") {
        throw new Error("The model declined this request.");
      }

      if (modelCallResult.assistantItem.toolCalls.length > 0) {
        const toolCallResults = await this.executeToolCalls(modelCallResult.assistantItem.toolCalls, builtinTools, registeredMcpTools, toolExecutionContext);
        const trailingUserContentParts = this.pendingSteerContentParts.splice(0);
        this.conversation.push({ kind: "tool_results", results: toolCallResults, trailingUserContentParts });
        for (const toolCallResult of toolCallResults) this.estimatedContextTokens += estimateTokensForContentParts(toolCallResult.contentParts);
        this.estimatedContextTokens += estimateTokensForContentParts(trailingUserContentParts);
        continue;
      }

      if (this.pendingSteerContentParts.length > 0) {
        const steerContentParts = this.pendingSteerContentParts.splice(0);
        this.conversation.push({ kind: "user", contentParts: steerContentParts });
        this.estimatedContextTokens += estimateTokensForContentParts(steerContentParts);
        continue;
      }

      if (modelCallResult.stopReason === "max_tokens") {
        this.conversation.push({ kind: "user", contentParts: [{ type: "text", text: "Your reply was cut off by the output limit. Continue from where you stopped." }] });
        continue;
      }

      return lastVisibleText;
    }
    throw new Error(`The turn hit the ${maximumStepsPerTurn} step limit.`);
  }

  private async callModelWithRetries(
    modelProvider: ModelProvider,
    callParameters: { model: string; toolDefinitions: ToolDefinition[]; turnAbortSignal: AbortSignal; purpose: "agent" | "compaction"; conversation: ConversationItem[] },
  ): Promise<ModelCallResult> {
    for (let attemptIndex = 0; ; attemptIndex++) {
      const modelCallAbortSignal = AbortSignal.any([
        callParameters.turnAbortSignal,
        AbortSignal.timeout(this.dependencies.agentLoopLimits.modelCallTimeoutMilliseconds),
      ]);
      try {
        return await modelProvider.callModel({
          model: callParameters.model,
          systemPrompt: this.systemPrompt ?? "",
          tools: callParameters.toolDefinitions,
          conversation: callParameters.conversation,
          purpose: callParameters.purpose,
          abortSignal: modelCallAbortSignal,
          onThinkingText: (thinkingText) => this.eventLog.append("thinking", { text: thinkingText }),
          onVisibleText:
            callParameters.purpose === "agent" ? (visibleText) => this.eventLog.append("commentary", { text: visibleText }) : undefined,
        });
      } catch (modelCallError) {
        if (callParameters.turnAbortSignal.aborted) throw modelCallError;
        const timedOut = modelCallAbortSignal.aborted;
        const isRetryable =
          !timedOut &&
          (modelCallError instanceof ModelHttpError ? RETRYABLE_MODEL_HTTP_STATUSES.has(modelCallError.httpStatus) : modelCallError instanceof TypeError);
        if (!isRetryable || attemptIndex >= MODEL_RETRY_DELAYS_MILLISECONDS.length) {
          if (timedOut) throw new Error("A model call took longer than the 10 minute limit.");
          throw modelCallError;
        }
        this.eventLog.append("log", { level: "warn", message: `Model call failed, retrying: ${String((modelCallError as Error).message ?? modelCallError)}` });
        await sleepUnlessAborted(MODEL_RETRY_DELAYS_MILLISECONDS[attemptIndex], callParameters.turnAbortSignal);
      }
    }
  }

  // ── Tools ──────────────────────────────────────────────────────────────

  private createMcpClient(mcpServerConfiguration: McpServerConfiguration, workspaceDirectory: string): McpClientBase {
    if (mcpServerConfiguration.command) {
      return new McpStdioClient(mcpServerConfiguration, {
        workingDirectory: workspaceDirectory,
        logServerMessage: (logLevel, messageText) => this.eventLog.append("log", { level: logLevel, message: messageText }),
      });
    }
    return new McpHttpClient(mcpServerConfiguration, this.dependencies.fetchImplementation);
  }

  private async connectMcpServers(turnRecord: PersistedTurnRecord, builtinTools: BuiltinTool[], turnAbortSignal: AbortSignal): Promise<RegisteredMcpTool[]> {
    const registeredMcpTools: RegisteredMcpTool[] = [];
    const takenToolNames = new Set(builtinTools.map((builtinTool) => builtinTool.definition.name));
    const mcpClientKeysForThisTurn = new Set<string>();
    for (const mcpServerConfiguration of turnRecord.mcp) {
      const mcpClientKey = JSON.stringify([
        mcpServerConfiguration.name,
        mcpServerConfiguration.url ?? null,
        mcpServerConfiguration.headers ?? {},
        mcpServerConfiguration.command ?? null,
        mcpServerConfiguration.env ?? {},
      ]);
      mcpClientKeysForThisTurn.add(mcpClientKey);
      let mcpClient = this.mcpClientsByKey.get(mcpClientKey);
      if (!mcpClient) {
        mcpClient = this.createMcpClient(mcpServerConfiguration, turnRecord.workspace);
        this.mcpClientsByKey.set(mcpClientKey, mcpClient);
      }
      try {
        const listedTools = await mcpClient.listTools(turnAbortSignal);
        for (const listedTool of listedTools) {
          const modelToolName = allocateUniqueMcpToolNameForModel(mcpServerConfiguration.name, listedTool.serverToolName, takenToolNames);
          takenToolNames.add(modelToolName);
          registeredMcpTools.push({
            modelToolName,
            serverToolName: listedTool.serverToolName,
            mcpClient,
            isReadOnly: listedTool.isReadOnly,
            toolDefinition: {
              name: modelToolName,
              description: `[${mcpServerConfiguration.name}] ${listedTool.description}`.slice(0, 4_000),
              inputSchema: listedTool.inputSchema,
            },
          });
        }
        this.eventLog.append("log", { level: "info", message: `MCP ${mcpServerConfiguration.name}: ${listedTools.length} tools` });
      } catch (mcpError) {
        if (turnAbortSignal.aborted) throw mcpError;
        mcpClient.close();
        this.mcpClientsByKey.delete(mcpClientKey);
        this.eventLog.append("log", { level: "warn", message: `MCP ${mcpServerConfiguration.name} unreachable: ${String((mcpError as Error).message ?? mcpError)}` });
      }
    }
    // A server dropped or reconfigured since an earlier turn: stop its process so each server has at most one.
    for (const [mcpClientKey, mcpClient] of this.mcpClientsByKey) {
      if (mcpClientKeysForThisTurn.has(mcpClientKey)) continue;
      mcpClient.close();
      this.mcpClientsByKey.delete(mcpClientKey);
    }
    return registeredMcpTools;
  }

  /** Read-only calls in a row run in parallel; every other call runs alone, in order. Results keep the call order. */
  private async executeToolCalls(
    toolCalls: ToolCallRequest[],
    builtinTools: BuiltinTool[],
    registeredMcpTools: RegisteredMcpTool[],
    toolExecutionContext: ToolExecutionContext,
  ): Promise<ToolCallResult[]> {
    const toolCallResults: ToolCallResult[] = new Array(toolCalls.length);
    const isReadOnlyCall = (toolCall: ToolCallRequest) =>
      builtinTools.find((builtinTool) => builtinTool.definition.name === toolCall.toolName)?.isReadOnly ??
      registeredMcpTools.find((mcpTool) => mcpTool.modelToolName === toolCall.toolName)?.isReadOnly ??
      false;

    let callIndex = 0;
    while (callIndex < toolCalls.length) {
      if (toolExecutionContext.abortSignal.aborted) throw new TurnAbortedError("aborted");
      if (isReadOnlyCall(toolCalls[callIndex])) {
        const parallelBatchIndexes: number[] = [];
        while (callIndex < toolCalls.length && isReadOnlyCall(toolCalls[callIndex])) parallelBatchIndexes.push(callIndex++);
        await Promise.all(
          parallelBatchIndexes.map(async (batchCallIndex) => {
            toolCallResults[batchCallIndex] = await this.executeOneToolCall(toolCalls[batchCallIndex], builtinTools, registeredMcpTools, toolExecutionContext);
          }),
        );
      } else {
        toolCallResults[callIndex] = await this.executeOneToolCall(toolCalls[callIndex], builtinTools, registeredMcpTools, toolExecutionContext);
        callIndex++;
      }
    }
    return toolCallResults;
  }

  private async executeOneToolCall(
    toolCall: ToolCallRequest,
    builtinTools: BuiltinTool[],
    registeredMcpTools: RegisteredMcpTool[],
    toolExecutionContext: ToolExecutionContext,
  ): Promise<ToolCallResult> {
    const builtinTool = builtinTools.find((candidateTool) => candidateTool.definition.name === toolCall.toolName);
    const mcpTool = registeredMcpTools.find((candidateTool) => candidateTool.modelToolName === toolCall.toolName);
    const toolInput = toolCall.toolInput ?? {};
    let toolSummary = "";
    try {
      toolSummary = builtinTool ? builtinTool.summarizeInput(toolInput) : JSON.stringify(toolInput).slice(0, 120);
    } catch {
      toolSummary = "";
    }
    this.eventLog.append("tool", { phase: "start", name: toolCall.toolName, callId: toolCall.callId, summary: toolSummary });

    let isError = false;
    let contentParts: UserContentPart[];
    try {
      if (toolCall.toolInputParseError) throw new Error(toolCall.toolInputParseError);
      if (builtinTool) {
        const toolOutcome = await builtinTool.execute(toolInput, toolExecutionContext);
        isError = toolOutcome.isError;
        contentParts = toolOutcome.contentParts;
      } else if (mcpTool) {
        toolExecutionContext.workingMemory.sideEffectDescriptions.push(`called ${toolCall.toolName}`);
        const mcpOutcome = await mcpTool.mcpClient.callTool(mcpTool.serverToolName, toolInput, toolExecutionContext.abortSignal);
        isError = mcpOutcome.isError;
        contentParts = mcpOutcome.contentParts;
      } else {
        throw new Error(`Unknown tool: ${toolCall.toolName}`);
      }
    } catch (toolError) {
      if (toolExecutionContext.abortSignal.aborted) throw new TurnAbortedError("aborted");
      isError = true;
      contentParts = [{ type: "text", text: `Error: ${toolError instanceof Error ? toolError.message : String(toolError)}` }];
    }
    this.eventLog.append("tool", { phase: "end", name: toolCall.toolName, callId: toolCall.callId, summary: toolSummary, isError });
    return { callId: toolCall.callId, toolName: toolCall.toolName, isError, contentParts };
  }

  private askUser(questionText: string, answerChoices: string[] | undefined, turnAbortSignal: AbortSignal): Promise<string> {
    const questionIdentifier = `q-${randomUUID().slice(0, 8)}`;
    return new Promise<string>((resolveAnswer, rejectAnswer) => {
      if (turnAbortSignal.aborted) return rejectAnswer(new TurnAbortedError("aborted"));
      const handleAbort = () => {
        this.pendingQuestionsByIdentifier.delete(questionIdentifier);
        rejectAnswer(new TurnAbortedError("aborted"));
      };
      turnAbortSignal.addEventListener("abort", handleAbort, { once: true });
      this.pendingQuestionsByIdentifier.set(questionIdentifier, {
        questionText,
        resolveAnswer: (answerText) => {
          turnAbortSignal.removeEventListener("abort", handleAbort);
          resolveAnswer(answerText);
        },
        rejectAnswer,
      });
      this.eventLog.append("question", { questionId: questionIdentifier, text: questionText, ...(answerChoices?.length ? { choices: answerChoices } : {}) });
    });
  }

  // ── Compaction ─────────────────────────────────────────────────────────

  private async compactConversation(
    modelProvider: ModelProvider,
    model: string,
    toolDefinitions: ToolDefinition[],
    workspaceDirectory: string,
    turnAbortSignal: AbortSignal,
  ): Promise<void> {
    const tokensBeforeCompaction = this.estimatedContextTokens;
    let summaryText: string;
    try {
      const summaryCallResult = await this.callModelWithRetries(modelProvider, {
        model,
        toolDefinitions,
        turnAbortSignal,
        purpose: "compaction",
        conversation: [...this.conversation, { kind: "user", contentParts: [{ type: "text", text: COMPACTION_INSTRUCTION }] }],
      });
      summaryText = summaryCallResult.assistantItem.visibleText;
      if (!summaryText.trim()) throw new Error("empty summary");
    } catch (compactionError) {
      if (turnAbortSignal.aborted) throw compactionError;
      this.eventLog.append("log", { level: "warn", message: `Compaction failed, continuing with full context: ${String((compactionError as Error).message ?? compactionError)}` });
      // Avoid retrying on every step; try again after the context grows by another quarter.
      this.estimatedContextTokens = Math.floor(this.dependencies.agentLoopLimits.compactionThresholdTokens * 0.75);
      return;
    }

    const listOrNone = (listEntries: string[]) => (listEntries.length > 0 ? listEntries.map((listEntry) => `- ${listEntry}`).join("\n") : "- none");
    const harnessTrackedSections = [
      `Read files (tracked by the runner):\n${listOrNone([...this.workingMemory.readFilePaths])}`,
      `Modified files (tracked by the runner):\n${listOrNone([...this.workingMemory.modifiedFilePaths])}`,
      `Side effects (tracked by the runner, most recent last):\n${listOrNone(this.workingMemory.sideEffectDescriptions.slice(-40))}`,
      `User answers:\n${listOrNone(this.workingMemory.userAnswers.map((userAnswer) => `Q: ${userAnswer.question} — A: ${userAnswer.answer}`))}`,
      `Current plan:\n${listOrNone(this.planSteps.map((planStep) => `[${planStep.status}] ${planStep.text}`))}`,
      `Job note (.deskbuddy/memory.md):\n${readJobMemoryNote(workspaceDirectory).trim() || "(empty)"}`,
    ];
    const compactedContextText = [
      "Earlier parts of this job were summarised to save context. Your summary of the work so far:",
      summaryText.trim(),
      ...harnessTrackedSections,
      "Continue the task from where you left off.",
    ].join("\n\n");

    this.conversation = [{ kind: "user", contentParts: [{ type: "text", text: compactedContextText }] }];
    this.estimatedContextTokens = estimateConversationTokens(this.conversation);
    this.eventLog.append("compacted", { tokensBefore: tokensBeforeCompaction, tokensAfter: this.estimatedContextTokens });
  }
}
