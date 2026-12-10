import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { MEMORY_FILE_RELATIVE_PATH } from "./tools/builtinTools.ts";

/** Job workspace layout: output/ (deliverables), tmp/, report.md, .deskbuddy/memory.md, optional AGENTS.md. */

const INITIAL_REPORT_TEXT = "# Report\n\n(The agent writes a short summary here when the task is finished.)\n";
const MAXIMUM_WORKSPACE_AGENT_INSTRUCTIONS_CHARACTERS = 20_000;

export function prepareJobWorkspace(workspaceDirectory: string): void {
  mkdirSync(path.join(workspaceDirectory, "output"), { recursive: true });
  mkdirSync(path.join(workspaceDirectory, "tmp"), { recursive: true });
  mkdirSync(path.join(workspaceDirectory, ".deskbuddy"), { recursive: true });
  const reportFilePath = path.join(workspaceDirectory, "report.md");
  if (!existsSync(reportFilePath)) writeFileSync(reportFilePath, INITIAL_REPORT_TEXT);
  const memoryFilePath = path.join(workspaceDirectory, MEMORY_FILE_RELATIVE_PATH);
  if (!existsSync(memoryFilePath)) writeFileSync(memoryFilePath, "");
}

export function readWorkspaceAgentInstructions(workspaceDirectory: string): string | undefined {
  const agentInstructionsFilePath = path.join(workspaceDirectory, "AGENTS.md");
  if (!existsSync(agentInstructionsFilePath)) return undefined;
  return readFileSync(agentInstructionsFilePath, "utf8").slice(0, MAXIMUM_WORKSPACE_AGENT_INSTRUCTIONS_CHARACTERS);
}

export function readJobMemoryNote(workspaceDirectory: string): string {
  const memoryFilePath = path.join(workspaceDirectory, MEMORY_FILE_RELATIVE_PATH);
  return existsSync(memoryFilePath) ? readFileSync(memoryFilePath, "utf8") : "";
}
