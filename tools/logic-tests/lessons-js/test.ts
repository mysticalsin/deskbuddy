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
      // The stage, and the director's per-step part labels (the one piece of
      // text hologram mode keeps, synced to the voice).
      const exempt = (element: MarkupElement) =>
        element.tagName === "body" || element.classNames.includes("sd-stage") || element.id === "studio-canvas"
        || element.classNames.includes("sd-callouts") || element.id === "sd-callout-svg";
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

describe("hologram mode keeps only the part labels", () => {
  const selectors = hologramHiddenSelectors();

  test("the callout layer and chips are not in the hide list", () => {
    expect(selectors).not.toContain(".sd-callouts");
    expect(selectors).not.toContain(".sd-callout-chip");
  });

  for (const sampleFileName of sampleFileNames) {
    test(`${sampleFileName}: the callout layer exists and is visible`, () => {
      const sampleHtmlText = readFileSync(join(samplesDirectory, sampleFileName), "utf8");
      const calloutLayer = bodyMarkupElements(sampleHtmlText, selectors).find((element) => element.classNames.includes("sd-callouts"));
      expect(calloutLayer).toBeDefined();
      expect(calloutLayer!.isHidden).toBe(false);
    });
  }

  test("labels stay hidden until revealed, so they appear when the voice says the part", () => {
    expect(hologramScriptText).toMatch(/\.sd-callout-chip:not\(\[data-holo-shown\]\)/);
    expect(hologramScriptText).toMatch(/#sd-callout-svg > \*:not\(\[data-holo-shown\]\)/);
    expect(hologramScriptText).toMatch(/window\.__deskbuddyRevealLabels = function/);
    expect(hologramScriptText).toMatch(/window\.__deskbuddyHideLabels = function/);
  });

  test("labels are a light pill with a dark outline and a leader line, readable on any desktop", () => {
    expect(hologramScriptText).toMatch(/\.sd-callout-chip \{[^}]*background: rgba\(255, 255, 255, 0\.9\d*\)/);
    expect(hologramScriptText).toMatch(/\.sd-callout-chip \{[^}]*border: 1px solid rgba\(0, 0, 0, 0\.[6-9]/);
    expect(hologramScriptText).toMatch(/\.sd-callout-line \{[^}]*drop-shadow/);
    expect(hologramScriptText).toMatch(/\.sd-callout-chip \{[^}]*backdrop-filter: none/);
  });

  test("the reveal schedule is cancelled when a step ends or a new one is revealed", () => {
    expect(hologramScriptText).toMatch(/clearTimeout/);
    expect(hologramScriptText).toMatch(/removeAttribute\("data-holo-shown"\)/);
  });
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

  test("keeps orbit and pan on, and zoom off (the spec has no zoom; scroll belongs to the app underneath)", () => {
    expect(hologramScriptText).toContain("enablePan = true");
    expect(hologramScriptText).toContain("enableZoom = false");
    expect(hologramScriptText).not.toContain("enableZoom = true");
    expect(hologramScriptText).toContain("enableRotate = true");
  });

  test("puts no shadow or filter on the stage (Tony's call) and still outlines SVG text", () => {
    expect(hologramScriptText).not.toMatch(/\.sd-stage \{[^}]*(drop-shadow|filter)/);
    expect(hologramScriptText).not.toMatch(/\.sd-stage[^"]*"[^]*?drop-shadow\(0 10px/);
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

// ---------------------------------------------------------------------------
// Live lessons (L2): the generic page runtime. The page must stay offline and
// speak the same surface as the director so the bridge, narrator and hologram
// script work unchanged.
// ---------------------------------------------------------------------------

describe("live lesson page", () => {
  const liveHtmlText = readFileSync(join(lessonsDirectory, "lesson-live.html"), "utf8");
  const liveScriptText = readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8");
  const threeBundleText = readFileSync(join(lessonsDirectory, "three.min.js"), "utf8");

  test("loads only the two local scripts, no network URL anywhere in the page", () => {
    const scriptSources = [...liveHtmlText.matchAll(/<script[^>]*\ssrc="([^"]*)"/g)].map((match) => match[1]);
    expect(scriptSources).toEqual(["three.min.js", "lesson-live.js"]);
    expect(liveHtmlText).not.toMatch(/https?:\/\//);
    expect(liveHtmlText).not.toMatch(/<link[^>]+href=/);
  });

  test("the runtime has no network path, and runs model code through exactly one sandbox compile", () => {
    // The SVG namespace string is an XML namespace, not a request.
    const scriptWithoutXmlNamespaces = liveScriptText.replace(/http:\/\/www\.w3\.org\/\d+\/\w+/g, "");
    // Names inside the sandbox block-list (strings such as "XMLHttpRequest") are not uses; calls and constructions are.
    for (const forbidden of [/\bfetch\s*\(/, /new\s+XMLHttpRequest/, /new\s+WebSocket/, /new\s+EventSource/, /sendBeacon\s*\(/, /\bimport\s*\(/, /\beval\s*\(/, /\bnew Function\b/, /https?:\/\//]) {
      expect(scriptWithoutXmlNamespaces).not.toMatch(forbidden);
    }
    // The one place model code is compiled: the sandbox, through the captured native Function.
    expect(liveScriptText.match(/new NativeFunction\(/g)?.length).toBe(1);
    // The sandbox blocks the network and dynamic-code globals by shadowing them.
    for (const blockedName of ["fetch", "XMLHttpRequest", "WebSocket", "eval", "Function", "importScripts"]) {
      expect(liveScriptText).toContain(`"${blockedName}"`);
    }
  });

  test("exposes the director's surface: __studio, the stage, and the callout DOM", () => {
    expect(liveScriptText).toMatch(/window\.__studio = studio/);
    expect(liveScriptText).toMatch(/seekStep: seekStep/);
    expect(liveScriptText).toMatch(/canvas\.__studioStage = \{ scene: scene, camera: camera, renderer: renderer, controls: controls \}/);
    expect(liveScriptText).toMatch(/className = "sd-callout-chip"/);
    expect(liveScriptText).toMatch(/"data-target"/);
    expect(liveHtmlText).toMatch(/id="studio-canvas"/);
    expect(liveHtmlText).toMatch(/class="sd-stage"/);
    expect(liveHtmlText).toMatch(/id="sd-callout-svg"/);
  });

  test("runs model statements one at a time, holds those after a say() until the voice reaches the beat", () => {
    expect(liveScriptText).toMatch(/window\.LessonScanner/);
    expect(liveScriptText).toMatch(/window\.LessonSandbox/);
    expect(liveScriptText).toMatch(/window\.__live = \{/);
    for (const messageType of ["liveBeat", "livePhoto", "liveFinished"]) {
      expect(liveScriptText).toContain(`"${messageType}"`);
    }
    // A statement is held (queued on its beat) until seekStep reaches that beat.
    expect(liveScriptText).toMatch(/function seekStep/);
    expect(liveScriptText).toMatch(/statements\.push/);
  });

  test("the scene stays transparent and a part cannot be placed by a model-controlled string", () => {
    expect(liveScriptText).toMatch(/alpha: true, premultipliedAlpha: true/);
    expect(liveScriptText).toMatch(/setClearColor\(0x000000, 0\)/);
    expect(liveScriptText).not.toMatch(/scene\.background\s*=/);
    expect(liveScriptText).not.toMatch(/innerHTML/); // label text goes through textContent
    expect(liveScriptText).toMatch(/chip\.textContent = spec\.text/);
  });

  test("three.min.js is a classic script (window.THREE) with its MIT banner and the classes used", () => {
    expect(threeBundleText.startsWith("/*! three.js r187")).toBe(true);
    expect(threeBundleText).toMatch(/MIT License/);
    expect(threeBundleText).toMatch(/window\.THREE ?=/);
    expect(threeBundleText).not.toMatch(/^\s*import\s/m);
    // The only URL in the bundle is the XHTML namespace string.
    expect(threeBundleText.replace(/http:\/\/www\.w3\.org\/\d+\/\w+/g, "")).not.toMatch(/https?:\/\//);
  });

  test("three.js and its notice are credited with the version", () => {
    const notices = readFileSync(join(import.meta.dir, "../../../THIRD_PARTY_NOTICES.md"), "utf8");
    expect(notices).toMatch(/three\.js/);
    expect(notices).toMatch(/0\.187\.0/);
    expect(notices).toMatch(/Copyright © 2010-2026 three\.js authors/);
    expect(notices).toMatch(/three-bvh-csg/);
    expect(notices).toMatch(/0\.0\.19/);
    expect(notices).toMatch(/three-mesh-bvh/);
    expect(notices).toMatch(/0\.10\.1/);
    expect(notices).toMatch(/Copyright \(c\) 2022 Garrett Johnson/);
    expect(threeBundleText.slice(0, 600)).toMatch(/three-bvh-csg 0\.0\.19/);
  });
});

describe("hologram script keeps the pointer for the object", () => {
  test("blocks the browser context menu so right-drag can pan", () => {
    expect(hologramScriptText).toMatch(/addEventListener\("contextmenu"/);
  });
});
