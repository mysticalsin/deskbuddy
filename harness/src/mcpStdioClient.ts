import path from "node:path";
import { MCP_CLIENT_INFO, MCP_PROTOCOL_VERSION, MCP_REQUEST_TIMEOUT_MILLISECONDS, McpClientBase, type JsonRpcResponse } from "./mcpClient.ts";
import { buildChildEnvironment } from "./tools/bashTool.ts";
import type { McpServerConfiguration } from "./types.ts";

/**
 * MCP over stdio: the server is a child process that reads newline-delimited
 * JSON-RPC messages on stdin and writes them on stdout (MCP stdio transport).
 *
 * One process per client. The process starts on first use, runs in its own
 * process group (so stopping it also stops anything it spawned) and gets the
 * same stripped environment as the bash tool, plus the configured `env`. If it
 * crashes, pending calls fail and the next call starts a fresh process.
 */

export const MCP_STDIO_STARTUP_TIMEOUT_MILLISECONDS = 20_000;
/** After stdin is closed, how long a server may take to exit on its own before its group is killed. */
const MCP_STDIO_EXIT_GRACE_MILLISECONDS = 1_000;
const MAXIMUM_LOGGED_STDERR_LINES = 40;
const MAXIMUM_LOGGED_STDERR_LINE_CHARACTERS = 500;
/** A stdout line longer than this is a broken server; it is stopped rather than buffered without bound. */
const MAXIMUM_STDOUT_LINE_CHARACTERS = 64 * 1024 * 1024;

/** Process groups of running stdio MCP servers, so the harness can kill them when it exits. */
export const runningMcpServerProcessGroupIdentifiers = new Set<number>();

function killProcessGroup(processGroupIdentifier: number): void {
  try {
    process.kill(-processGroupIdentifier, "SIGKILL");
  } catch {
    // Already gone.
  }
}

export function killAllRunningMcpServerProcessGroups(): void {
  for (const processGroupIdentifier of runningMcpServerProcessGroupIdentifiers) killProcessGroup(processGroupIdentifier);
  runningMcpServerProcessGroupIdentifiers.clear();
}

export type McpServerLogLevel = "info" | "warn";

export interface McpStdioClientOptions {
  /** The server's working directory (the job workspace). */
  workingDirectory: string;
  /** Receives the server's stderr lines (capped) and lifecycle notes, for the job log. */
  logServerMessage: (logLevel: McpServerLogLevel, messageText: string) => void;
  startupTimeoutMilliseconds?: number;
  requestTimeoutMilliseconds?: number;
  /** The environment the stripped child environment is built from; defaults to the harness's own. */
  parentEnvironment?: Record<string, string | undefined>;
}

class McpRequestTimeoutError extends Error {}

interface PendingStdioRequest {
  method: string;
  resolveResult: (result: any) => void;
  rejectWithError: (requestError: Error) => void;
}

/** One running server process and the requests waiting on it. */
class StdioServerProcess {
  readonly processGroupIdentifier: number;
  hasExited = false;
  isReady = false;

  private readonly serverName: string;
  private readonly childProcess: Bun.Subprocess<"pipe", "pipe", "pipe">;
  private readonly logServerMessage: McpStdioClientOptions["logServerMessage"];
  private readonly pendingRequestsByIdentifier = new Map<number, PendingStdioRequest>();
  private nextRequestIdentifier = 1;
  private isStopping = false;
  private loggedStderrLineCount = 0;
  private lastStderrLine = "";

  constructor(serverName: string, command: string[], childEnvironment: Record<string, string>, workingDirectory: string, logServerMessage: McpStdioClientOptions["logServerMessage"]) {
    this.serverName = serverName;
    this.logServerMessage = logServerMessage;
    this.childProcess = Bun.spawn(command, {
      cwd: workingDirectory,
      env: childEnvironment,
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
      // setsid(): the server leads its own process group, so killing the group also stops its children.
      detached: true,
    });
    this.processGroupIdentifier = this.childProcess.pid;
    runningMcpServerProcessGroupIdentifiers.add(this.processGroupIdentifier);
    void this.readStdoutMessages();
    void this.drainStderrToLog();
    void this.childProcess.exited.then((exitCode) => this.handleProcessExit(exitCode));
  }

  sendRequest(method: string, requestParameters: Record<string, unknown>, abortSignal: AbortSignal, timeoutMilliseconds: number): Promise<any> {
    if (this.hasExited || this.isStopping) return Promise.reject(new Error(`MCP server "${this.serverName}" is not running`));
    if (abortSignal.aborted) return Promise.reject(new Error("aborted"));
    const requestIdentifier = this.nextRequestIdentifier++;
    return new Promise((resolveResult, rejectWithError) => {
      const finishRequest = () => {
        clearTimeout(requestTimeout);
        abortSignal.removeEventListener("abort", handleAbort);
        this.pendingRequestsByIdentifier.delete(requestIdentifier);
      };
      // A request the client gives up on is cancelled on the server too, so it can stop the work.
      const giveUpOnRequest = (cancellationReason: string, requestError: Error) => {
        finishRequest();
        this.sendNotification("notifications/cancelled", { requestId: requestIdentifier, reason: cancellationReason });
        rejectWithError(requestError);
      };
      const handleAbort = () => giveUpOnRequest("The user cancelled the request.", new Error("aborted"));
      const requestTimeout = setTimeout(
        () => giveUpOnRequest("The request timed out.", new McpRequestTimeoutError(`MCP ${this.serverName} ${method} timed out after ${Math.round(timeoutMilliseconds / 1000)} s`)),
        timeoutMilliseconds,
      );
      abortSignal.addEventListener("abort", handleAbort, { once: true });
      this.pendingRequestsByIdentifier.set(requestIdentifier, {
        method,
        resolveResult: (result) => {
          finishRequest();
          resolveResult(result);
        },
        rejectWithError: (requestError) => {
          finishRequest();
          rejectWithError(requestError);
        },
      });
      try {
        this.writeMessage({ jsonrpc: "2.0", id: requestIdentifier, method, params: requestParameters });
      } catch (writeError) {
        this.pendingRequestsByIdentifier.get(requestIdentifier)?.rejectWithError(writeError as Error);
      }
    });
  }

  sendNotification(method: string, notificationParameters?: Record<string, unknown>): void {
    if (this.hasExited || this.isStopping) return;
    try {
      this.writeMessage({ jsonrpc: "2.0", method, ...(notificationParameters ? { params: notificationParameters } : {}) });
    } catch {
      // The process is going away; its exit handler reports that.
    }
  }

  /**
   * Stops the server. Graceful (job ended): close stdin as the stdio transport
   * asks, then kill the group after a short grace period. Immediate: kill now.
   */
  stop(stopMode: "graceful" | "immediate"): void {
    if (this.isStopping) return;
    this.isStopping = true;
    this.rejectAllPendingRequests(new Error(`MCP server "${this.serverName}" was stopped`));
    if (this.hasExited || stopMode === "immediate") {
      this.killGroupAndForget();
      return;
    }
    try {
      this.childProcess.stdin.end();
    } catch {
      // Already closed.
    }
    const graceTimeout = setTimeout(() => this.killGroupAndForget(), MCP_STDIO_EXIT_GRACE_MILLISECONDS);
    graceTimeout.unref?.();
    void this.childProcess.exited.then(() => {
      clearTimeout(graceTimeout);
      this.killGroupAndForget();
    });
  }

  private killGroupAndForget(): void {
    killProcessGroup(this.processGroupIdentifier);
    runningMcpServerProcessGroupIdentifiers.delete(this.processGroupIdentifier);
  }

  private writeMessage(jsonRpcMessage: Record<string, unknown>): void {
    this.childProcess.stdin.write(JSON.stringify(jsonRpcMessage) + "\n");
    this.childProcess.stdin.flush();
  }

  private rejectAllPendingRequests(requestError: Error): void {
    for (const pendingRequest of [...this.pendingRequestsByIdentifier.values()]) pendingRequest.rejectWithError(requestError);
  }

  private handleProcessExit(exitCode: number | null): void {
    this.hasExited = true;
    // Children the server left behind must not outlive it.
    this.killGroupAndForget();
    if (this.isStopping) return;
    const exitDescription = `MCP server "${this.serverName}" exited unexpectedly (exit code ${exitCode ?? this.childProcess.signalCode ?? "unknown"})`;
    const lastStderrDetail = this.lastStderrLine ? `; last stderr: ${this.lastStderrLine}` : "";
    this.rejectAllPendingRequests(new Error(`${exitDescription}${lastStderrDetail}. It restarts on the next call.`));
    this.logServerMessage("warn", `MCP ${this.serverName}: ${exitDescription}; it restarts on next use.`);
  }

  private handleServerMessage(serverMessage: any): void {
    if (!serverMessage || typeof serverMessage !== "object") return;
    const isResponse = serverMessage.id !== undefined && serverMessage.id !== null && typeof serverMessage.method !== "string";
    if (isResponse) {
      const pendingRequest = this.pendingRequestsByIdentifier.get(serverMessage.id);
      if (!pendingRequest) return;
      const jsonRpcResponse = serverMessage as JsonRpcResponse;
      if (jsonRpcResponse.error) {
        pendingRequest.rejectWithError(new Error(`MCP ${this.serverName} ${pendingRequest.method} error ${jsonRpcResponse.error.code}: ${jsonRpcResponse.error.message}`));
      } else {
        pendingRequest.resolveResult(jsonRpcResponse.result);
      }
      return;
    }
    if (typeof serverMessage.method === "string" && serverMessage.id !== undefined && serverMessage.id !== null) {
      // A request from the server. We declare no client capabilities, so only `ping` is answered.
      try {
        if (serverMessage.method === "ping") {
          this.writeMessage({ jsonrpc: "2.0", id: serverMessage.id, result: {} });
        } else {
          this.writeMessage({ jsonrpc: "2.0", id: serverMessage.id, error: { code: -32601, message: `Method not supported by this client: ${serverMessage.method}` } });
        }
      } catch {
        // The process is going away.
      }
    }
    // Server notifications (progress, logging, list_changed) are not used.
  }

  private async readStdoutMessages(): Promise<void> {
    const textDecoder = new TextDecoder();
    let bufferedText = "";
    try {
      const stdoutReader = this.childProcess.stdout.getReader();
      while (true) {
        const { value: stdoutChunk, done: stdoutFinished } = await stdoutReader.read();
        if (stdoutFinished) break;
        bufferedText += textDecoder.decode(stdoutChunk, { stream: true });
        let newlineIndex: number;
        while ((newlineIndex = bufferedText.indexOf("\n")) >= 0) {
          const messageLine = bufferedText.slice(0, newlineIndex).trim();
          bufferedText = bufferedText.slice(newlineIndex + 1);
          if (!messageLine) continue;
          let parsedMessage: unknown;
          try {
            parsedMessage = JSON.parse(messageLine);
          } catch {
            this.logStderrLine(`(non-JSON line on stdout) ${messageLine}`);
            continue;
          }
          for (const singleMessage of Array.isArray(parsedMessage) ? parsedMessage : [parsedMessage]) this.handleServerMessage(singleMessage);
        }
        if (bufferedText.length > MAXIMUM_STDOUT_LINE_CHARACTERS) {
          this.logServerMessage("warn", `MCP ${this.serverName}: stdout line too long; stopping the server.`);
          this.stop("immediate");
          return;
        }
      }
    } catch {
      // The pipe broke because the process died; the exit handler reports it.
    }
  }

  private async drainStderrToLog(): Promise<void> {
    const textDecoder = new TextDecoder();
    let bufferedText = "";
    try {
      // Always read to the end so a chatty server never blocks on a full pipe; only the first lines are logged.
      const stderrReader = this.childProcess.stderr.getReader();
      while (true) {
        const { value: stderrChunk, done: stderrFinished } = await stderrReader.read();
        if (stderrFinished) break;
        bufferedText += textDecoder.decode(stderrChunk, { stream: true });
        let newlineIndex: number;
        while ((newlineIndex = bufferedText.indexOf("\n")) >= 0) {
          this.logStderrLine(bufferedText.slice(0, newlineIndex));
          bufferedText = bufferedText.slice(newlineIndex + 1);
        }
        if (bufferedText.length > MAXIMUM_LOGGED_STDERR_LINE_CHARACTERS) {
          this.logStderrLine(bufferedText);
          bufferedText = "";
        }
      }
      if (bufferedText) this.logStderrLine(bufferedText);
    } catch {
      // The pipe broke because the process died.
    }
  }

  private logStderrLine(stderrLine: string): void {
    const trimmedLine = stderrLine.trim();
    if (!trimmedLine) return;
    const shortenedLine = trimmedLine.length > MAXIMUM_LOGGED_STDERR_LINE_CHARACTERS ? trimmedLine.slice(0, MAXIMUM_LOGGED_STDERR_LINE_CHARACTERS) + "…" : trimmedLine;
    this.lastStderrLine = shortenedLine;
    this.loggedStderrLineCount++;
    if (this.loggedStderrLineCount <= MAXIMUM_LOGGED_STDERR_LINES) {
      this.logServerMessage("info", `MCP ${this.serverName} stderr: ${shortenedLine}`);
    } else if (this.loggedStderrLineCount === MAXIMUM_LOGGED_STDERR_LINES + 1) {
      this.logServerMessage("info", `MCP ${this.serverName}: further stderr output is not shown.`);
    }
  }
}

function rejectWhenAborted<Value>(pendingValue: Promise<Value>, abortSignal: AbortSignal): Promise<Value> {
  if (abortSignal.aborted) return Promise.reject(new Error("aborted"));
  return new Promise((resolveValue, rejectWithError) => {
    const handleAbort = () => rejectWithError(new Error("aborted"));
    abortSignal.addEventListener("abort", handleAbort, { once: true });
    pendingValue.then(
      (settledValue) => {
        abortSignal.removeEventListener("abort", handleAbort);
        resolveValue(settledValue);
      },
      (settledError) => {
        abortSignal.removeEventListener("abort", handleAbort);
        rejectWithError(settledError);
      },
    );
  });
}

export class McpStdioClient extends McpClientBase {
  private readonly clientOptions: McpStdioClientOptions;
  private currentServerProcess: StdioServerProcess | undefined;
  private startupPromise: Promise<StdioServerProcess> | undefined;

  constructor(serverConfiguration: McpServerConfiguration, clientOptions: McpStdioClientOptions) {
    super(serverConfiguration);
    if (!serverConfiguration.command?.length) throw new Error(`MCP ${serverConfiguration.name}: a stdio server needs a command`);
    this.clientOptions = clientOptions;
  }

  /** Process group of the running server, if any (for tests and diagnostics). */
  get runningProcessGroupIdentifier(): number | undefined {
    const serverProcess = this.currentServerProcess;
    return serverProcess && !serverProcess.hasExited ? serverProcess.processGroupIdentifier : undefined;
  }

  async initialize(abortSignal: AbortSignal): Promise<void> {
    await this.ensureServerProcessReady(abortSignal);
  }

  close(): void {
    this.currentServerProcess?.stop("graceful");
    this.currentServerProcess = undefined;
  }

  protected async sendRequest(method: string, requestParameters: Record<string, unknown>, abortSignal: AbortSignal): Promise<any> {
    const serverProcess = await this.ensureServerProcessReady(abortSignal);
    return serverProcess.sendRequest(method, requestParameters, abortSignal, this.clientOptions.requestTimeoutMilliseconds ?? MCP_REQUEST_TIMEOUT_MILLISECONDS);
  }

  /** The running, initialized server; starts (or restarts after a crash) one when needed. Parallel callers share one startup. */
  private ensureServerProcessReady(abortSignal: AbortSignal): Promise<StdioServerProcess> {
    const serverProcess = this.currentServerProcess;
    if (serverProcess && serverProcess.isReady && !serverProcess.hasExited) return Promise.resolve(serverProcess);
    if (!this.startupPromise) {
      this.startupPromise = this.startServerProcess().finally(() => {
        this.startupPromise = undefined;
      });
    }
    return rejectWhenAborted(this.startupPromise, abortSignal);
  }

  private async startServerProcess(): Promise<StdioServerProcess> {
    const serverName = this.serverConfiguration.name;
    const startupTimeoutMilliseconds = this.clientOptions.startupTimeoutMilliseconds ?? MCP_STDIO_STARTUP_TIMEOUT_MILLISECONDS;
    const childEnvironment = { ...buildChildEnvironment(this.clientOptions.parentEnvironment ?? process.env), ...(this.serverConfiguration.env ?? {}) };
    const [requestedExecutable, ...commandArguments] = this.serverConfiguration.command!;
    const executablePath = requestedExecutable.includes("/")
      ? path.resolve(this.clientOptions.workingDirectory, requestedExecutable)
      : Bun.which(requestedExecutable, { PATH: childEnvironment.PATH });
    if (!executablePath) throw new Error(`MCP server "${serverName}": command not found: ${requestedExecutable}`);

    let serverProcess: StdioServerProcess;
    try {
      serverProcess = new StdioServerProcess(serverName, [executablePath, ...commandArguments], childEnvironment, this.clientOptions.workingDirectory, this.clientOptions.logServerMessage);
    } catch (spawnError) {
      throw new Error(`MCP server "${serverName}" could not start: ${(spawnError as Error).message ?? spawnError}`);
    }
    this.currentServerProcess = serverProcess;
    try {
      // The handshake itself is not cancellable by the turn; it is bounded by the startup timeout instead.
      await serverProcess.sendRequest(
        "initialize",
        { protocolVersion: MCP_PROTOCOL_VERSION, capabilities: {}, clientInfo: MCP_CLIENT_INFO },
        new AbortController().signal,
        startupTimeoutMilliseconds,
      );
      serverProcess.sendNotification("notifications/initialized");
      serverProcess.isReady = true;
      return serverProcess;
    } catch (startupError) {
      serverProcess.stop("immediate");
      if (this.currentServerProcess === serverProcess) this.currentServerProcess = undefined;
      if (startupError instanceof McpRequestTimeoutError) {
        throw new Error(`MCP server "${serverName}" did not finish starting within ${Math.round(startupTimeoutMilliseconds / 1000)} s`);
      }
      throw startupError;
    }
  }
}
