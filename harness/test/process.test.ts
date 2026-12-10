import { expect, test } from "bun:test";
import path from "node:path";
import { createTemporaryDirectory } from "./helpers.ts";

const HARNESS_ENTRY_POINT = path.join(import.meta.dir, "../src/main.ts");

async function readFirstStdoutLine(stdoutStream: ReadableStream<Uint8Array>): Promise<string> {
  const stdoutReader = stdoutStream.getReader();
  const textDecoder = new TextDecoder();
  let receivedText = "";
  while (!receivedText.includes("\n")) {
    const { value: receivedChunk, done: streamFinished } = await stdoutReader.read();
    if (streamFinished) break;
    receivedText += textDecoder.decode(receivedChunk);
  }
  stdoutReader.releaseLock();
  return receivedText.split("\n")[0];
}

test("prints one ready line, enforces the bearer token, and exits when stdin closes", async () => {
  const harnessProcess = Bun.spawn([process.execPath, "run", HARNESS_ENTRY_POINT], {
    env: { ...process.env, DESKBUDDY_HARNESS_TOKEN: "process-test-token", DESKBUDDY_HARNESS_STATE: createTemporaryDirectory("deskbuddy-process-state-") },
    stdin: "pipe",
    stdout: "pipe",
    stderr: "pipe",
  });
  try {
    const readyLine = await readFirstStdoutLine(harnessProcess.stdout);
    expect(readyLine).toMatch(/^\{"ready":true,"port":\d+\}$/);
    const harnessPort = JSON.parse(readyLine).port;
    const baseUrl = `http://127.0.0.1:${harnessPort}`;

    expect((await fetch(`${baseUrl}/events?job=x`)).status).toBe(401);
    expect((await fetch(`${baseUrl}/prewarm`, { method: "POST", headers: { authorization: "Bearer wrong-token" } })).status).toBe(401);
    expect((await fetch(`${baseUrl}/prewarm`, { method: "POST", headers: { authorization: "Bearer process-test-token-plus" } })).status).toBe(401);
    expect((await fetch(`${baseUrl}/turn`, { method: "POST", headers: { authorization: "process-test-token" }, body: "{}" })).status).toBe(401);
    const authorizedPrewarm = await fetch(`${baseUrl}/prewarm`, { method: "POST", headers: { authorization: "Bearer process-test-token" } });
    expect(authorizedPrewarm.status).toBe(200);
    expect(await authorizedPrewarm.json()).toEqual({ ok: true });

    harnessProcess.stdin.end();
    const exitCode = await Promise.race([harnessProcess.exited, Bun.sleep(5_000).then(() => "still running")]);
    expect(exitCode).toBe(0);
  } finally {
    harnessProcess.kill();
  }
});

test("refuses to start without the token and state env vars", async () => {
  const { DESKBUDDY_HARNESS_TOKEN: _unusedToken, DESKBUDDY_HARNESS_STATE: _unusedState, ...environmentWithoutHarnessVariables } = process.env;
  const harnessProcess = Bun.spawn([process.execPath, "run", HARNESS_ENTRY_POINT], {
    env: environmentWithoutHarnessVariables,
    stdin: "pipe",
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(await harnessProcess.exited).toBe(2);
  expect(await new Response(harnessProcess.stdout).text()).toBe("");
});
