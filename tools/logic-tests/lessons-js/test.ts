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

// ---------------------------------------------------------------------------
// Hologram mode: lesson-hologram.js must hide every piece of the director's
// real chrome. The markup is read from the vendored samples, so a chrome
// element the list misses fails here.
// ---------------------------------------------------------------------------

const lessonsDirectory = join(import.meta.dir, "../../../leanring-buddy/Lessons");
const hologramScriptText = readFileSync(join(lessonsDirectory, "lesson-hologram.js"), "utf8");

function hologramHiddenSelectors(): string[] {
  const listMatch = hologramScriptText.match(/HOLOGRAM_HIDDEN_CHROME_SELECTORS = (\[[\s\S]*?\]);/);
  expect(listMatch).not.toBeNull();
  return JSON.parse(listMatch![1]);
}

interface MarkupElement {
  tagName: string;
  id: string | null;
  classNames: string[];
  isHidden: boolean;
  description: string;
}

/** Every element in the sample's body markup (before the first <script>), with whether the hide list covers it. */
function bodyMarkupElements(sampleHtmlText: string, selectors: string[]): MarkupElement[] {
  const bodyMarkup = sampleHtmlText.slice(sampleHtmlText.indexOf("<body"), sampleHtmlText.indexOf("<script"));
  const voidTagNames = new Set(["meta", "br", "img", "input", "link", "hr", "path", "circle", "rect", "line", "polyline", "use"]);
  const elements: MarkupElement[] = [];
  const openElementStack: MarkupElement[] = [];

  const matchesSelector = (tagName: string, id: string | null, classNames: string[]): boolean =>
    selectors.some((selector) => {
      if (selector.startsWith("#")) return id === selector.slice(1);
      if (selector.startsWith(".")) return classNames.includes(selector.slice(1));
      return tagName === selector;
    });

  for (const tagMatch of bodyMarkup.matchAll(/<(\/?)([a-zA-Z][\w-]*)([^>]*?)(\/?)>/g)) {
    const [, closingSlash, rawTagName, attributeText, selfClosingSlash] = tagMatch;
    const tagName = rawTagName.toLowerCase();
    if (closingSlash) {
      // Pop up to the matching open tag (tolerates unclosed void-like tags).
      while (openElementStack.length && openElementStack[openElementStack.length - 1].tagName !== tagName) openElementStack.pop();
      openElementStack.pop();
      continue;
    }
    const id = attributeText.match(/\bid="([^"]*)"/)?.[1] ?? null;
    const classNames = (attributeText.match(/\bclass="([^"]*)"/)?.[1] ?? "").split(/\s+/).filter(Boolean);
    const parentIsHidden = openElementStack.some((openElement) => openElement.isHidden);
    const element: MarkupElement = {
      tagName,
      id,
      classNames,
      isHidden: parentIsHidden || matchesSelector(tagName, id, classNames),
      description: `<${tagName}${id ? ` id="${id}"` : ""}${classNames.length ? ` class="${classNames.join(" ")}"` : ""}>`,
    };
    elements.push(element);
    if (!selfClosingSlash && !voidTagNames.has(tagName)) openElementStack.push(element);
  }
  return elements;
}

describe("hologram mode hides the director's real chrome", () => {
  const selectors = hologramHiddenSelectors();

  test("the hide list is a non-empty list of simple selectors", () => {
    expect(selectors.length).toBeGreaterThan(10);
    for (const selector of selectors) expect(selector).toMatch(/^[#.]?[\w-]+$/);
  });

  for (const sampleFileName of sampleFileNames) {
    const sampleHtmlText = readFileSync(join(samplesDirectory, sampleFileName), "utf8");

    test(`${sampleFileName}: every body element except the stage and canvas is hidden`, () => {
      const elements = bodyMarkupElements(sampleHtmlText, selectors);
      expect(elements.length).toBeGreaterThan(20);
      const exempt = (element: MarkupElement) =>
        element.tagName === "body" || element.classNames.includes("sd-stage") || element.id === "studio-canvas";
      const uncovered = elements.filter((element) => !exempt(element) && !element.isHidden).map((element) => element.description);
      expect(uncovered).toEqual([]);
    });

    test(`${sampleFileName}: the known chrome ids are present in the markup and hidden`, () => {
      const elements = bodyMarkupElements(sampleHtmlText, selectors);
      for (const chromeId of ["sd-steps", "sd-telemetry", "sd-theme-btn", "sd-sound-btn", "sd-subtitle", "sd-prev", "sd-play", "sd-next", "sd-reset-btn", "sd-tune"]) {
        const element = elements.find((candidate) => candidate.id === chromeId);
        expect(element, `${chromeId} should exist in ${sampleFileName}`).toBeDefined();
        expect(element!.isHidden, `${chromeId} should be hidden`).toBe(true);
      }
    });
  }
});

describe("hologram script behaviour that the app relies on", () => {
  test("forces transparent, premultiplied WebGL contexts", () => {
    expect(hologramScriptText).toContain("alpha: true");
    expect(hologramScriptText).toContain("premultipliedAlpha: true");
    expect(hologramScriptText).toContain("HTMLCanvasElement.prototype.getContext");
  });

  test("removes the engine's floor shadow and nulls scene.background", () => {
    expect(hologramScriptText).toContain("isBaseMount");
    expect(hologramScriptText).toContain('"background"');
    expect(hologramScriptText).toContain("setClearColor(0x000000, 0)");
  });

  test("swallows every key event so the page's shortcuts cannot change steps", () => {
    for (const eventName of ["keydown", "keyup", "keypress"]) expect(hologramScriptText).toContain(`"${eventName}"`);
    expect(hologramScriptText).toContain("stopImmediatePropagation");
  });

  test("keeps orbit, pan and zoom on", () => {
    expect(hologramScriptText).toContain("enablePan = true");
    expect(hologramScriptText).toContain("enableZoom = true");
    expect(hologramScriptText).toContain("enableRotate = true");
  });

  test("adds a drop shadow and an SVG text outline", () => {
    expect(hologramScriptText).toContain("drop-shadow");
    expect(hologramScriptText).toContain("paint-order: stroke fill");
  });
});

describe("lesson image manifests", () => {
  test("turbofan.images.json maps valid step indexes to non-blank queries", () => {
    const manifest = JSON.parse(readFileSync(join(samplesDirectory, "turbofan.images.json"), "utf8"));
    const entries = Object.entries(manifest.steps) as [string, string][];
    expect(entries.length).toBeGreaterThanOrEqual(3);
    for (const [stepKey, query] of entries) {
      expect(Number.isInteger(Number(stepKey))).toBe(true);
      expect(Number(stepKey)).toBeGreaterThanOrEqual(0);
      expect(Number(stepKey)).toBeLessThan(7); // the turbofan sample has 7 steps
      expect(query.trim().length).toBeGreaterThan(0);
    }
  });
});

// ---------------------------------------------------------------------------
// First-drag bug: WKWebView.acceptsFirstMouse(for:) is false, so the first
// mouseDown on an inactive panel only made it key and never reached the page.
// The lesson web view must be a subclass that accepts the first mouse.
// (The behavioural proof is the WebKit harness; this guards the source.)
// ---------------------------------------------------------------------------

describe("lesson web view accepts the first mouse", () => {
  const webViewControllerText = readFileSync(join(lessonsDirectory, "LessonWebViewController.swift"), "utf8");

  test("defines a WKWebView subclass whose acceptsFirstMouse returns true", () => {
    expect(webViewControllerText).toMatch(/final class LessonWebView: WKWebView/);
    expect(webViewControllerText).toMatch(/override func acceptsFirstMouse\(for event: NSEvent\?\) -> Bool \{\s*true\s*\}/);
  });

  test("the controller builds that subclass, not a plain WKWebView", () => {
    expect(webViewControllerText).toMatch(/LessonWebView\(frame: \.zero, configuration: webViewConfiguration\)/);
    expect(webViewControllerText).not.toMatch(/= WKWebView\(frame: \.zero/);
  });
});
