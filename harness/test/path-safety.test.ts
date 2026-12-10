import { expect, test } from "bun:test";
import { mkdirSync, symlinkSync } from "node:fs";
import path from "node:path";
import { RefusedPathError, resolveAndCheckToolPath } from "../src/tools/pathSafety.ts";
import { createTemporaryDirectory } from "./helpers.ts";

test("allows ordinary paths and resolves them against the workspace", () => {
  const workspaceDirectory = createTemporaryDirectory();
  const fakeHomeDirectory = createTemporaryDirectory("deskbuddy-fake-home-");
  expect(resolveAndCheckToolPath("output/report.pdf", workspaceDirectory, fakeHomeDirectory)).toBe(path.join(workspaceDirectory, "output/report.pdf"));
  expect(resolveAndCheckToolPath("~/Downloads/invoice.pdf", workspaceDirectory, fakeHomeDirectory)).toBe(path.join(fakeHomeDirectory, "Downloads/invoice.pdf"));
  expect(resolveAndCheckToolPath("notes/environment.md", workspaceDirectory, fakeHomeDirectory)).toBe(path.join(workspaceDirectory, "notes/environment.md"));
});

test("refuses protected directories, .env files and symlinked escapes", () => {
  const workspaceDirectory = createTemporaryDirectory();
  const fakeHomeDirectory = createTemporaryDirectory("deskbuddy-fake-home-");
  mkdirSync(path.join(fakeHomeDirectory, ".ssh"));
  mkdirSync(path.join(fakeHomeDirectory, ".config/gh"), { recursive: true });
  symlinkSync(path.join(fakeHomeDirectory, ".ssh"), path.join(workspaceDirectory, "keys"));
  symlinkSync(path.join(fakeHomeDirectory, ".config"), path.join(workspaceDirectory, "config-link"));
  symlinkSync(path.join(workspaceDirectory, "keys"), path.join(workspaceDirectory, "double-link"));

  const refusedPaths = [
    "~/.ssh",
    "~/.ssh/id_rsa",
    path.join(fakeHomeDirectory, ".gnupg/secring.gpg"),
    "~/Library/Keychains/login.keychain-db",
    "~/.aws/credentials",
    "~/.config/gh/hosts.yml",
    ".env",
    "app/.env.production",
    "keys/id_rsa",
    "keys/not-yet-created",
    "config-link/gh/hosts.yml",
    "double-link/id_rsa",
  ];
  for (const refusedPath of refusedPaths) {
    expect(() => resolveAndCheckToolPath(refusedPath, workspaceDirectory, fakeHomeDirectory)).toThrow(RefusedPathError);
  }
  expect(() => resolveAndCheckToolPath("", workspaceDirectory, fakeHomeDirectory)).toThrow(RefusedPathError);
});
