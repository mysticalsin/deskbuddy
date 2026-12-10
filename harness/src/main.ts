import { mkdirSync } from "node:fs";
import { startHarnessServer } from "./server.ts";
import { killAllRunningMcpServerProcessGroups } from "./mcpStdioClient.ts";
import { killAllRunningBashProcessGroups } from "./tools/bashTool.ts";

/**
 * Entry point of the compiled `deskbuddy-harness` binary.
 *
 * Env: DESKBUDDY_HARNESS_TOKEN (bearer token), DESKBUDDY_HARNESS_STATE (state directory).
 * Prints exactly one stdout line, `{"ready":true,"port":N}`, then serves on
 * 127.0.0.1:N. Exits when stdin closes (the app quit or crashed).
 */

const harnessAuthToken = process.env.DESKBUDDY_HARNESS_TOKEN ?? "";
const harnessStateDirectory = process.env.DESKBUDDY_HARNESS_STATE ?? "";
if (!harnessAuthToken || !harnessStateDirectory) {
  console.error("deskbuddy-harness: DESKBUDDY_HARNESS_TOKEN and DESKBUDDY_HARNESS_STATE must both be set");
  process.exit(2);
}
mkdirSync(harnessStateDirectory, { recursive: true, mode: 0o700 });

const runningHarnessServer = startHarnessServer({ authToken: harnessAuthToken, stateDirectory: harnessStateDirectory });
process.stdout.write(JSON.stringify({ ready: true, port: runningHarnessServer.port }) + "\n");

function shutDownAndExit(exitCode: number): never {
  runningHarnessServer.stop();
  killAllRunningBashProcessGroups();
  killAllRunningMcpServerProcessGroups();
  process.exit(exitCode);
}

process.on("SIGTERM", () => shutDownAndExit(0));
process.on("SIGINT", () => shutDownAndExit(0));

// Exit when the parent closes our stdin, so an app crash never leaves an orphaned runner.
(async () => {
  try {
    const stdinReader = Bun.stdin.stream().getReader();
    // The app never sends anything; we only wait for end-of-file.
    while (!(await stdinReader.read()).done) {}
  } finally {
    shutDownAndExit(0);
  }
})();
