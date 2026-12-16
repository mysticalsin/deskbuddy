// lesson-hologram.js
//
// Injected at document START into every lesson page (see LessonWebViewController).
// Hologram mode: no box and no text, only the object floating over the user's
// real screen. The vendored Visualize page is never edited; everything here is
// layered on top of it.
//
//   1. Hide all page chrome (title, step pills, telemetry, buttons, dock, tune
//      panel, challenge card, captions, evidence dialog). The one thing kept is
//      the director's per-step part labels (callouts), restyled as a light pill
//      with a dark outline and a leader line. They are hidden until the app
//      reveals them (`__deskbuddyRevealLabels`) at the moment the voice says
//      the part, and hidden again when the step ends (`__deskbuddyHideLabels`).
//   2. Make html, body, the stage and the canvas transparent.
//   3. Make WebGL canvases transparent: force `alpha: true, premultipliedAlpha:
//      true` on every webgl / webgl2 context. After the director has built the
//      scene (`holographicTweaks`), also stop `scene.background` from being
//      set and clear to alpha 0. The floor shadow and contact ring (baseMount)
//      are removed from the scene.
//   4. Engine C (2D lessons): the 2D canvas paints a paper gradient and a dot
//      grid; those draw calls are swapped for a clear. Packet trails stay.
//   5. Give the object a soft drop shadow and a faint light glow so it reads on
//      both dark and light desktops. SVG text gets a light outline.
//   6. No navigation: every key event is swallowed in the capture phase, so the
//      page's own shortcuts (arrows, space, number keys, r, t, d, m, c) cannot
//      change steps. The narrator drives the steps. The mouse is the only
//      interaction (orbit and right-drag pan; no zoom).
//
// HOLOGRAM_HIDDEN_CHROME_SELECTORS is read by tools/logic-tests/lessons-js to
// check it covers the director's real markup. Keep it as plain JSON.

(function () {
  "use strict";
  if (window.__deskbuddyHologramInstalled) { return; }
  window.__deskbuddyHologramInstalled = true;

  var HOLOGRAM_HIDDEN_CHROME_SELECTORS = [
    ".sd-top",
    ".sd-challenge",
    ".sd-subtitle-wrap",
    ".sd-tune",
    ".sd-dock",
    "#sd-evidence",
    "dialog",
    "#sd-steps",
    ".sd-step",
    "#sd-telemetry",
    ".sd-utils",
    ".sd-util-btn",
    ".sd-inferred-pill",
    ".sd-title",
    ".sd-about",
    ".sd-hint",
    "#sd-subtitle",
    ".sd-btn",
    ".sd-variant-btn"
  ];

  // ---- 1, 2, 5: CSS -------------------------------------------------------

  var cssText = [
    HOLOGRAM_HIDDEN_CHROME_SELECTORS.join(",\n") + " { display: none !important; }",
    "html, body, .sd-stage, #studio-canvas {",
    "  background: transparent !important;",
    "  background-color: transparent !important;",
    "  background-image: none !important;",
    "}",
    // One filter on the stage (canvas and SVG together): a faint light rim
    // glow, then a soft shadow so the object separates from a busy screen.
    ".sd-stage {",
    "  filter: drop-shadow(0 0 1.5px rgba(255, 255, 255, 0.7)) drop-shadow(0 10px 24px rgba(0, 0, 0, 0.42));",
    "}",
    // Part labels (callouts): a light pill with a dark outline and a leader
    // line, readable on any desktop. The director positions them every frame
    // from the part's projected position, so they follow the part when the
    // object rotates or moves. Hidden until revealed (see __deskbuddyRevealLabels).
    ".sd-callout-chip {",
    "  background: rgba(255, 255, 255, 0.94) !important;",
    "  color: #14171c !important;",
    "  border: 1px solid rgba(0, 0, 0, 0.8) !important;",
    "  box-shadow: 0 1px 5px rgba(0, 0, 0, 0.35) !important;",
    "  backdrop-filter: none !important;",
    "  -webkit-backdrop-filter: none !important;",
    "  font: 500 12px/1.25 -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif !important;",
    "  transition: opacity 0.25s ease !important;",
    "}",
    ".sd-callout-line {",
    // A thin graphite leader (1 px, 0x2D3036 at 0.55) on a white underlay (the glow), so it reads on dark and light desktops.
    "  stroke: rgba(45, 48, 54, 0.55) !important;",
    "  stroke-width: 1 !important;",
    "  filter: drop-shadow(0 0 0.6px #ffffff) drop-shadow(0 0 1.2px #ffffff);",
    "}",
    ".sd-callout-halo { fill: rgba(255, 255, 255, 0.28) !important; }",
    ".sd-callout-dot { fill: #e05a1e !important; stroke: #ffffff; stroke-width: 1.6; }",
    "#sd-callout-svg > * { transition: opacity 0.25s ease; }",
    ".sd-callout-chip:not([data-holo-shown]) { opacity: 0 !important; }",
    "#sd-callout-svg > *:not([data-holo-shown]) { opacity: 0 !important; }",
    // Engine C labels: light outline behind the ink so text reads on dark and light.
    ".ec-svg text {",
    "  paint-order: stroke fill !important;",
    "  stroke: rgba(255, 255, 255, 0.9) !important;",
    "  stroke-width: 3px !important;",
    "  stroke-linejoin: round !important;",
    "}"
  ].join("\n");

  var styleElement = document.createElement("style");
  styleElement.id = "deskbuddy-hologram-style";
  styleElement.textContent = cssText;
  (document.head || document.documentElement).appendChild(styleElement);

  // ---- 3, 4: canvas contexts ------------------------------------------------

  var originalGetContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function (contextType, contextAttributes) {
    var requestedType = String(contextType);
    if (requestedType === "webgl" || requestedType === "webgl2" || requestedType === "experimental-webgl") {
      // three.js asks for alpha: false; the desktop must show through instead.
      var transparentAttributes = Object.assign({}, contextAttributes, { alpha: true, premultipliedAlpha: true });
      return originalGetContext.call(this, contextType, transparentAttributes);
    }
    var context = originalGetContext.call(this, contextType, contextAttributes);
    if (requestedType === "2d" && context && this.id === "studio-canvas") {
      makeBackdropTransparent(context);
    }
    return context;
  };

  // Engine C draws, in order each frame: a radial paper gradient with fillRect,
  // a 24 px dot grid with fill() at full alpha, then packet trails with fill()
  // at globalAlpha < 1. Swap the paper for a clear (so trails do not smear) and
  // skip the full-alpha grid fills.
  function makeBackdropTransparent(context) {
    if (context.__deskbuddyTransparentBackdrop) { return; }
    context.__deskbuddyTransparentBackdrop = true;
    var originalFillRect = context.fillRect;
    var originalFill = context.fill;
    context.fillRect = function (x, y, width, height) {
      if (typeof this.fillStyle === "object") { // a CanvasGradient: the paper
        this.clearRect(x, y, width, height);
        return;
      }
      originalFillRect.call(this, x, y, width, height);
    };
    context.fill = function () {
      if (this.globalAlpha >= 1) { return; } // the dot grid
      originalFill.apply(this, arguments);
    };
  }

  // ---- 6: no keyboard navigation ---------------------------------------------

  ["keydown", "keyup", "keypress"].forEach(function (eventName) {
    window.addEventListener(eventName, function (event) {
      event.stopImmediatePropagation();
      event.preventDefault();
    }, true);
  });

  // Right-drag pans the object; the browser's context menu (Reload, Inspect) must not open.
  window.addEventListener("contextmenu", function (event) { event.preventDefault(); }, true);

  // ---- Part labels, revealed in time with the voice -------------------------

  // `data-holo-shown` marks a revealed label. Each callout is one `.sd-callout-chip`
  // plus three SVG nodes (leader line, halo, dot), in the same order.
  var revealedLabelTargets = {};
  var labelRevealTimers = [];
  var labelObserver = null;

  function markRevealedLabels() {
    var chips = document.querySelectorAll(".sd-callout-chip");
    var svgNodes = document.querySelectorAll("#sd-callout-svg > *");
    Array.prototype.forEach.call(chips, function (chip, chipIndex) {
      if (!revealedLabelTargets[chip.getAttribute("data-target")]) { return; }
      chip.setAttribute("data-holo-shown", "1");
      for (var nodeOffset = 0; nodeOffset < 3; nodeOffset += 1) {
        var svgNode = svgNodes[chipIndex * 3 + nodeOffset];
        if (svgNode) { svgNode.setAttribute("data-holo-shown", "1"); }
      }
    });
  }

  // The director rebuilds its labels when the step changes (and a live lesson
  // adds them as beats arrive). A label whose time has already come must show
  // up even if its element is created after the reveal.
  function watchForNewLabels() {
    var labelLayer = document.querySelector(".sd-callouts");
    if (labelObserver || !labelLayer) { return; }
    labelObserver = new MutationObserver(markRevealedLabels);
    labelObserver.observe(labelLayer, { childList: true, subtree: true });
  }

  window.__deskbuddyHideLabels = function () {
    labelRevealTimers.forEach(function (timer) { clearTimeout(timer); });
    labelRevealTimers = [];
    revealedLabelTargets = {};
    Array.prototype.forEach.call(document.querySelectorAll("[data-holo-shown]"), function (node) {
      node.removeAttribute("data-holo-shown");
    });
  };

  // `labels` is [{target, offsetSeconds}]: reveal the label for `target` that
  // many seconds from now (0 = at once). Replaces any earlier schedule.
  window.__deskbuddyRevealLabels = function (labels) {
    window.__deskbuddyHideLabels();
    watchForNewLabels();
    (labels || []).forEach(function (label) {
      var delayMilliseconds = Math.max(0, Number(label.offsetSeconds) || 0) * 1000;
      labelRevealTimers.push(setTimeout(function () {
        revealedLabelTargets[label.target] = true;
        markRevealedLabels();
      }, delayMilliseconds));
    });
  };

  // ---- Tweaks that need the built scene --------------------------------------

  // Called by the bridge script once window.__studio exists (before `ready`).
  window.__deskbuddyHolographicTweaks = function () {
    var canvas = document.getElementById("studio-canvas");
    var stage = canvas && canvas.__studioStage;
    if (!stage || !stage.scene || !stage.renderer) { return "engine-c"; }

    // Engine A re-assigns scene.background on every theme change.
    Object.defineProperty(stage.scene, "background", {
      configurable: true,
      get: function () { return null; },
      set: function () {}
    });
    stage.renderer.setClearColor(0x000000, 0);

    // Engine A anchors the model on a shadow-catching floor plus a contact ring
    // (`baseMount`). Over the real desktop they read as a dark smear, so they go.
    // Detached rather than hidden: the GTAO pass toggles `visible` while it runs.
    var baseMountObjects = [];
    stage.scene.traverse(function (object) {
      if (object.userData && object.userData.isBaseMount) { baseMountObjects.push(object); }
    });
    baseMountObjects.forEach(function (object) {
      if (object.parent) { object.parent.remove(object); }
    });
    if (stage.controls) {
      stage.controls.enablePan = true;   // right-drag pans
      // No zoom: the spec is rotate (left-drag) and move (handle or Option-drag). Scrolling over the transparent
      // panel belongs to the app underneath, and a zoom could push the object out of its frame.
      stage.controls.enableZoom = false;
      stage.controls.enableRotate = true; // drag orbits
    }
    return "engine-a";
  };
})();
