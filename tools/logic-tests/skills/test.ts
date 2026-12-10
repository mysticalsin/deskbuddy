// Checks for the bundled agent skills in skills/<name>/SKILL.md.
// Run: ~/.bun/bin/bun test tools/logic-tests/skills
//
// Each skill must have YAML frontmatter with a `name` equal to its folder and a
// one-line `description`, a non-empty body under a line cap, existing
// references/*.md files, and no vendor names or secret-looking strings.

import { describe, expect, test } from "bun:test";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

const skillsDirectoryPath = join(import.meta.dir, "../../../skills");

const SKILL_NAME_PATTERN = /^[a-z0-9][a-z0-9-]{0,63}$/;
const MAXIMUM_DESCRIPTION_CHARACTERS = 400;
const MAXIMUM_BODY_LINES = 140;

const REQUIRED_SKILL_NAMES = [
  "browser",
  "gmail", "outlook", "google-calendar", "google-docs", "google-tasks", "slack", "notion", "linear", "jira",
  "github", "hubspot", "salesforce", "dropbox", "clickup", "microsoft-teams",
  "apple-notes", "apple-reminders", "apple-calendar", "messages", "finder-files", "spotify", "apple-maps",
  "documents", "research-report", "jobs", "coding",
];

const COMPOSIO_SKILL_NAMES = [
  "gmail", "outlook", "google-calendar", "google-docs", "google-tasks", "slack", "notion", "linear", "jira",
  "github", "hubspot", "salesforce", "dropbox", "clickup", "microsoft-teams",
];

const FORBIDDEN_VENDOR_STRINGS = ["heyclicky", "clicky", "humansongs"];

const SECRET_LIKE_PATTERNS: Array<{ label: string; pattern: RegExp }> = [
  { label: "OpenAI/Anthropic-style key", pattern: /\bsk-(?:ant-)?[A-Za-z0-9_-]{20,}/ },
  { label: "AWS access key id", pattern: /\bAKIA[0-9A-Z]{16}\b/ },
  { label: "GitHub token", pattern: /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}/ },
  { label: "GitHub fine-grained token", pattern: /\bgithub_pat_[A-Za-z0-9_]{30,}/ },
  { label: "Slack token", pattern: /\bxox[abprs]-[A-Za-z0-9-]{10,}/ },
  { label: "Google API key", pattern: /\bAIza[0-9A-Za-z_-]{35}\b/ },
  { label: "private key block", pattern: /-----BEGIN [A-Z ]*PRIVATE KEY-----/ },
  { label: "bearer token literal", pattern: /Bearer\s+[A-Za-z0-9._-]{30,}/ },
  { label: "Composio-style API key", pattern: /\bak_[A-Za-z0-9]{20,}/ },
];

type ParsedSkillFile = {
  frontmatterFields: Record<string, string>;
  frontmatterLines: string[];
  bodyText: string;
};

// Minimal frontmatter reader: the skills use only flat `key: value` lines.
function parseSkillFile(skillFileText: string): ParsedSkillFile | null {
  const allLines = skillFileText.split("\n");
  if (allLines[0]?.trim() !== "---") return null;
  const closingLineIndex = allLines.findIndex((lineText, lineIndex) => lineIndex > 0 && lineText.trim() === "---");
  if (closingLineIndex < 0) return null;
  const frontmatterLines = allLines.slice(1, closingLineIndex);
  const frontmatterFields: Record<string, string> = {};
  for (const frontmatterLine of frontmatterLines) {
    if (frontmatterLine.trim() === "") continue;
    const keyValueMatch = frontmatterLine.match(/^([A-Za-z_][A-Za-z0-9_-]*):\s*(.*)$/);
    if (!keyValueMatch) continue;
    let fieldValue = keyValueMatch[2].trim();
    const isQuoted = fieldValue.length >= 2 && (fieldValue[0] === '"' || fieldValue[0] === "'") && fieldValue.at(-1) === fieldValue[0];
    if (isQuoted) fieldValue = fieldValue.slice(1, -1);
    frontmatterFields[keyValueMatch[1]] = fieldValue;
  }
  return { frontmatterFields, frontmatterLines, bodyText: allLines.slice(closingLineIndex + 1).join("\n") };
}

function listFilesRecursively(directoryPath: string): string[] {
  const collectedFilePaths: string[] = [];
  for (const entryName of readdirSync(directoryPath)) {
    const entryPath = join(directoryPath, entryName);
    if (statSync(entryPath).isDirectory()) collectedFilePaths.push(...listFilesRecursively(entryPath));
    else collectedFilePaths.push(entryPath);
  }
  return collectedFilePaths;
}

const skillFolderNames = existsSync(skillsDirectoryPath)
  ? readdirSync(skillsDirectoryPath).filter((entryName) => statSync(join(skillsDirectoryPath, entryName)).isDirectory()).sort()
  : [];

describe("skills directory", () => {
  test("exists and holds skills", () => {
    expect(existsSync(skillsDirectoryPath)).toBe(true);
    expect(skillFolderNames.length).toBeGreaterThan(0);
  });

  test("contains every required skill", () => {
    const missingSkillNames = REQUIRED_SKILL_NAMES.filter((requiredSkillName) => !skillFolderNames.includes(requiredSkillName));
    expect(missingSkillNames).toEqual([]);
  });

  test("every folder has a SKILL.md", () => {
    const foldersWithoutSkillFile = skillFolderNames.filter((skillFolderName) => !existsSync(join(skillsDirectoryPath, skillFolderName, "SKILL.md")));
    expect(foldersWithoutSkillFile).toEqual([]);
  });
});

describe("frontmatter parser", () => {
  test("reads flat fields and strips quotes", () => {
    const parsedSkillFile = parseSkillFile('---\nname: demo\ndescription: "Use it."\n---\nBody\n');
    expect(parsedSkillFile?.frontmatterFields).toEqual({ name: "demo", description: "Use it." });
    expect(parsedSkillFile?.bodyText.trim()).toBe("Body");
  });

  test("rejects files without frontmatter", () => {
    expect(parseSkillFile("# No frontmatter\n")).toBeNull();
    expect(parseSkillFile("---\nname: demo\n")).toBeNull();
  });
});

for (const skillFolderName of skillFolderNames) {
  const skillFolderPath = join(skillsDirectoryPath, skillFolderName);
  const skillFilePath = join(skillFolderPath, "SKILL.md");

  describe(`skill ${skillFolderName}`, () => {
    const skillFileText = existsSync(skillFilePath) ? readFileSync(skillFilePath, "utf8") : "";
    const parsedSkillFile = parseSkillFile(skillFileText);

    test("has valid frontmatter", () => {
      expect(parsedSkillFile).not.toBeNull();
    });

    test("name matches the folder and the allowed pattern", () => {
      expect(skillFolderName).toMatch(SKILL_NAME_PATTERN);
      expect(parsedSkillFile?.frontmatterFields.name).toBe(skillFolderName);
    });

    test("description is one present line within the length limit", () => {
      const descriptionText = parsedSkillFile?.frontmatterFields.description ?? "";
      expect(descriptionText.length).toBeGreaterThan(0);
      expect(descriptionText.length).toBeLessThanOrEqual(MAXIMUM_DESCRIPTION_CHARACTERS);
      // A multi-line YAML description would leave continuation lines without a key.
      const continuationLines = (parsedSkillFile?.frontmatterLines ?? []).filter((frontmatterLine) => frontmatterLine.trim() !== "" && !/^[A-Za-z_][A-Za-z0-9_-]*:/.test(frontmatterLine));
      expect(continuationLines).toEqual([]);
      expect(descriptionText).not.toMatch(/^[|>]/);
    });

    test("body is non-empty and under the line cap", () => {
      const bodyText = parsedSkillFile?.bodyText ?? "";
      expect(bodyText.trim().length).toBeGreaterThan(0);
      expect(bodyText.trimEnd().split("\n").length).toBeLessThanOrEqual(MAXIMUM_BODY_LINES);
    });

    test("referenced references/*.md files exist", () => {
      const referencedRelativePaths = [...skillFileText.matchAll(/references\/[A-Za-z0-9._-]+\.md/g)].map((referenceMatch) => referenceMatch[0]);
      const missingReferencePaths = referencedRelativePaths.filter((referencedRelativePath) => !existsSync(join(skillFolderPath, referencedRelativePath)));
      expect(missingReferencePaths).toEqual([]);
    });

    test("references folder holds only Markdown files", () => {
      const referencesFolderPath = join(skillFolderPath, "references");
      if (!existsSync(referencesFolderPath)) return;
      const nonMarkdownFiles = listFilesRecursively(referencesFolderPath).filter((referenceFilePath) => !referenceFilePath.endsWith(".md"));
      expect(nonMarkdownFiles).toEqual([]);
    });

    test("no vendor names or secret-looking strings in any file", () => {
      for (const skillFileOrReferencePath of listFilesRecursively(skillFolderPath)) {
        const fileText = readFileSync(skillFileOrReferencePath, "utf8");
        const lowercasedFileText = fileText.toLowerCase();
        for (const forbiddenVendorString of FORBIDDEN_VENDOR_STRINGS) {
          expect({ file: skillFileOrReferencePath, containsForbiddenString: forbiddenVendorString, found: lowercasedFileText.includes(forbiddenVendorString) })
            .toEqual({ file: skillFileOrReferencePath, containsForbiddenString: forbiddenVendorString, found: false });
        }
        for (const secretLikePattern of SECRET_LIKE_PATTERNS) {
          expect({ file: skillFileOrReferencePath, pattern: secretLikePattern.label, found: secretLikePattern.pattern.test(fileText) })
            .toEqual({ file: skillFileOrReferencePath, pattern: secretLikePattern.label, found: false });
        }
      }
    });

    if (COMPOSIO_SKILL_NAMES.includes(skillFolderName)) {
      test("Composio skill discovers tools and asks before acting for others", () => {
        expect(skillFileText).toContain("composio");
        expect(skillFileText).toMatch(/search tool/i);
        expect(skillFileText).toMatch(/account/i);
        expect(skillFileText).toMatch(/confirm/i);
      });
    }

    test("says where outputs go", () => {
      expect(skillFileText).toContain("output/");
    });
  });
}
