import { createHash, timingSafeEqual } from "node:crypto";
import { MAXIMUM_LONG_POLL_WAIT_MILLISECONDS } from "./eventLog.ts";
import { AgentHarness, HarnessRequestError, type AgentHarnessOptions } from "./harness.ts";

/**
 * Localhost HTTP API for the Deskbuddy app. Every route needs
 * `Authorization: Bearer <DESKBUDDY_HARNESS_TOKEN>`.
 *
 *   POST /turn     {job, text, images?, workspace, model?, instructions?, mcp?, worker, planTool?, skills?} → {ok, after, turnRef}
 *                  mcp: [{name, url, headers?} | {name, command: argv, env?}]; skills: [{name, description, path of SKILL.md}]
 *   POST /steer    {job, text?, images?}         → {ok, after, turnRef?}
 *   POST /cancel   {job}                         → {ok, cancelled}
 *   POST /answer   {job, questionId, text}       → {ok}
 *   POST /prewarm  {}                            → {ok}
 *   GET  /events?job=&after=&wait=               → {events, latest}
 */

const MAXIMUM_REQUEST_BODY_BYTES = 40 * 1024 * 1024;

export interface HarnessServerOptions extends AgentHarnessOptions {
  authToken: string;
  port?: number;
}

export interface RunningHarnessServer {
  port: number;
  agentHarness: AgentHarness;
  stop: () => void;
}

function sha256Digest(inputText: string): Buffer {
  return createHash("sha256").update(inputText).digest();
}

/** Constant-time token check; hashing first makes the comparison length-independent too. */
export function isAuthorizedRequest(request: Request, expectedToken: string): boolean {
  const authorizationHeader = request.headers.get("authorization") ?? "";
  const presentedToken = authorizationHeader.startsWith("Bearer ") ? authorizationHeader.slice(7) : "";
  return timingSafeEqual(sha256Digest(presentedToken), sha256Digest(expectedToken)) && presentedToken.length > 0;
}

function jsonResponse(responseBody: unknown, httpStatus = 200): Response {
  return new Response(JSON.stringify(responseBody), { status: httpStatus, headers: { "content-type": "application/json" } });
}

async function readJsonBody(request: Request): Promise<any> {
  const declaredLength = Number(request.headers.get("content-length") ?? 0);
  if (declaredLength > MAXIMUM_REQUEST_BODY_BYTES) throw new HarnessRequestError(413, "request body too large");
  const bodyText = await request.text();
  if (bodyText.length > MAXIMUM_REQUEST_BODY_BYTES) throw new HarnessRequestError(413, "request body too large");
  if (!bodyText.trim()) return {};
  try {
    return JSON.parse(bodyText);
  } catch {
    throw new HarnessRequestError(400, "request body must be JSON");
  }
}

async function routeRequest(request: Request, agentHarness: AgentHarness): Promise<Response> {
  const requestUrl = new URL(request.url);
  const routeKey = `${request.method} ${requestUrl.pathname}`;
  switch (routeKey) {
    case "POST /turn":
      return jsonResponse(agentHarness.submitTurn(await readJsonBody(request)));
    case "POST /steer":
      return jsonResponse(agentHarness.steer(await readJsonBody(request)));
    case "POST /cancel":
      return jsonResponse(agentHarness.cancel(await readJsonBody(request)));
    case "POST /answer":
      return jsonResponse(agentHarness.answer(await readJsonBody(request)));
    case "POST /prewarm":
      await readJsonBody(request);
      return jsonResponse({ ok: true });
    case "GET /events": {
      const jobEventLog = agentHarness.eventLogForJob(requestUrl.searchParams.get("job"));
      if (!jobEventLog) return jsonResponse({ error: "unknown job" }, 404);
      const afterSequenceNumber = Math.max(0, Number(requestUrl.searchParams.get("after") ?? 0) || 0);
      const waitMilliseconds = Math.min(MAXIMUM_LONG_POLL_WAIT_MILLISECONDS, Math.max(0, Number(requestUrl.searchParams.get("wait") ?? 0) || 0));
      const newEvents = await jobEventLog.waitForEventsAfter(afterSequenceNumber, waitMilliseconds);
      return jsonResponse({ events: newEvents, latest: jobEventLog.latestSequenceNumber });
    }
    default:
      return jsonResponse({ error: "not found" }, 404);
  }
}

export function startHarnessServer(harnessServerOptions: HarnessServerOptions): RunningHarnessServer {
  if (!harnessServerOptions.authToken) throw new Error("An auth token is required");
  const agentHarness = new AgentHarness(harnessServerOptions);
  agentHarness.pruneExpiredState();
  agentHarness.resumeInterruptedJobs();
  const pruneInterval = setInterval(() => agentHarness.pruneExpiredState(), 6 * 60 * 60_000);
  pruneInterval.unref?.();

  const bunServer = Bun.serve({
    hostname: "127.0.0.1",
    port: harnessServerOptions.port ?? 0,
    // Long polls wait up to 25 s; Bun's default idle timeout (10 s) would cut them off.
    idleTimeout: 60,
    maxRequestBodySize: MAXIMUM_REQUEST_BODY_BYTES,
    async fetch(request) {
      if (!isAuthorizedRequest(request, harnessServerOptions.authToken)) return jsonResponse({ error: "unauthorized" }, 401);
      try {
        return await routeRequest(request, agentHarness);
      } catch (requestError) {
        if (requestError instanceof HarnessRequestError) return jsonResponse({ error: requestError.message }, requestError.httpStatus);
        console.error(`[harness] ${request.method} ${new URL(request.url).pathname} failed:`, requestError);
        return jsonResponse({ error: "internal error" }, 500);
      }
    },
  });

  return {
    port: bunServer.port!,
    agentHarness,
    stop: () => {
      clearInterval(pruneInterval);
      agentHarness.shutdown();
      bunServer.stop(true);
    },
  };
}
