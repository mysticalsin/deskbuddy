import { existsSync, realpathSync } from "node:fs";
import path from "node:path";

/**
 * File-tool path policy.
 *
 * The harness runs without an OS sandbox, so the file tools refuse locations
 * that hold credentials. Symlinks are resolved first so a link inside the
 * workspace cannot be used to reach a refused directory.
 *
 * Skill folders (the directory of each SKILL.md listed for the job) may be
 * read even outside the workspace, but never written: a skill must not be
 * able to rewrite itself or another skill. The credential refusals win over
 * both.
 */

const REFUSED_DIRECTORIES_RELATIVE_TO_HOME = [".ssh", ".gnupg", "Library/Keychains", ".aws", ".config/gh"];

export class RefusedPathError extends Error {}

/** realpath that also works for paths that don't exist yet (e.g. a file about to be written). */
function resolveSymlinksAllowingMissingTail(absolutePath: string): string {
  const missingTrailingSegments: string[] = [];
  let existingAncestorPath = absolutePath;
  while (!existsSync(existingAncestorPath)) {
    const parentPath = path.dirname(existingAncestorPath);
    if (parentPath === existingAncestorPath) break;
    missingTrailingSegments.unshift(path.basename(existingAncestorPath));
    existingAncestorPath = parentPath;
  }
  let resolvedAncestorPath = existingAncestorPath;
  try {
    resolvedAncestorPath = realpathSync(existingAncestorPath);
  } catch {
    // Unreadable ancestor: fall back to the lexical path, still checked below.
  }
  return path.join(resolvedAncestorPath, ...missingTrailingSegments);
}

function isPathInsideOrEqual(candidatePath: string, directoryPath: string): boolean {
  const relativePath = path.relative(directoryPath, candidatePath);
  return relativePath === "" || (!relativePath.startsWith("..") && !path.isAbsolute(relativePath));
}

function isEnvironmentFileName(fileName: string): boolean {
  return fileName.toLowerCase().startsWith(".env");
}

export interface ToolPathAccess {
  /** "write" for tools that create or change the file. */
  accessMode: "read" | "write";
  /** Folders of the job's skills: readable, never writable. */
  skillDirectories?: readonly string[];
}

/**
 * Turns a model-supplied path into an absolute path and throws RefusedPathError
 * when it (or what it resolves to through symlinks) is a refused location.
 */
export function resolveAndCheckToolPath(
  requestedPath: string,
  workspaceDirectory: string,
  homeDirectory: string,
  toolPathAccess: ToolPathAccess = { accessMode: "read" },
): string {
  if (typeof requestedPath !== "string" || requestedPath.trim() === "") {
    throw new RefusedPathError("A non-empty path is required.");
  }
  let expandedPath = requestedPath.trim();
  if (expandedPath === "~") expandedPath = homeDirectory;
  else if (expandedPath.startsWith("~/")) expandedPath = path.join(homeDirectory, expandedPath.slice(2));

  const lexicalAbsolutePath = path.resolve(workspaceDirectory, expandedPath);
  const symlinkResolvedPath = resolveSymlinksAllowingMissingTail(lexicalAbsolutePath);

  // HOME itself may sit behind a symlink (macOS /var -> /private/var), so check both spellings.
  const homeDirectorySpellings = new Set([path.resolve(homeDirectory), resolveSymlinksAllowingMissingTail(path.resolve(homeDirectory))]);
  const refusedDirectories: string[] = [];
  for (const homeDirectorySpelling of homeDirectorySpellings) {
    for (const refusedRelativeDirectory of REFUSED_DIRECTORIES_RELATIVE_TO_HOME) {
      refusedDirectories.push(path.join(homeDirectorySpelling, refusedRelativeDirectory));
    }
  }

  for (const candidatePath of [lexicalAbsolutePath, symlinkResolvedPath]) {
    for (const refusedDirectory of refusedDirectories) {
      if (isPathInsideOrEqual(candidatePath, refusedDirectory)) {
        throw new RefusedPathError(`Refused: ${requestedPath} is inside a protected credentials location.`);
      }
    }
    if (isEnvironmentFileName(path.basename(candidatePath))) {
      throw new RefusedPathError(`Refused: ${requestedPath} is an environment (.env) file, which may hold secrets.`);
    }
  }

  if (toolPathAccess.accessMode === "write") {
    for (const skillDirectory of toolPathAccess.skillDirectories ?? []) {
      const skillDirectorySpellings = new Set([path.resolve(skillDirectory), resolveSymlinksAllowingMissingTail(path.resolve(skillDirectory))]);
      for (const candidatePath of [lexicalAbsolutePath, symlinkResolvedPath]) {
        for (const skillDirectorySpelling of skillDirectorySpellings) {
          if (isPathInsideOrEqual(candidatePath, skillDirectorySpelling)) {
            throw new RefusedPathError(`Refused: ${requestedPath} is inside a skill folder, which is read-only.`);
          }
        }
      }
    }
  }
  return symlinkResolvedPath;
}
