import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import path from "node:path";
import type { McpServerConfiguration, SkillReference, WorkerConnection } from "./types.ts";

/**
 * On-disk job state: `<state>/<job>/{job.json, turns.json, events.jsonl}`.
 *
 * turns.json holds the worker auth headers so a crashed job can be resumed on
 * the next launch; the job directory and its files are owner-only (0700/0600).
 */

export type JobStatus = "idle" | "running" | "done" | "failed" | "cancelled" | "restarted";
export type TurnStatus = "queued" | "running" | "done" | "failed" | "cancelled";

export interface PersistedJobRecord {
  job: string;
  status: JobStatus;
  workspace: string;
  createdAt: number;
  updatedAt: number;
  restartedFrom?: string;
  restartedAs?: string;
}

export interface PersistedTurnRecord {
  turnRef: string;
  text: string;
  images: string[];
  workspace: string;
  model: string;
  instructions?: string;
  mcp: McpServerConfiguration[];
  worker: WorkerConnection;
  planTool: boolean;
  /** Optional so turns.json files written before skills existed still load. */
  skills?: SkillReference[];
  status: TurnStatus;
  error?: string;
  finalText?: string;
  createdAt: number;
  finishedAt?: number;
}

export const JOB_RECORD_FILE_NAME = "job.json";
export const TURNS_FILE_NAME = "turns.json";
export const EVENTS_FILE_NAME = "events.jsonl";

const JOB_IDENTIFIER_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

export function isValidJobIdentifier(candidateJobIdentifier: unknown): candidateJobIdentifier is string {
  return typeof candidateJobIdentifier === "string" && JOB_IDENTIFIER_PATTERN.test(candidateJobIdentifier) && !candidateJobIdentifier.includes("..");
}

export function jobDirectoryPath(stateDirectory: string, jobIdentifier: string): string {
  return path.join(stateDirectory, jobIdentifier);
}

export function ensureJobDirectory(stateDirectory: string, jobIdentifier: string): string {
  const jobDirectory = jobDirectoryPath(stateDirectory, jobIdentifier);
  mkdirSync(jobDirectory, { recursive: true, mode: 0o700 });
  return jobDirectory;
}

/** Write-then-rename so a crash never leaves a half-written JSON file. */
function writeJsonFileAtomically(filePath: string, jsonValue: unknown): void {
  const temporaryFilePath = `${filePath}.tmp`;
  writeFileSync(temporaryFilePath, JSON.stringify(jsonValue, null, 2), { mode: 0o600 });
  chmodSync(temporaryFilePath, 0o600);
  renameSync(temporaryFilePath, filePath);
}

export function writeJobRecord(jobDirectory: string, jobRecord: PersistedJobRecord): void {
  writeJsonFileAtomically(path.join(jobDirectory, JOB_RECORD_FILE_NAME), jobRecord);
}

export function writeTurnRecords(jobDirectory: string, turnRecords: PersistedTurnRecord[]): void {
  writeJsonFileAtomically(path.join(jobDirectory, TURNS_FILE_NAME), turnRecords);
}

export function readJobRecord(jobDirectory: string): PersistedJobRecord | undefined {
  const jobRecordFilePath = path.join(jobDirectory, JOB_RECORD_FILE_NAME);
  if (!existsSync(jobRecordFilePath)) return undefined;
  try {
    return JSON.parse(readFileSync(jobRecordFilePath, "utf8")) as PersistedJobRecord;
  } catch {
    return undefined;
  }
}

export function readTurnRecords(jobDirectory: string): PersistedTurnRecord[] {
  const turnsFilePath = path.join(jobDirectory, TURNS_FILE_NAME);
  if (!existsSync(turnsFilePath)) return [];
  try {
    const parsedTurnRecords = JSON.parse(readFileSync(turnsFilePath, "utf8"));
    return Array.isArray(parsedTurnRecords) ? parsedTurnRecords : [];
  } catch {
    return [];
  }
}
