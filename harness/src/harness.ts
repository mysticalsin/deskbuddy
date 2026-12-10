import { existsSync, readdirSync, rmSync, statSync } from "node:fs";
import path from "node:path";
import { AgentJob, DEFAULT_AGENT_LOOP_LIMITS, parseImageDataUrl, type AgentJobDependencies, type AgentLoopLimits } from "./agentJob.ts";
import { JobEventLog } from "./eventLog.ts";
import {
  EVENTS_FILE_NAME,
  isValidJobIdentifier,
  jobDirectoryPath,
  readJobRecord,
  readTurnRecords,
  writeJobRecord,
  type PersistedTurnRecord,
} from "./jobPersistence.ts";
import { createModelProviderViaWorker, isSupportedModelName } from "./modelProviders.ts";
import type { McpServerConfiguration, ModelProviderFactory, UserContentPart, WorkerConnection } from "./types.ts";

/**
 * Owns every job: creates them on first turn, routes steer/cancel/answer,
 * resumes jobs that were running when the process died, and prunes old state.
 */

export const DEFAULT_MODEL = "claude-sonnet-5-5";
export const STATE_RETENTION_MILLISECONDS = 30 * 24 * 60 * 60_000;

export interface AgentHarnessOptions {
  stateDirectory: string;
  homeDirectory?: string;
  modelProviderFactory?: ModelProviderFactory;
  fetchImplementation?: typeof fetch;
  agentLoopLimits?: Partial<AgentLoopLimits>;
  stateRetentionMilliseconds?: number;
}

export class HarnessRequestError extends Error {
  readonly httpStatus: number;
  constructor(httpStatus: number, message: string) {
    super(message);
    this.httpStatus = httpStatus;
  }
}

function requireString(fieldValue: unknown, fieldName: string): string {
  if (typeof fieldValue !== "string") throw new HarnessRequestError(400, `\`${fieldName}\` must be a string`);
  return fieldValue;
}

function parseImageDataUrls(rawImages: unknown): string[] {
  if (rawImages === undefined || rawImages === null) return [];
  if (!Array.isArray(rawImages)) throw new HarnessRequestError(400, "`images` must be an array of base64 data URLs");
  for (const rawImage of rawImages) {
    if (typeof rawImage !== "string" || !parseImageDataUrl(rawImage)) {
      throw new HarnessRequestError(400, "each image must be a data:image/...;base64,... URL");
    }
  }
  return rawImages as string[];
}

function parseWorkerConnection(rawWorker: any): WorkerConnection {
  if (!rawWorker || typeof rawWorker.base !== "string" || !/^https?:\/\//.test(rawWorker.base)) {
    throw new HarnessRequestError(400, "`worker.base` must be an http(s) URL");
  }
  const authHeaders: Record<string, string> = {};
  for (const [headerName, headerValue] of Object.entries(rawWorker.authHeaders ?? {})) {
    if (typeof headerValue === "string") authHeaders[headerName] = headerValue;
  }
  return { base: rawWorker.base, authHeaders };
}

function parseMcpServers(rawMcpServers: unknown): McpServerConfiguration[] {
  if (rawMcpServers === undefined || rawMcpServers === null) return [];
  if (!Array.isArray(rawMcpServers)) throw new HarnessRequestError(400, "`mcp` must be an array");
  return rawMcpServers.map((rawMcpServer: any) => {
    if (typeof rawMcpServer?.name !== "string" || typeof rawMcpServer?.url !== "string") {
      throw new HarnessRequestError(400, "each `mcp` entry needs a string `name` and `url`");
    }
    const headers: Record<string, string> = {};
    for (const [headerName, headerValue] of Object.entries(rawMcpServer.headers ?? {})) {
      if (typeof headerValue === "string") headers[headerName] = headerValue;
    }
    return { name: rawMcpServer.name, url: rawMcpServer.url, headers };
  });
}

export class AgentHarness {
  private readonly jobsByIdentifier = new Map<string, AgentJob>();
  /** Event logs of jobs from earlier runs, loaded read-only on demand for /events. */
  private readonly archivedEventLogsByIdentifier = new Map<string, JobEventLog>();
  private readonly jobDependencies: AgentJobDependencies;
  private readonly stateRetentionMilliseconds: number;

  constructor(harnessOptions: AgentHarnessOptions) {
    this.jobDependencies = {
      stateDirectory: harnessOptions.stateDirectory,
      homeDirectory: harnessOptions.homeDirectory ?? process.env.HOME ?? "/",
      modelProviderFactory: harnessOptions.modelProviderFactory ?? createModelProviderViaWorker,
      fetchImplementation: harnessOptions.fetchImplementation ?? fetch,
      agentLoopLimits: { ...DEFAULT_AGENT_LOOP_LIMITS, ...(harnessOptions.agentLoopLimits ?? {}) },
    };
    this.stateRetentionMilliseconds = harnessOptions.stateRetentionMilliseconds ?? STATE_RETENTION_MILLISECONDS;
  }

  get stateDirectory(): string {
    return this.jobDependencies.stateDirectory;
  }

  // ── Requests ───────────────────────────────────────────────────────────

  submitTurn(rawBody: any): { ok: true; after: number; turnRef: string } {
    const jobIdentifier = rawBody?.job;
    if (!isValidJobIdentifier(jobIdentifier)) throw new HarnessRequestError(400, "`job` must match [A-Za-z0-9][A-Za-z0-9._-]{0,127}");
    const turnText = requireString(rawBody.text, "text");
    const workspaceDirectory = requireString(rawBody.workspace, "workspace");
    if (!path.isAbsolute(workspaceDirectory)) throw new HarnessRequestError(400, "`workspace` must be an absolute path");
    const model = rawBody.model === undefined || rawBody.model === "" ? DEFAULT_MODEL : requireString(rawBody.model, "model");
    if (!isSupportedModelName(model)) throw new HarnessRequestError(400, `unsupported model "${model}" (expected claude-*, gpt-* or o*)`);
    const images = parseImageDataUrls(rawBody.images);
    const worker = parseWorkerConnection(rawBody.worker);
    const mcpServers = parseMcpServers(rawBody.mcp);
    const instructions = rawBody.instructions === undefined || rawBody.instructions === null ? undefined : requireString(rawBody.instructions, "instructions");

    let agentJob = this.jobsByIdentifier.get(jobIdentifier);
    if (!agentJob) {
      // A job id from an earlier run continues its event sequence (the log reloads events.jsonl),
      // and its finished turns come back as context.
      const earlierTurnRecords = readTurnRecords(jobDirectoryPath(this.stateDirectory, jobIdentifier));
      this.archivedEventLogsByIdentifier.delete(jobIdentifier);
      agentJob = new AgentJob(jobIdentifier, workspaceDirectory, this.jobDependencies);
      this.jobsByIdentifier.set(jobIdentifier, agentJob);
      for (const earlierTurnRecord of earlierTurnRecords) {
        if (earlierTurnRecord.status === "done") agentJob.restoreCompletedTurnAsContext(earlierTurnRecord);
      }
    }
    const eventSequenceBeforeTurn = agentJob.eventLog.latestSequenceNumber;
    const turnRecord = agentJob.enqueueTurn({
      text: turnText,
      images,
      workspace: workspaceDirectory,
      model,
      instructions,
      mcp: mcpServers,
      worker,
      planTool: rawBody.planTool !== false,
    });
    return { ok: true, after: eventSequenceBeforeTurn, turnRef: turnRecord.turnRef };
  }

  steer(rawBody: any): { ok: true; after: number; turnRef?: string } {
    const agentJob = this.requireLiveJob(rawBody?.job);
    const steerText = rawBody.text === undefined ? "" : requireString(rawBody.text, "text");
    const steerImages = parseImageDataUrls(rawBody.images);
    if (!steerText.trim() && steerImages.length === 0) throw new HarnessRequestError(400, "`text` or `images` is required");
    const eventSequenceBeforeSteer = agentJob.eventLog.latestSequenceNumber;

    if (!agentJob.isRunning) {
      // Nothing to steer: treat it as a follow-up turn with the previous turn's settings.
      const previousTurn = agentJob.lastTurnRecord;
      if (!previousTurn) throw new HarnessRequestError(409, "job has no turn to steer");
      const followUpTurn = agentJob.enqueueTurn({ ...previousTurn, text: steerText, images: steerImages, finalText: undefined, error: undefined, finishedAt: undefined });
      return { ok: true, after: eventSequenceBeforeSteer, turnRef: followUpTurn.turnRef };
    }
    const steerImageParts = steerImages.map((steerImage) => parseImageDataUrl(steerImage)).filter(Boolean) as UserContentPart[];
    agentJob.steer(steerText, steerImageParts);
    return { ok: true, after: eventSequenceBeforeSteer };
  }

  cancel(rawBody: any): { ok: true; cancelled: boolean } {
    const agentJob = this.requireLiveJob(rawBody?.job);
    return { ok: true, cancelled: agentJob.cancel() };
  }

  answer(rawBody: any): { ok: true } {
    const agentJob = this.requireLiveJob(rawBody?.job);
    const questionIdentifier = requireString(rawBody.questionId, "questionId");
    const answerText = requireString(rawBody.text, "text");
    if (!agentJob.answerQuestion(questionIdentifier, answerText)) throw new HarnessRequestError(404, "no open question with that id");
    return { ok: true };
  }

  /** The live job's log, or a read-only log loaded from disk for a job from an earlier run. */
  eventLogForJob(jobIdentifier: unknown): JobEventLog | undefined {
    if (!isValidJobIdentifier(jobIdentifier)) return undefined;
    const liveJob = this.jobsByIdentifier.get(jobIdentifier);
    if (liveJob) return liveJob.eventLog;
    const archivedEventLog = this.archivedEventLogsByIdentifier.get(jobIdentifier);
    if (archivedEventLog) return archivedEventLog;
    const eventsFilePath = path.join(jobDirectoryPath(this.stateDirectory, jobIdentifier), EVENTS_FILE_NAME);
    if (!existsSync(eventsFilePath)) return undefined;
    const loadedEventLog = new JobEventLog(jobIdentifier, eventsFilePath, false);
    this.archivedEventLogsByIdentifier.set(jobIdentifier, loadedEventLog);
    return loadedEventLog;
  }

  private requireLiveJob(jobIdentifier: unknown): AgentJob {
    if (!isValidJobIdentifier(jobIdentifier)) throw new HarnessRequestError(400, "`job` is required");
    const agentJob = this.jobsByIdentifier.get(jobIdentifier);
    if (!agentJob) throw new HarnessRequestError(404, "unknown job");
    return agentJob;
  }

  // ── Lifecycle ──────────────────────────────────────────────────────────

  /** Deletes job state older than the retention window. */
  pruneExpiredState(): void {
    if (!existsSync(this.stateDirectory)) return;
    const oldestAllowedTime = Date.now() - this.stateRetentionMilliseconds;
    for (const directoryEntryName of readdirSync(this.stateDirectory)) {
      if (this.jobsByIdentifier.get(directoryEntryName)?.isRunning) continue;
      const entryPath = path.join(this.stateDirectory, directoryEntryName);
      try {
        if (!statSync(entryPath).isDirectory()) continue;
        const lastUpdateTime = readJobRecord(entryPath)?.updatedAt ?? statSync(entryPath).mtimeMs;
        if (lastUpdateTime < oldestAllowedTime) {
          rmSync(entryPath, { recursive: true, force: true });
          this.jobsByIdentifier.delete(directoryEntryName);
          this.archivedEventLogsByIdentifier.delete(directoryEntryName);
        }
      } catch {
        // Unreadable entry; leave it alone.
      }
    }
  }

  /**
   * Jobs that were running when the previous process died continue as `<job>-r<N>`:
   * finished turns come back as context (they are not run again, so their side
   * effects aren't repeated), the interrupted and queued turns run again.
   */
  resumeInterruptedJobs(): string[] {
    if (!existsSync(this.stateDirectory)) return [];
    const resumedJobIdentifiers: string[] = [];
    for (const directoryEntryName of readdirSync(this.stateDirectory)) {
      const oldJobDirectory = path.join(this.stateDirectory, directoryEntryName);
      const oldJobRecord = readJobRecord(oldJobDirectory);
      if (!oldJobRecord || oldJobRecord.status !== "running" || this.jobsByIdentifier.has(directoryEntryName)) continue;

      const baseJobIdentifier = directoryEntryName.replace(/-r\d+$/, "");
      let restartNumber = Number(/-r(\d+)$/.exec(directoryEntryName)?.[1] ?? 0) + 1;
      while (existsSync(jobDirectoryPath(this.stateDirectory, `${baseJobIdentifier}-r${restartNumber}`))) restartNumber++;
      const newJobIdentifier = `${baseJobIdentifier}-r${restartNumber}`;

      const oldTurnRecords: PersistedTurnRecord[] = readTurnRecords(oldJobDirectory);
      const newJob = new AgentJob(newJobIdentifier, oldJobRecord.workspace, this.jobDependencies, directoryEntryName);
      this.jobsByIdentifier.set(newJobIdentifier, newJob);
      newJob.eventLog.append("log", { level: "warn", message: `Resumed after a restart of the agent runner (was ${directoryEntryName}).`, restartedFrom: directoryEntryName });

      const oldEventLog = new JobEventLog(directoryEntryName, path.join(oldJobDirectory, EVENTS_FILE_NAME));
      oldEventLog.append("log", { level: "warn", message: `The agent runner restarted; this job continues as ${newJobIdentifier}.`, restartedAs: newJobIdentifier });
      oldEventLog.append("turn_end", { status: "failed", error: `interrupted by a restart; continues as ${newJobIdentifier}`, restartedAs: newJobIdentifier });
      writeJobRecord(oldJobDirectory, { ...oldJobRecord, status: "restarted", restartedAs: newJobIdentifier, updatedAt: Date.now() });

      for (const oldTurnRecord of oldTurnRecords) {
        if (oldTurnRecord.status === "done") newJob.restoreCompletedTurnAsContext(oldTurnRecord);
      }
      for (const oldTurnRecord of oldTurnRecords) {
        if (oldTurnRecord.status === "running" || oldTurnRecord.status === "queued") newJob.enqueueInterruptedTurn(oldTurnRecord);
      }
      resumedJobIdentifiers.push(newJobIdentifier);
    }
    return resumedJobIdentifiers;
  }

  /** Stops running turns without marking them finished, so the next launch resumes them. */
  shutdown(): void {
    for (const agentJob of this.jobsByIdentifier.values()) agentJob.abortForShutdown();
  }
}
