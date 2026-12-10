import { appendFileSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import type { PlanStep, ToolDefinition, UserContentPart } from "../types.ts";
import { runBashCommand } from "./bashTool.ts";
import { resolveAndCheckToolPath } from "./pathSafety.ts";

/**
 * The agent's built-in tools. Each tool declares whether it only reads, so the
 * loop can run read-only calls in parallel and everything else one at a time.
 */

export interface JobWorkingMemory {
  readFilePaths: Set<string>;
  modifiedFilePaths: Set<string>;
  sideEffectDescriptions: string[];
  userAnswers: Array<{ question: string; answer: string }>;
}

export function createEmptyWorkingMemory(): JobWorkingMemory {
  return { readFilePaths: new Set(), modifiedFilePaths: new Set(), sideEffectDescriptions: [], userAnswers: [] };
}

export interface ToolExecutionContext {
  workspaceDirectory: string;
  homeDirectory: string;
  abortSignal: AbortSignal;
  workingMemory: JobWorkingMemory;
  emitCommentary: (commentaryText: string) => void;
  /** Emits a `question` event and resolves with the user's answer (rejects on cancel). */
  askUser: (questionText: string, answerChoices: string[] | undefined) => Promise<string>;
  updatePlan: (planSteps: PlanStep[]) => void;
  fetchImplementation: typeof fetch;
  /** Folders of the job's skills (each SKILL.md's directory): readable, never writable. */
  skillDirectories: readonly string[];
}

export interface ToolExecutionOutcome {
  isError: boolean;
  contentParts: UserContentPart[];
}

export interface BuiltinTool {
  definition: ToolDefinition;
  isReadOnly: boolean;
  summarizeInput: (toolInput: Record<string, any>) => string;
  execute: (toolInput: Record<string, any>, toolExecutionContext: ToolExecutionContext) => Promise<ToolExecutionOutcome>;
}

const MAXIMUM_READ_CHARACTERS = 100_000;
const MAXIMUM_FETCH_DOWNLOAD_BYTES = 2_000_000;
const MAXIMUM_FETCH_TEXT_CHARACTERS = 50_000;
const FETCH_TIMEOUT_MILLISECONDS = 30_000;
const MAXIMUM_IMAGE_BYTES = 5_000_000;
const MAXIMUM_SIDE_EFFECT_ENTRIES = 200;

export const MEMORY_FILE_RELATIVE_PATH = ".deskbuddy/memory.md";

const IMAGE_MEDIA_TYPES_BY_EXTENSION: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
};

function textOutcome(outcomeText: string, isError = false): ToolExecutionOutcome {
  return { isError, contentParts: [{ type: "text", text: outcomeText }] };
}

function shorten(fullText: unknown, maximumCharacters = 120): string {
  const flattenedText = String(fullText ?? "").replace(/\s+/g, " ").trim();
  return flattenedText.length > maximumCharacters ? flattenedText.slice(0, maximumCharacters - 1) + "…" : flattenedText;
}

function recordSideEffect(workingMemory: JobWorkingMemory, sideEffectDescription: string): void {
  workingMemory.sideEffectDescriptions.push(sideEffectDescription);
  if (workingMemory.sideEffectDescriptions.length > MAXIMUM_SIDE_EFFECT_ENTRIES) workingMemory.sideEffectDescriptions.shift();
}

function requireStringInput(toolInput: Record<string, any>, inputFieldName: string): string {
  const inputValue = toolInput[inputFieldName];
  if (typeof inputValue !== "string") throw new Error(`\`${inputFieldName}\` must be a string.`);
  return inputValue;
}

function htmlToReadableText(htmlText: string): string {
  return htmlText
    .replace(/<(script|style|noscript)[\s\S]*?<\/\1>/gi, " ")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(p|div|li|h[1-6]|tr)>/gi, "\n")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/[ \t]+/g, " ")
    .replace(/\n\s*\n+/g, "\n\n")
    .trim();
}

const bashTool: BuiltinTool = {
  definition: {
    name: "bash",
    description:
      "Run a shell command with /bin/bash in the job workspace. 300 second timeout; output is truncated in the middle when long. Use it for listing files, converting documents, running scripts and other command-line work.",
    inputSchema: {
      type: "object",
      properties: { command: { type: "string", description: "The shell command to run." } },
      required: ["command"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => shorten(toolInput.command),
  async execute(toolInput, toolExecutionContext) {
    const shellCommand = requireStringInput(toolInput, "command");
    recordSideEffect(toolExecutionContext.workingMemory, `ran: ${shorten(shellCommand, 200)}`);
    const commandOutcome = await runBashCommand(shellCommand, toolExecutionContext.workspaceDirectory, toolExecutionContext.abortSignal);
    if (commandOutcome.cancelled) return textOutcome("Command cancelled.", true);
    const statusLine = commandOutcome.timedOut ? "[timed out after 300 s and was killed]" : `[exit code ${commandOutcome.exitCode}]`;
    return textOutcome(`${commandOutcome.outputText}\n${statusLine}`.trim(), commandOutcome.timedOut || commandOutcome.exitCode !== 0);
  },
};

const readTool: BuiltinTool = {
  definition: {
    name: "read",
    description: "Read a text file. Relative paths are resolved against the workspace. Optionally pass a 1-based start line and a line count for large files.",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string" },
        start_line: { type: "integer", minimum: 1 },
        line_count: { type: "integer", minimum: 1 },
      },
      required: ["path"],
    },
  },
  isReadOnly: true,
  summarizeInput: (toolInput) => shorten(toolInput.path),
  async execute(toolInput, toolExecutionContext) {
    const resolvedFilePath = resolveAndCheckToolPath(requireStringInput(toolInput, "path"), toolExecutionContext.workspaceDirectory, toolExecutionContext.homeDirectory, {
      accessMode: "read",
      skillDirectories: toolExecutionContext.skillDirectories,
    });
    if (!existsSync(resolvedFilePath)) return textOutcome(`No such file: ${resolvedFilePath}`, true);
    if (statSync(resolvedFilePath).isDirectory()) return textOutcome(`${resolvedFilePath} is a directory; use bash \`ls\` to list it.`, true);
    let fileText = readFileSync(resolvedFilePath, "utf8");
    toolExecutionContext.workingMemory.readFilePaths.add(resolvedFilePath);
    if (toolInput.start_line !== undefined || toolInput.line_count !== undefined) {
      const allLines = fileText.split("\n");
      const startLineIndex = Math.max(0, Number(toolInput.start_line ?? 1) - 1);
      const lineCount = Number(toolInput.line_count ?? allLines.length);
      fileText = allLines.slice(startLineIndex, startLineIndex + lineCount).join("\n");
    }
    if (fileText.length > MAXIMUM_READ_CHARACTERS) {
      fileText = fileText.slice(0, MAXIMUM_READ_CHARACTERS) + `\n…[truncated; read with start_line/line_count for more]`;
    }
    return textOutcome(fileText);
  },
};

const writeTool: BuiltinTool = {
  definition: {
    name: "write",
    description: "Create or overwrite a file with the given content. Parent directories are created. Put deliverables in output/.",
    inputSchema: {
      type: "object",
      properties: { path: { type: "string" }, content: { type: "string" } },
      required: ["path", "content"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => shorten(toolInput.path),
  async execute(toolInput, toolExecutionContext) {
    const resolvedFilePath = resolveAndCheckToolPath(requireStringInput(toolInput, "path"), toolExecutionContext.workspaceDirectory, toolExecutionContext.homeDirectory, {
      accessMode: "write",
      skillDirectories: toolExecutionContext.skillDirectories,
    });
    const fileContent = requireStringInput(toolInput, "content");
    mkdirSync(path.dirname(resolvedFilePath), { recursive: true });
    writeFileSync(resolvedFilePath, fileContent);
    toolExecutionContext.workingMemory.modifiedFilePaths.add(resolvedFilePath);
    return textOutcome(`Wrote ${fileContent.length} characters to ${resolvedFilePath}`);
  },
};

const editTool: BuiltinTool = {
  definition: {
    name: "edit",
    description: "Replace an exact string in a file. old_string must match exactly once unless replace_all is true.",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string" },
        old_string: { type: "string" },
        new_string: { type: "string" },
        replace_all: { type: "boolean" },
      },
      required: ["path", "old_string", "new_string"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => shorten(toolInput.path),
  async execute(toolInput, toolExecutionContext) {
    const resolvedFilePath = resolveAndCheckToolPath(requireStringInput(toolInput, "path"), toolExecutionContext.workspaceDirectory, toolExecutionContext.homeDirectory, {
      accessMode: "write",
      skillDirectories: toolExecutionContext.skillDirectories,
    });
    const oldString = requireStringInput(toolInput, "old_string");
    const newString = requireStringInput(toolInput, "new_string");
    if (oldString === "") return textOutcome("old_string must not be empty.", true);
    if (!existsSync(resolvedFilePath)) return textOutcome(`No such file: ${resolvedFilePath}`, true);
    const originalFileText = readFileSync(resolvedFilePath, "utf8");
    const occurrenceCount = originalFileText.split(oldString).length - 1;
    if (occurrenceCount === 0) return textOutcome("old_string was not found in the file.", true);
    if (occurrenceCount > 1 && toolInput.replace_all !== true) {
      return textOutcome(`old_string occurs ${occurrenceCount} times; add context to make it unique or set replace_all.`, true);
    }
    const updatedFileText = toolInput.replace_all === true ? originalFileText.split(oldString).join(newString) : originalFileText.replace(oldString, () => newString);
    writeFileSync(resolvedFilePath, updatedFileText);
    toolExecutionContext.workingMemory.modifiedFilePaths.add(resolvedFilePath);
    return textOutcome(`Replaced ${toolInput.replace_all === true ? occurrenceCount : 1} occurrence(s) in ${resolvedFilePath}`);
  },
};

const viewImageTool: BuiltinTool = {
  definition: {
    name: "view_image",
    description: "Look at an image file (PNG, JPEG, GIF or WebP, at most 5 MB).",
    inputSchema: { type: "object", properties: { path: { type: "string" } }, required: ["path"] },
  },
  isReadOnly: true,
  summarizeInput: (toolInput) => shorten(toolInput.path),
  async execute(toolInput, toolExecutionContext) {
    const resolvedFilePath = resolveAndCheckToolPath(requireStringInput(toolInput, "path"), toolExecutionContext.workspaceDirectory, toolExecutionContext.homeDirectory, {
      accessMode: "read",
      skillDirectories: toolExecutionContext.skillDirectories,
    });
    const imageMediaType = IMAGE_MEDIA_TYPES_BY_EXTENSION[path.extname(resolvedFilePath).toLowerCase()];
    if (!imageMediaType) return textOutcome("Unsupported image type; convert it to PNG or JPEG first (e.g. with `sips`).", true);
    if (!existsSync(resolvedFilePath)) return textOutcome(`No such file: ${resolvedFilePath}`, true);
    const imageBytes = readFileSync(resolvedFilePath);
    if (imageBytes.length > MAXIMUM_IMAGE_BYTES) return textOutcome("Image is larger than 5 MB; downscale it first (e.g. `sips -Z 1600`).", true);
    toolExecutionContext.workingMemory.readFilePaths.add(resolvedFilePath);
    return { isError: false, contentParts: [{ type: "image", mediaType: imageMediaType, base64Data: imageBytes.toString("base64") }] };
  },
};

const fetchUrlTool: BuiltinTool = {
  definition: {
    name: "fetch_url",
    description: "Fetch a web page or text resource over http(s) and return it as text (HTML is reduced to readable text; output is capped).",
    inputSchema: { type: "object", properties: { url: { type: "string" } }, required: ["url"] },
  },
  isReadOnly: true,
  summarizeInput: (toolInput) => shorten(toolInput.url),
  async execute(toolInput, toolExecutionContext) {
    const requestedUrl = new URL(requireStringInput(toolInput, "url"));
    if (requestedUrl.protocol !== "http:" && requestedUrl.protocol !== "https:") return textOutcome("Only http and https URLs are supported.", true);
    const response = await toolExecutionContext.fetchImplementation(requestedUrl, {
      redirect: "follow",
      headers: { "user-agent": "Mozilla/5.0 (Macintosh) DeskbuddyAgent/0.1", accept: "text/html,text/plain,application/json,*/*" },
      signal: AbortSignal.any([toolExecutionContext.abortSignal, AbortSignal.timeout(FETCH_TIMEOUT_MILLISECONDS)]),
    });
    const responseBytes = new Uint8Array(await response.arrayBuffer()).slice(0, MAXIMUM_FETCH_DOWNLOAD_BYTES);
    const responseContentType = response.headers.get("content-type") ?? "";
    let responseText = new TextDecoder().decode(responseBytes);
    if (responseContentType.includes("html")) responseText = htmlToReadableText(responseText);
    if (responseText.length > MAXIMUM_FETCH_TEXT_CHARACTERS) responseText = responseText.slice(0, MAXIMUM_FETCH_TEXT_CHARACTERS) + "\n…[truncated]";
    return textOutcome(`HTTP ${response.status} ${responseContentType}\n\n${responseText}`, !response.ok);
  },
};

const askUserTool: BuiltinTool = {
  definition: {
    name: "ask_user",
    description:
      "Ask the user a question and wait for the answer. Use it to confirm before deleting anything, overwriting the user's files outside the workspace, sending messages or spending money, and when the task is genuinely ambiguous.",
    inputSchema: {
      type: "object",
      properties: {
        question: { type: "string" },
        choices: { type: "array", items: { type: "string" }, description: "Optional short answer choices." },
      },
      required: ["question"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => shorten(toolInput.question),
  async execute(toolInput, toolExecutionContext) {
    const questionText = requireStringInput(toolInput, "question");
    const answerChoices = Array.isArray(toolInput.choices) ? toolInput.choices.filter((answerChoice: unknown) => typeof answerChoice === "string") : undefined;
    const answerText = await toolExecutionContext.askUser(questionText, answerChoices);
    toolExecutionContext.workingMemory.userAnswers.push({ question: questionText, answer: answerText });
    return textOutcome(`The user answered: ${answerText}`);
  },
};

const progressTool: BuiltinTool = {
  definition: {
    name: "progress",
    description: "Tell the user, in one short sentence, what you are doing now. Use it at meaningful milestones, not for every step.",
    inputSchema: { type: "object", properties: { message: { type: "string" } }, required: ["message"] },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => shorten(toolInput.message),
  async execute(toolInput, toolExecutionContext) {
    toolExecutionContext.emitCommentary(requireStringInput(toolInput, "message"));
    return textOutcome("Shown to the user.");
  },
};

const updatePlanTool: BuiltinTool = {
  definition: {
    name: "update_plan",
    description: "Set the task plan shown to the user: the full list of steps, each with status pending, in_progress or done. Send the whole list every time.",
    inputSchema: {
      type: "object",
      properties: {
        steps: {
          type: "array",
          items: {
            type: "object",
            properties: { text: { type: "string" }, status: { type: "string", enum: ["pending", "in_progress", "done"] } },
            required: ["text", "status"],
          },
        },
      },
      required: ["steps"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => `${Array.isArray(toolInput.steps) ? toolInput.steps.length : 0} steps`,
  async execute(toolInput, toolExecutionContext) {
    if (!Array.isArray(toolInput.steps)) return textOutcome("`steps` must be an array.", true);
    const planSteps: PlanStep[] = toolInput.steps.map((rawStep: any) => ({
      text: String(rawStep?.text ?? ""),
      status: rawStep?.status === "done" || rawStep?.status === "in_progress" ? rawStep.status : "pending",
    }));
    toolExecutionContext.updatePlan(planSteps);
    return textOutcome("Plan updated.");
  },
};

const noteTool: BuiltinTool = {
  definition: {
    name: "note",
    description:
      "The job's scratch note (workspace .deskbuddy/memory.md). It survives context compaction, so keep key facts, decisions and progress there. action: read, append or replace.",
    inputSchema: {
      type: "object",
      properties: { action: { type: "string", enum: ["read", "append", "replace"] }, text: { type: "string" } },
      required: ["action"],
    },
  },
  isReadOnly: false,
  summarizeInput: (toolInput) => String(toolInput.action ?? ""),
  async execute(toolInput, toolExecutionContext) {
    const memoryFilePath = path.join(toolExecutionContext.workspaceDirectory, MEMORY_FILE_RELATIVE_PATH);
    mkdirSync(path.dirname(memoryFilePath), { recursive: true });
    if (toolInput.action === "read") {
      return textOutcome(existsSync(memoryFilePath) ? readFileSync(memoryFilePath, "utf8") || "(empty)" : "(empty)");
    }
    const noteText = requireStringInput(toolInput, "text");
    if (toolInput.action === "append") {
      appendFileSync(memoryFilePath, (noteText.endsWith("\n") ? noteText : noteText + "\n"));
      return textOutcome("Note appended.");
    }
    if (toolInput.action === "replace") {
      writeFileSync(memoryFilePath, noteText);
      return textOutcome("Note replaced.");
    }
    return textOutcome("action must be read, append or replace.", true);
  },
};

export function buildBuiltinTools(includePlanTool: boolean): BuiltinTool[] {
  const builtinTools = [bashTool, readTool, writeTool, editTool, viewImageTool, fetchUrlTool, askUserTool, progressTool, noteTool];
  if (includePlanTool) builtinTools.push(updatePlanTool);
  return builtinTools;
}
