// Checks the bundled sample lessons: each must expose the Lesson Contract
// (`window.__studio` with `seekStep`) and must be self-contained, with no
// script or stylesheet loaded from the network (the web view blocks the network).
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const samplesDirectory = join(import.meta.dir, "../../../leanring-buddy/Lessons/Samples");
const sampleFileNames = ["turbofan-studio.html", "lru-studio.html"];

describe("bundled sample lessons", () => {
  for (const sampleFileName of sampleFileNames) {
    const sampleHtmlText = readFileSync(join(samplesDirectory, sampleFileName), "utf8");

    test(`${sampleFileName} exposes window.__studio with seekStep`, () => {
      expect(sampleHtmlText).toContain("window.__studio");
      expect(sampleHtmlText).toContain("seekStep");
    });

    test(`${sampleFileName} exposes the steps and pause the narrator relies on`, () => {
      expect(sampleHtmlText).toContain("get steps()");
      expect(sampleHtmlText).toContain("pause:");
      expect(sampleHtmlText).toContain("get currentStep()");
    });

    test(`${sampleFileName} loads no script from the network`, () => {
      expect(sampleHtmlText).not.toMatch(/<script[^>]*\bsrc\s*=\s*["']?https?:/i);
    });

    test(`${sampleFileName} loads no stylesheet or link from the network`, () => {
      expect(sampleHtmlText).not.toMatch(/<link[^>]*\bhref\s*=\s*["']?https?:/i);
    });

    test(`${sampleFileName} has no script src or link href at all`, () => {
      expect(sampleHtmlText).not.toMatch(/<script[^>]*\bsrc\s*=/i);
      expect(sampleHtmlText).not.toMatch(/<link[^>]*\bhref\s*=/i);
    });
  }
});
