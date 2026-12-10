import { spawn } from "node:child_process";

/**
 * Runs one shell command for the agent.
 *
 * The child runs in its own process group so cancel and timeout can kill the
 * whole tree (a `sleep` started by bash included). Secrets meant for the
 * harness or the model providers never reach the child environment.
 */

export const BASH_TIMEOUT_MILLISECONDS = 300_000;
const MAXIMUM_BASH_OUTPUT_CHARACTERS = 30_000;
const STRIPPED_ENVIRONMENT_PREFIXES = ["DESKBUDDY_", "OPENAI_", "ANTHROPIC_"];
const EXTRA_PATH_DIRECTORIES = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"];

/** Process groups of running bash children, so the harness can kill them when it exits. */
export const runningBashProcessGroupIdentifiers = new Set<number>();

export function buildChildEnvironment(parentEnvironment: Record<string, string | undefined>): Record<string, string> {
  const childEnvironment: Record<string, string> = {};
  for (const [variableName, variableValue] of Object.entries(parentEnvironment)) {
    if (variableValue === undefined) continue;
    const upperCasedVariableName = variableName.toUpperCase();
    if (STRIPPED_ENVIRONMENT_PREFIXES.some((strippedPrefix) => upperCasedVariableName.startsWith(strippedPrefix))) continue;
    childEnvironment[variableName] = variableValue;
  }
  // Apps launched from Finder get a minimal PATH; add the usual tool locations.
  const existingPathDirectories = (childEnvironment.PATH ?? "").split(":").filter(Boolean);
  for (const extraPathDirectory of EXTRA_PATH_DIRECTORIES) {
    if (!existingPathDirectories.includes(extraPathDirectory)) existingPathDirectories.push(extraPathDirectory);
  }
  childEnvironment.PATH = existingPathDirectories.join(":");
  return childEnvironment;
}

function truncateMiddle(fullText: string, maximumCharacters: number): string {
  if (fullText.length <= maximumCharacters) return fullText;
  const keptHalfLength = Math.floor(maximumCharacters / 2);
  const omittedCharacterCount = fullText.length - keptHalfLength * 2;
  return `${fullText.slice(0, keptHalfLength)}\n…[${omittedCharacterCount} characters omitted]…\n${fullText.slice(-keptHalfLength)}`;
}

function killProcessGroup(processGroupIdentifier: number): void {
  try {
    process.kill(-processGroupIdentifier, "SIGKILL");
  } catch {
    // Already gone.
  }
}

export function killAllRunningBashProcessGroups(): void {
  for (const processGroupIdentifier of runningBashProcessGroupIdentifiers) killProcessGroup(processGroupIdentifier);
  runningBashProcessGroupIdentifiers.clear();
}

export interface BashCommandOutcome {
  outputText: string;
  exitCode: number | null;
  timedOut: boolean;
  cancelled: boolean;
}

export function runBashCommand(
  shellCommand: string,
  workingDirectory: string,
  abortSignal: AbortSignal,
  timeoutMilliseconds: number = BASH_TIMEOUT_MILLISECONDS,
): Promise<BashCommandOutcome> {
  return new Promise((resolveOutcome) => {
    if (abortSignal.aborted) {
      resolveOutcome({ outputText: "", exitCode: null, timedOut: false, cancelled: true });
      return;
    }
    const childProcess = spawn("/bin/bash", ["-c", shellCommand], {
      cwd: workingDirectory,
      env: buildChildEnvironment(process.env),
      detached: true,
      stdio: ["ignore", "pipe", "pipe"],
    });
    const processGroupIdentifier = childProcess.pid;
    if (processGroupIdentifier !== undefined) runningBashProcessGroupIdentifiers.add(processGroupIdentifier);

    let combinedOutput = "";
    let timedOut = false;
    let cancelled = false;
    childProcess.stdout?.on("data", (outputChunk: Buffer) => (combinedOutput += outputChunk.toString("utf8")));
    childProcess.stderr?.on("data", (outputChunk: Buffer) => (combinedOutput += outputChunk.toString("utf8")));

    const timeoutHandle = setTimeout(() => {
      timedOut = true;
      if (processGroupIdentifier !== undefined) killProcessGroup(processGroupIdentifier);
    }, timeoutMilliseconds);
    const handleAbort = () => {
      cancelled = true;
      if (processGroupIdentifier !== undefined) killProcessGroup(processGroupIdentifier);
    };
    abortSignal.addEventListener("abort", handleAbort, { once: true });

    let hasFinished = false;
    let recordedExitCode: number | null = null;
    const finish = (exitCode: number | null, spawnErrorMessage?: string) => {
      if (hasFinished) return;
      hasFinished = true;
      clearTimeout(timeoutHandle);
      abortSignal.removeEventListener("abort", handleAbort);
      if (processGroupIdentifier !== undefined) {
        // Kill anything the command left running in the background so it can't outlive the tool call.
        killProcessGroup(processGroupIdentifier);
        runningBashProcessGroupIdentifiers.delete(processGroupIdentifier);
      }
      let outputText = truncateMiddle(combinedOutput, MAXIMUM_BASH_OUTPUT_CHARACTERS);
      if (spawnErrorMessage) outputText += `\n[could not start bash: ${spawnErrorMessage}]`;
      resolveOutcome({ outputText, exitCode, timedOut, cancelled });
    };
    childProcess.on("error", (spawnError) => finish(null, spawnError.message));
    // A background job (`cmd &`) keeps the output pipes open after bash exits, so on exit
    // kill the group first; "close" then follows once the pipes are drained.
    childProcess.on("exit", (exitCode) => {
      recordedExitCode = exitCode;
      if (processGroupIdentifier !== undefined) killProcessGroup(processGroupIdentifier);
      setTimeout(() => finish(recordedExitCode), 2_000);
    });
    childProcess.on("close", (exitCode) => finish(exitCode ?? recordedExitCode));
  });
}
