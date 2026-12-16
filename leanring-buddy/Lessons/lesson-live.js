// lesson-live.js
//
// Live lessons (L2): the runtime for a lesson the model writes as it goes.
// The model streams a small JavaScript program: say("...") lines (what the
// voice says) interleaved with scene code (helpers such as gear(), tube(),
// label()). The app forwards the text deltas to window.__live.feed(); this file
//   1. scans the stream into complete top-level statements (LessonScanner),
//   2. runs each one, in order, inside a sandbox (LessonSandbox), one
//      try/catch per statement: a failing statement is skipped and logged,
//   3. turns say() into a beat for the narrator (the app is told through the
//      bridge), and runs the statements that follow a say() when the narrator
//      reaches that beat (window.__studio.seekStep) or at once if it already did,
//   4. builds the scene from a parts library (LessonParts) that every topic
//      shares, so everything has the same locked look (palette roles, edge
//      lines, studio light), with housings cut open by default (three-bvh-csg).
//
// It exposes the same small surface as Visualize's director, so the app's
// bridge script, narrator and hologram script treat it like any other lesson:
//   window.__studio = { steps, currentStep, variant, pause(), seekStep(k) }
//   canvas#studio-canvas.__studioStage = { scene, camera, renderer, controls }
// and renders part labels with the director's DOM (.sd-callouts,
// .sd-callout-chip, #sd-callout-svg), so lesson-hologram.js styles and reveals
// them. The page never touches the network.
//
// The first three sections (scanner, sandbox, parts library) have no DOM and
// load in bun for the logic tests (tools/logic-tests/lessons-scene).

// ===========================================================================
// 1. Statement scanner
//
// Feed text in any chunking; get back each complete top-level statement as it
// closes. Understands strings, template literals (with nested ${}), comments,
// nested brackets, block statements (for/if/try/function ... closing brace,
// held back one token so an `else` is not cut off) and markdown fences.
// Regex literals are not understood; the author prompt says not to use them.
// ===========================================================================
(function (global) {
  "use strict";

  var CONTINUATIONS = { "if": ["else"], "try": ["catch", "finally"], "do": ["while"] };
  var BLOCK_START = /^(?:async\s+)?(?:function|class|for|while|if|switch|try|do)\b|^\{/;

  function create() {
    var statement = "";
    var stack = [];            // "(", "[", "{", "`" (template text), "${" (code inside a template)
    var mode = "code";         // code | single | double | line | block | fence
    var escaped = false;
    var dollarPending = false; // in template text, the last char was "$"
    var slashPending = false;  // in code, the last char was "/" (maybe a comment)
    var starPending = false;   // in a block comment, the last char was "*"
    var awaiting = false;      // a block statement just closed: waiting for the next token
    var lookahead = "";
    var fenceProbe = "";
    var output = [];

    function topOfStack() { return stack.length ? stack[stack.length - 1] : ""; }

    function emit() {
      var text = statement.trim();
      statement = ""; stack = []; mode = "code"; escaped = false; dollarPending = false; slashPending = false; starPending = false; awaiting = false;
      if (text && text !== ";") { output.push(text); }
    }

    function startsBlock() { return BLOCK_START.test(statement.replace(/^(\s|\/\/[^\n]*\n|\/\*[\s\S]*?\*\/)+/, "")); }

    function firstKeyword() {
      var match = /^(?:\s|\/\/[^\n]*\n|\/\*[\s\S]*?\*\/)*([A-Za-z]+)/.exec(statement);
      return match ? match[1] : "";
    }

    // Decide what a closed block statement does with the next token.
    function resolveLookahead(isFinal) {
      var allowed = CONTINUATIONS[firstKeyword()] || [];
      var couldStillMatch = false;
      for (var index = 0; index < allowed.length; index += 1) {
        var word = allowed[index];
        if (lookahead.length > word.length && lookahead.indexOf(word) === 0 && !/[\w$]/.test(lookahead.charAt(word.length))) {
          return "continue";
        }
        if (word.indexOf(lookahead) === 0 || (lookahead.indexOf(word) === 0 && lookahead.length === word.length)) { couldStillMatch = true; }
      }
      if (couldStillMatch && !isFinal) { return "wait"; }
      return "end";
    }

    function replay(text) { for (var index = 0; index < text.length; index += 1) { consume(text.charAt(index)); } }

    function consume(character) {
      if (awaiting) {
        if (lookahead === "" && /\s/.test(character)) { statement += character; return; }
        lookahead += character;
        var decision = resolveLookahead(false);
        if (decision === "wait") { return; }
        var pending = lookahead;
        lookahead = ""; awaiting = false;
        if (decision === "end") { emit(); }
        replay(pending);
        return;
      }

      if (mode === "fence") { if (character === "\n") { mode = "code"; } return; }
      if (mode === "line") { statement += character; if (character === "\n") { mode = "code"; } return; }
      if (mode === "block") {
        statement += character;
        if (starPending && character === "/") { mode = "code"; starPending = false; } else { starPending = character === "*"; }
        return;
      }
      if (mode === "single" || mode === "double") {
        statement += character;
        if (escaped) { escaped = false; }
        else if (character === "\\") { escaped = true; }
        else if ((mode === "single" && character === "'") || (mode === "double" && character === '"')) { mode = "code"; }
        return;
      }

      if (topOfStack() === "`") {
        statement += character;
        if (escaped) { escaped = false; dollarPending = false; return; }
        if (character === "\\") { escaped = true; return; }
        if (character === "`") { stack.pop(); dollarPending = false; return; }
        if (dollarPending && character === "{") { stack.push("${"); dollarPending = false; return; }
        dollarPending = character === "$";
        return;
      }

      // Code. A line that is only ``` (a markdown fence) is dropped.
      if (character === "`" && stack.length === 0 && statement.trim() === "") {
        fenceProbe += character;
        if (fenceProbe === "```") { fenceProbe = ""; statement = ""; mode = "fence"; }
        return;
      }
      if (fenceProbe) { var probed = fenceProbe; fenceProbe = ""; replayCode(probed); }

      consumeCode(character);
    }

    // The backticks of a probe that turned out not to be a fence: a template literal start.
    function replayCode(text) { for (var index = 0; index < text.length; index += 1) { consumeCode(text.charAt(index)); } }

    function consumeCode(character) {
      if (slashPending) {
        slashPending = false;
        if (character === "/") { statement += character; mode = "line"; return; }
        if (character === "*") { statement += character; mode = "block"; starPending = false; return; }
      }
      if (statement === "" && /\s/.test(character)) { return; }
      statement += character;
      if (character === "'") { mode = "single"; }
      else if (character === '"') { mode = "double"; }
      else if (character === "`") { stack.push("`"); }
      else if (character === "/") { slashPending = true; }
      else if (character === "(" || character === "[" || character === "{") { stack.push(character); }
      else if (character === ")" || character === "]") { if (stack.length && topOfStack() !== "${") { stack.pop(); } }
      else if (character === "}") {
        if (stack.length) { stack.pop(); }
        if (stack.length === 0 && startsBlock()) { awaiting = true; lookahead = ""; }
      }
      else if (character === ";" && stack.length === 0) { emit(); }
    }

    function push(chunk) {
      output = [];
      for (var index = 0; index < chunk.length; index += 1) { consume(chunk.charAt(index)); }
      return output;
    }

    function finish() {
      output = [];
      if (awaiting) { var pending = lookahead; lookahead = ""; awaiting = false; emit(); replay(pending); }
      if (fenceProbe) { var probe = fenceProbe; fenceProbe = ""; replayCode(probe); }
      if (mode !== "fence") { emit(); }
      return output;
    }

    return { push: push, finish: finish };
  }

  global.LessonScanner = { create: create };
})(typeof window !== "undefined" ? window : globalThis);

// ===========================================================================
// 2. Sandbox
//
// Model code runs strict, as the body of a function whose parameters are the
// helper API, the variables earlier statements declared, and an undefined for
// every dangerous global (network, DOM, storage, timers, the global object,
// Function, eval). Declarations are rewritten to assignments so variables
// persist between statements. The code-constructors that could rebuild
// Function (Function.prototype.constructor and the async/generator
// equivalents) are disarmed, and the global eval is removed. The network is
// also blocked by the web view's content rules, so this is defence in depth.
// ===========================================================================
(function (global) {
  "use strict";

  var NativeFunction = Function;

  var BLOCKED_GLOBALS = [
    "fetch", "XMLHttpRequest", "WebSocket", "EventSource", "Worker", "SharedWorker", "ServiceWorker", "BroadcastChannel", "MessageChannel",
    "document", "window", "self", "globalThis", "top", "parent", "frames", "opener", "location", "history", "navigator", "open", "close", "alert",
    "localStorage", "sessionStorage", "indexedDB", "caches", "webkit", "postMessage", "importScripts",
    "setTimeout", "setInterval", "setImmediate", "clearTimeout", "clearInterval", "requestAnimationFrame", "cancelAnimationFrame", "queueMicrotask",
    "Function", "Reflect", "Proxy", "WebAssembly", "Blob", "URL", "FileReader", "Image", "Audio", "Notification", "XMLSerializer", "DOMParser",
    "performance", "crypto", "require", "process", "Bun",
    "THREE", "LessonScanner", "LessonSandbox", "LessonParts", "__live", "__studio"
  ];
  var ENDLESS_LOOP = /\bwhile\s*\(\s*(?:true|1)\s*\)|\bfor\s*\(\s*;\s*;\s*\)/;
  var IDENTIFIER = /^[A-Za-z_$][\w$]*$/;
  var disarmed = false;

  function disarmCodeConstructors() {
    if (disarmed) { return; }
    disarmed = true;
    var prototypes = [
      NativeFunction.prototype,
      Object.getPrototypeOf(async function () {}),
      Object.getPrototypeOf(function* () {}),
      Object.getPrototypeOf(async function* () {})
    ];
    prototypes.forEach(function (prototype) {
      try { Object.defineProperty(prototype, "constructor", { value: undefined, configurable: true, writable: true }); } catch (ignored) { /* keep going */ }
    });
    try { Object.defineProperty(global, "eval", { value: undefined, configurable: true, writable: true }); } catch (ignored) { /* keep going */ }
  }

  // Splits text at top-level occurrences of `separator`, ignoring brackets, strings and templates.
  function splitTopLevel(text, separator) {
    var pieces = [], depth = 0, current = "", quote = "", index = 0, templateDepth = [];
    for (; index < text.length; index += 1) {
      var character = text.charAt(index);
      if (quote) {
        current += character;
        if (character === "\\") { index += 1; current += text.charAt(index); }
        else if (character === quote) { quote = ""; }
        continue;
      }
      if (character === "'" || character === '"' || character === "`") { quote = character; current += character; continue; }
      if (character === "(" || character === "[" || character === "{") { depth += 1; }
      else if (character === ")" || character === "]" || character === "}") { depth -= 1; }
      if (character === separator && depth === 0) { pieces.push(current); current = ""; continue; }
      current += character;
    }
    pieces.push(current);
    return pieces;
  }

  function topLevelIndexOf(text, target) {
    var pieces = splitTopLevel(text, target);
    return pieces.length > 1 ? pieces[0].length : -1;
  }

  // Names bound by a declaration head: x, [a, b], { c, d: e, f = 1, ...g }.
  function namesInHead(head) {
    var trimmed = head.trim();
    if (IDENTIFIER.test(trimmed)) { return [trimmed]; }
    var open = trimmed.charAt(0);
    if (open !== "[" && open !== "{") { return []; }
    var names = [];
    splitTopLevel(trimmed.slice(1, -1), ",").forEach(function (element) {
      var part = element.trim().replace(/^\.\.\./, "");
      if (!part) { return; }
      if (open === "{" && topLevelIndexOf(part, ":") >= 0) { part = part.slice(topLevelIndexOf(part, ":") + 1).trim(); }
      var assignment = topLevelIndexOf(part, "=");
      if (assignment >= 0) { part = part.slice(0, assignment).trim(); }
      namesInHead(part).forEach(function (name) { names.push(name); });
    });
    return names;
  }

  function stripLeadingComments(code) { return code.replace(/^(\s|\/\/[^\n]*\n?|\/\*[\s\S]*?\*\/)+/, ""); }

  // Rewrites `const a = 1, [b] = x;` into `a = 1, [b] = x` (the names are parameters of the
  // statement's function) and reports every name the statement declares.
  function rewriteDeclaration(statement) {
    var code = stripLeadingComments(statement);
    var declaredNames = [];
    var functionMatch = /^(?:async\s+)?(?:function\*?|class)\s+([A-Za-z_$][\w$]*)/.exec(code);
    if (functionMatch) { return { code: code, declaredNames: [functionMatch[1]] }; }
    var keywordMatch = /^(?:const|let|var)\s+/.exec(code);
    if (!keywordMatch) { return { code: code, declaredNames: declaredNames }; }
    var body = code.slice(keywordMatch[0].length).replace(/;\s*$/, "");
    var rewritten = splitTopLevel(body, ",").map(function (declarator) {
      var assignment = topLevelIndexOf(declarator, "=");
      var head = assignment >= 0 ? declarator.slice(0, assignment) : declarator;
      namesInHead(head).forEach(function (name) { declaredNames.push(name); });
      if (assignment < 0) { return head.trim() + " = undefined"; }
      return head.trim().charAt(0) === "{" ? "(" + declarator.trim() + ")" : declarator.trim();
    });
    return { code: rewritten.join(", ") + ";", declaredNames: declaredNames };
  }

  function create(options) {
    disarmCodeConstructors();
    var api = options && options.api ? options.api : {};
    var variables = {};
    var variableNames = [];

    function run(statement) {
      try {
        if (ENDLESS_LOOP.test(statement)) { throw new Error("endless loops are not allowed"); }
        var rewritten = rewriteDeclaration(statement);
        rewritten.declaredNames.forEach(function (name) { if (!Object.prototype.hasOwnProperty.call(variables, name)) { variables[name] = Object.prototype.hasOwnProperty.call(api, name) ? api[name] : undefined; variableNames.push(name); } });
        var parameterNames = [], parameterValues = [], seen = {};
        function addParameter(name, value) {
          if (seen[name] || name === "eval" || name === "arguments" || !IDENTIFIER.test(name)) { return; }
          seen[name] = true; parameterNames.push(name); parameterValues.push(value);
        }
        variableNames.forEach(function (name) { addParameter(name, variables[name]); });
        Object.keys(api).forEach(function (name) { addParameter(name, api[name]); });
        BLOCKED_GLOBALS.forEach(function (name) { addParameter(name, undefined); });
        var writeBack = variableNames.filter(function (name) { return seen[name]; });
        var body = '"use strict";\n' + rewritten.code + "\n;return [" + writeBack.join(", ") + "];";
        var compiled = new NativeFunction(parameterNames.join(","), body);
        var finalValues = compiled.apply(undefined, parameterValues);
        writeBack.forEach(function (name, index) { variables[name] = finalValues[index]; });
        return { ok: true };
      } catch (error) {
        return { ok: false, error: String(error && error.message ? error.message : error) };
      }
    }

    return { run: run, variable: function (name) { return variables[name]; } };
  }

  global.LessonSandbox = { create: create, blockedGlobals: BLOCKED_GLOBALS };
})(typeof window !== "undefined" ? window : globalThis);

// ===========================================================================
// 3. Parts library
//
// Parametric, procedurally built parts (gear, bladeRing, piston ...), plus
// primitives (box, lathe, extrude, tube, sweep, surface). Each part is a
// THREE.Group with sensible defaults, clamped params, NAMED ANCHORS (nodes
// inside the group that labels attach to: part.anchor("hub")), and materials
// from one locked palette of ROLES ported from Visualize Engine A: matte clay
// tones, satin metal, and a few accents, with thin edge lines. The model picks
// roles, never colours.
//
// Everything is modelled around the local Y axis, centred on the origin, in
// scene units where a default part is 1 to 3 units across. Axial kinds take an
// `axis` param (x|y|z) that turns that axis. No DOM here: it loads in bun.
// ===========================================================================
(function (global) {
  "use strict";
  var THREE = global.THREE;
  if (!THREE) { return; }

  var TAU = Math.PI * 2;
  var HALF_PI = Math.PI / 2;
  var COORDINATE_LIMIT = 20;
  var MAXIMUM_PARTS = 140;
  var MAXIMUM_TOTAL_TRIANGLES = 600000;

  // ---- Locked palette (Visualize Engine A: clay tones + accents) -----------------

  // R8: every role is a MeshPhysicalMaterial (clearcoat for a wet or painted skin, sheen for soft tissue). `patch` asks
  // for a shader patch (micro normal detail and a red terminator tint); it is not a material option.
  var TISSUE_PATCH = { micro: 16, strength: 3.2, terminator: [0.78, 0.16, 0.1], terminatorStrength: 0.26 };
  // Muscle and organ skin: the same, with the bump stretched along a diagonal so it reads as fibres, not gravel.
  var FIBRE_PATCH = { micro: 16, strength: 3.2, terminator: [0.78, 0.16, 0.1], terminatorStrength: 0.26, fibre: 1 };
  var ROLES = {
    shell: { color: 0xf1f0ea, roughness: 0.74, metalness: 0.06, clearcoat: 0.12, clearcoatRoughness: 0.5 },
    body: { color: 0xd6d4cc, roughness: 0.74, metalness: 0.06, clearcoat: 0.1, clearcoatRoughness: 0.5 },
    metal: { color: 0xa5a49d, roughness: 0.38, metalness: 0.55, clearcoat: 0.15, clearcoatRoughness: 0.4 },
    dark: { color: 0x4b4e54, roughness: 0.5, metalness: 0.25, clearcoat: 0.3, clearcoatRoughness: 0.25 },
    hot: { color: 0xe05a1e, roughness: 0.52, metalness: 0.08, emissive: 0xe05a1e, emissiveIntensity: 0.22, clearcoat: 0.2, clearcoatRoughness: 0.3 },
    cold: { color: 0x2563eb, roughness: 0.5, metalness: 0.08, emissive: 0x2563eb, emissiveIntensity: 0.12, clearcoat: 0.2, clearcoatRoughness: 0.3 },
    fluid: { color: 0x0d9488, roughness: 0.4, metalness: 0.05, emissive: 0x0d9488, emissiveIntensity: 0.12, clearcoat: 0.2, clearcoatRoughness: 0.3 },
    accent: { color: 0xd69624, roughness: 0.4, metalness: 0.45, clearcoat: 0.5, clearcoatRoughness: 0.2 },
    organic: { color: 0xc9655c, roughness: 0.42, metalness: 0.0, clearcoat: 0.6, clearcoatRoughness: 0.25, sheen: 0.7, sheenColor: 0xffb0a0, sheenRoughness: 0.45, patch: FIBRE_PATCH },
    glass: { color: 0xdce8ff, roughness: 0.08, metalness: 0.0, opacity: 0.22, transparent: true, depthWrite: false },
    cut: { color: 0xc4c2b8, roughness: 0.74, metalness: 0.05 },
    // Vessels: arterial red and venous blue, wet (clearcoat) and with no emissive. tissue is the darker flesh colour of a cut organ's cap.
    artery: { color: 0xc8323a, roughness: 0.35, metalness: 0.0, clearcoat: 0.7, clearcoatRoughness: 0.2, patch: { micro: 9, strength: 1.6, terminator: [0.6, 0.1, 0.1], terminatorStrength: 0.08 } },
    vein: { color: 0x3b5aa8, roughness: 0.35, metalness: 0.0, clearcoat: 0.7, clearcoatRoughness: 0.2, patch: { micro: 9, strength: 1.6, terminator: [0.1, 0.12, 0.4], terminatorStrength: 0.08 } },
    tissue: { color: 0x9a403a, roughness: 0.6, metalness: 0.02, clearcoat: 0.15, clearcoatRoughness: 0.4, sheen: 0.2, sheenColor: 0xffb0a0, sheenRoughness: 0.6, patch: TISSUE_PATCH },
    // Internal presets used by the anatomy recipes (not offered to the model).
    muscle: { color: 0x9e3a35, roughness: 0.5, metalness: 0.0, clearcoat: 0.35, clearcoatRoughness: 0.35, sheen: 0.3, sheenColor: 0xff9a8a, sheenRoughness: 0.5, patch: { micro: 20, strength: 4, terminator: [0.7, 0.12, 0.08], terminatorStrength: 0.12 } },
    bone: { color: 0xe8e0cc, roughness: 0.7, metalness: 0.0, sheen: 0.2, sheenColor: 0xffffff, sheenRoughness: 0.6, patch: { micro: 30, strength: 2.5, terminator: [0.3, 0.25, 0.15], terminatorStrength: 0.05 } },
    cartilage: { color: 0xdfe6ea, roughness: 0.3, metalness: 0.0, clearcoat: 1.0, clearcoatRoughness: 0.1 },
    fat: { color: 0xe6d29a, roughness: 0.45, metalness: 0.0, clearcoat: 0.4, clearcoatRoughness: 0.3, patch: { micro: 8, strength: 3, terminator: [0.6, 0.4, 0.05], terminatorStrength: 0.08 } }
  };
  var ROLE_NAMES = Object.keys(ROLES);
  var EDGE_COLOR = 0x2d3036;
  var EDGE_OPACITY = 0.22;
  var EDGE_CREASE_DEGREES = 28; // only real creases get a line, not the facets of a smooth curve

  // Micro surface detail without textures or UVs: a value-noise height in object space perturbs the normal per pixel
  // (screen-space derivatives), and a thin red band along the light terminator suggests light passing through flesh.
  // The cardiac cycle as a vertex displacement (identity while the contraction uniform is 0): the ventricles squeeze toward their
  // axis and twist a little, the atria shrink toward their middle. Heart coordinates; no other part ever sets the uniform.
  var HEART_DISPLACEMENT_GLSL = [
    "{",
    "  float ventricularWeight = smoothstep(0.4, 0.05, transformed.y);",
    "  vec3 axisPoint = vec3(0.3, -0.4, 0.0);",
    "  vec3 fromAxis = transformed - axisPoint;",
    "  float twist = uHeartContraction.y * 0.1 * clamp((0.1 - transformed.y) / 1.2, -0.3, 1.0) * ventricularWeight;",
    "  fromAxis.xz = mat2(cos(twist), sin(twist), -sin(twist), cos(twist)) * fromAxis.xz;",
    "  fromAxis *= vec3(1.0 - 0.06 * uHeartContraction.y * ventricularWeight, 1.0 - 0.05 * uHeartContraction.y * ventricularWeight, 1.0 - 0.06 * uHeartContraction.y * ventricularWeight);",
    "  vec3 atrialCentre = vec3(0.0, 0.6, -0.1);",
    "  vec3 fromAtria = transformed - atrialCentre;",
    "  transformed = mix(axisPoint + fromAxis, atrialCentre + fromAtria * (1.0 - 0.1 * uHeartContraction.x), 1.0 - ventricularWeight);",
    "}"
  ].join("\n");

  function patchTissueShader(material, patch) {
    material.onBeforeCompile = function (shader) {
      shader.uniforms.uMicroFrequency = { value: patch.micro };
      shader.uniforms.uMicroStrength = { value: patch.strength * 0.003 };
      shader.uniforms.uFibre = { value: patch.fibre || 0 };
      shader.uniforms.uCutStyle = { value: material.userData.cutStyle === "sponge" ? 2 : 1 };
      shader.uniforms.uCutPlaneZ = { value: typeof material.userData.cutPlaneZ === "number" ? material.userData.cutPlaneZ : 1e9 };
      // The heart's own contraction (atria, ventricles), 0 for everything else: with 0 the displacement below is the identity.
      shader.uniforms.uHeartContraction = material.userData.heartContraction || { value: new THREE.Vector2(0, 0) };
      shader.uniforms.uTerminatorColor = { value: new THREE.Color(patch.terminator[0], patch.terminator[1], patch.terminator[2]) };
      shader.uniforms.uTerminatorStrength = { value: patch.terminatorStrength };
      shader.vertexShader = shader.vertexShader
        .replace("#include <common>", "#include <common>\nvarying vec3 vObjectPosition; varying vec3 vObjectAxisX; varying vec3 vObjectAxisY; varying vec3 vObjectAxisZ; uniform vec2 uHeartContraction;")
        .replace("#include <begin_vertex>", "#include <begin_vertex>\n" + HEART_DISPLACEMENT_GLSL + "\nvObjectPosition = position;\nvObjectAxisX = mat3(modelViewMatrix) * vec3(1.0, 0.0, 0.0); vObjectAxisY = mat3(modelViewMatrix) * vec3(0.0, 1.0, 0.0); vObjectAxisZ = mat3(modelViewMatrix) * vec3(0.0, 0.0, 1.0);");
      shader.fragmentShader = shader.fragmentShader
        .replace("#include <common>", [
          "#include <common>",
          "varying vec3 vObjectPosition; varying vec3 vObjectAxisX; varying vec3 vObjectAxisY; varying vec3 vObjectAxisZ; uniform float uMicroFrequency; uniform float uMicroStrength; uniform float uFibre; uniform float uCutPlaneZ; uniform float uCutStyle; uniform vec3 uTerminatorColor; uniform float uTerminatorStrength;",
          "float hashThree(vec3 p) { p = fract(p * 0.1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }",
          "float valueNoiseThree(vec3 p) {",
          "  vec3 cell = floor(p), local = fract(p); local = local * local * (3.0 - 2.0 * local);",
          "  float a = mix(mix(hashThree(cell), hashThree(cell + vec3(1,0,0)), local.x), mix(hashThree(cell + vec3(0,1,0)), hashThree(cell + vec3(1,1,0)), local.x), local.y);",
          "  float b = mix(mix(hashThree(cell + vec3(0,0,1)), hashThree(cell + vec3(1,0,1)), local.x), mix(hashThree(cell + vec3(0,1,1)), hashThree(cell + vec3(1,1,1)), local.x), local.y);",
          "  return mix(a, b, local.z);",
          "}",
          "float microBumpHeight(vec3 p) { vec3 q = p * uMicroFrequency; if (uFibre > 0.5) { q = vec3(q.x * 0.62 - q.y * 0.78, (q.x * 0.78 + q.y * 0.62) * 0.26, q.z); } return valueNoiseThree(q) * 0.6 + valueNoiseThree(q * 2.3) * 0.4; }"
        ].join("\n"))
        .replace("#include <color_fragment>", [
          "#include <color_fragment>",
          "{",
          "  // The flat cut face of a sectioned organ: striated muscle (fine stripes along a fibre direction, broken up by grain).",
          "  float onCut = 1.0 - smoothstep(0.0012, 0.004, abs(vObjectPosition.z - uCutPlaneZ));",
          "  float fibreCoordinate = vObjectPosition.x * 0.62 - vObjectPosition.y * 0.78;",
          "  float stripes = 0.5 + 0.5 * sin(fibreCoordinate * 150.0 + 4.0 * valueNoiseThree(vec3(vObjectPosition.xy * 9.0, 1.7)));",
          "  float grain = valueNoiseThree(vec3(vObjectPosition.xy * 60.0, 3.1));",
          "  // sponge (lung parenchyma): a pale pink cut face pitted with small airspaces of varied size, instead of muscle stripes",
          "  float airspaceCells = valueNoiseThree(vec3(vObjectPosition.xy * 34.0, 5.3)) * 0.65 + valueNoiseThree(vec3(vObjectPosition.xy * 75.0, 9.1)) * 0.35;",
          "  float airspace = smoothstep(0.58, 0.66, airspaceCells);",
          "  vec3 spongeColor = vec3(0.8, 0.46, 0.44) * (1.0 - 0.34 * airspace) * (0.9 + 0.2 * grain);",
          "  diffuseColor.rgb = mix(diffuseColor.rgb, mix(diffuseColor.rgb * (0.78 + 0.3 * stripes + 0.12 * grain), spongeColor, step(1.5, uCutStyle)), onCut);",
          "}"
        ].join("\n"))
        .replace("#include <normal_fragment_maps>", [
          "#include <normal_fragment_maps>",
          "{",
          "  // The bump is the analytic gradient of the noise (forward differences), turned into view space with the object axes:",
          "  // smooth at any zoom, unlike screen-space derivatives of the noise, which block up when the view is magnified.",
          "  float epsilon = 0.2 / uMicroFrequency;",
          "  float heightHere = microBumpHeight(vObjectPosition);",
          "  vec3 objectGradient = vec3(microBumpHeight(vObjectPosition + vec3(epsilon, 0.0, 0.0)) - heightHere, microBumpHeight(vObjectPosition + vec3(0.0, epsilon, 0.0)) - heightHere, microBumpHeight(vObjectPosition + vec3(0.0, 0.0, epsilon)) - heightHere) / epsilon;",
          "  vec3 viewGradient = (objectGradient.x * normalize(vObjectAxisX) + objectGradient.y * normalize(vObjectAxisY) + objectGradient.z * normalize(vObjectAxisZ));",
          "  // Fade out when the noise cells get smaller than a pixel (zoomed far out), where a bump can only shimmer.",
          "  vec3 cellsPerPixel = fwidth(vObjectPosition) * uMicroFrequency;",
          "  float fade = 1.0 - smoothstep(0.25, 0.7, max(cellsPerPixel.x, max(cellsPerPixel.y, cellsPerPixel.z)));",
          "  normal = normalize(normal - uMicroStrength * fade * (viewGradient - dot(viewGradient, normal) * normal));",
          "}"
        ].join("\n"))
        .replace("#include <opaque_fragment>", [
          "{",
          "  float lightFacing = dot(normal, normalize(directionalLights[0].direction));",
          "  float terminatorBand = smoothstep(-0.25, 0.15, lightFacing) * (1.0 - smoothstep(0.15, 0.6, lightFacing));",
          "  outgoingLight += uTerminatorColor * terminatorBand * uTerminatorStrength * diffuseColor.rgb;",
          "}",
          "#include <opaque_fragment>"
        ].join("\n"));
    };
    material.customProgramCacheKey = function () { return "tissue-patch-v6"; };
  }

  function makeMaterial(role) {
    var spec = ROLES[role] || ROLES.metal;
    var options = {};
    Object.keys(spec).forEach(function (key) { if (key !== "patch") { options[key] = spec[key]; } });
    options.polygonOffset = true; options.polygonOffsetFactor = 1; options.polygonOffsetUnits = 1;
    // Vertex colours are always on: a mesh without a colour attribute reads white (three's default), and the baked
    // occlusion and the organ colour variation need no second shader program.
    options.vertexColors = true;
    var material = new THREE.MeshPhysicalMaterial(options);
    // A mesh with no colour attribute (not baked yet, or a cut that was just rebuilt) must read white, not black.
    material.defaultAttributeValues = { color: [1, 1, 1] };
    material.userData.role = ROLES[role] ? role : "metal";
    if (spec.patch) { patchTissueShader(material, spec.patch); }
    return material;
  }

  function isPaletteMaterial(material) {
    var list = Array.isArray(material) ? material : [material];
    return list.every(function (entry) { return entry && entry.userData && ROLES[entry.userData.role] !== undefined; });
  }

  // ---- Param specs -----------------------------------------------------------------

  function number(defaultValue, min, max) { return { type: "number", default: defaultValue, min: min, max: max }; }
  function integer(defaultValue, min, max) { return { type: "int", default: defaultValue, min: min, max: max }; }
  function flag(defaultValue) { return { type: "bool", default: defaultValue }; }
  function choice(defaultValue, values) { return { type: "enum", default: defaultValue, values: values }; }
  function points(defaultPoints, min, max) { return { type: "points", default: defaultPoints, min: min, max: max }; }

  function clampNumber(value, min, max) { return Math.min(max, Math.max(min, value)); }

  function cleanPoint(candidate) {
    if (!Array.isArray(candidate) || candidate.length < 3) { return null; }
    var cleaned = [];
    for (var index = 0; index < 3; index += 1) {
      if (typeof candidate[index] !== "number" || !isFinite(candidate[index])) { return null; }
      cleaned.push(clampNumber(candidate[index], -COORDINATE_LIMIT, COORDINATE_LIMIT));
    }
    return cleaned;
  }

  var kinds = {};

  function clampParams(kind, raw) {
    var spec = kinds[kind];
    var source = raw && typeof raw === "object" ? raw : {};
    var clamped = {};
    Object.keys(spec.params).forEach(function (name) {
      var parameter = spec.params[name];
      var value = source[name];
      if (parameter.type === "number") {
        clamped[name] = typeof value === "number" && isFinite(value) ? clampNumber(value, parameter.min, parameter.max) : parameter.default;
      } else if (parameter.type === "int") {
        clamped[name] = typeof value === "number" && isFinite(value) ? Math.round(clampNumber(value, parameter.min, parameter.max)) : parameter.default;
      } else if (parameter.type === "bool") {
        clamped[name] = typeof value === "boolean" ? value : parameter.default;
      } else if (parameter.type === "enum") {
        clamped[name] = parameter.values.indexOf(value) >= 0 ? value : parameter.default;
      } else if (parameter.type === "points") {
        var cleaned = [];
        if (Array.isArray(value)) { value.forEach(function (candidate) { var point = cleanPoint(candidate); if (point) { cleaned.push(point); } }); }
        cleaned = cleaned.slice(0, parameter.max);
        clamped[name] = cleaned.length >= parameter.min ? cleaned : parameter.default.map(function (point) { return point.slice(); });
      }
    });
    return clamped;
  }

  // ---- Geometry helpers --------------------------------------------------------------

  function place(object, x, y, z) { object.position.set(x, y, z); return object; }

  function cylinderMesh(radiusTop, radiusBottom, height, material, segments) {
    return new THREE.Mesh(new THREE.CylinderGeometry(radiusTop, radiusBottom, height, segments || 48), material);
  }
  function boxMesh(width, height, depth, material) { return new THREE.Mesh(new THREE.BoxGeometry(width, height, depth), material); }
  function sphereMesh(radius, material, widthSegments, heightSegments) {
    return new THREE.Mesh(new THREE.SphereGeometry(radius, widthSegments || 40, heightSegments || 28), material);
  }
  function latheMesh(profile, material, segments) {
    material.side = THREE.DoubleSide;
    return new THREE.Mesh(new THREE.LatheGeometry(profile.map(function (pair) { return new THREE.Vector2(pair[0], pair[1]); }), Math.max(segments || 64, 48)), material);
  }
  // A ring with a hole, as a closed lathe profile.
  function ringProfile(innerRadius, outerRadius, halfHeight) {
    return [[innerRadius, -halfHeight], [outerRadius, -halfHeight], [outerRadius, halfHeight], [innerRadius, halfHeight], [innerRadius, -halfHeight]];
  }
  // Quarter-ellipse points from (radius, baseY) to the pole (0, baseY + direction * domeHeight).
  function domeProfile(radius, baseY, domeHeight, direction, steps) {
    var result = [];
    for (var step = 0; step <= steps; step += 1) {
      var angle = (step / steps) * HALF_PI;
      result.push([radius * Math.cos(angle), baseY + direction * domeHeight * Math.sin(angle)]);
    }
    return result;
  }
  // Closed wall profile (a shell with thickness) for a vessel of the given outer profile.
  function shellProfile(outer, inner) { return outer.concat(inner.slice().reverse()).concat([outer[0]]); }

  // ---- Paths: cleaned polylines, rounded corners, sampling ---------------------------

  function vectorsFrom(rawPoints) {
    var vectors = [];
    rawPoints.forEach(function (point) {
      var vector = new THREE.Vector3(point[0], point[1], point[2]);
      if (!vectors.length || vector.distanceTo(vectors[vectors.length - 1]) > 1e-3) { vectors.push(vector); }
    });
    if (vectors.length < 2) {
      var start = vectors[0] || new THREE.Vector3();
      vectors = [start, start.clone().add(new THREE.Vector3(1, 0, 0))];
    }
    return vectors;
  }

  function roundedPath(vectors, cornerRadius) {
    var path = new THREE.CurvePath();
    var previousEnd = vectors[0].clone();
    for (var index = 1; index < vectors.length - 1; index += 1) {
      var incoming = new THREE.Vector3().subVectors(vectors[index], vectors[index - 1]);
      var outgoing = new THREE.Vector3().subVectors(vectors[index + 1], vectors[index]);
      var radius = Math.min(cornerRadius, incoming.length() / 2, outgoing.length() / 2);
      var entry = vectors[index].clone().addScaledVector(incoming.normalize(), -radius);
      var exit = vectors[index].clone().addScaledVector(outgoing.normalize(), radius);
      if (entry.distanceTo(previousEnd) > 1e-4) { path.add(new THREE.LineCurve3(previousEnd, entry)); }
      if (entry.distanceTo(exit) > 1e-4) { path.add(new THREE.QuadraticBezierCurve3(entry, vectors[index].clone(), exit)); }
      previousEnd = exit;
    }
    var last = vectors[vectors.length - 1];
    if (previousEnd.distanceTo(last) > 1e-4) { path.add(new THREE.LineCurve3(previousEnd, last.clone())); }
    return path;
  }

  function tubeGeometry(path, radius, radialSegments) {
    var length = Math.max(path.getLength(), 0.05);
    var tubularSegments = Math.min(400, Math.max(12, Math.ceil(length * 20)));
    // At least 24 sides (15 degrees each): fewer would show as long crease lines along the pipe.
    return new THREE.TubeGeometry(path, tubularSegments, radius, Math.max(24, radialSegments || 24), false);
  }

  // A sampler over a polyline by arc length: returns a function (fraction) -> Vector3.
  function polylineSampler(vectors) {
    var cumulative = [0];
    for (var index = 1; index < vectors.length; index += 1) { cumulative.push(cumulative[index - 1] + vectors[index].distanceTo(vectors[index - 1])); }
    var total = cumulative[cumulative.length - 1] || 1;
    var scratch = new THREE.Vector3();
    var sampler = function (fraction, target) {
      var distance = ((fraction % 1) + 1) % 1 * total;
      var segment = 1;
      while (segment < cumulative.length - 1 && cumulative[segment] < distance) { segment += 1; }
      var segmentLength = cumulative[segment] - cumulative[segment - 1] || 1;
      var local = (distance - cumulative[segment - 1]) / segmentLength;
      return (target || scratch).lerpVectors(vectors[segment - 1], vectors[segment], local);
    };
    sampler.totalLength = total;
    return sampler;
  }

  // ---- Build context -----------------------------------------------------------------

  function createContext(kind, params, roleOverride) {
    var root = new THREE.Group();
    var body = new THREE.Group();
    var materialCache = {};
    var context = {
      kind: kind, params: params, root: root, body: body,
      anchors: {}, centrelines: {}, spinners: [], housing: [], updaters: [], role: roleOverride || null,
      mover: null, moverAmplitude: 0.2, oscillateAxis: "y", oscillateScale: false,
      m: function (role) { if (!materialCache[role]) { materialCache[role] = makeMaterial(role); } return materialCache[role]; },
      // The part's main material: the caller's role, else the kind's default.
      main: function (defaultRole) { return context.m(roleOverride && ROLES[roleOverride] && roleOverride !== "cut" ? roleOverride : defaultRole); },
      spinner: function (ratio) { var group = new THREE.Group(); body.add(group); context.spinners.push({ object: group, ratio: ratio === undefined ? 1 : ratio }); return group; },
      anchor: function (name, x, y, z, parent) { var node = new THREE.Object3D(); node.name = name; node.position.set(x, y, z); (parent || body).add(node); context.anchors[name] = node; return node; },
      // A named path through the part (body-local points) that flow(part, name) rides: a vessel's or a chamber's centreline.
      centreline: function (name, points, radius) { context.centrelines[name] = { points: points.map(function (point) { return new THREE.Vector3(point[0], point[1], point[2]); }), radius: radius }; },
      housed: function (mesh) { context.housing.push(mesh); return mesh; },
      // A housing wall built open toward the camera (no boolean afterwards): see openShell.
      openShell: function (profile, material, segments) {
        context.opened = true;
        return new THREE.Mesh(openShell(profile, { openDeg: OPEN_SECTOR_DEGREES, facing: context.facingAngle, segments: segments || 48 }), material);
      }
    };
    context.opened = false;
    context.facingAngle = FACING_ANGLE_BY_AXIS[params && params.axis] !== undefined ? FACING_ANGLE_BY_AXIS[params.axis] : FACING_ANGLE_BY_AXIS.y;
    return context;
  }

  function define(name, definition) {
    var params = definition.params;
    if (definition.axis) { params.axis = choice(definition.axis, ["x", "y", "z"]); }
    kinds[name] = {
      params: params, anchors: definition.anchors, axis: definition.axis || null, build: definition.build,
      defaultMotion: definition.defaultMotion || null, container: !!definition.container, enclosure: !!definition.enclosure, seeThrough: !!definition.seeThrough
    };
  }

  function attachAnchorMethod(root) {
    root.anchor = function (name) { var node = root.userData.anchors[name]; return node || root; };
    return root;
  }

  // The triangles a mesh's contour lines are built from. A cut cap is a flat face cut out of a curved
  // shell, so its triangulation (with T-junctions along the rim) would show as stray lines: caps are left
  // out, and the rim still gets its line from the body faces around it.
  function edgeSourceGeometry(mesh) {
    var geometry = mesh.geometry;
    if (!Array.isArray(mesh.material) || !geometry.groups || !geometry.groups.length) { return geometry; }
    var capIndexes = [];
    mesh.material.forEach(function (material, index) { if (material.userData && material.userData.isCap) { capIndexes.push(index); } });
    if (!capIndexes.length) { return geometry; }
    var source = geometry.index ? geometry.index.array : null;
    var kept = [];
    geometry.groups.forEach(function (group) {
      if (capIndexes.indexOf(group.materialIndex) >= 0) { return; }
      for (var cursor = group.start; cursor < group.start + group.count; cursor += 1) { kept.push(source ? source[cursor] : cursor); }
    });
    var bodyOnly = new THREE.BufferGeometry();
    bodyOnly.setAttribute("position", geometry.attributes.position);
    bodyOnly.setIndex(kept);
    return bodyOnly;
  }

  // Thin contour lines on every opaque mesh, as Visualize does.
  function addEdges(mesh) {
    if (mesh.userData.edges) { mesh.remove(mesh.userData.edges); mesh.userData.edges.geometry.dispose(); mesh.userData.edges = null; }
    // A sculpt is one smooth blended surface: contour lines on it only trace the marching-cubes facets, and
    // finding them is the most expensive part of building it. Skip them before any EdgesGeometry work.
    if (mesh.userData.isSculptSurface) { return; }
    var materials = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
    if (materials.some(function (material) { return material.userData.role === "glass" || material.isShaderMaterial; })) { return; }
    var geometry = edgeSourceGeometry(mesh);
    var triangles = (geometry.index ? geometry.index.count : geometry.attributes.position.count) / 3;
    if (triangles > 30000) { return; }
    var lineMaterial = new THREE.LineBasicMaterial({ color: EDGE_COLOR, transparent: true, opacity: EDGE_OPACITY, depthWrite: false });
    lineMaterial.userData.baseOpacity = EDGE_OPACITY;
    var lines = new THREE.LineSegments(new THREE.EdgesGeometry(geometry, EDGE_CREASE_DEGREES), lineMaterial);
    lines.renderOrder = 2;
    lines.userData.isEdges = true;
    mesh.add(lines);
    mesh.userData.edges = lines;
  }

  function decorate(root) {
    var meshes = [];
    root.traverse(function (node) { if (node.isMesh) { meshes.push(node); } });
    meshes.forEach(addEdges);
  }

  function build(kind, rawParams, roleOverride) {
    var spec = kinds[kind];
    if (!spec) { return null; }
    var params = clampParams(kind, rawParams);
    var context = createContext(kind, params, roleOverride);
    spec.build(context, params);
    var axisGroup = new THREE.Group();
    if (params.axis === "x") { axisGroup.rotation.z = -HALF_PI; } else if (params.axis === "z") { axisGroup.rotation.x = HALF_PI; }
    axisGroup.add(context.body);
    context.root.add(axisGroup);
    var restPositions = {};
    if (context.mover) { restPositions.mover = context.mover.position.clone(); }
    context.root.userData = {
      kind: kind, radialSegments: context.radialSegments, anchors: context.anchors, centrelines: context.centrelines, cardiac: context.cardiac || null, valves: context.valves ? context.valves.reduce(function (byName, valve) { byName[valve.name] = valve; return byName; }, {}) : null, body: context.body, spinners: context.spinners, mover: context.mover,
      moverAmplitude: context.moverAmplitude, oscillateAxis: context.oscillateAxis, oscillateScale: context.oscillateScale,
      updaters: context.updaters, housingMeshes: context.housing.length ? context.housing : null, restPositions: restPositions,
      container: spec.container, enclosure: spec.enclosure, seeThrough: context.seeThrough !== undefined ? context.seeThrough : spec.seeThrough, glass: !!context.glass, defaultMotion: spec.defaultMotion
    };
    if (context.opened) {
      var facingDirection = new THREE.Vector3(Math.sin(context.facingAngle), 0, Math.cos(context.facingAngle)).applyQuaternion(axisGroup.quaternion);
      context.root.userData.facing = [facingDirection.x, facingDirection.y, facingDirection.z];
      context.root.userData.isCutAway = true; context.root.userData.cutMethod = "open";
    }
    addCenterAnchor(context.root, context.body, context.anchors);
    decorate(context.root);
    return attachAnchorMethod(context.root);
  }

  // Every part has a "center" anchor at the middle of its bounding box (a kind may define its own, as chamber does),
  // so a part can always be placed by its middle, which keeps it inside the housing it is put in.
  function addCenterAnchor(root, body, anchors) {
    if (anchors.center) { return; }
    root.updateMatrixWorld(true);
    var middle = new THREE.Box3().setFromObject(root).getCenter(new THREE.Vector3());
    var node = new THREE.Object3D();
    node.name = "center";
    node.position.copy(body.worldToLocal(middle));
    body.add(node);
    anchors.center = node;
  }

  // ---- Primitives (the model's own shapes) ----------------------------------------------

  function wrapMesh(mesh, shapeName, role, container) {
    var root = new THREE.Group();
    root.add(mesh);
    root.userData = {
      kind: "primitive:" + shapeName, anchors: {}, body: root, spinners: [], mover: null, moverAmplitude: 0.2, oscillateAxis: "y", oscillateScale: false,
      updaters: [], housingMeshes: null, restPositions: {}, container: container !== false, seeThrough: role === "glass", glass: role === "glass", defaultMotion: null, mesh: mesh
    };
    addEdges(mesh);
    addCenterAnchor(root, root, root.userData.anchors);
    return attachAnchorMethod(root);
  }

  function positive(value, fallback, limit) { return typeof value === "number" && isFinite(value) && value > 0 ? Math.min(value, limit || COORDINATE_LIMIT) : fallback; }

  function ensureUV(geometry) {
    if (!geometry.attributes.uv) { geometry.setAttribute("uv", new THREE.Float32BufferAttribute(new Float32Array(geometry.attributes.position.count * 2), 2)); }
    if (!geometry.attributes.normal) { geometry.computeVertexNormals(); }
    return geometry;
  }

  function primitive(shape, size, role) {
    var material = makeMaterial(ROLES[role] ? role : (shape === "tube" ? "metal" : "body"));
    var dims = Array.isArray(size) ? size : [];
    var geometry;
    if (shape === "box") { geometry = new THREE.BoxGeometry(positive(dims[0], 1), positive(dims[1], 1), positive(dims[2], 1)); }
    else if (shape === "cylinder") { geometry = new THREE.CylinderGeometry(positive(dims[0], 0.5), positive(dims[0], 0.5), positive(dims[1], 1), 40); }
    else if (shape === "cone") { geometry = new THREE.ConeGeometry(positive(dims[0], 0.5), positive(dims[1], 1), 40); }
    else if (shape === "sphere") { geometry = new THREE.SphereGeometry(positive(dims[0], 0.5), 48, 32); }
    else if (shape === "torus") { geometry = new THREE.TorusGeometry(positive(dims[0], 1), positive(dims[1], 0.2), 20, 56); }
    else { return null; }
    return wrapMesh(new THREE.Mesh(geometry, material), shape, role);
  }

  function latheShape(profile, role, segments) {
    var cleaned = (Array.isArray(profile) ? profile : []).filter(function (pair) { return Array.isArray(pair) && isFinite(pair[0]) && isFinite(pair[1]); }).slice(0, 80)
      .map(function (pair) { return [clampNumber(Math.abs(pair[0]), 0, COORDINATE_LIMIT), clampNumber(pair[1], -COORDINATE_LIMIT, COORDINATE_LIMIT)]; });
    if (cleaned.length < 2) { cleaned = [[0.5, -0.5], [0.5, 0.5]]; }
    var mesh = latheMesh(cleaned, makeMaterial(ROLES[role] ? role : "body"), Math.round(clampNumber(segments || 48, 8, 96)));
    return wrapMesh(mesh, "lathe", role);
  }

  // A polygon [[x,y]...] extruded `depth` along z, optional bevel and holes: [[[x,y]...], ...].
  function extrudeShape(outline, depth, options, role) {
    var settings = options || {};
    function toVectors(list) { return (Array.isArray(list) ? list : []).filter(function (pair) { return Array.isArray(pair) && isFinite(pair[0]) && isFinite(pair[1]); }).slice(0, 200).map(function (pair) { return new THREE.Vector2(clampNumber(pair[0], -COORDINATE_LIMIT, COORDINATE_LIMIT), clampNumber(pair[1], -COORDINATE_LIMIT, COORDINATE_LIMIT)); }); }
    var vectors = toVectors(outline);
    if (vectors.length < 3) { vectors = [new THREE.Vector2(-0.5, -0.5), new THREE.Vector2(0.5, -0.5), new THREE.Vector2(0, 0.5)]; }
    var shape = new THREE.Shape(vectors);
    (Array.isArray(settings.holes) ? settings.holes : []).slice(0, 12).forEach(function (hole) {
      var holeVectors = toVectors(hole);
      if (holeVectors.length >= 3) { shape.holes.push(new THREE.Path(holeVectors)); }
    });
    var bevel = clampNumber(typeof settings.bevel === "number" && isFinite(settings.bevel) ? settings.bevel : 0, 0, 0.5);
    var extrudeDepth = positive(depth, 0.3);
    var geometry = new THREE.ExtrudeGeometry(shape, { depth: extrudeDepth, bevelEnabled: bevel > 0, bevelThickness: bevel, bevelSize: bevel, bevelSegments: 2, curveSegments: 12 });
    geometry.translate(0, 0, -extrudeDepth / 2);
    return wrapMesh(new THREE.Mesh(geometry, makeMaterial(ROLES[role] ? role : "body")), "extrude", role);
  }

  // Cheap repeated detail (bolts, fins, rivets): many transformed copies of one small geometry merged into ONE
  // geometry, so they cost a single draw call. Copies are translated only (so normals are copied as they are); the
  // bundled three build has no InstancedMesh or Matrix3.
  function mergeCopies(baseGeometry, matrices, material) {
    var source = baseGeometry.index ? baseGeometry : baseGeometry.toNonIndexed();
    var vertexCount = source.attributes.position.count, indexCount = source.index ? source.index.count : vertexCount;
    var positions = new Float32Array(vertexCount * matrices.length * 3), normals = new Float32Array(vertexCount * matrices.length * 3);
    var indices = new Uint32Array(indexCount * matrices.length);
    var point = new THREE.Vector3(), normal = new THREE.Vector3();
    matrices.forEach(function (matrix, copy) {
      for (var vertex = 0; vertex < vertexCount; vertex++) {
        point.fromBufferAttribute(source.attributes.position, vertex).applyMatrix4(matrix);
        var target = (copy * vertexCount + vertex) * 3;
        positions[target] = point.x; positions[target + 1] = point.y; positions[target + 2] = point.z;
        normal.set(source.attributes.normal.getX(vertex), source.attributes.normal.getY(vertex), source.attributes.normal.getZ(vertex)).transformDirection(matrix);
        normals[target] = normal.x; normals[target + 1] = normal.y; normals[target + 2] = normal.z;
      }
      for (var index = 0; index < indexCount; index++) { indices[copy * indexCount + index] = copy * vertexCount + (source.index ? source.index.getX(index) : index); }
    });
    var merged = new THREE.BufferGeometry();
    merged.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    merged.setAttribute("normal", new THREE.Float32BufferAttribute(normals, 3));
    merged.setAttribute("uv", new THREE.Float32BufferAttribute(new Float32Array(vertexCount * matrices.length * 2), 2));
    merged.setIndex(Array.from(indices));
    var mesh = new THREE.Mesh(merged, material);
    mesh.userData.copies = matrices.length;
    return mesh;
  }

  // ---- sculpt: one smooth mesh from blended primitives ---------------------------------
  // A list of spheres, ellipsoids, capsules and rounded boxes is combined with a smooth union (and smooth
  // subtraction for dents and cavities) into one signed distance field, then meshed with surface nets: a closed,
  // watertight mesh with normals taken from the field, so organs, food and bodies come out smooth instead of as
  // stacked blobs. The mesher is plain JavaScript (no library); cell size adapts to the shape's size and to its
  // thinnest feature, and the triangle count is capped.

  var SCULPT_MAX_PRIMITIVES = 160;
  // Cell size is chosen so the chord sag is far under a pixel (normals come from the field, not the facets): fewer cells
  // means a cheaper build and a much cheaper cutaway, which keeps every frame short.
  var SCULPT_MAX_SAMPLES = 24000;
  var SCULPT_MAX_TRIANGLES = 36000;
  // The dense build (R8): about 150k grid samples and up to 60k triangles per organ, built in short slices.
  var SCULPT_FULL_SAMPLES = 150000;
  var SCULPT_FULL_TRIANGLES = 60000;
  // One entry per sculpt: how long it took to build, the cell size and the triangles. Read by the preview and the tests.
  var sculptLog = [];

  function smoothMinimum(first, second, blend) {
    if (blend <= 1e-6) { return Math.min(first, second); }
    var mix = Math.max(blend - Math.abs(first - second), 0) / blend;
    return Math.min(first, second) - mix * mix * blend * 0.25;
  }

  function normalizeSculptPrimitive(raw, defaultBlend) {
    if (!raw || typeof raw !== "object") { return null; }
    var shape = raw.shape;
    var blend = typeof raw.blend === "number" && isFinite(raw.blend) ? clampNumber(raw.blend, 0, 6) : defaultBlend;
    var primitiveDefinition = { wall: typeof raw.wall === "number" && isFinite(raw.wall) && shape !== "box" ? clampNumber(raw.wall, 0.02, 2) : 0, shape: shape, blend: blend, subtract: raw.op === "subtract" || raw.subtract === true, name: typeof raw.name === "string" ? raw.name.slice(0, 24) : null, rotation: null };
    var at = cleanPoint(raw.at) || [0, 0, 0];
    if (shape === "sphere") {
      primitiveDefinition.center = at; primitiveDefinition.radius = positive(raw.radius, 0.5, 10);
      primitiveDefinition.reach = primitiveDefinition.radius; primitiveDefinition.thinnest = primitiveDefinition.radius;
    } else if (shape === "ellipsoid") {
      var radii = Array.isArray(raw.radii) ? raw.radii : [];
      primitiveDefinition.center = at; primitiveDefinition.radii = [positive(radii[0], 0.5, 10), positive(radii[1], 0.5, 10), positive(radii[2], 0.5, 10)];
      primitiveDefinition.reach = Math.max.apply(null, primitiveDefinition.radii); primitiveDefinition.thinnest = Math.min.apply(null, primitiveDefinition.radii);
    } else if (shape === "capsule") {
      var from = cleanPoint(raw.from), to = cleanPoint(raw.to);
      if (!from || !to) { return null; }
      primitiveDefinition.from = from; primitiveDefinition.to = to;
      primitiveDefinition.radius = positive(raw.radius, 0.3, 10); primitiveDefinition.radiusEnd = positive(raw.radius2, primitiveDefinition.radius, 10);
      primitiveDefinition.center = [(from[0] + to[0]) / 2, (from[1] + to[1]) / 2, (from[2] + to[2]) / 2];
      primitiveDefinition.reach = Math.hypot(to[0] - from[0], to[1] - from[1], to[2] - from[2]) / 2 + Math.max(primitiveDefinition.radius, primitiveDefinition.radiusEnd);
      primitiveDefinition.thinnest = Math.min(primitiveDefinition.radius, primitiveDefinition.radiusEnd);
    } else if (shape === "box") {
      var size = Array.isArray(raw.size) ? raw.size : [];
      primitiveDefinition.center = at; primitiveDefinition.half = [positive(size[0], 1, 20) / 2, positive(size[1], 1, 20) / 2, positive(size[2], 1, 20) / 2];
      var smallestHalf = Math.min.apply(null, primitiveDefinition.half);
      primitiveDefinition.round = clampNumber(typeof raw.round === "number" && isFinite(raw.round) ? raw.round : smallestHalf * 0.3, 0, smallestHalf);
      primitiveDefinition.reach = Math.hypot(primitiveDefinition.half[0], primitiveDefinition.half[1], primitiveDefinition.half[2]);
      primitiveDefinition.thinnest = smallestHalf;
    } else { return null; }
    if (Array.isArray(raw.rot) && shape !== "sphere" && shape !== "capsule") {
      var rotationMatrix = new THREE.Matrix4().makeRotationFromEuler(new THREE.Euler(Number(raw.rot[0]) || 0, Number(raw.rot[1]) || 0, Number(raw.rot[2]) || 0));
      primitiveDefinition.rotation = rotationMatrix.invert().elements; // world offset -> primitive space
    }
    return primitiveDefinition;
  }

  // Signed distance from (x, y, z) to one primitive: negative inside.
  function primitiveDistance(primitiveDefinition, x, y, z) {
    var shape = primitiveDefinition.shape;
    if (shape === "capsule") {
      var from = primitiveDefinition.from, to = primitiveDefinition.to;
      var ax = to[0] - from[0], ay = to[1] - from[1], az = to[2] - from[2];
      var px = x - from[0], py = y - from[1], pz = z - from[2];
      var lengthSquared = ax * ax + ay * ay + az * az;
      var along = lengthSquared > 1e-12 ? clampNumber((px * ax + py * ay + pz * az) / lengthSquared, 0, 1) : 0;
      var dx = px - ax * along, dy = py - ay * along, dz = pz - az * along;
      return Math.sqrt(dx * dx + dy * dy + dz * dz) - (primitiveDefinition.radius + (primitiveDefinition.radiusEnd - primitiveDefinition.radius) * along);
    }
    var offsetX = x - primitiveDefinition.center[0], offsetY = y - primitiveDefinition.center[1], offsetZ = z - primitiveDefinition.center[2];
    var inverse = primitiveDefinition.rotation;
    if (inverse) {
      var rotatedX = inverse[0] * offsetX + inverse[4] * offsetY + inverse[8] * offsetZ;
      var rotatedY = inverse[1] * offsetX + inverse[5] * offsetY + inverse[9] * offsetZ;
      var rotatedZ = inverse[2] * offsetX + inverse[6] * offsetY + inverse[10] * offsetZ;
      offsetX = rotatedX; offsetY = rotatedY; offsetZ = rotatedZ;
    }
    if (shape === "sphere") { return Math.sqrt(offsetX * offsetX + offsetY * offsetY + offsetZ * offsetZ) - primitiveDefinition.radius; }
    if (shape === "ellipsoid") {
      var radii = primitiveDefinition.radii;
      var scaledX = offsetX / radii[0], scaledY = offsetY / radii[1], scaledZ = offsetZ / radii[2];
      var firstLength = Math.sqrt(scaledX * scaledX + scaledY * scaledY + scaledZ * scaledZ);
      var secondX = scaledX / radii[0], secondY = scaledY / radii[1], secondZ = scaledZ / radii[2];
      var secondLength = Math.sqrt(secondX * secondX + secondY * secondY + secondZ * secondZ);
      return secondLength > 1e-9 ? firstLength * (firstLength - 1) / secondLength : -Math.min(radii[0], radii[1], radii[2]);
    }
    // rounded box
    var half = primitiveDefinition.half, round = primitiveDefinition.round;
    var qx = Math.abs(offsetX) - half[0] + round, qy = Math.abs(offsetY) - half[1] + round, qz = Math.abs(offsetZ) - half[2] + round;
    var outside = Math.sqrt(Math.pow(Math.max(qx, 0), 2) + Math.pow(Math.max(qy, 0), 2) + Math.pow(Math.max(qz, 0), 2));
    return outside + Math.min(Math.max(qx, qy, qz), 0) - round;
  }

  function createSculptField(primitives) {
    var additive = primitives.filter(function (item) { return !item.subtract; });
    var cutters = primitives.filter(function (item) { return item.subtract; });
    // A primitive whose bounding sphere is farther than (current distance + its blend) cannot change a smooth union,
    // so its exact (costlier) distance is not computed there.
    function boundsDistance(item, x, y, z) { return Math.sqrt(Math.pow(x - item.center[0], 2) + Math.pow(y - item.center[1], 2) + Math.pow(z - item.center[2], 2)) - item.reach; }
    return function field(x, y, z) {
      var distance = Infinity;
      for (var index = 0; index < additive.length; index++) {
        var item = additive[index];
        if (index > 0 && boundsDistance(item, x, y, z) > distance + item.blend) { continue; }
        var next = primitiveDistance(item, x, y, z);
        // wall: a hollow shell of that thickness just inside the surface (outside surface unchanged).
        if (item.wall) { next = Math.abs(next + item.wall / 2) - item.wall / 2; }
        distance = index === 0 ? next : smoothMinimum(distance, next, item.blend);
      }
      for (var cutIndex = 0; cutIndex < cutters.length; cutIndex++) {
        var cutter = cutters[cutIndex];
        if (boundsDistance(cutter, x, y, z) > -distance + cutter.blend) { continue; }
        distance = -smoothMinimum(-distance, primitiveDistance(cutter, x, y, z), cutter.blend);
      }
      return distance;
    };
  }

  // ---- Value noise, for lumpy organs and for colour variation (deterministic, no textures) ----------------------------
  function hashUnit(ix, iy, iz) {
    var hash = (Math.imul(ix, 374761393) + Math.imul(iy, 668265263) + Math.imul(iz, 1442695041)) | 0;
    hash = Math.imul(hash ^ (hash >>> 13), 1274126177);
    return ((hash ^ (hash >>> 16)) >>> 0) / 4294967296;
  }
  function valueNoise3(x, y, z) {
    var cellX = Math.floor(x), cellY = Math.floor(y), cellZ = Math.floor(z);
    var localX = x - cellX, localY = y - cellY, localZ = z - cellZ;
    localX = localX * localX * (3 - 2 * localX); localY = localY * localY * (3 - 2 * localY); localZ = localZ * localZ * (3 - 2 * localZ);
    function lerp(from, to, amount) { return from + (to - from) * amount; }
    var lowerFace = lerp(lerp(hashUnit(cellX, cellY, cellZ), hashUnit(cellX + 1, cellY, cellZ), localX), lerp(hashUnit(cellX, cellY + 1, cellZ), hashUnit(cellX + 1, cellY + 1, cellZ), localX), localY);
    var upperFace = lerp(lerp(hashUnit(cellX, cellY, cellZ + 1), hashUnit(cellX + 1, cellY, cellZ + 1), localX), lerp(hashUnit(cellX, cellY + 1, cellZ + 1), hashUnit(cellX + 1, cellY + 1, cellZ + 1), localX), localY);
    return lerp(lowerFace, upperFace, localZ);
  }
  // Several octaves of value noise, in -1..1.
  function fractalNoise3(x, y, z, octaves) {
    var sum = 0, amplitude = 1, total = 0, frequency = 1;
    for (var octave = 0; octave < octaves; octave += 1) {
      sum += amplitude * (valueNoise3(x * frequency + octave * 17.1, y * frequency + octave * 5.3, z * frequency - octave * 9.7) - 0.5) * 2;
      total += amplitude; amplitude *= 0.5; frequency *= 2.03;
    }
    return sum / total;
  }

  // Surface nets as a generator: one vertex per grid cell the surface passes through (the mean of its edge crossings),
  // one quad per grid edge that crosses it. Every `yield` is a safe place to pause (the page builds an organ a few
  // milliseconds per frame). A coarse pass first finds the blocks that are far from the surface; their samples are
  // interpolated instead of evaluated, which is most of the grid. Returns positions and triangle indices in world units.
  function* surfaceNetsSteps(field, origin, cellSize, cellsX, cellsY, cellsZ, noiseReach) {
    var samplesX = cellsX + 1, samplesY = cellsY + 1, samplesZ = cellsZ + 1;
    var values = new Float32Array(samplesX * samplesY * samplesZ);
    function sampleIndex(i, j, k) { return i + samplesX * (j + samplesY * k); }
    var coarseX = (samplesX >> 1) + 2, coarseY = (samplesY >> 1) + 2, coarseZ = (samplesZ >> 1) + 2;
    var coarse = new Float32Array(coarseX * coarseY * coarseZ);
    function coarseIndex(i, j, k) { return i + coarseX * (j + coarseY * k); }
    for (var coarseK = 0; coarseK < coarseZ; coarseK++) {
      for (var coarseJ = 0; coarseJ < coarseY; coarseJ++) { for (var coarseI = 0; coarseI < coarseX; coarseI++) {
        coarse[coarseIndex(coarseI, coarseJ, coarseK)] = field(origin[0] + coarseI * 2 * cellSize, origin[1] + coarseJ * 2 * cellSize, origin[2] + coarseK * 2 * cellSize);
      } }
      yield;
    }
    // A block (2 cells wide) whose eight corners are all farther from the surface than this holds no surface.
    var safeDistance = 2.7 * cellSize + 2 * noiseReach;
    for (var k = 0; k < samplesZ; k++) {
      var blockK = k >> 1, weightK = (k & 1) * 0.5;
      for (var j = 0; j < samplesY; j++) {
        var blockJ = j >> 1, weightJ = (j & 1) * 0.5;
        for (var i = 0; i < samplesX; i++) {
          var blockI = i >> 1, weightI = (i & 1) * 0.5;
          var near = false, interpolated = 0;
          for (var corner = 0; corner < 8; corner++) {
            var cornerValue = coarse[coarseIndex(blockI + (corner & 1), blockJ + ((corner >> 1) & 1), blockK + ((corner >> 2) & 1))];
            if (Math.abs(cornerValue) <= safeDistance) { near = true; break; }
            var weight = ((corner & 1) ? weightI : 1 - weightI) * (((corner >> 1) & 1) ? weightJ : 1 - weightJ) * (((corner >> 2) & 1) ? weightK : 1 - weightK);
            interpolated += cornerValue * weight;
          }
          values[sampleIndex(i, j, k)] = near ? field(origin[0] + i * cellSize, origin[1] + j * cellSize, origin[2] + k * cellSize) : interpolated;
        }
      }
      yield;
    }
    var cellVertex = new Int32Array(cellsX * cellsY * cellsZ).fill(-1);
    function cellIndex(i, j, k) { return i + cellsX * (j + cellsY * k); }
    var positions = [];
    var cornerValues = new Float32Array(8);
    var edgePairs = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]];
    for (var cellZ = 0; cellZ < cellsZ; cellZ++) {
      for (var cellY = 0; cellY < cellsY; cellY++) { for (var cellX = 0; cellX < cellsX; cellX++) {
        var mask = 0;
        for (var cornerIndex = 0; cornerIndex < 8; cornerIndex++) {
          var value = values[sampleIndex(cellX + (cornerIndex & 1), cellY + ((cornerIndex >> 1) & 1), cellZ + ((cornerIndex >> 2) & 1))];
          cornerValues[cornerIndex] = value;
          if (value < 0) { mask |= 1 << cornerIndex; }
        }
        if (mask === 0 || mask === 255) { continue; }
        var sumX = 0, sumY = 0, sumZ = 0, crossings = 0;
        for (var edge = 0; edge < 12; edge++) {
          var cornerA = edgePairs[edge][0], cornerB = edgePairs[edge][1];
          if (((mask >> cornerA) & 1) === ((mask >> cornerB) & 1)) { continue; }
          var valueA = cornerValues[cornerA], valueB = cornerValues[cornerB];
          var crossing = valueA / (valueA - valueB);
          sumX += (cornerA & 1) + ((cornerB & 1) - (cornerA & 1)) * crossing;
          sumY += ((cornerA >> 1) & 1) + (((cornerB >> 1) & 1) - ((cornerA >> 1) & 1)) * crossing;
          sumZ += ((cornerA >> 2) & 1) + (((cornerB >> 2) & 1) - ((cornerA >> 2) & 1)) * crossing;
          crossings += 1;
        }
        cellVertex[cellIndex(cellX, cellY, cellZ)] = positions.length / 3;
        positions.push(origin[0] + (cellX + sumX / crossings) * cellSize, origin[1] + (cellY + sumY / crossings) * cellSize, origin[2] + (cellZ + sumZ / crossings) * cellSize);
      } }
      if ((cellZ & 3) === 3) { yield; }
    }
    var indices = [];
    function addQuad(cellA, cellB, cellC, cellD, startInside) {
      var a = cellVertex[cellA], b = cellVertex[cellB], c = cellVertex[cellC], d = cellVertex[cellD];
      if (a < 0 || b < 0 || c < 0 || d < 0) { return; }
      if (startInside) { indices.push(a, b, c, a, c, d); } else { indices.push(a, d, c, a, c, b); }
    }
    for (var gridZ = 0; gridZ < samplesZ; gridZ++) {
      for (var gridY = 0; gridY < samplesY; gridY++) { for (var gridX = 0; gridX < samplesX; gridX++) {
        var here = values[sampleIndex(gridX, gridY, gridZ)] < 0;
        if (gridX < cellsX && gridY > 0 && gridY < cellsY && gridZ > 0 && gridZ < cellsZ && here !== (values[sampleIndex(gridX + 1, gridY, gridZ)] < 0)) {
          addQuad(cellIndex(gridX, gridY - 1, gridZ - 1), cellIndex(gridX, gridY, gridZ - 1), cellIndex(gridX, gridY, gridZ), cellIndex(gridX, gridY - 1, gridZ), here);
        }
        if (gridY < cellsY && gridX > 0 && gridX < cellsX && gridZ > 0 && gridZ < cellsZ && here !== (values[sampleIndex(gridX, gridY + 1, gridZ)] < 0)) {
          addQuad(cellIndex(gridX - 1, gridY, gridZ - 1), cellIndex(gridX - 1, gridY, gridZ), cellIndex(gridX, gridY, gridZ), cellIndex(gridX, gridY, gridZ - 1), here);
        }
        if (gridZ < cellsZ && gridX > 0 && gridX < cellsX && gridY > 0 && gridY < cellsY && here !== (values[sampleIndex(gridX, gridY, gridZ + 1)] < 0)) {
          addQuad(cellIndex(gridX - 1, gridY - 1, gridZ), cellIndex(gridX, gridY - 1, gridZ), cellIndex(gridX, gridY, gridZ), cellIndex(gridX - 1, gridY, gridZ), here);
        }
      } }
      if ((gridZ & 7) === 7) { yield; }
    }
    return { positions: positions, indices: indices };
  }

  // Cut a closed triangle mesh with the plane z = cutZ, keeping z <= cutZ, exactly: triangles are split on the plane (so the
  // rim is a crisp line, not a staircase of cells), and a flat cap closes the cut. The cap is triangulated from the loops
  // the cut leaves in the skin, so it meets the skin with no gap. Returns new arrays plus where the cap's vertices start.
  function clipMeshAtPlaneZ(positionArray, normalArray, indexArray, cutZ, occlusionArray) {
    var positions = Array.prototype.slice.call(positionArray), normals = Array.prototype.slice.call(normalArray), occlusion = Array.prototype.slice.call(occlusionArray), indices = [];
    var edgeVertex = new Map(), segments = [];
    function crossingVertex(inside, outside) {
      var key = inside < outside ? inside + "_" + outside : outside + "_" + inside;
      var existing = edgeVertex.get(key);
      if (existing !== undefined) { return existing; }
      var zInside = positions[inside * 3 + 2], zOutside = positions[outside * 3 + 2];
      var amount = (cutZ - zInside) / (zOutside - zInside);
      var created = positions.length / 3;
      positions.push(positions[inside * 3] + (positions[outside * 3] - positions[inside * 3]) * amount, positions[inside * 3 + 1] + (positions[outside * 3 + 1] - positions[inside * 3 + 1]) * amount, cutZ);
      var normalX = normals[inside * 3] + (normals[outside * 3] - normals[inside * 3]) * amount, normalY = normals[inside * 3 + 1] + (normals[outside * 3 + 1] - normals[inside * 3 + 1]) * amount, normalZ = normals[inside * 3 + 2] + (normals[outside * 3 + 2] - normals[inside * 3 + 2]) * amount;
      var normalLength = Math.sqrt(normalX * normalX + normalY * normalY + normalZ * normalZ) || 1;
      normals.push(normalX / normalLength, normalY / normalLength, normalZ / normalLength);
      occlusion.push(occlusion[inside] + (occlusion[outside] - occlusion[inside]) * amount);
      edgeVertex.set(key, created);
      return created;
    }
    for (var triangle = 0; triangle < indexArray.length; triangle += 3) {
      var corners = [indexArray[triangle], indexArray[triangle + 1], indexArray[triangle + 2]];
      var insideFlags = corners.map(function (vertex) { return positions[vertex * 3 + 2] <= cutZ; });
      var insideCount = (insideFlags[0] ? 1 : 0) + (insideFlags[1] ? 1 : 0) + (insideFlags[2] ? 1 : 0);
      if (insideCount === 3) { indices.push(corners[0], corners[1], corners[2]); continue; }
      if (insideCount === 0) { continue; }
      // Rotate so the lone vertex (the one on its own side of the plane) comes first, keeping the winding.
      var lone = insideCount === 1 ? insideFlags.indexOf(true) : insideFlags.indexOf(false);
      var first = corners[lone], second = corners[(lone + 1) % 3], third = corners[(lone + 2) % 3];
      if (insideCount === 1) {
        var crossingSecond = crossingVertex(first, second), crossingThird = crossingVertex(first, third);
        indices.push(first, crossingSecond, crossingThird);
        segments.push([crossingSecond, crossingThird]);
      } else {
        var crossingFirstSecond = crossingVertex(second, first), crossingFirstThird = crossingVertex(third, first);
        indices.push(second, third, crossingFirstThird, second, crossingFirstThird, crossingFirstSecond);
        segments.push([crossingFirstThird, crossingFirstSecond]);
      }
    }
    // Chain the cut segments into closed loops.
    var nextFrom = new Map();
    segments.forEach(function (segment) { if (!nextFrom.has(segment[0])) { nextFrom.set(segment[0], []); } nextFrom.get(segment[0]).push(segment[1]); });
    var loops = [];
    nextFrom.forEach(function (_, startVertex) {
      while (nextFrom.get(startVertex) && nextFrom.get(startVertex).length) {
        var loop = [startVertex], current = nextFrom.get(startVertex).pop();
        var guard = 0;
        while (current !== startVertex && guard++ < 100000) {
          loop.push(current);
          var options = nextFrom.get(current);
          if (!options || !options.length) { loop = null; break; }
          current = options.pop();
        }
        if (loop && loop.length >= 3) { loops.push(loop); }
      }
    });
    // Which loops are holes: those inside an odd number of other loops.
    function pointInLoop(x, y, loop) {
      var inside = false;
      for (var index = 0, previous = loop.length - 1; index < loop.length; previous = index++) {
        var ax = positions[loop[index] * 3], ay = positions[loop[index] * 3 + 1], bx = positions[loop[previous] * 3], by = positions[loop[previous] * 3 + 1];
        if ((ay > y) !== (by > y) && x < (bx - ax) * (y - ay) / (by - ay) + ax) { inside = !inside; }
      }
      return inside;
    }
    var depths = loops.map(function (loop, loopIndex) {
      var count = 0;
      loops.forEach(function (other, otherIndex) { if (otherIndex !== loopIndex && pointInLoop(positions[loop[0] * 3], positions[loop[0] * 3 + 1], other)) { count += 1; } });
      return count;
    });
    var capVertexStart = positions.length / 3;
    loops.forEach(function (loop, loopIndex) {
      if (depths[loopIndex] % 2 === 1) { return; }
      // Holes of this outer loop: loops one level deeper that sit inside it.
      var holes = loops.filter(function (other, otherIndex) { return depths[otherIndex] === depths[loopIndex] + 1 && pointInLoop(positions[other[0] * 3], positions[other[0] * 3 + 1], loop); });
      var contourPoints = loop.map(function (vertex) { return new THREE.Vector2(positions[vertex * 3], positions[vertex * 3 + 1]); });
      var holePoints = holes.map(function (hole) { return hole.map(function (vertex) { return new THREE.Vector2(positions[vertex * 3], positions[vertex * 3 + 1]); }); });
      var faces = THREE.ShapeUtils.triangulateShape(contourPoints, holePoints);
      var every = contourPoints.concat.apply(contourPoints, holePoints);
      var base = positions.length / 3;
      every.forEach(function (point) { positions.push(point.x, point.y, cutZ); normals.push(0, 0, 1); occlusion.push(1); });
      faces.forEach(function (face) {
        var a = every[face[0]], b = every[face[1]], c = every[face[2]];
        var facingUp = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) > 0;
        if (facingUp) { indices.push(base + face[0], base + face[1], base + face[2]); } else { indices.push(base + face[0], base + face[2], base + face[1]); }
      });
    });
    // Drop the vertices the cut left unused (everything above the plane), keeping the cap's vertices last.
    var remap = new Int32Array(positions.length / 3).fill(-1), keptPositions = [], keptNormals = [], keptOcclusion = [], keptCapStart = -1;
    var compactedIndices = indices.map(function (vertex) {
      if (remap[vertex] < 0) {
        remap[vertex] = keptPositions.length / 3;
        keptPositions.push(positions[vertex * 3], positions[vertex * 3 + 1], positions[vertex * 3 + 2]);
        keptNormals.push(normals[vertex * 3], normals[vertex * 3 + 1], normals[vertex * 3 + 2]);
        keptOcclusion.push(occlusion[vertex]);
      }
      return remap[vertex];
    });
    // Cap vertices were appended after capVertexStart; give them their own tail so colour passes can find them.
    var skinCount = 0;
    for (var originalVertex = 0; originalVertex < capVertexStart; originalVertex += 1) { if (remap[originalVertex] >= 0) { skinCount += 1; } }
    keptCapStart = skinCount;
    return { positions: new Float32Array(keptPositions), normals: new Float32Array(keptNormals), indices: compactedIndices, capVertexStart: keptCapStart, occlusion: new Float32Array(keptOcclusion) };
  }

  // Everything that depends only on the shapes and the options: the field (with wall and noise), the grid and the
  // slice plane. `quality` "draft" is the cheap first build (the budget the library parts always used); "full" is the
  // dense mesh the page swaps in a few milliseconds per frame.
  function prepareSculpt(rawPrimitives, options, quality) {
    var settings = options || {};
    var isFull = quality === "full";
    var defaultBlend = typeof settings.blend === "number" && isFinite(settings.blend) ? clampNumber(settings.blend, 0, 6) : 0.3;
    var primitives = (Array.isArray(rawPrimitives) ? rawPrimitives : []).slice(0, SCULPT_MAX_PRIMITIVES).map(function (raw) { return normalizeSculptPrimitive(raw, defaultBlend); }).filter(Boolean);
    var additive = primitives.filter(function (item) { return !item.subtract; });
    if (!additive.length) { primitives = [normalizeSculptPrimitive({ shape: "sphere", radius: 0.5 }, defaultBlend)]; additive = primitives; }
    var minimum = [Infinity, Infinity, Infinity], maximum = [-Infinity, -Infinity, -Infinity], largestBlend = 0, thinnest = Infinity;
    additive.forEach(function (item) {
      var reach = item.shape === "capsule" ? Math.max(item.radius, item.radiusEnd) : item.reach;
      var corners = item.shape === "capsule" ? [item.from, item.to] : [item.center];
      corners.forEach(function (point) { for (var axis = 0; axis < 3; axis++) { minimum[axis] = Math.min(minimum[axis], point[axis] - reach); maximum[axis] = Math.max(maximum[axis], point[axis] + reach); } });
      largestBlend = Math.max(largestBlend, item.blend);
      thinnest = Math.min(thinnest, item.wall ? Math.max(item.wall, item.thinnest * 0.15) : item.thinnest);
    });
    var noise = settings.noise && typeof settings.noise === "object" ? { amp: clampNumber(Number(settings.noise.amp) || 0, 0, 0.3), freq: clampNumber(Number(settings.noise.freq) || 2.5, 0.3, 12), octaves: clampNumber(Math.round(Number(settings.noise.octaves) || 3), 1, 4) } : null;
    if (noise && noise.amp <= 0) { noise = null; }
    var noiseReach = noise ? noise.amp : 0;
    var padding = largestBlend * 0.3 + 0.02 + noiseReach * 1.2;
    var longest = Math.max(maximum[0] - minimum[0], maximum[1] - minimum[1], maximum[2] - minimum[2]) + 2 * padding;
    var volumeEstimate = Math.max((maximum[0] - minimum[0] + 2 * padding) * (maximum[1] - minimum[1] + 2 * padding) * (maximum[2] - minimum[2] + 2 * padding), 1e-6);
    var detail = clampNumber(typeof settings.detail === "number" && isFinite(settings.detail) ? settings.detail : 1, 0.4, 2.5);
    var sampleBudget = isFull ? SCULPT_FULL_SAMPLES : SCULPT_MAX_SAMPLES;
    // Fine enough for the thinnest primitive and for a smooth outline, never more samples than the budget allows.
    var wantedCell = typeof settings.cellSize === "number" && isFinite(settings.cellSize) && settings.cellSize > 0 ? settings.cellSize : Math.min(thinnest / 2.5, longest / (isFull ? 72 : 30));
    var cellSize = Math.max(wantedCell, Math.cbrt(volumeEstimate / (sampleBudget * detail * detail * detail)), 0.004) / detail;
    // slice: take the front part of the form away with a flat cut so what is inside shows (the organ equivalent of an open housing).
    var slice = typeof settings.slice === "number" && isFinite(settings.slice) ? clampNumber(settings.slice, 0, 0.9) : 0;
    // cutAtZ: an absolute cut plane (so two organs can be cut on the same plane); slice: a fraction of this organ's own depth.
    var cutPlaneZ = typeof settings.cutAtZ === "number" && isFinite(settings.cutAtZ) ? settings.cutAtZ : (slice > 0.03 ? maximum[2] - slice * (maximum[2] - minimum[2]) : null);
    var baseField = createSculptField(primitives);
    var field = noise ? function (x, y, z) { return baseField(x, y, z) + noise.amp * fractalNoise3(x * noise.freq, y * noise.freq, z * noise.freq, noise.octaves); } : baseField;
    return { primitives: primitives, field: field, minimum: minimum, maximum: maximum, padding: padding, cellSize: cellSize, cutPlaneZ: cutPlaneZ, noiseReach: noiseReach,
      sampleBudget: sampleBudget, triangleBudget: isFull ? SCULPT_FULL_TRIANGLES : SCULPT_MAX_TRIANGLES };
  }

  // The geometry of a sculpt as a generator (see surfaceNetsSteps): { geometry, anchors, cellSize, triangles, cutPlaneZ, capVertexStart }.
  function* sculptBuildSteps(prepared) {
    var field = prepared.field, minimum = prepared.minimum, maximum = prepared.maximum, padding = prepared.padding, cellSize = prepared.cellSize;
    // Coarsen until the grid fits the sample budget and the mesh fits the triangle cap; always ends with a mesh.
    var mesh = null, attempts = 0;
    while (!mesh || (mesh.indices.length / 3 > prepared.triangleBudget && attempts < 40)) {
      attempts += 1;
      var origin = [minimum[0] - padding - cellSize, minimum[1] - padding - cellSize, minimum[2] - padding - cellSize];
      var cells = [0, 1, 2].map(function (axis) { return Math.ceil((maximum[axis] - minimum[axis] + 2 * padding + 2 * cellSize) / cellSize) + 1; });
      if (cells[0] * cells[1] * cells[2] > prepared.sampleBudget * 1.6 && attempts < 40) { cellSize *= 1.15; mesh = null; continue; }
      mesh = yield* surfaceNetsSteps(field, origin, cellSize, cells[0], cells[1], cells[2], prepared.noiseReach);
      if (mesh.indices.length / 3 > prepared.triangleBudget) { cellSize *= Math.sqrt(mesh.indices.length / 3 / prepared.triangleBudget) * 1.05; }
    }
    var vertexCount = mesh.positions.length / 3;
    // The per-vertex passes below evaluate the whole field several times a vertex: yield by elapsed time, not by count.
    var lastYieldAt = performance.now();
    var positionArray = new Float32Array(mesh.positions);
    var normalArray = new Float32Array(positionArray.length);
    var step = cellSize * 0.5;
    for (var vertex = 0; vertex < vertexCount; vertex++) {
      var x = positionArray[vertex * 3], y = positionArray[vertex * 3 + 1], z = positionArray[vertex * 3 + 2];
      // Forward differences give the smooth normal; the same gradient pulls the vertex onto the true surface.
      var surfaceDistance = field(x, y, z);
      var gradientX = field(x + step, y, z) - surfaceDistance, gradientY = field(x, y + step, z) - surfaceDistance, gradientZ = field(x, y, z + step) - surfaceDistance;
      var gradientLength = Math.sqrt(gradientX * gradientX + gradientY * gradientY + gradientZ * gradientZ) || 1;
      var pull = clampNumber(surfaceDistance, -cellSize * 0.5, cellSize * 0.5);
      positionArray[vertex * 3] = x - gradientX / gradientLength * pull; positionArray[vertex * 3 + 1] = y - gradientY / gradientLength * pull; positionArray[vertex * 3 + 2] = z - gradientZ / gradientLength * pull;
      normalArray[vertex * 3] = gradientX / gradientLength; normalArray[vertex * 3 + 1] = gradientY / gradientLength; normalArray[vertex * 3 + 2] = gradientZ / gradientLength;
      if ((vertex & 31) === 31 && performance.now() - lastYieldAt > 1.5) { yield; lastYieldAt = performance.now(); }
    }
    // Contact darkening from the field itself: how much nearer the solid is than a free surface would be, at five steps
    // along the normal (near steps weigh most). 1 = open, lower = tucked into a crease or a cavity.
    var occlusionArray = new Float32Array(vertexCount);
    var tapDistances = [0.05, 0.1, 0.18, 0.28, 0.4], tapWeights = [1, 0.8, 0.6, 0.4, 0.25], tapWeightSum = 3.05;
    for (var occlusionVertex = 0; occlusionVertex < vertexCount; occlusionVertex++) {
      var px = positionArray[occlusionVertex * 3], py = positionArray[occlusionVertex * 3 + 1], pz = positionArray[occlusionVertex * 3 + 2];
      var nx = normalArray[occlusionVertex * 3], ny = normalArray[occlusionVertex * 3 + 1], nz = normalArray[occlusionVertex * 3 + 2];
      var tucked = 0;
      for (var tap = 0; tap < 5; tap++) {
        var tapDistance = tapDistances[tap];
        tucked += tapWeights[tap] * clampNumber((tapDistance - field(px + nx * tapDistance, py + ny * tapDistance, pz + nz * tapDistance)) / tapDistance, 0, 1);
      }
      occlusionArray[occlusionVertex] = 1 - clampNumber(tucked / tapWeightSum * 1.6, 0, 1);
      if ((occlusionVertex & 31) === 31 && performance.now() - lastYieldAt > 1.5) { yield; lastYieldAt = performance.now(); }
    }
    var finalPositions = positionArray, finalNormals = normalArray, finalIndices = mesh.indices, capVertexStart = vertexCount, finalOcclusion = occlusionArray;
    if (prepared.cutPlaneZ !== null) {
      var clipped = clipMeshAtPlaneZ(positionArray, normalArray, mesh.indices, prepared.cutPlaneZ, occlusionArray);
      finalPositions = clipped.positions; finalNormals = clipped.normals; finalIndices = clipped.indices; capVertexStart = clipped.capVertexStart; finalOcclusion = clipped.occlusion;
      yield;
    }
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(finalPositions, 3));
    geometry.setAttribute("normal", new THREE.Float32BufferAttribute(finalNormals, 3));
    geometry.setAttribute("uv", new THREE.Float32BufferAttribute(new Float32Array(finalPositions.length / 3 * 2), 2));
    geometry.setIndex(finalIndices);
    geometry.computeBoundingBox();
    var anchors = {};
    prepared.primitives.forEach(function (item) { if (item.name) { anchors[item.name] = item.center.slice(); } });
    var bounds = geometry.boundingBox;
    var middleX = (bounds.min.x + bounds.max.x) / 2, middleZ = (bounds.min.z + bounds.max.z) / 2;
    if (!anchors.top) { anchors.top = [middleX, bounds.max.y, middleZ]; }
    if (!anchors.bottom) { anchors.bottom = [middleX, bounds.min.y, middleZ]; }
    return { geometry: geometry, anchors: anchors, cellSize: cellSize, triangles: finalIndices.length / 3, cutPlaneZ: prepared.cutPlaneZ, capVertexStart: capVertexStart, occlusion: finalOcclusion };
  }

  // The geometry of a sculpt, built to the end at once: { geometry, anchors: {name: [x,y,z]}, cellSize, triangles, ... }. Used by
  // sculptShape (the draft) and by library parts (the chamber's hollow shell). options.quality "full" asks for the dense build.
  function sculptGeometry(rawPrimitives, options) {
    var steps = sculptBuildSteps(prepareSculpt(rawPrimitives, options, options && options.quality));
    var step = steps.next();
    while (!step.done) { step = steps.next(); }
    return step.value;
  }

  // For the tests: the same build, timing the stretch between pauses (what one frame would pay).
  function sculptBuildSlices(rawPrimitives, options, sliceMilliseconds) {
    var steps = sculptBuildSteps(prepareSculpt(rawPrimitives, options, options && options.quality));
    var sliceStartedAt = performance.now(), step = steps.next();
    while (!step.done) { sliceMilliseconds.push(performance.now() - sliceStartedAt); sliceStartedAt = performance.now(); step = steps.next(); }
    sliceMilliseconds.push(performance.now() - sliceStartedAt);
    return step.value;
  }

  // Dense rebuilds waiting to replace a sculpt's first (draft) mesh. The page runs a few milliseconds of them per frame.
  var sculptRefinements = [];
  function pendingSculptRefinements() { return sculptRefinements.length; }
  function isInScene(node) { var top = node; while (top.parent) { top = top.parent; } return !!top.isScene; }
  function runSculptRefinements(budgetMilliseconds) {
    var deadline = performance.now() + budgetMilliseconds;
    while (sculptRefinements.length && performance.now() < deadline) {
      var job = sculptRefinements[0];
      // A part that was removed (or never added to a scene) needs no dense mesh.
      if (!isInScene(job.mesh)) { sculptRefinements.shift(); continue; }
      if (!job.steps) { job.steps = sculptBuildSteps(prepareSculpt(job.rawPrimitives, job.options, "full")); job.spentMilliseconds = 0; }
      var sliceStartedAt = performance.now(), step;
      do { step = job.steps.next(); } while (!step.done && performance.now() < deadline);
      job.spentMilliseconds += performance.now() - sliceStartedAt;
      if (step.done) {
        sculptRefinements.shift();
        var built = step.value;
        job.mesh.geometry.dispose();
        job.mesh.geometry = built.geometry;
        finishSculptMesh(job.mesh, built, job.role, job.options);
        sculptLog.push({ ms: Math.round(job.spentMilliseconds * 10) / 10, cellSize: built.cellSize, triangles: built.triangles, refined: true });
      }
    }
  }
  function finishSculptRefinements() { while (sculptRefinements.length) { runSculptRefinements(1e9); } }

  // Vertex colours of a sculpt. An organic one gets a soft lightness and hue drift (lumpy flesh is never one flat colour) and,
  // on the flat cap of a sliced organ, the darker cut-tissue colour. Every sculpt gets its baked occlusion; the flat and the
  // occluded colours are both kept for the LESSON_AO switch. The material colour multiplies these.
  function finishSculptMesh(mesh, built, role, options) {
    var isOrganic = !ROLES[role] || role === "organic";
    var skinColor = new THREE.Color(ROLES.organic.color), tissueColor = new THREE.Color(ROLES.tissue.color);
    var positions = built.geometry.attributes.position, count = positions.count;
    var flat = new Float32Array(count * 3), lit = new Float32Array(count * 3);
    for (var vertexIndex = 0; vertexIndex < count; vertexIndex += 1) {
      var red = 1, green = 1, blue = 1;
      if (isOrganic) {
        var x = positions.getX(vertexIndex), y = positions.getY(vertexIndex), z = positions.getZ(vertexIndex);
        var lightness = 1 + 0.06 * fractalNoise3(x * 0.9 + 3.1, y * 0.9 - 1.7, z * 0.9 + 8.3, 2);
        var hueRadians = 4 * Math.PI / 180 * fractalNoise3(x * 0.7 - 6.4, y * 0.7 + 2.2, z * 0.7 - 0.9, 2);
        var cosine = Math.cos(hueRadians), sine = Math.sin(hueRadians);
        var onCap = built.cutPlaneZ !== null && vertexIndex >= built.capVertexStart;
        var base = onCap ? tissueColor : skinColor;
        var baseRed = base.r * lightness, baseGreen = base.g * lightness, baseBlue = base.b * lightness;
        // Hue rotation about the grey axis (the standard colour matrix).
        var rotatedRed = (0.213 + cosine * 0.787 - sine * 0.213) * baseRed + (0.715 - cosine * 0.715 - sine * 0.715) * baseGreen + (0.072 - cosine * 0.072 + sine * 0.928) * baseBlue;
        var rotatedGreen = (0.213 - cosine * 0.213 + sine * 0.143) * baseRed + (0.715 + cosine * 0.285 + sine * 0.140) * baseGreen + (0.072 - cosine * 0.072 - sine * 0.283) * baseBlue;
        var rotatedBlue = (0.213 - cosine * 0.213 - sine * 0.787) * baseRed + (0.715 - cosine * 0.715 + sine * 0.715) * baseGreen + (0.072 + cosine * 0.928 + sine * 0.072) * baseBlue;
        red = rotatedRed / skinColor.r; green = rotatedGreen / skinColor.g; blue = rotatedBlue / skinColor.b;
      }
      // A caller's own colouring (the heart paints its cut walls and inner linings): multipliers on the material colour by position.
      if (options && typeof options.colorizer === "function") {
        var painted = options.colorizer(positions.getX(vertexIndex), positions.getY(vertexIndex), positions.getZ(vertexIndex));
        if (painted) { red *= painted[0]; green *= painted[1]; blue *= painted[2]; }
      }
      var occlusionFactor = 1 - OCCLUSION_STRENGTH_SDF * (1 - (built.occlusion ? built.occlusion[vertexIndex] : 1));
      flat[vertexIndex * 3] = red; flat[vertexIndex * 3 + 1] = green; flat[vertexIndex * 3 + 2] = blue;
      lit[vertexIndex * 3] = red * occlusionFactor; lit[vertexIndex * 3 + 1] = green * occlusionFactor; lit[vertexIndex * 3 + 2] = blue * occlusionFactor;
    }
    var owner = mesh;
    mesh.geometry = built.geometry;
    attachOcclusionColors(owner, flat, lit);
  }

  function sculptShape(rawPrimitives, options, role) {
    var startedAt = performance.now();
    var built = sculptGeometry(rawPrimitives, options);
    var mesh = new THREE.Mesh(built.geometry, makeMaterial(ROLES[role] ? role : "organic"));
    mesh.userData.isSculptSurface = true;
    finishSculptMesh(mesh, built, role, options);
    // Flesh cut open shows darker tissue; every other sculpt (a bone, a shell, fruit) keeps the neutral cut colour.
    if (!ROLES[role] || role === "organic") { mesh.userData.capRole = "tissue"; }
    var root = wrapMesh(mesh, "sculpt", role, true);
    if (options && ((typeof options.slice === "number" && options.slice > 0.03) || typeof options.cutAtZ === "number")) { root.userData.isCutAway = true; root.userData.cutMethod = "open"; }
    Object.keys(built.anchors).forEach(function (name) {
      var node = new THREE.Object3D();
      node.name = name; node.position.set(built.anchors[name][0], built.anchors[name][1], built.anchors[name][2]);
      root.add(node); root.userData.anchors[name] = node;
    });
    sculptLog.push({ ms: Math.round((performance.now() - startedAt) * 10) / 10, cellSize: built.cellSize, triangles: built.triangles });
    // The dense build replaces this draft a few milliseconds per frame (immediately in the headless checks).
    if (!(options && options.refine === false) && !(options && options.quality === "full")) { sculptRefinements.push({ mesh: mesh, rawPrimitives: rawPrimitives, options: options, role: role }); }
    return root;
  }

  function tubeShape(rawPath, radius, role) {
    var cleanedPoints = (Array.isArray(rawPath) ? rawPath : []).map(cleanPoint).filter(Boolean).slice(0, 16);
    var vectors = vectorsFrom(cleanedPoints);
    var tubeRadius = clampNumber(positive(radius, 0.08), 0.01, 1);
    var geometry = tubeGeometry(roundedPath(vectors, Math.max(0.2, tubeRadius * 3)), tubeRadius, 12);
    return wrapMesh(new THREE.Mesh(geometry, makeMaterial(ROLES[role] ? role : "metal")), "tube", role, false);
  }

  // A tube whose radius changes along the path: radii is [r0, r1, ...] spread evenly along it.
  function sweepShape(rawPath, rawRadii, role, segmentsAround) {
    var vectors = vectorsFrom((Array.isArray(rawPath) ? rawPath : []).map(cleanPoint).filter(Boolean).slice(0, 16));
    var radii = (Array.isArray(rawRadii) ? rawRadii : [0.1]).filter(function (value) { return typeof value === "number" && isFinite(value); }).slice(0, 16).map(function (value) { return clampNumber(Math.abs(value), 0.005, 4); });
    if (!radii.length) { radii = [0.1]; }
    var curve = new THREE.CatmullRomCurve3(vectors, false, "catmullrom", 0.5);
    var thin = typeof segmentsAround === "number" && segmentsAround < 20;
    var rings = Math.min(120, Math.max(thin ? 6 : 10, Math.ceil(curve.getLength() * (thin ? 8 : 14))));
    // segmentsAround: fewer sides for thin companion tubes that are never seen close up (default 20).
    var around = typeof segmentsAround === "number" && segmentsAround >= 6 && segmentsAround <= 20 ? Math.floor(segmentsAround) : 20;
    var positions = [], indices = [];
    var tangent = new THREE.Vector3(), normal = new THREE.Vector3(), binormal = new THREE.Vector3(), reference = new THREE.Vector3(0, 1, 0);
    curve.getTangentAt(0, tangent).normalize();
    if (Math.abs(tangent.dot(reference)) > 0.95) { reference.set(1, 0, 0); }
    normal.crossVectors(reference, tangent).normalize();
    for (var ring = 0; ring <= rings; ring += 1) {
      var fraction = ring / rings;
      var center = curve.getPointAt(fraction);
      curve.getTangentAt(fraction, tangent).normalize();
      binormal.crossVectors(tangent, normal).normalize();
      normal.crossVectors(binormal, tangent).normalize(); // parallel transport keeps the ring from twisting
      var position = fraction * (radii.length - 1);
      var lowIndex = Math.floor(position), highIndex = Math.min(radii.length - 1, lowIndex + 1);
      var radius = radii[lowIndex] + (radii[highIndex] - radii[lowIndex]) * (position - lowIndex);
      for (var step = 0; step <= around; step += 1) {
        var angle = (step / around) * TAU;
        positions.push(
          center.x + radius * (Math.cos(angle) * normal.x + Math.sin(angle) * binormal.x),
          center.y + radius * (Math.cos(angle) * normal.y + Math.sin(angle) * binormal.y),
          center.z + radius * (Math.cos(angle) * normal.z + Math.sin(angle) * binormal.z));
      }
    }
    for (var ringIndex = 0; ringIndex < rings; ringIndex += 1) {
      for (var stepIndex = 0; stepIndex < around; stepIndex += 1) {
        var a = ringIndex * (around + 1) + stepIndex, b = a + 1, c = a + around + 1, d = c + 1;
        indices.push(a, c, b, b, c, d);
      }
    }
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    geometry.setIndex(indices);
    geometry.computeVertexNormals();
    ensureUV(geometry);
    var material = makeMaterial(ROLES[role] ? role : "organic"); material.side = THREE.DoubleSide;
    return wrapMesh(new THREE.Mesh(geometry, material), "sweep", role, false);
  }

  // A parametric surface: fn(u, v) -> [x, y, z] for u, v in 0..1, on an nu x nv grid.
  function surfaceShape(callback, columns, rows, role) {
    var nu = Math.round(clampNumber(columns || 24, 2, 80)), nv = Math.round(clampNumber(rows || 24, 2, 80));
    var positions = [], indices = [];
    for (var row = 0; row <= nv; row += 1) {
      for (var column = 0; column <= nu; column += 1) {
        var point = typeof callback === "function" ? callback(column / nu, row / nv) : [0, 0, 0];
        var cleaned = cleanPoint(Array.isArray(point) ? point : [0, 0, 0]) || [0, 0, 0];
        positions.push(cleaned[0], cleaned[1], cleaned[2]);
      }
    }
    for (var rowIndex = 0; rowIndex < nv; rowIndex += 1) {
      for (var columnIndex = 0; columnIndex < nu; columnIndex += 1) {
        var a = rowIndex * (nu + 1) + columnIndex, b = a + 1, c = a + nu + 1, d = c + 1;
        indices.push(a, c, b, b, c, d);
      }
    }
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    geometry.setIndex(indices);
    geometry.computeVertexNormals();
    ensureUV(geometry);
    var material = makeMaterial(ROLES[role] ? role : "organic"); material.side = THREE.DoubleSide;
    return wrapMesh(new THREE.Mesh(geometry, material), "surface", role, false);
  }

  // ---- Ghosting (see-through housings) -----------------------------------------------

  // The meshes that belong to this part itself: stops at child parts (a node with its own partId).
  function ownMeshes(part) {
    var found = [];
    (function visit(node, isRoot) {
      if (!isRoot && node.userData && node.userData.partId !== undefined) { return; }
      if (node.isMesh) { found.push(node); }
      node.children.forEach(function (child) { visit(child, false); });
    })(part, true);
    return found;
  }

  function targetMeshes(part) {
    var housing = part.userData && part.userData.housingMeshes;
    if (housing && housing.length) {
      var own = ownMeshes(part);
      var living = housing.filter(function (mesh) { return own.indexOf(mesh) >= 0; });
      if (living.length) { return living; }
    }
    return ownMeshes(part);
  }

  function materialList(mesh) { return Array.isArray(mesh.material) ? mesh.material : [mesh.material]; }

  function applyGhost(part, opacity) {
    var level = clampNumber(typeof opacity === "number" && isFinite(opacity) ? opacity : 0.2, 0.02, 1);
    targetMeshes(part).forEach(function (mesh) {
      materialList(mesh).forEach(function (material) {
        if (!material.userData.ghostBackup) { material.userData.ghostBackup = { opacity: material.opacity, transparent: material.transparent, depthWrite: material.depthWrite }; }
        material.transparent = true;
        material.opacity = Math.min(material.userData.ghostBackup.opacity, level);
        material.depthWrite = false;
        material.needsUpdate = true;
      });
      if (mesh.userData.edges) { mesh.userData.edges.material.opacity = Math.min(EDGE_OPACITY, level * 0.5); }
    });
    part.userData.isGhost = true;
  }

  function clearGhost(part) {
    targetMeshes(part).forEach(function (mesh) {
      materialList(mesh).forEach(function (material) {
        var backup = material.userData.ghostBackup;
        if (!backup) { return; }
        material.opacity = backup.opacity; material.transparent = backup.transparent; material.depthWrite = backup.depthWrite;
        material.userData.ghostBackup = null;
        material.needsUpdate = true;
      });
      if (mesh.userData.edges) { mesh.userData.edges.material.opacity = EDGE_OPACITY; }
    });
    part.userData.isGhost = false;
  }

  // ---- Cutaway (three-bvh-csg): a wedge or half-space is removed, with cap faces in the cut role ----

  var sharedEvaluator = null;
  var cutMaterials = {};
  var PLANE_DIRECTIONS = { "+x": [1, 0, 0], "-x": [-1, 0, 0], "+y": [0, 1, 0], "-y": [0, -1, 0], "+z": [0, 0, 1], "-z": [0, 0, -1] };

  function boundsInFrame(meshes, frameObject) {
    var inverseFrame = new THREE.Matrix4().copy(frameObject.matrixWorld).invert();
    var box = new THREE.Box3();
    var corner = new THREE.Vector3();
    meshes.forEach(function (mesh) {
      mesh.geometry.computeBoundingBox();
      var source = mesh.geometry.boundingBox;
      var toFrame = new THREE.Matrix4().multiplyMatrices(inverseFrame, mesh.matrixWorld);
      for (var index = 0; index < 8; index += 1) {
        corner.set(index & 1 ? source.max.x : source.min.x, index & 2 ? source.max.y : source.min.y, index & 4 ? source.max.z : source.min.z).applyMatrix4(toFrame);
        box.expandByPoint(corner);
      }
    });
    return box;
  }

  function cutterMatrixInFrame(options, frameBounds, frameObject) {
    var center = frameBounds.getCenter(new THREE.Vector3());
    var size = frameBounds.getSize(new THREE.Vector3());
    var reach = Math.max(size.x, size.y, size.z) * 1.2 + 0.5;
    var matrix = new THREE.Matrix4();
    if (options.plane && PLANE_DIRECTIONS[options.plane]) {
      var direction = PLANE_DIRECTIONS[options.plane];
      var halfSpace = new THREE.Vector3(direction[0] ? reach : reach * 2, direction[1] ? reach : reach * 2, direction[2] ? reach : reach * 2);
      var centerPoint = new THREE.Vector3(center.x * (direction[0] ? 0 : 1) + direction[0] * reach / 2, center.y * (direction[1] ? 0 : 1) + direction[1] * reach / 2, center.z * (direction[2] ? 0 : 1) + direction[2] * reach / 2);
      // A plane through the part's origin: the cutter's near face sits at 0 along the chosen axis.
      matrix.compose(centerPoint, new THREE.Quaternion(), halfSpace);
      return { matrix: matrix };
    }
    // Wedge about the frame's Y axis, its bisector pointing at the viewer.
    var worldQuaternion = new THREE.Quaternion();
    frameObject.getWorldQuaternion(worldQuaternion);
    var view = new THREE.Vector3().fromArray(options.viewDirection || [0.35, 0.45, 1]).normalize().applyQuaternion(worldQuaternion.invert());
    var bisectorAngle = Math.hypot(view.x, view.z) > 0.2 ? Math.atan2(view.z, view.x) : Math.PI / 4;
    // A 90 degree wedge: a square quadrant box, turned so its diagonal points at the viewer.
    var extent = reach * 1.5;
    var tall = Math.max(size.y, 0.1) * 2 + 1;
    var quaternion = new THREE.Quaternion().setFromAxisAngle(new THREE.Vector3(0, 1, 0), Math.PI / 4 - bisectorAngle);
    var offset = new THREE.Vector3(extent / 2, 0, extent / 2).applyQuaternion(quaternion);
    matrix.compose(new THREE.Vector3(center.x + offset.x, center.y, center.z + offset.z), quaternion, new THREE.Vector3(extent, tall, extent));
    return { matrix: matrix };
  }

  // Cap faces get the cut colour, or the mesh's own capRole (blood inside a heart wall keeps its colour).
  function getCutMaterial(role) { var key = ROLES[role] ? role : "cut"; if (!cutMaterials[key]) { cutMaterials[key] = makeMaterial(key); cutMaterials[key].side = THREE.DoubleSide; cutMaterials[key].userData.isCap = true; } return cutMaterials[key]; }

  function cutMeshWithBrush(mesh, cutterGeometry, cutterMatrixInMeshSpace) {
    var evaluator = sharedEvaluator || (sharedEvaluator = new THREE.Evaluator());
    evaluator.useGroups = true;
    ensureUV(mesh.geometry);
    var brushA = new THREE.Brush(mesh.geometry, mesh.material);
    brushA.updateMatrixWorld(true);
    var brushB = new THREE.Brush(cutterGeometry, getCutMaterial(mesh.userData.capRole));
    cutterMatrixInMeshSpace.decompose(brushB.position, brushB.quaternion, brushB.scale);
    brushB.updateMatrixWorld(true);
    return evaluator.evaluate(brushA, brushB, THREE.SUBTRACTION);
  }

  function createCutawayJob(part, options) {
    var settings = options || {};
    var meshes = targetMeshes(part);
    // A non-uniformly scaled mesh would turn the cutter into a sheared box: bake its own transform into its vertices first.
    meshes.forEach(function (mesh) {
      if (Math.abs(mesh.scale.x - mesh.scale.y) > 1e-6 || Math.abs(mesh.scale.y - mesh.scale.z) > 1e-6) {
        mesh.updateMatrix();
        var baked = mesh.geometry.clone();
        baked.applyMatrix4(mesh.matrix);
        mesh.geometry.dispose();
        mesh.geometry = baked;
        mesh.position.set(0, 0, 0); mesh.quaternion.identity(); mesh.scale.set(1, 1, 1);
      }
    });
    part.updateMatrixWorld(true);
    var frameObject = settings.plane ? part : (part.userData.body || part);
    var cutter = null, cutterGeometry = null, setupFailure = null;
    try {
      cutter = cutterMatrixInFrame(settings, boundsInFrame(meshes, frameObject), frameObject);
      cutterGeometry = new THREE.BoxGeometry(1, 1, 1);
    } catch (error) { setupFailure = error; }
    var outcome = { method: "csg", removedMeshes: 0 };
    var nextMesh = 0;
    var failed = false;

    function fallBackToGhost(error) {
      failed = true;
      applyGhost(part, 0.28);
      part.userData.cutMethod = "ghost";
      outcome.method = "ghost";
      outcome.reason = String(error && error.message ? error.message : error);
    }

    function step() {
      if (failed || nextMesh >= meshes.length && !setupFailure) {
        if (!failed && !part.userData.isCutAway) { part.userData.isCutAway = true; part.userData.cutMethod = "csg"; }
        return true;
      }
      if (setupFailure) { fallBackToGhost(setupFailure); return true; }
      var mesh = meshes[nextMesh];
      nextMesh += 1;
      var startedAt = performance.now();
      try {
        var inverseMesh = new THREE.Matrix4().copy(mesh.matrixWorld).invert();
        var cutterInMesh = new THREE.Matrix4().multiplyMatrices(inverseMesh, new THREE.Matrix4().multiplyMatrices(frameObject.matrixWorld, cutter.matrix));
        var result = cutMeshWithBrush(mesh, cutterGeometry, cutterInMesh);
        var triangles = result.geometry.index ? result.geometry.index.count / 3 : result.geometry.attributes.position.count / 3;
        if (triangles < 1) { if (mesh.parent) { mesh.parent.remove(mesh); } outcome.removedMeshes += 1; }
        else {
          mesh.geometry.dispose();
          mesh.geometry = result.geometry;
          mesh.material = result.material;
          materialList(mesh).forEach(function (material) { material.side = THREE.DoubleSide; });
          addEdges(mesh);
        }
      } catch (error) { fallBackToGhost(error); }
      cutawayLog.push({ ms: Math.round((performance.now() - startedAt) * 100) / 100, method: failed ? "ghost" : "csg" });
      if (!failed && nextMesh >= meshes.length) { part.userData.isCutAway = true; part.userData.cutMethod = "csg"; return true; }
      return failed;
    }
    return { step: step, outcome: outcome, remaining: function () { return failed ? 0 : meshes.length - nextMesh; } };
  }

  // One entry per cut mesh: how long the boolean took on the main thread, and whether it worked.
  var cutawayLog = [];

  function cutaway(part, options) {
    var job = createCutawayJob(part, options);
    while (!job.step()) { /* cut every mesh now */ }
    return job.outcome;
  }

  // subtract(a, b): cut b out of a (both primitives); returns a new primitive part.
  function subtract(partA, partB) {
    var meshA = partA.userData.mesh, meshB = partB.userData.mesh;
    if (!meshA || !meshB) { throw new Error("subtract needs two shapes made with box, cylinder, sphere, lathe or extrude"); }
    partA.updateMatrixWorld(true); partB.updateMatrixWorld(true);
    var evaluator = sharedEvaluator || (sharedEvaluator = new THREE.Evaluator());
    evaluator.useGroups = false;
    ensureUV(meshA.geometry); ensureUV(meshB.geometry);
    var brushA = new THREE.Brush(meshA.geometry, meshA.material);
    var brushB = new THREE.Brush(meshB.geometry, meshA.material);
    var relative = new THREE.Matrix4().multiplyMatrices(new THREE.Matrix4().copy(meshA.matrixWorld).invert(), meshB.matrixWorld);
    relative.decompose(brushB.position, brushB.quaternion, brushB.scale);
    brushA.updateMatrixWorld(true); brushB.updateMatrixWorld(true);
    var result = evaluator.evaluate(brushA, brushB, THREE.SUBTRACTION);
    var mesh = new THREE.Mesh(result.geometry, meshA.material);
    mesh.material.side = THREE.DoubleSide;
    var role = meshA.material.userData.role;
    var part = wrapMesh(mesh, "subtract", role);
    partA.matrixWorld.decompose(part.position, part.quaternion, part.scale);
    return part;
  }

  // ---- Motion ------------------------------------------------------------------------

  // ---- Framing, measuring and connecting --------------------------------------------------

  // Bounding box of a part's own meshes, in world space, at the size it has right now.
  function partBounds(part) {
    part.updateMatrixWorld(true);
    var box = new THREE.Box3();
    ownMeshes(part).forEach(function (mesh) {
      if (!mesh.geometry.boundingBox) { mesh.geometry.computeBoundingBox(); }
      box.union(mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrixWorld));
    });
    return box;
  }

  // Where to put the camera so the whole box sits inside the central 90% of a panel of any shape: the
  // camera looks at the centre of the box's bounding sphere from `direction`, at the distance where that
  // sphere fills about 80% of the narrower view angle. The sphere contains the box, so the box always fits.
  // Where to put the camera so the box fills the panel: looks at the box centre from `direction` and moves in or
  // out until the box's eight corners just reach `fill` (default 0.78) of the panel's half-size on the limiting
  // axis. That leaves a margin inside the 90% fit line and lets the real object, which is smaller than the corner
  // box, cover about 55% to 80% of the panel. (A bounding sphere, used before, left the object at about a quarter.)
  function fitCamera(box, settings) {
    var center = box.getCenter(new THREE.Vector3());
    var halfSize = box.getSize(new THREE.Vector3()).multiplyScalar(0.5);
    var radius = Math.max(halfSize.length(), settings.minimumRadius || 0.6);
    // A tiny box is treated as at least minimumRadius big, so the camera never dives into a speck.
    if (halfSize.length() < radius) { halfSize.multiplyScalar(radius / Math.max(halfSize.length(), 1e-6)); }
    var direction = settings.direction.clone();
    if (direction.lengthSq() < 1e-6) { direction.set(0.25, 0.35, 1); }
    direction.normalize();
    var fill = settings.fill || 0.78;
    var probe = new THREE.PerspectiveCamera(settings.fov, settings.aspect, 0.01, 1000);
    var corner = new THREE.Vector3();
    function widestNormalizedExtent(distance) {
      probe.position.copy(center).addScaledVector(direction, distance);
      probe.lookAt(center);
      probe.updateMatrixWorld(true);
      probe.updateProjectionMatrix();
      var widest = 0;
      [-1, 1].forEach(function (sx) { [-1, 1].forEach(function (sy) { [-1, 1].forEach(function (sz) {
        corner.set(center.x + sx * halfSize.x, center.y + sy * halfSize.y, center.z + sz * halfSize.z).project(probe);
        widest = Math.max(widest, Math.abs(corner.x), Math.abs(corner.y));
      }); }); });
      return widest;
    }
    // The camera must stay outside the box's bounding sphere (every corner in front of it); the extent only
    // shrinks as the camera moves back, so bisect between that and a far point.
    var near = radius * 1.02, far = radius * 60;
    for (var step = 0; step < 40; step++) {
      var middle = (near + far) / 2;
      if (widestNormalizedExtent(middle) > fill) { near = middle; } else { far = middle; }
    }
    return { position: center.clone().addScaledVector(direction, far), target: center };
  }

  // The hero view of the reference studio: the engine seen from the upstream side, 17.6 degrees above, through an
  // orthographic camera (so a long object keeps its proportions and parallel edges stay parallel). The camera's
  // frustum is 6.4 tall at zoom 1, like the reference; fitting changes the zoom, not the distance.
  var HERO_VIEW_DIRECTION = new THREE.Vector3(-0.355, 0.303, 0.885).normalize();
  var ORTHOGRAPHIC_FRUSTUM_HEIGHT = 6.4;

  // Where to put an orthographic camera so the given world points (the corners of every mesh's own box, over its whole
  // motion: tighter than a box around everything) cover `fill` of the panel on the limiting axis: look from `direction`,
  // aim at the middle of what the points cover on screen, and set the zoom. Returns {position, target, zoom}.
  function fitOrthographic(points, settings) {
    var direction = settings.direction && settings.direction.lengthSq() > 1e-6 ? settings.direction.clone().normalize() : HERO_VIEW_DIRECTION.clone();
    var fill = settings.fill || 0.8, aspect = settings.aspect || 1;
    if (!points.length) { return { position: direction.clone().multiplyScalar(12), target: new THREE.Vector3(), zoom: 1 }; }
    var basis = new THREE.Matrix4().lookAt(direction, new THREE.Vector3(), new THREE.Vector3(0, 1, 0));
    var rightAxis = new THREE.Vector3(), upAxis = new THREE.Vector3(), backAxis = new THREE.Vector3();
    basis.extractBasis(rightAxis, upAxis, backAxis);
    var low = new THREE.Vector3(Infinity, Infinity, Infinity), high = new THREE.Vector3(-Infinity, -Infinity, -Infinity);
    var everything = new THREE.Box3().setFromPoints(points);
    points.forEach(function (point) {
      var across = point.dot(rightAxis), upward = point.dot(upAxis), depth = point.dot(backAxis);
      low.set(Math.min(low.x, across), Math.min(low.y, upward), Math.min(low.z, depth));
      high.set(Math.max(high.x, across), Math.max(high.y, upward), Math.max(high.z, depth));
    });
    var target = rightAxis.clone().multiplyScalar((low.x + high.x) / 2).addScaledVector(upAxis, (low.y + high.y) / 2).addScaledVector(backAxis, (low.z + high.z) / 2);
    var radius = Math.max(everything.getSize(new THREE.Vector3()).length() / 2, 0.6);
    // Half the frustum height the panel needs: the limiting one of width and height at the requested fill.
    var neededHalfHeight = Math.max((high.x - low.x) / (2 * aspect * fill), (high.y - low.y) / (2 * fill), 0.3);
    return { position: target.clone().addScaledVector(direction, Math.max(radius * 3, 12)), target: target, zoom: (ORTHOGRAPHIC_FRUSTUM_HEIGHT / 2) / neededHalfHeight };
  }

  // How much of the panel the object covers on its limiting axis: the larger of its projected width and height,
  // as a share of the panel's width and height (0..1).
  function fillFraction(parts, camera) {
    var projected = projectedBounds(parts, camera);
    return Math.max(projected.maxX - projected.minX, projected.maxY - projected.minY) / 2;
  }

  // ---- Design metrics (round 5) --------------------------------------------------------------------
  // Measured looks, used by the headless report and the WebKit preview, so "does it look like the reference" is a
  // number and not an opinion. None of this runs in the lesson page itself.

  // Volumes of moving air, fire and plume are not "the object": framing and fill are judged on the solids only, the
  // way the reference studio frames its engine.
  var NON_SOLID_KINDS = { airflow: true, jetPlume: true, flame: true };
  function solidPartsOf(parts) {
    return parts.filter(function (part) { return !NON_SOLID_KINDS[part.userData.kind]; });
  }

  // How much of the panel the solids cover: width and height as shares of the panel, and which one limits.
  function solidFill(parts, camera) {
    var projected = projectedBounds(solidPartsOf(parts), camera);
    if (!isFinite(projected.minX)) { return { widthFraction: 0, heightFraction: 0, limiting: 0, other: 0 }; }
    var widthFraction = (projected.maxX - projected.minX) / 2, heightFraction = (projected.maxY - projected.minY) / 2;
    return { widthFraction: widthFraction, heightFraction: heightFraction, limiting: Math.max(widthFraction, heightFraction), other: Math.min(widthFraction, heightFraction) };
  }

  // Opaque sphere markers still riding flows (round 4 and earlier drew every flow as beads). Streaks are instanced.
  function flowSphereMarkers(root) {
    var count = 0;
    root.traverse(function (node) {
      if (node.userData && node.userData.isFlowMarker && node.isMesh && !node.isInstancedMesh && node.geometry && node.geometry.type === "SphereGeometry") { count += 1; }
    });
    return count;
  }

  // ---- Baked ambient occlusion: contact darkening in the vertex colours (not a shadow, never cast on a ground) ---------
  // Sculpts take it from their signed distance field as they are built; hard parts take it from how close other parts'
  // surfaces are in front of each vertex (closest-point queries on a BVH per mesh, a few ms a frame). The baked and the
  // flat colours are both kept, so one switch (LESSON_AO, or setAmbientOcclusion) flips between them with no rebuild.
  var OCCLUSION_STRENGTH_SDF = 0.7;
  var OCCLUSION_STRENGTH_HARD = 0.3;
  var OCCLUSION_REACH = 0.3; // world units: how near a neighbouring surface has to be to darken a vertex
  var ambientOcclusionOn = !(global && global.LESSON_AO === false);
  var occlusionMeshes = [];
  var occlusionGeometryOwner = new WeakMap();

  function ambientOcclusionEnabled() { return ambientOcclusionOn; }
  function applyOcclusionColors(mesh) {
    var colors = mesh.userData.occlusionColors, attribute = mesh.geometry.attributes.color;
    if (!colors || !attribute || attribute.array.length !== colors.flat.length) { return; }
    attribute.array.set(ambientOcclusionOn ? colors.lit : colors.flat);
    attribute.needsUpdate = true;
  }
  function setAmbientOcclusion(on) {
    ambientOcclusionOn = !!on;
    if (global) { global.LESSON_AO = ambientOcclusionOn; }
    occlusionMeshes = occlusionMeshes.filter(function (mesh) { return isInScene(mesh) && mesh.userData.occlusionColors; });
    occlusionMeshes.forEach(applyOcclusionColors);
  }
  // Give a mesh its colour attribute: `flat` (no occlusion) and `lit` (baked) arrays, showing whichever the switch says.
  function attachOcclusionColors(mesh, flat, lit) {
    var geometry = mesh.geometry;
    var owner = occlusionGeometryOwner.get(geometry);
    if (owner && owner !== mesh) { geometry = mesh.geometry = geometry.clone(); } // a geometry shared by several meshes cannot hold one mesh's occlusion
    occlusionGeometryOwner.set(geometry, mesh);
    geometry.setAttribute("color", new THREE.BufferAttribute(new Float32Array(ambientOcclusionOn ? lit : flat), 3));
    mesh.userData.occlusionColors = { flat: flat, lit: lit };
    if (occlusionMeshes.indexOf(mesh) < 0) { occlusionMeshes.push(mesh); }
  }

  // The meshes that take part in the contact bake: solid, opaque, indexed or not, never flows, plumes or glass.
  function occlusionCandidateMeshes(parts) {
    var meshes = [];
    solidPartsOf(parts).forEach(function (part) {
      part.traverse(function (node) {
        if (!node.isMesh || node.isInstancedMesh || (node.userData && node.userData.isFlowMarker) || !node.geometry || !node.geometry.attributes.position) { return; }
        if (Array.isArray(node.material) || !node.material || node.material.transparent) { return; }
        meshes.push(node);
      });
    });
    return meshes;
  }

  // The bake as a generator over every candidate mesh (sculpts only as neighbours: they have their own occlusion).
  function* occlusionBakeSteps(parts) {
    var meshes = occlusionCandidateMeshes(parts);
    var inverse = new Map(), expanded = new Map(), bvhs = new Map();
    meshes.forEach(function (mesh) {
      mesh.updateWorldMatrix(true, false);
      mesh.geometry.computeBoundingBox();
      inverse.set(mesh, new THREE.Matrix4().copy(mesh.matrixWorld).invert());
      expanded.set(mesh, mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrixWorld).expandByScalar(OCCLUSION_REACH));
    });
    var probe = new THREE.Vector3(), local = new THREE.Vector3(), hitWorld = new THREE.Vector3(), direction = new THREE.Vector3(), normalWorld = new THREE.Vector3();
    var hit = { point: new THREE.Vector3(), distance: 0, faceIndex: 0 };
    for (var meshIndex = 0; meshIndex < meshes.length; meshIndex += 1) {
      var mesh = meshes[meshIndex];
      if (mesh.userData.isSculptSurface) { continue; }
      var positions = mesh.geometry.attributes.position, normals = mesh.geometry.attributes.normal, count = positions.count;
      var neighbours = meshes.filter(function (other) { return other !== mesh && expanded.get(other).intersectsBox(expanded.get(mesh)); });
      var normalMatrix = new THREE.Matrix3().getNormalMatrix(mesh.matrixWorld);
      var cache = new Map(), flat = new Float32Array(count * 3).fill(1), lit = new Float32Array(count * 3), lastBakeYieldAt = performance.now();
      var existing = mesh.geometry.attributes.color;
      if (existing && existing.itemSize === 3 && existing.count === count) { flat.set(existing.array); }
      for (var vertex = 0; vertex < count; vertex += 1) {
        probe.fromBufferAttribute(positions, vertex).applyMatrix4(mesh.matrixWorld);
        var key = Math.round(probe.x / 0.05) + "," + Math.round(probe.y / 0.05) + "," + Math.round(probe.z / 0.05);
        var nearest = cache.get(key);
        if (!nearest) {
          nearest = { distance: OCCLUSION_REACH, dx: 0, dy: 0, dz: 0 };
          for (var neighbourIndex = 0; neighbourIndex < neighbours.length; neighbourIndex += 1) {
            var neighbour = neighbours[neighbourIndex];
            if (!expanded.get(neighbour).containsPoint(probe)) { continue; }
            var bvh = bvhs.get(neighbour);
            if (!bvh) { bvh = new THREE.MeshBVH(neighbour.geometry, { maxLeafTris: 20 }); bvhs.set(neighbour, bvh); }
            local.copy(probe).applyMatrix4(inverse.get(neighbour));
            var found = bvh.closestPointToPoint(local, hit, 0, nearest.distance);
            if (found && found.distance < nearest.distance) {
              hitWorld.copy(found.point).applyMatrix4(neighbour.matrixWorld);
              direction.subVectors(hitWorld, probe);
              nearest = { distance: found.distance, dx: direction.x, dy: direction.y, dz: direction.z };
            }
          }
          cache.set(key, nearest);
        }
        var occlusion = 0;
        if (nearest.distance < OCCLUSION_REACH) {
          var closeness = 1 - nearest.distance / OCCLUSION_REACH;
          var facing = 1;
          var directionLength = Math.sqrt(nearest.dx * nearest.dx + nearest.dy * nearest.dy + nearest.dz * nearest.dz);
          // A neighbour behind the surface (the other side of a wall) does not darken it.
          if (normals && directionLength > 1e-4) {
            normalWorld.set(normals.getX(vertex), normals.getY(vertex), normals.getZ(vertex)).applyMatrix3(normalMatrix).normalize();
            facing = clampNumber((normalWorld.x * nearest.dx + normalWorld.y * nearest.dy + normalWorld.z * nearest.dz) / directionLength * 2 + 0.4, 0, 1);
          }
          occlusion = closeness * closeness * facing;
        }
        var factor = 1 - OCCLUSION_STRENGTH_HARD * occlusion;
        lit[vertex * 3] = flat[vertex * 3] * factor; lit[vertex * 3 + 1] = flat[vertex * 3 + 1] * factor; lit[vertex * 3 + 2] = flat[vertex * 3 + 2] * factor;
        if ((vertex & 15) === 15 && performance.now() - lastBakeYieldAt > 1.5) { yield; lastBakeYieldAt = performance.now(); }
      }
      attachOcclusionColors(mesh, flat, lit);
      yield;
    }
  }

  // Watches a world: once the parts have stopped changing for a moment it bakes the contact darkening of the hard parts,
  // a few milliseconds a frame (update), or all at once (finish: the headless checks and the tests).
  function createOcclusionBaker(world) {
    var bakedSignature = "", lastSeenSignature = "", lastChangeAt = performance.now(), lastCheckAt = 0, job = null;
    function signature() { return occlusionCandidateMeshes(world.parts).map(function (mesh) { return mesh.uuid; }).join(","); }
    function update(budgetMilliseconds) {
      var now = performance.now();
      if (!job && now - lastCheckAt > 250) {
        lastCheckAt = now;
        var current = signature();
        if (current !== lastSeenSignature) { lastSeenSignature = current; lastChangeAt = now; }
        if (current !== bakedSignature && now - lastChangeAt > 700) { job = { steps: occlusionBakeSteps(world.parts), signature: current }; }
      }
      if (!job) { return; }
      var deadline = performance.now() + budgetMilliseconds, step;
      do { step = job.steps.next(); } while (!step.done && performance.now() < deadline);
      if (step.done) { bakedSignature = job.signature; job = null; }
    }
    function finish() {
      var current = signature();
      if (current === bakedSignature) { return; }
      var steps = occlusionBakeSteps(world.parts), step = steps.next();
      while (!step.done) { step = steps.next(); }
      bakedSignature = current; job = null;
    }
    return { update: update, finish: finish, pending: function () { return !!job || signature() !== bakedSignature; } };
  }

  // A photographic studio in code, for PMREM: a dim grey dome and a warm floor bounce, and three bright soft boxes (a
  // key at the upper right front, a cool vertical strip on the left, a top box) plus a thin rim strip behind. The boxes
  // are brighter than white (HDR), so a wet curved surface picks up a clear, soft-edged highlight instead of the even
  // wash a room environment gives. Built from planes and a sphere only: no image file, no network.
  function softboxStudioScene() {
    var studio = new THREE.Scene();
    function addDome(radius, red, green, blue) {
      var dome = new THREE.Mesh(new THREE.SphereGeometry(radius, 24, 12), new THREE.MeshBasicMaterial({ side: THREE.BackSide }));
      dome.material.color.setRGB(red, green, blue); studio.add(dome); return dome;
    }
    addDome(60, 0.2, 0.2, 0.21);
    function addSoftbox(name, width, height, position, red, green, blue) {
      var box = new THREE.Mesh(new THREE.PlaneGeometry(width, height), new THREE.MeshBasicMaterial({ side: THREE.DoubleSide }));
      box.material.color.setRGB(red, green, blue);
      box.position.set(position[0], position[1], position[2]); box.lookAt(0, 0, 0); box.name = name; studio.add(box); return box;
    }
    addSoftbox("key", 14, 10, [9, 10, 9], 8.6, 8.0, 7.2);
    addSoftbox("strip", 3, 14, [-12, 3, 5], 2.6, 2.9, 3.4);
    addSoftbox("top", 12, 12, [0, 16, 0], 3.2, 3.2, 3.2);
    addSoftbox("rim", 10, 2, [-5, 7, -12], 3.4, 3.2, 3.0);
    var floorBounce = new THREE.Mesh(new THREE.PlaneGeometry(80, 80), new THREE.MeshBasicMaterial({ side: THREE.DoubleSide }));
    floorBounce.material.color.setRGB(0.34, 0.32, 0.29); floorBounce.rotation.x = Math.PI / 2; floorBounce.position.y = -14; studio.add(floorBounce);
    return studio;
  }

  // What a turbofan is made of, to hold against the reference studio engine (nacelle in 3 tapered segments at 84 or more
  // radial segments, two strut sets of 5 and 4, four compressor rows, two turbine rows and a fan).
  function jetDensity(parts) {
    var density = { casingSegments: 0, minRadialSegments: Infinity, struts: 0, bladeRows: 0 };
    parts.forEach(function (part) {
      var data = part.userData;
      if (data.kind === "cutawayShell") { density.casingSegments += 1; density.minRadialSegments = Math.min(density.minRadialSegments, data.radialSegments || 0); }
      if (data.kind === "bladeRing") { density.bladeRows += 1; }
      if (data.strut) { density.struts += 1; }
    });
    if (density.minRadialSegments === Infinity) { density.minRadialSegments = 0; }
    return density;
  }

  // Lightest large material against the darkest material with real surface, as (L1 + 0.05) / (L2 + 0.05) on linear
  // luminance. "Large" = at least 5% of the scene's surface; "real surface" = at least 2%. Pre-lighting colours, so it
  // reads the palette and its use, not the render.
  function contrastProbe(parts) {
    var entries = [], total = 0;
    parts.forEach(function (part) {
      part.updateMatrixWorld(true);
      ownMeshes(part).forEach(function (mesh) {
        var material = mesh.material;
        if (!material || !material.color || material.userData && material.userData.isShader || material.transparent && material.opacity < 0.5) { return; }
        var size = new THREE.Box3().setFromObject(mesh).getSize(new THREE.Vector3());
        var area = 2 * (size.x * size.y + size.y * size.z + size.z * size.x);
        var color = material.color;
        entries.push({ area: area, luminance: 0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b });
        total += area;
      });
    });
    var lightest = 0, darkest = Infinity;
    entries.forEach(function (entry) {
      var share = total > 0 ? entry.area / total : 0;
      if (share >= 0.05) { lightest = Math.max(lightest, entry.luminance); }
      if (share >= 0.02) { darkest = Math.min(darkest, entry.luminance); }
    });
    if (!isFinite(darkest) || lightest === 0) { return { ratio: 1, lightest: lightest, darkest: isFinite(darkest) ? darkest : 0 }; }
    return { ratio: Math.max(1, (lightest + 0.05) / (darkest + 0.05)), lightest: lightest, darkest: darkest };
  }

  // Share of opaque pixels (alpha >= 128) whose luma is below 0.2. Pixels are RGBA bytes as read from a canvas, so
  // colour is premultiplied and display-encoded; luma is Rec. 709 on the un-premultiplied value.
  function darkPixelShare(rgbaBytes) {
    var opaque = 0, dark = 0;
    for (var offset = 0; offset + 3 < rgbaBytes.length; offset += 4) {
      var alpha = rgbaBytes[offset + 3];
      if (alpha < 128) { continue; }
      opaque += 1;
      var luma = (0.2126 * rgbaBytes[offset] + 0.7152 * rgbaBytes[offset + 1] + 0.0722 * rgbaBytes[offset + 2]) / alpha;
      if (luma < 0.2) { dark += 1; }
    }
    return opaque ? dark / opaque : 0;
  }

  // For each label ({text, object, ndcX, ndcY}): what the camera ray through the dot hits first, and whether that is
  // the part the label names. Glass, ghosted and shader volumes do not block the ray (you see through them).
  var labelRaycaster = null;
  // The whole part a node belongs to: the outermost ancestor that is a part, so the vessels and chambers built into a
  // heart count as the heart.
  function outermostPartOf(node) {
    var outermost = null;
    for (var current = node; current; current = current.parent) { if (current.userData && current.userData.kind) { outermost = current; } }
    return outermost;
  }
  function labelDotOwnership(entries, camera, parts) {
    labelRaycaster = labelRaycaster || new THREE.Raycaster();
    var blockers = [];
    parts.forEach(function (part) {
      part.updateMatrixWorld(true);
      ownMeshes(part).forEach(function (mesh) {
        var material = mesh.material;
        if (material && (material.isShaderMaterial || material.transparent && material.opacity < 0.5)) { return; }
        blockers.push(mesh);
      });
    });
    camera.updateMatrixWorld(true);
    return entries.map(function (entry) {
      labelRaycaster.setFromCamera({ x: entry.ndcX, y: entry.ndcY }, camera);
      var namedPart = outermostPartOf(entry.object);
      // A label on a volume of air, fire or plume sits on it when the ray passes through that volume.
      if (namedPart && NON_SOLID_KINDS[namedPart.userData.kind]) {
        namedPart.updateMatrixWorld(true);
        var throughVolume = labelRaycaster.intersectObjects(ownMeshes(namedPart), false).length > 0;
        return { text: entry.text, owned: throughVolume, hitKind: throughVolume ? namedPart.userData.kind : null, namedKind: namedPart.userData.kind };
      }
      var hit = labelRaycaster.intersectObjects(blockers, false)[0];
      var hitPart = hit ? outermostPartOf(hit.object) : null;
      return { text: entry.text, owned: !!hitPart && hitPart === namedPart, hitKind: hitPart ? hitPart.userData.kind : null, namedKind: namedPart ? namedPart.userData.kind : null };
    });
  }

  // Where a label's dot goes: the point under the part's projected centre if the camera ray there hits the part (a solid
  // part's centre usually does), otherwise the nearest screen point, searched in rings out to reachNdc, whose camera ray
  // does (a ring, a casing or a tube is hollow at its centre, and a dot floating there belongs to nothing). Volumes of air,
  // fire and plume, and parts that cannot be hit near the centre, keep the centre. NDC in, NDC out.
  var surfaceAnchorRaycaster = null;
  function surfaceAnchorNdc(object, camera, ndcX, ndcY, reachNdc, allParts) {
    var centre = { ndcX: ndcX, ndcY: ndcY, hit: false };
    var part = outermostPartOf(object) || object;
    if (NON_SOLID_KINDS[part.userData && part.userData.kind]) { return centre; }
    surfaceAnchorRaycaster = surfaceAnchorRaycaster || new THREE.Raycaster();
    part.updateMatrixWorld(true);
    camera.updateMatrixWorld(true);
    var meshes = ownMeshes(part).filter(function (mesh) { return mesh.visible && !(mesh.material && mesh.material.isShaderMaterial); });
    if (!meshes.length) { return centre; }
    function hitsAt(x, y) {
      if (Math.abs(x) > 1 || Math.abs(y) > 1) { return false; }
      surfaceAnchorRaycaster.setFromCamera({ x: x, y: y }, camera);
      return surfaceAnchorRaycaster.intersectObjects(meshes, false).length > 0;
    }
    // With every part given, a candidate also has to be what the camera sees first there (nothing in front of it).
    var blockers = null;
    if (allParts) {
      blockers = [];
      allParts.forEach(function (other) {
        other.updateMatrixWorld(true);
        ownMeshes(other).forEach(function (mesh) {
          var material = mesh.material;
          if (mesh.visible && !(material && (material.isShaderMaterial || material.transparent && material.opacity < 0.5))) { blockers.push(mesh); }
        });
      });
    }
    function isSeenFirst(x, y) {
      if (!blockers) { return true; }
      surfaceAnchorRaycaster.setFromCamera({ x: x, y: y }, camera);
      var first = surfaceAnchorRaycaster.intersectObjects(blockers, false)[0];
      return !!first && outermostPartOf(first.object) === part;
    }
    var firstOwnHit = null;
    if (hitsAt(ndcX, ndcY)) {
      centre.hit = true;
      if (isSeenFirst(ndcX, ndcY)) { return centre; }
      firstOwnHit = centre;
    }
    var rings = 6, spokes = 12, verifications = 0;
    for (var ring = 1; ring <= rings; ring += 1) {
      var radius = reachNdc * ring / rings;
      for (var spoke = 0; spoke < spokes; spoke += 1) {
        var angle = (spoke + (ring % 2) * 0.5) / spokes * Math.PI * 2;
        var candidateX = ndcX + Math.cos(angle) * radius, candidateY = ndcY + Math.sin(angle) * radius;
        if (!hitsAt(candidateX, candidateY)) { continue; }
        var candidate = { ndcX: candidateX, ndcY: candidateY, hit: true };
        if (!firstOwnHit) { firstOwnHit = candidate; }
        // Checking against every part costs a full raycast: only a few candidates are tried.
        verifications += 1;
        if (isSeenFirst(candidateX, candidateY)) { return candidate; }
        if (verifications >= 6) { return firstOwnHit; }
      }
    }
    return firstOwnHit || centre;
  }

  // Where a label points: an anchor is its own position; a whole part is the middle of its bounds, not its origin
  // (a part built off to one side has its origin in empty space).
  var referenceBox = null;
  function labelReferencePoint(object) {
    object.updateWorldMatrix(true, false);
    if (!(object.userData && object.userData.kind)) { return new THREE.Vector3().setFromMatrixPosition(object.matrixWorld); }
    referenceBox = referenceBox || new THREE.Box3();
    object.updateMatrixWorld(true);
    referenceBox.setFromObject(object);
    return referenceBox.isEmpty() ? new THREE.Vector3().setFromMatrixPosition(object.matrixWorld) : referenceBox.getCenter(new THREE.Vector3());
  }

  // Normalized (-1..1) screen box of every mesh of the given parts, as the camera sees them now.
  function projectedBounds(parts, camera) {
    camera.updateMatrixWorld(true);
    var result = { minX: Infinity, maxX: -Infinity, minY: Infinity, maxY: -Infinity };
    var corner = new THREE.Vector3();
    parts.forEach(function (part) {
      part.updateMatrixWorld(true);
      ownMeshes(part).forEach(function (mesh) {
        if (!mesh.geometry.boundingBox) { mesh.geometry.computeBoundingBox(); }
        var box = mesh.geometry.boundingBox;
        [box.min.x, box.max.x].forEach(function (x) { [box.min.y, box.max.y].forEach(function (y) { [box.min.z, box.max.z].forEach(function (z) {
          corner.set(x, y, z).applyMatrix4(mesh.matrixWorld).project(camera);
          result.minX = Math.min(result.minX, corner.x); result.maxX = Math.max(result.maxX, corner.x);
          result.minY = Math.min(result.minY, corner.y); result.maxY = Math.max(result.maxY, corner.y);
        }); }); });
      });
    });
    return result;
  }

  // Is any visible part under this point? (NDC, -1..1.) The point and four neighbours a few pixels away are
  // tried, so thin parts (a wire, a pipe) are not a pixel-perfect target.
  var objectAtPointRaycaster = null;
  function objectAtPoint(parts, camera, ndcX, ndcY) {
    if (!parts.length) { return false; }
    if (!objectAtPointRaycaster) { objectAtPointRaycaster = new THREE.Raycaster(); }
    var meshes = [];
    parts.forEach(function (part) {
      if (!part.visible) { return; }
      part.updateMatrixWorld(true);
      ownMeshes(part).forEach(function (mesh) { if (mesh.visible && mesh.parent) { meshes.push(mesh); } });
    });
    var offsets = [[0, 0], [0.025, 0], [-0.025, 0], [0, 0.04], [0, -0.04]];
    for (var index = 0; index < offsets.length; index++) {
      objectAtPointRaycaster.setFromCamera(new THREE.Vector2(ndcX + offsets[index][0], ndcY + offsets[index][1]), camera);
      if (objectAtPointRaycaster.intersectObjects(meshes, false).length) { return true; }
    }
    return false;
  }

  // Where a pointer is, for moving the panel: "object" over a solid part (the airflow, plume and flame volumes do not
  // count: they are large and would make most of the panel the object), "near" inside the solids' projected bounds
  // widened by marginNdc (the empty space around the object, which a drag moves the panel from), else "outside".
  function pointerZoneAt(parts, camera, ndcX, ndcY, marginNdc) {
    var solids = solidPartsOf(parts);
    if (!solids.length) { return "outside"; }
    if (objectAtPoint(solids, camera, ndcX, ndcY)) { return "object"; }
    var bounds = projectedBounds(solids, camera);
    var inside = ndcX >= bounds.minX - marginNdc && ndcX <= bounds.maxX + marginNdc && ndcY >= bounds.minY - marginNdc && ndcY <= bounds.maxY + marginNdc;
    return inside ? "near" : "outside";
  }

  // Parts whose bounding box is farther than `ratio` of the scene radius from every other part's box.
  function floatingParts(parts, ratio) {
    var entries = parts.map(function (part) { return { part: part, box: partBounds(part) }; }).filter(function (entry) { return !entry.box.isEmpty(); });
    if (entries.length < 2) { return []; }
    var all = new THREE.Box3();
    entries.forEach(function (entry) { all.union(entry.box); });
    var tolerance = (ratio === undefined ? 0.02 : ratio) * (all.getSize(new THREE.Vector3()).length() / 2);
    function gapBetween(a, b) {
      var dx = Math.max(0, a.min.x - b.max.x, b.min.x - a.max.x);
      var dy = Math.max(0, a.min.y - b.max.y, b.min.y - a.max.y);
      var dz = Math.max(0, a.min.z - b.max.z, b.min.z - a.max.z);
      return Math.sqrt(dx * dx + dy * dy + dz * dz);
    }
    return entries.filter(function (entry, index) {
      var nearest = Infinity;
      entries.forEach(function (other, otherIndex) { if (otherIndex !== index) { nearest = Math.min(nearest, gapBetween(entry.box, other.box)); } });
      return nearest > tolerance;
    }).map(function (entry) { return entry.part; });
  }

  // attach(part, "pin", other.anchor("rod")): move `part` so its named anchor lands exactly on the target.
  // The part an anchor (or the part itself) belongs to.
  function owningPart(node) {
    while (node && !(node.userData && node.userData.anchors)) { node = node.parent; }
    return node || null;
  }

  function attach(part, ownAnchorName, target) {
    // The target is a part or anchor, or a plain [x, y, z] point (what pos() returns).
    var targetPoint = Array.isArray(target) && target.length === 3 && target.every(function (value) { return typeof value === "number" && isFinite(value); }) ? target : null;
    if (!part || !part.isObject3D || !target || (!target.isObject3D && !targetPoint)) { throw new Error("attach needs a part, one of its anchor names, and a target part or anchor"); }
    var ownAnchor = part.anchor ? part.anchor(ownAnchorName) : null;
    if (!ownAnchor || ownAnchor === part) { throw new Error('attach: the part has no anchor named "' + ownAnchorName + '"'); }
    part.updateMatrixWorld(true); if (!targetPoint) { target.updateMatrixWorld(true); }
    var ownWorld = new THREE.Vector3().setFromMatrixPosition(ownAnchor.matrixWorld);
    var targetWorld = targetPoint ? new THREE.Vector3(targetPoint[0], targetPoint[1], targetPoint[2]) : new THREE.Vector3().setFromMatrixPosition(target.matrixWorld);
    var partWorld = new THREE.Vector3().setFromMatrixPosition(part.matrixWorld).add(targetWorld).sub(ownWorld);
    part.position.copy(part.parent ? part.parent.worldToLocal(partWorld) : partWorld);
    part.updateMatrixWorld(true);
    if (part.userData.baseScale) { part.userData.baseScale = part.scale.clone(); }
    if (!targetPoint) { part.userData.attachedTo = owningPart(target); }
    return part;
  }

  // inside(housing, part, where): put a part INSIDE a housing by construction. `where` is [x, y, z], each -1..1 (default
  // the middle): -1 is the floor / left wall / back, 1 the top / right wall / front. The part is shrunk if it is bigger
  // than the housing's interior and never placed through a wall, so it cannot stick out. Bad input is ignored.
  var HOUSING_WALL_ALLOWANCE = 0.14; // of the housing's size on each side: wall thickness plus a little air
  function inside(housing, part, where) {
    if (!housing || !housing.isObject3D || !part || !part.isObject3D || housing === part) { return part; }
    var weights = Array.isArray(where) ? [0, 1, 2].map(function (axis) { var value = Number(where[axis]); return isFinite(value) ? clampNumber(value, -1, 1) : 0; }) : [0, 0, 0];
    housing.updateMatrixWorld(true); part.updateMatrixWorld(true);
    var housingBox = new THREE.Box3().setFromObject(housing);
    var partBox = new THREE.Box3().setFromObject(part);
    if (housingBox.isEmpty() || partBox.isEmpty()) { return part; }
    var housingSize = housingBox.getSize(new THREE.Vector3()), partSize = partBox.getSize(new THREE.Vector3());
    var interiorHalf = housingSize.clone().multiplyScalar(0.5 - HOUSING_WALL_ALLOWANCE);
    var shrink = Math.min(1, interiorHalf.x * 2 / Math.max(partSize.x, 1e-6), interiorHalf.y * 2 / Math.max(partSize.y, 1e-6), interiorHalf.z * 2 / Math.max(partSize.z, 1e-6));
    if (shrink < 1) {
      part.scale.multiplyScalar(shrink);
      if (part.userData.baseScale) { part.userData.baseScale.multiplyScalar(shrink); }
      part.updateMatrixWorld(true);
      partBox = new THREE.Box3().setFromObject(part);
      partSize = partBox.getSize(new THREE.Vector3());
    }
    var room = interiorHalf.clone().sub(partSize.clone().multiplyScalar(0.5)).max(new THREE.Vector3(0, 0, 0));
    var target = housingBox.getCenter(new THREE.Vector3()).add(new THREE.Vector3(weights[0] * room.x, weights[1] * room.y, weights[2] * room.z));
    var delta = target.sub(partBox.getCenter(new THREE.Vector3()));
    var worldPosition = new THREE.Vector3().setFromMatrixPosition(part.matrixWorld).add(delta);
    part.position.copy(part.parent ? part.parent.worldToLocal(worldPosition) : worldPosition);
    part.updateMatrixWorld(true);
    if (part.userData.baseScale) { part.userData.baseScale = part.scale.clone(); }
    part.userData.attachedTo = owningPart(housing);
    return part;
  }

  // Parts that stick out of the housing they are meant to sit in. A part belongs to a see-through housing (chamber,
  // cabinet) when it was attach()ed to one of its anchors or its middle lies inside it. It escapes when its box leaves
  // the housing's box by more than `ratio` of the housing's size on any axis. Pipes, wires and ducts (they route out
  // of housings on purpose) and shafts (they stick out of what they drive) are not checked.
  var LEAVES_HOUSING_BY_DESIGN = { pipe: true, wire: true, duct: true, shaft: true, flame: true, jetPlume: true, airflow: true };
  // A part's world box, with any open-sector shell counted as the full round shell it was cut from.
  function closedBoxOf(part) {
    var box = new THREE.Box3().setFromObject(part);
    part.traverse(function (node) {
      var closed = node.isMesh && node.geometry && node.geometry.userData && node.geometry.userData.closedBounds;
      if (!closed) { return; }
      var localBox = new THREE.Box3(new THREE.Vector3(-closed.radius, closed.low, -closed.radius), new THREE.Vector3(closed.radius, closed.high, closed.radius));
      box.union(localBox.applyMatrix4(node.matrixWorld));
    });
    return box;
  }
  function escapingParts(parts, ratio) {
    var allowed = ratio === undefined ? 0.1 : ratio;
    var boxes = new Map();
    parts.forEach(function (part) { part.updateMatrixWorld(true); boxes.set(part, closedBoxOf(part)); });
    var escaping = [];
    // Casing segments laid end to end (a recipe's nacelle or core) are one housing: a part may sit across their joints.
    var segmentBoxes = {};
    parts.forEach(function (part) {
      var group = part.userData.segmentGroup;
      if (group) { segmentBoxes[group] = (segmentBoxes[group] || new THREE.Box3()).union(boxes.get(part)); }
    });
    parts.forEach(function (part) {
      if (LEAVES_HOUSING_BY_DESIGN[part.userData.kind] || String(part.userData.kind).indexOf("primitive:") === 0 && part.userData.seeThrough) { return; }
      var partBox = boxes.get(part);
      if (partBox.isEmpty()) { return; }
      var middle = partBox.getCenter(new THREE.Vector3());
      var escapes = parts.some(function (housing) {
        if (housing === part || !housing.userData.enclosure) { return false; }
        var housingBox = housing.userData.segmentGroup ? segmentBoxes[housing.userData.segmentGroup] : boxes.get(housing);
        if (housingBox.isEmpty()) { return false; }
        if (part.userData.attachedTo !== housing && !housingBox.containsPoint(middle)) { return false; }
        var housingSize = housingBox.getSize(new THREE.Vector3()), partSize = partBox.getSize(new THREE.Vector3());
        // A part that is bigger than a housing is not inside it (a casing around a smaller casing).
        if (part.userData.attachedTo !== housing && partSize.x * partSize.y * partSize.z >= housingSize.x * housingSize.y * housingSize.z) { return false; }
        return ["x", "y", "z"].some(function (axis) {
          var overshoot = Math.max(partBox.max[axis] - housingBox.max[axis], housingBox.min[axis] - partBox.min[axis], 0);
          return overshoot > allowed * housingSize[axis];
        });
      });
      if (escapes) { escaping.push(part); }
    });
    return escaping;
  }

  // Transparent enclosures (glass role, or ghosted) that have other parts inside them. A glass box around a machine
  // or an organ is the "diagram" look; the budget is 0 unless the real object is glass.
  function glassEnclosures(parts) {
    var boxes = new Map();
    parts.forEach(function (part) { part.updateMatrixWorld(true); boxes.set(part, new THREE.Box3().setFromObject(part)); });
    return parts.filter(function (part) {
      if (!part.userData.glass && !part.userData.isGhost) { return false; }
      var box = boxes.get(part);
      return !box.isEmpty() && parts.some(function (other) { return other !== part && !boxes.get(other).isEmpty() && box.containsPoint(boxes.get(other).getCenter(new THREE.Vector3())); });
    });
  }

  // Which parts are moving: a snapshot of every node's local matrix per part, taken twice with time between them.
  // snapshotMotion(parts) -> [{ kind, key }]; changedParts(before, after) -> kinds whose key differs.
  function snapshotMotion(parts) {
    return parts.map(function (part) {
      var numbers = [];
      part.traverse(function (node) {
        node.updateMatrix();
        node.matrix.elements.forEach(function (value) { numbers.push(Math.round(value * 10000)); });
      });
      return { kind: part.userData.kind, key: numbers.join(",") };
    });
  }
  function changedParts(before, after) {
    var kinds = [];
    before.forEach(function (entry, index) { if (after[index] && after[index].key !== entry.key) { kinds.push(entry.kind); } });
    return kinds;
  }

  function triangleCount(parts) {
    var total = 0;
    parts.forEach(function (part) {
      part.traverse(function (node) { if (node.isMesh) { total += (node.geometry.index ? node.geometry.index.count : node.geometry.attributes.position.count) / 3; } });
    });
    return Math.round(total);
  }

  function frameStatistics(deltas) {
    if (!deltas.length) { return { p50: 0, p95: 0, max: 0, count: 0 }; }
    var sorted = deltas.slice().sort(function (a, b) { return a - b; });
    function at(fraction) { return sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * fraction))]; }
    return { p50: at(0.5), p95: at(0.95), max: sorted[sorted.length - 1], count: sorted.length };
  }

  // Flow dots and arrowheads are sized from the scene, so they read the same on a small heart as on a big engine.
  function flowSizeScaleForRadius(sceneRadius) { return clampNumber(sceneRadius / 3, 0.3, 2.2); }

  // A flow path point that wanders far from every part is pulled back to just outside the parts' box.
  function clampPathToBounds(path, box, padding) {
    if (!box || box.isEmpty()) { return path; }
    return path.map(function (point) {
      return [clampNumber(point[0], box.min.x - padding, box.max.x + padding), clampNumber(point[1], box.min.y - padding, box.max.y + padding), clampNumber(point[2], box.min.z - padding, box.max.z + padding)];
    });
  }

  function applyMotion(part, motion, phase) {
    var data = part.userData;
    if (!data || !data.body) { return; }
    if (motion === "spin") {
      var spinners = data.spinners && data.spinners.length ? data.spinners : [{ object: data.body, ratio: 1 }];
      spinners.forEach(function (spinner) { spinner.object.rotation.y = phase * 2 * spinner.ratio; });
      (data.updaters || []).forEach(function (update) { update(phase); });
    } else if (motion === "oscillate") {
      if (data.oscillateScale) { data.body.scale.y = 1 + 0.2 * Math.sin(phase * 3); return; }
      var target = data.mover || data.body;
      var rest = data.mover ? data.restPositions.mover : null;
      var axis = data.oscillateAxis || "y";
      var offset = Math.sin(phase * 3) * data.moverAmplitude;
      if (rest) { target.position[axis] = rest[axis] + offset; } else { target.position[axis] = offset; }
    } else if (motion === "pulse") {
      // A heart runs its own cardiac cycle (atria, then ventricles, valves in step); everything else swells and relaxes.
      if (data.cardiac) { data.cardiac(phase); return; }
      data.body.scale.setScalar(1 + 0.07 * Math.sin(phase * 4));
    }
  }

  // ---- Flow: particles travelling along a path -----------------------------------------

  var FLOW_MEDIA = ["air", "liquid", "gas", "heat", "electric", "blood_red", "blood_blue"];
  var FLOW_LOOK = {
    air: { color: 0xf1f0ea, radius: 0.045, speed: 1.1, opacity: 0.85, wobble: 0 },
    liquid: { color: 0x0d9488, radius: 0.06, speed: 0.9, opacity: 1, wobble: 0 },
    gas: { color: 0xd6d4cc, radius: 0.1, speed: 0.75, opacity: 0.45, wobble: 0.06 },
    heat: { color: 0xe05a1e, radius: 0.07, speed: 0.7, opacity: 0.9, wobble: 0.08 },
    electric: { color: 0xd69624, radius: 0.04, speed: 2.2, opacity: 1, wobble: 0.02 },
    blood_red: { color: 0xef4444, radius: 0.05, speed: 0.9, opacity: 1, wobble: 0.02 },
    blood_blue: { color: 0x2563eb, radius: 0.05, speed: 0.9, opacity: 1, wobble: 0.02 }
  };

  function createFlow(rawPath, medium, rampOptions) {
    var look = FLOW_LOOK[medium] || FLOW_LOOK.air;
    // rampOptions { colorStart, colorEnd, rampFrom }: each marker's colour follows its place on the path (blue blood turning red in the lungs).
    var ramp = rampOptions && rampOptions.colorEnd !== undefined ? { start: new THREE.Color(rampOptions.colorStart), end: new THREE.Color(rampOptions.colorEnd), from: rampOptions.rampFrom || 0.6, scratch: new THREE.Color() } : null;
    var vectors = vectorsFrom((Array.isArray(rawPath) ? rawPath : []).map(cleanPoint).filter(Boolean).slice(0, 12));
    var sampler = polylineSampler(vectors);
    var length = sampler.totalLength;
    var particleCount = Math.round(clampNumber(length * 2.5, 6, 60));
    // Marker size follows the scene (setSizeScale), not this path: see flowSizeScaleForRadius.
    var sizeScale = 1;
    var group = new THREE.Group();
    // The markers are streaks, as in the reference: one instanced, stretched sphere per particle, turned along the path.
    // (Opaque round beads, a guide line and an arrow cone read as a diagram, not as motion.)
    var material = new THREE.MeshBasicMaterial({ color: ramp ? 0xffffff : look.color, transparent: true, opacity: look.opacity < 1 ? Math.min(look.opacity, 0.68) : 0.68, depthWrite: false });
    var streaks = new THREE.InstancedMesh(new THREE.SphereGeometry(look.radius, 10, 8), material, particleCount);
    streaks.frustumCulled = false; // the instances move; the base geometry's bounds would hide them
    streaks.userData.isFlowMarker = true;
    group.add(streaks);
    var STREAK_STRETCH = new THREE.Vector3(3.8, 0.38, 0.38);
    var alongX = new THREE.Vector3(1, 0, 0), streakQuaternion = new THREE.Quaternion(), streakScale = new THREE.Vector3(), streakMatrix = new THREE.Matrix4();
    var scratch = new THREE.Vector3();
    var ahead = new THREE.Vector3();
    var side = new THREE.Vector3();

    function update(timeMilliseconds) {
      var travelled = (timeMilliseconds / 1000) * look.speed / Math.max(length, 0.5);
      for (var particleIndex = 0; particleIndex < particleCount; particleIndex += 1) {
        var fraction = travelled + particleIndex / particleCount;
        sampler(fraction, scratch);
        if (look.wobble) {
          sampler(fraction + 0.01, ahead);
          side.subVectors(ahead, scratch).cross(new THREE.Vector3(0, 1, 0));
          if (side.lengthSq() < 1e-8) { side.set(0, 0, 1); }
          side.normalize().multiplyScalar(Math.sin(timeMilliseconds / 260 + particleIndex * 1.7) * look.wobble * sizeScale);
          scratch.add(side);
        }
        sampler(fraction + 0.012, ahead);
        ahead.sub(scratch);
        if (ahead.lengthSq() < 1e-10) { ahead.copy(alongX); }
        streakQuaternion.setFromUnitVectors(alongX, ahead.normalize());
        streakScale.copy(STREAK_STRETCH).multiplyScalar(sizeScale);
        streakMatrix.compose(scratch, streakQuaternion, streakScale);
        streaks.setMatrixAt(particleIndex, streakMatrix);
        if (ramp) {
          var along = ((fraction % 1) + 1) % 1, blend = clampNumber((along - ramp.from) / (1 - ramp.from), 0, 1);
          streaks.setColorAt(particleIndex, ramp.scratch.copy(ramp.start).lerp(ramp.end, blend * blend * (3 - 2 * blend)));
        }
      }
      if (ramp && streaks.instanceColor) { streaks.instanceColor.needsUpdate = true; }
      streaks.instanceMatrix.needsUpdate = true;
    }
    update(0);

    function dispose() {
      group.traverse(function (node) { if (node.geometry) { node.geometry.dispose(); } });
      streaks.dispose(); material.dispose();
    }
    function setSizeScale(scale) { sizeScale = scale; }
    return { group: group, particleCount: particleCount, update: update, dispose: dispose, setSizeScale: setSizeScale };
  }

  // ---- Shared shapes for the kinds below -------------------------------------------------

  // A closed vessel wall (outer + inner surface) with domed ends, as a lathe profile.
  function vesselShell(radius, height, wall, domeHeight) {
    var steps = 8;
    function outline(r, h, dome) {
      var bottom = domeProfile(r, -h / 2 + dome, dome, -1, steps).reverse();
      var top = domeProfile(r, h / 2 - dome, dome, 1, steps);
      return bottom.concat(top);
    }
    return shellProfile(outline(radius, height, domeHeight), outline(radius - wall, height - wall * 2, Math.max(domeHeight - wall, 0.02)));
  }

  // The outline around two pulleys/sprockets (centres at x = -distance/2 and +distance/2), counter-clockwise.
  function stadiumPoints(radiusA, radiusB, distance, arcSteps) {
    var slope = clampNumber((radiusA - radiusB) / distance, -0.98, 0.98);
    var alpha = Math.acos(slope);
    var result = [];
    for (var step = 0; step <= arcSteps; step += 1) { var angleB = -alpha + (2 * alpha) * (step / arcSteps); result.push([distance / 2 + radiusB * Math.cos(angleB), radiusB * Math.sin(angleB)]); }
    for (var stepA = 0; stepA <= arcSteps; stepA += 1) { var angleA = alpha + (TAU - 2 * alpha) * (stepA / arcSteps); result.push([-distance / 2 + radiusA * Math.cos(angleA), radiusA * Math.sin(angleA)]); }
    return result;
  }

  function gearGeometry(teeth, radius, thickness, boreRadius) {
    var rootRadius = radius * 0.84, pitch = TAU / teeth;
    var shape = new THREE.Shape();
    var profile = [[rootRadius, 0], [radius, 0.17], [radius, 0.43], [rootRadius, 0.6], [rootRadius, 0.82]];
    for (var tooth = 0; tooth < teeth; tooth += 1) {
      profile.forEach(function (pair, index) {
        var angle = (tooth + pair[1]) * pitch;
        var x = Math.cos(angle) * pair[0], y = Math.sin(angle) * pair[0];
        if (tooth === 0 && index === 0) { shape.moveTo(x, y); } else { shape.lineTo(x, y); }
      });
    }
    if (boreRadius > 0.02) { var hole = new THREE.Path(); hole.absarc(0, 0, boreRadius, 0, TAU, true); shape.holes.push(hole); }
    var geometry = new THREE.ExtrudeGeometry(shape, { depth: thickness, bevelEnabled: false, curveSegments: 24 });
    geometry.translate(0, 0, -thickness / 2);
    geometry.rotateX(-HALF_PI);
    return geometry;
  }

  function spiralRibbon(radius, turns, thickness, height) {
    var count = Math.round(turns * 26), start = radius * 0.08, growth = (radius - start) / (turns * TAU);
    var outer = [], inner = [];
    for (var index = 0; index <= count; index += 1) {
      var angle = (index / count) * turns * TAU, middle = start + growth * angle;
      outer.push(new THREE.Vector2(Math.cos(angle) * (middle + thickness / 2), Math.sin(angle) * (middle + thickness / 2)));
      inner.push(new THREE.Vector2(Math.cos(angle) * Math.max(middle - thickness / 2, 0.001), Math.sin(angle) * Math.max(middle - thickness / 2, 0.001)));
    }
    var geometry = new THREE.ExtrudeGeometry(new THREE.Shape(outer.concat(inner.reverse())), { depth: height, bevelEnabled: false, curveSegments: 4 });
    geometry.translate(0, 0, -height / 2);
    geometry.rotateX(-HALF_PI);
    return geometry;
  }

  var yAxis = new THREE.Vector3(0, 1, 0);

  // A hollow sphere wall as a closed lathe profile (outer surface pole to pole, then the inner surface back).
  function sphereShellProfile(radius, innerRadius) {
    var outer = [], inner = [], steps = 14;
    for (var step = 0; step <= steps; step += 1) {
      var angle = Math.PI * step / steps;
      outer.push([radius * Math.sin(angle), -radius * Math.cos(angle)]);
      inner.push([innerRadius * Math.sin(angle), -innerRadius * Math.cos(angle)]);
    }
    return shellProfile(outer, inner);
  }

  // ---- Visualize Engine A kit: open-sector shells, airfoil blades, shader flame and flow -----------------
  // Ported from Aaryan1524/Visualize (MIT, see THIRD_PARTY_NOTICES.md): its cutawayCylinder, bladeRing,
  // combustorRing, jetPlume and airVolume primitives. A housing is built OPEN toward the camera (a revolved wall
  // with a wedge left out and flat cut faces), not cut by a boolean afterwards, so it is clean, cheap and exact.

  var OPEN_SECTOR_DEGREES = 130;
  // The middle of the opening, in the part's own frame (angle from local +z around local y), per kind axis:
  // after the axis turn it points toward the default camera (front, a little up or to the right).
  // Derived from the hero direction so cuts face the camera: an axis-y shell opens toward the camera's side, an axis-x
  // shell (turned about z) toward its up and front, an axis-z shell (turned about x) as close to it as a sideways
  // opening can get.
  var FACING_ANGLE_BY_AXIS = {
    y: Math.atan2(HERO_VIEW_DIRECTION.x, HERO_VIEW_DIRECTION.z),
    x: -Math.atan2(HERO_VIEW_DIRECTION.y, HERO_VIEW_DIRECTION.z),
    z: Math.atan2(HERO_VIEW_DIRECTION.x, -HERO_VIEW_DIRECTION.y)
  };

  function polygonArea(points) {
    var area = 0;
    for (var index = 0; index < points.length; index += 1) {
      var next = points[(index + 1) % points.length];
      area += points[index][0] * next[1] - next[0] * points[index][1];
    }
    return area / 2;
  }

  // Ear clipping for a simple counter-clockwise polygon (a wall cross-section is concave and may touch the axis).
  function triangulatePolygon(points) {
    var remaining = points.map(function (unused, index) { return index; }), triangles = [], guard = 0;
    function cross(a, b, c) { return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]); }
    function covers(point, a, b, c) { return cross(a, b, point) >= -1e-9 && cross(b, c, point) >= -1e-9 && cross(c, a, point) >= -1e-9; }
    while (remaining.length > 3 && guard < 20000) {
      guard += 1;
      var clipped = false;
      for (var position = 0; position < remaining.length && !clipped; position += 1) {
        var previousIndex = remaining[(position + remaining.length - 1) % remaining.length], currentIndex = remaining[position], nextIndex = remaining[(position + 1) % remaining.length];
        var a = points[previousIndex], b = points[currentIndex], c = points[nextIndex];
        if (cross(a, b, c) <= 1e-12) { continue; }
        var blocked = false;
        for (var other = 0; other < remaining.length && !blocked; other += 1) {
          var otherIndex = remaining[other];
          if (otherIndex !== previousIndex && otherIndex !== currentIndex && otherIndex !== nextIndex && covers(points[otherIndex], a, b, c)) { blocked = true; }
        }
        if (blocked) { continue; }
        triangles.push([previousIndex, currentIndex, nextIndex]); remaining.splice(position, 1); clipped = true;
      }
      if (!clipped) {
        var flat = -1;
        for (var scan = 0; scan < remaining.length && flat < 0; scan += 1) {
          if (Math.abs(cross(points[remaining[(scan + remaining.length - 1) % remaining.length]], points[remaining[scan]], points[remaining[(scan + 1) % remaining.length]])) <= 1e-9) { flat = scan; }
        }
        if (flat >= 0) { remaining.splice(flat, 1); } else { for (var fan = 1; fan + 1 < remaining.length; fan += 1) { triangles.push([remaining[0], remaining[fan], remaining[fan + 1]]); } remaining = []; }
      }
    }
    if (remaining.length === 3) { triangles.push([remaining[0], remaining[1], remaining[2]]); }
    return triangles;
  }

  // Revolve a closed wall profile ([radius, y] points) about local y, leaving an opening of openDeg degrees centred
  // on the angle `facing`. Each profile edge is its own strip (crisp normals) and the two cut faces are flat.
  function openShell(rawProfile, options) {
    var settings = options || {};
    var profile = [];
    (Array.isArray(rawProfile) ? rawProfile : []).forEach(function (pair) {
      var last = profile[profile.length - 1];
      if (!last || Math.abs(last[0] - pair[0]) + Math.abs(last[1] - pair[1]) > 1e-6) { profile.push([Number(pair[0]) || 0, Number(pair[1]) || 0]); }
    });
    if (profile.length > 2 && Math.abs(profile[0][0] - profile[profile.length - 1][0]) + Math.abs(profile[0][1] - profile[profile.length - 1][1]) <= 1e-6) { profile.pop(); }
    if (profile.length < 3) { profile = [[0.5, -0.5], [1, -0.5], [1, 0.5], [0.5, 0.5]]; }
    if (polygonArea(profile) < 0) { profile.reverse(); }
    var openDeg = clampNumber(typeof settings.openDeg === "number" && isFinite(settings.openDeg) ? settings.openDeg : OPEN_SECTOR_DEGREES, 0, 340);
    var gap = openDeg > 0.5 ? openDeg * Math.PI / 180 : 0;
    var facing = typeof settings.facing === "number" && isFinite(settings.facing) ? settings.facing : 0;
    var fullSegments = Math.max(12, Math.round(typeof settings.segments === "number" && isFinite(settings.segments) ? settings.segments : 48));
    var segments = Math.max(3, Math.ceil(fullSegments * (TAU - gap) / TAU));
    var startAngle = gap ? facing + gap / 2 : 0, sweep = TAU - gap;
    var positions = [], normals = [], indices = [];
    function addVertex(radius, y, angle, normalRadius, normalY, normalX, normalZ) {
      var sine = Math.sin(angle), cosine = Math.cos(angle);
      positions.push(radius * sine, y, radius * cosine);
      if (normalX !== undefined) { normals.push(normalX, normalY, normalZ); } else { normals.push(normalRadius * sine, normalY, normalRadius * cosine); }
      return positions.length / 3 - 1;
    }
    for (var edge = 0; edge < profile.length; edge += 1) {
      var from = profile[edge], to = profile[(edge + 1) % profile.length];
      var deltaRadius = to[0] - from[0], deltaY = to[1] - from[1], length = Math.hypot(deltaRadius, deltaY);
      if (length < 1e-9 || (from[0] < 1e-9 && to[0] < 1e-9)) { continue; }
      var normalRadius = deltaY / length, normalY = -deltaRadius / length;
      var strip = [];
      for (var step = 0; step <= segments; step += 1) {
        var angle = startAngle + sweep * step / segments;
        strip.push([addVertex(from[0], from[1], angle, normalRadius, normalY), addVertex(to[0], to[1], angle, normalRadius, normalY)]);
      }
      for (var cell = 0; cell < segments; cell += 1) {
        var a = strip[cell][0], b = strip[cell][1], c = strip[cell + 1][0], d = strip[cell + 1][1];
        if (to[0] >= 1e-9) { indices.push(a, d, b); }
        if (from[0] >= 1e-9) { indices.push(a, c, d); }
      }
    }
    if (gap) {
      var capTriangles = triangulatePolygon(profile);
      [startAngle, startAngle + sweep].forEach(function (angle, side) {
        var normalX = side === 0 ? -Math.cos(angle) : Math.cos(angle), normalZ = side === 0 ? Math.sin(angle) : -Math.sin(angle);
        var capIndex = profile.map(function (pair) { return addVertex(pair[0], pair[1], angle, 0, 0, normalX, normalZ); });
        capTriangles.forEach(function (triangle) {
          if (side === 0) { indices.push(capIndex[triangle[0]], capIndex[triangle[1]], capIndex[triangle[2]]); } else { indices.push(capIndex[triangle[0]], capIndex[triangle[2]], capIndex[triangle[1]]); }
        });
      });
    }
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    geometry.setAttribute("normal", new THREE.Float32BufferAttribute(normals, 3));
    geometry.setAttribute("uv", new THREE.Float32BufferAttribute(new Float32Array(positions.length / 3 * 2), 2));
    geometry.setIndex(indices);
    // The box of the same shell closed all the way round, in its own frame: the opening takes the wall away on one side,
    // which would otherwise shrink the housing's box and make a part sitting inside look as if it stuck out.
    var closedRadius = 0, closedLow = Infinity, closedHigh = -Infinity;
    profile.forEach(function (pair) { closedRadius = Math.max(closedRadius, pair[0]); closedLow = Math.min(closedLow, pair[1]); closedHigh = Math.max(closedHigh, pair[1]); });
    geometry.userData.closedBounds = { radius: closedRadius, low: closedLow, high: closedHigh };
    return geometry;
  }

  // A twisted, tapered NACA-style blade: root at radius rootRadius along local +x, chord along y, thickness along z.
  function airfoilBladeGeometry(rootRadius, tipRadius, chord, thickness, pitchDegrees, twistDegrees) {
    var spanSteps = 8, halfProfile = 7, ringPoints = halfProfile * 2, profileU = [], profileV = [];
    function halfThickness(fraction) {
      var x = clampNumber(fraction, 0, 1);
      return 5 * (0.2969 * Math.sqrt(x) - 0.126 * x - 0.3516 * x * x + 0.2843 * x * x * x - 0.1015 * x * x * x * x);
    }
    function camber(fraction) { var x = clampNumber(fraction, 0, 1); return 0.065 * 4 * x * (1 - x); }
    for (var upper = 0; upper < halfProfile; upper += 1) {
      var upperFraction = 0.5 * (1 - Math.cos(Math.PI * upper / halfProfile));
      profileU.push(upperFraction - 0.5); profileV.push(camber(upperFraction) + Math.max(0.08, halfThickness(upperFraction)) * 0.5);
    }
    for (var lower = 0; lower < halfProfile; lower += 1) {
      var lowerFraction = 0.5 * (1 + Math.cos(Math.PI * lower / halfProfile));
      profileU.push(lowerFraction - 0.5); profileV.push(camber(lowerFraction) - Math.max(0.08, halfThickness(lowerFraction)) * 0.5);
    }
    var positions = [], indices = [];
    function station(fraction) {
      var radius = rootRadius + (tipRadius - rootRadius) * fraction;
      var localChord = chord * (0.86 + 0.2 * Math.sin(fraction * Math.PI) - 0.06 * fraction), localThickness = thickness * (1.15 - 0.5 * fraction);
      var angle = (pitchDegrees + twistDegrees * fraction) * Math.PI / 180, cosine = Math.cos(angle), sine = Math.sin(angle);
      var points = [];
      for (var point = 0; point < ringPoints; point += 1) {
        var alongChord = profileU[point] * localChord, acrossChord = profileV[point] * localThickness;
        points.push([radius, alongChord * cosine - acrossChord * sine, -(alongChord * sine + acrossChord * cosine)]);
      }
      return points;
    }
    var rings = [];
    for (var span = 0; span <= spanSteps; span += 1) {
      var row = [];
      station(span / spanSteps).forEach(function (point) { row.push(positions.length / 3); positions.push(point[0], point[1], point[2]); });
      rings.push(row);
    }
    for (var strip = 0; strip < spanSteps; strip += 1) {
      for (var around = 0; around < ringPoints; around += 1) {
        var next = (around + 1) % ringPoints;
        var a = rings[strip][around], b = rings[strip][next], c = rings[strip + 1][around], d = rings[strip + 1][next];
        indices.push(a, c, d, a, d, b);
      }
    }
    [0, 1].forEach(function (end) {
      var points = station(end), centerX = 0, centerY = 0, centerZ = 0;
      points.forEach(function (point) { centerX += point[0] / ringPoints; centerY += point[1] / ringPoints; centerZ += point[2] / ringPoints; });
      var center = positions.length / 3; positions.push(centerX, centerY, centerZ);
      var ringStart = positions.length / 3;
      points.forEach(function (point) { positions.push(point[0], point[1], point[2]); });
      for (var edge = 0; edge < ringPoints; edge += 1) {
        var following = (edge + 1) % ringPoints;
        if (end === 0) { indices.push(center, ringStart + edge, ringStart + following); } else { indices.push(center, ringStart + following, ringStart + edge); }
      }
    });
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    geometry.setIndex(indices);
    geometry.computeVertexNormals();
    geometry.setAttribute("uv", new THREE.Float32BufferAttribute(new Float32Array(positions.length / 3 * 2), 2));
    return geometry;
  }

  // A surface of revolution about local y whose radius follows radiusAt(0..1), with the attributes the flow shaders read:
  // uv.x runs along the axis, uv.y around it, aTheta is the angle (x = r sin, z = r cos).
  function flowSurfaceGeometry(length, radiusAt, alongSteps, aroundSteps) {
    var positions = [], uvs = [], thetas = [], indices = [], rowSize = aroundSteps + 1;
    for (var along = 0; along <= alongSteps; along += 1) {
      var fraction = along / alongSteps, radius = Math.max(0.004, radiusAt(fraction));
      for (var around = 0; around <= aroundSteps; around += 1) {
        var theta = around / aroundSteps * TAU;
        positions.push(radius * Math.sin(theta), -length / 2 + fraction * length, radius * Math.cos(theta));
        uvs.push(fraction, around / aroundSteps); thetas.push(theta);
      }
    }
    for (var row = 0; row < alongSteps; row += 1) {
      for (var column = 0; column < aroundSteps; column += 1) {
        var a = row * rowSize + column, b = a + 1, c = (row + 1) * rowSize + column, d = c + 1;
        indices.push(a, c, b, b, c, d);
      }
    }
    var geometry = new THREE.BufferGeometry();
    geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
    geometry.setAttribute("uv", new THREE.Float32BufferAttribute(uvs, 2));
    geometry.setAttribute("aTheta", new THREE.Float32BufferAttribute(thetas, 1));
    geometry.setIndex(indices);
    geometry.computeVertexNormals();
    return geometry;
  }

  var FLOW_NOISE_GLSL = [
    "float hash3(vec3 p) { p = fract(p * 0.3183099 + vec3(0.11, 0.17, 0.23)); p *= 17.0; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }",
    "float noise3(vec3 x) {",
    "  vec3 i = floor(x); vec3 f = fract(x); f = f * f * (3.0 - 2.0 * f);",
    "  return mix(mix(mix(hash3(i), hash3(i + vec3(1,0,0)), f.x), mix(hash3(i + vec3(0,1,0)), hash3(i + vec3(1,1,0)), f.x), f.y),",
    "             mix(mix(hash3(i + vec3(0,0,1)), hash3(i + vec3(1,0,1)), f.x), mix(hash3(i + vec3(0,1,1)), hash3(i + vec3(1,1,1)), f.x), f.y), f.z);",
    "}",
    "float fbm(vec3 p) { float v = 0.0; float a = 0.55; for (int i = 0; i < 3; i++) { v += a * noise3(p); p = p * 2.1 + vec3(1.7, 3.1, 2.3); a *= 0.5; } return v; }"
  ].join("\n");

  var FLAME_VERTEX = [
    "varying vec2 vUv; varying vec3 vNormalView; uniform float uTime; uniform float uPhase; uniform float uIntensity;",
    "void main() {",
    "  vUv = uv; vec3 displaced = position;",
    "  float tip = smoothstep(0.12, 0.95, uv.y);",
    "  displaced.x += sin(uv.y * 14.0 - uTime * 11.0 + uPhase) * 0.05 * tip * uIntensity;",
    "  displaced.z += cos(uv.y * 9.5 - uTime * 8.0 + uPhase * 1.7) * 0.04 * tip * uIntensity;",
    "  vNormalView = normalize(normalMatrix * normal);",
    "  gl_Position = projectionMatrix * modelViewMatrix * vec4(displaced, 1.0);",
    "}"
  ].join("\n");
  var FLAME_FRAGMENT = [
    "varying vec2 vUv; varying vec3 vNormalView; uniform float uTime; uniform float uPhase; uniform float uIntensity; uniform float uOpacity;",
    "void main() {",
    "  float axial = clamp(vUv.y, 0.0, 1.0);",
    "  float coreMask = pow(clamp(abs(normalize(vNormalView).z), 0.0, 1.0), 0.92);",
    "  float wisp = 0.76 + 0.24 * sin(axial * 20.0 - uTime * 14.0 + uPhase + vUv.x * 12.566);",
    "  float wisp2 = 0.85 + 0.15 * cos(axial * 11.0 - uTime * 9.0 + uPhase * 2.1);",
    "  vec3 whiteGold = vec3(1.0, 0.94, 0.72); vec3 amber = vec3(1.0, 0.44, 0.06); vec3 ember = vec3(0.88, 0.16, 0.04);",
    "  vec3 col = mix(whiteGold, amber, smoothstep(0.05, 0.36, axial));",
    "  col = mix(col, ember, smoothstep(0.36, 0.88, axial));",
    "  col = mix(col, whiteGold, pow(coreMask, 2.6) * (1.0 - smoothstep(0.08, 0.48, axial)) * 0.68);",
    "  float alpha = coreMask * smoothstep(0.0, 0.10, axial) * (1.0 - smoothstep(0.56, 1.0, axial)) * wisp * wisp2 * uOpacity * clamp(0.56 + 0.50 * uIntensity, 0.32, 1.25);",
    "  if (alpha < 0.01) discard;",
    "  gl_FragColor = vec4(col * (0.96 + 0.28 * uIntensity), clamp(alpha, 0.0, 0.96));",
    "}"
  ].join("\n");

  var PLUME_VERTEX = [
    "attribute float aTheta; varying vec2 vUv; varying float vTheta; varying vec3 vNormalView;",
    "uniform float uTime; uniform float uIntensity; uniform float uFlutter;",
    "void main() {",
    "  vUv = uv; vTheta = aTheta; vec3 pos = position;",
    "  float t = uv.x;",
    "  float turbulence = smoothstep(0.12, 0.95, t) * uFlutter * (0.65 + 0.55 * uIntensity);",
    "  float displacement = (sin(t * 16.0 - uTime * 15.0 + aTheta * 2.0) * 0.6 + cos(t * 24.0 - uTime * 21.0 - aTheta * 3.0) * 0.4) * turbulence;",
    "  pos.x += sin(aTheta) * displacement; pos.z += cos(aTheta) * displacement;",
    "  vNormalView = normalize(normalMatrix * normal);",
    "  gl_Position = projectionMatrix * modelViewMatrix * vec4(pos, 1.0);",
    "}"
  ].join("\n");
  var PLUME_FRAGMENT = [
    "varying vec2 vUv; varying float vTheta; varying vec3 vNormalView;",
    "uniform float uTime; uniform float uIntensity; uniform float uOpacity; uniform float uIsCore; uniform float uMachFreq;",
    FLOW_NOISE_GLSL,
    "void main() {",
    "  float t = clamp(vUv.x, 0.0, 1.0);",
    "  float coreVolume = pow(abs(normalize(vNormalView).z), mix(1.15, 1.65, uIsCore));",
    "  vec3 coordinate = vec3(t * 5.5 - uTime * 5.2, sin(vTheta) * 2.2, cos(vTheta) * 2.2);",
    "  float turbulenceMask = mix(0.68, 1.28, fbm(coordinate) * 0.65 + fbm(coordinate * 1.9 + vec3(-uTime * 3.4, 1.2, 2.4)) * 0.35);",
    "  float shock = pow(max(0.0, sin(t * uMachFreq * 3.14159 - uTime * 2.6)), 2.6) * smoothstep(0.04, 0.16, t) * (1.0 - smoothstep(0.45, 0.88, t)) * clamp(uIntensity * 0.72, 0.15, 1.35);",
    "  vec3 white = vec3(1.0, 0.96, 0.80); vec3 orange = vec3(1.0, 0.42, 0.06); vec3 crimson = vec3(0.86, 0.12, 0.05); vec3 darkRed = vec3(0.58, 0.07, 0.04);",
    "  vec3 outerColor = mix(orange, crimson, smoothstep(0.06, 0.52, t)); outerColor = mix(outerColor, darkRed, smoothstep(0.55, 0.96, t)); outerColor = mix(outerColor, white, shock * 0.38 * coreVolume);",
    "  vec3 innerColor = mix(white, orange, smoothstep(0.05, 0.58, t)); innerColor = mix(innerColor, crimson, smoothstep(0.54, 0.95, t)); innerColor = mix(innerColor, white, shock * 0.78);",
    "  vec3 col = mix(outerColor, innerColor, uIsCore);",
    "  float tailFade = pow(max(0.0, 1.0 - smoothstep(0.28, 1.0, t)), mix(1.05, 1.35, uIsCore));",
    "  float alpha = coreVolume * smoothstep(0.0, 0.08, t) * tailFade * turbulenceMask * uOpacity * clamp(0.45 + 0.55 * uIntensity, 0.25, 1.45) + shock * coreVolume * 0.28 * uOpacity;",
    "  if (alpha < 0.008) discard;",
    "  gl_FragColor = vec4(col, clamp(alpha, 0.0, mix(0.88, 0.96, uIsCore)));",
    "}"
  ].join("\n");

  var AIR_VERTEX = [
    "attribute float aTheta; varying vec2 vUv; varying float vTheta; varying vec3 vNormalView;",
    "void main() { vUv = uv; vTheta = aTheta; vNormalView = normalize(normalMatrix * normal); gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }"
  ].join("\n");
  var AIR_FRAGMENT = [
    "varying vec2 vUv; varying float vTheta; varying vec3 vNormalView;",
    "uniform float uTime; uniform float uOpacity; uniform float uLayerPhase; uniform float uSwirl; uniform vec3 uColor; uniform vec3 uSecondary;",
    FLOW_NOISE_GLSL,
    "void main() {",
    "  float t = clamp(vUv.x, 0.0, 1.0);",
    "  float theta = vTheta + t * uSwirl;",
    "  vec3 coordinate = vec3(t * 3.4 - uTime * 1.15 + uLayerPhase * 2.1, sin(theta) * 1.65 + uLayerPhase, cos(theta) * 1.65 - uLayerPhase);",
    "  float warp = fbm(coordinate * 0.9);",
    "  float mist = fbm(coordinate + vec3(warp * 0.65, (warp - 0.5) * 0.75, (0.5 - warp) * 0.75));",
    "  float silk = fbm(vec3(t * 2.0 - uTime * 1.65, sin(theta) * 3.4, cos(theta) * 3.4));",
    "  float density = smoothstep(0.24, 0.84, mist * 0.64 + silk * 0.44);",
    "  float opticalDepth = mix(1.22, 0.28, pow(abs(normalize(vNormalView).z), 1.15));",
    "  float endFade = smoothstep(0.0, 0.16, t) * (1.0 - smoothstep(0.74, 1.0, t));",
    "  vec3 col = mix(uColor, uSecondary, clamp(silk * 0.52, 0.0, 1.0));",
    "  float alpha = density * opticalDepth * endFade * uOpacity;",
    "  if (alpha < 0.006) discard;",
    "  gl_FragColor = vec4(col, clamp(alpha, 0.0, 0.52));",
    "}"
  ].join("\n");

  // Every shader part is one of the palette roles for the rest of the page (ghosting, metrics); the colours inside the
  // shader are the Visualize thermal gradients.
  function shaderMaterial(role, vertexShader, fragmentShader, uniforms, side) {
    var material = new THREE.ShaderMaterial({ vertexShader: vertexShader, fragmentShader: fragmentShader, uniforms: uniforms, transparent: true, depthWrite: false, side: side || THREE.DoubleSide });
    material.userData.role = role;
    material.userData.isShader = true;
    return material;
  }

  var FLOW_COLORS = {
    cold: [new THREE.Color(0x2563eb), new THREE.Color(0x60a5fa)],
    hot: [new THREE.Color(0xef4444), new THREE.Color(0xfdba74)],
    fluid: [new THREE.Color(0x0d9488), new THREE.Color(0x5eead4)]
  };

  // A flame mesh (lathe, tip at +y) with the Visualize shader. `baseY` is where the flame starts along y.
  function flameMesh(radius, length, baseY, phase, intensity) {
    var profile = [], steps = 12;
    for (var step = 0; step <= steps; step += 1) {
      var t = step / steps;
      profile.push(new THREE.Vector2(Math.max(0.002, radius * 1.28 * Math.sin(Math.pow(t, 0.52) * Math.PI)), t * length));
    }
    var material = shaderMaterial("hot", FLAME_VERTEX, FLAME_FRAGMENT, { uTime: { value: 0 }, uPhase: { value: phase }, uIntensity: { value: intensity }, uOpacity: { value: 0.92 } });
    var mesh = new THREE.Mesh(new THREE.LatheGeometry(profile, 16), material);
    mesh.position.y = baseY; mesh.renderOrder = 5;
    return mesh;
  }

  // ===========================================================================
  // Mechanical
  // ===========================================================================

  define("gear", {
    axis: "z", defaultMotion: "spin", anchors: ["hub", "tooth", "rim"],
    params: { teeth: integer(16, 6, 48), radius: number(1, 0.3, 3), thickness: number(0.3, 0.1, 1.5), bore: number(0.2, 0, 0.55) },
    build: function (c, p) {
      var rootRadius = p.radius * 0.84;
      var hubOuter = Math.min(Math.max(p.radius * p.bore * 1.7, p.radius * 0.3), rootRadius * 0.8);
      var boreRadius = Math.min(p.radius * p.bore, hubOuter * 0.7);
      var rotor = c.spinner(1);
      rotor.add(new THREE.Mesh(gearGeometry(p.teeth, p.radius, p.thickness, boreRadius), c.main("metal")));
      rotor.add(latheMesh(ringProfile(Math.max(boreRadius, 0.001), hubOuter, p.thickness * 0.65), c.m("dark"), 32));
      c.anchor("hub", 0, 0, 0, rotor); c.anchor("tooth", p.radius, 0, 0, rotor); c.anchor("rim", 0, 0, rootRadius, rotor);
    }
  });

  define("bladeRing", {
    axis: "z", defaultMotion: "spin", anchors: ["hub", "blade", "tip"],
    params: { blades: integer(12, 2, 40), radius: number(1.2, 0.4, 3), twist: number(0.6, 0, 1.2), hub: number(0.22, 0.1, 0.5), nose: flag(false), shroud: flag(false), tone: choice("shell", ["shell", "body", "metal", "dark"]), hubTone: choice("dark", ["shell", "body", "metal", "dark"]) },
    build: function (c, p) {
      var rotor = c.spinner(1);
      var hubRadius = p.radius * p.hub, span = p.radius - hubRadius * 0.9;
      // Real airfoil blades (twisted, tapered, pitched), as many as the count asks for, merged into one mesh.
      var chord = Math.min(span * 0.45, TAU * (hubRadius + span * 0.5) / p.blades * 1.1);
      var hubLength = Math.max(chord * 1.1, p.radius * 0.2);
      rotor.add(cylinderMesh(hubRadius, hubRadius, hubLength, c.m(p.hubTone), 32));
      if (p.nose) {
        // On axis x the air flows toward +x, so the spinner points upstream (-x); on the other axes it points along +y.
        var noseLength = Math.max(hubRadius * 1.6, p.radius * 0.5), noseSide = p.axis === "x" ? -1 : 1, ogive = [];
        for (var step = 0; step <= 16; step += 1) { var t = step / 16; ogive.push([Math.max(0.001, hubRadius * Math.pow(t, 0.62)), noseSide * (hubLength / 2 + noseLength * (1 - t))]); }
        rotor.add(latheMesh(ogive, c.m("dark"), 32));
      }
      var bladeGeometry = airfoilBladeGeometry(hubRadius * 0.9, p.radius, chord, chord * 0.13, 24, p.twist * 50);
      var placements = [];
      for (var index = 0; index < p.blades; index += 1) { placements.push(new THREE.Matrix4().makeRotationY(index / p.blades * TAU)); }
      rotor.add(mergeCopies(bladeGeometry, placements, c.main(p.tone)));
      if (p.shroud) { c.body.add(c.openShell(ringProfile(p.radius * 1.05, p.radius * 1.12, Math.max(chord * 0.6, p.radius * 0.14)), c.m("body"), 56)); }
      c.anchor("hub", 0, 0, 0, rotor); c.anchor("blade", hubRadius + span * 0.5, 0, 0, rotor); c.anchor("tip", p.radius, 0, 0, rotor);
    }
  });

  define("turbineDisc", {
    axis: "z", defaultMotion: "spin", anchors: ["hub", "blades", "rim"],
    params: { radius: number(1.3, 0.5, 3), blades: integer(40, 12, 80), thickness: number(0.22, 0.1, 0.6), bladeLength: number(0.3, 0.08, 0.6) },
    build: function (c, p) {
      var R = p.radius, h = p.thickness / 2;
      var rotor = c.spinner(1);
      rotor.add(latheMesh([[0, -h * 1.4], [0.2 * R, -h * 1.4], [0.3 * R, -h * 0.5], [0.9 * R, -h * 0.4], [R, -h * 0.5], [R, h * 0.5], [0.9 * R, h * 0.4], [0.3 * R, h * 0.5], [0.2 * R, h * 1.4], [0, h * 1.4]], c.main("metal"), 56));
      var chord = Math.min((TAU * R) / p.blades * 0.9, 0.3);
      var bladeGeometry = new THREE.BoxGeometry(p.bladeLength, p.thickness * 0.9, chord);
      var bladeMaterial = c.m("accent");
      for (var index = 0; index < p.blades; index += 1) {
        var pivot = new THREE.Group();
        pivot.rotation.y = (index / p.blades) * TAU;
        var blade = new THREE.Mesh(bladeGeometry, bladeMaterial);
        blade.position.x = R + p.bladeLength / 2 - 0.02; blade.rotation.x = 0.5;
        pivot.add(blade); rotor.add(pivot);
      }
      c.anchor("hub", 0, 0, 0, rotor); c.anchor("blades", R + p.bladeLength * 0.5, 0, 0, rotor); c.anchor("rim", R, 0, 0, rotor);
    }
  });

  define("shaft", {
    axis: "x", defaultMotion: "spin", anchors: ["end_a", "end_b", "middle"],
    params: { length: number(3, 0.5, 10), radius: number(0.12, 0.04, 0.5), collars: integer(2, 0, 4), keyway: flag(true) },
    build: function (c, p) {
      var L = p.length, r = p.radius;
      var rotor = c.spinner(1);
      rotor.add(latheMesh([[0, -L / 2], [r * 0.85, -L / 2], [r, -L / 2 + r * 0.15], [r, L / 2 - r * 0.15], [r * 0.85, L / 2], [0, L / 2]], c.main("dark"), 28));
      for (var index = 0; index < p.collars; index += 1) {
        rotor.add(place(latheMesh(ringProfile(r * 0.9, r * 1.5, 0.06), c.m("dark"), 28), 0, -L / 2 + L * (index + 1) / (p.collars + 1), 0));
      }
      if (p.keyway) { rotor.add(place(boxMesh(r * 0.35, L * 0.25, r * 0.35, c.m("body")), r, -L / 2 + L * 0.2, 0)); }
      c.anchor("end_a", 0, -L / 2, 0, rotor); c.anchor("end_b", 0, L / 2, 0, rotor); c.anchor("middle", 0, 0, 0, rotor);
    }
  });

  define("bearing", {
    axis: "z", defaultMotion: "spin", anchors: ["inner_ring", "outer_ring", "ball"],
    params: { radius: number(0.6, 0.2, 1.5), width: number(0.3, 0.1, 0.8), balls: integer(8, 5, 16) },
    build: function (c, p) {
      var R = p.radius, halfWidth = p.width / 2;
      c.body.add(latheMesh(ringProfile(0.8 * R, R, halfWidth), c.main("metal"), 40));
      var inner = c.spinner(1);
      inner.add(latheMesh(ringProfile(0.42 * R, 0.62 * R, halfWidth), c.m("metal"), 40));
      var orbit = c.spinner(0.4);
      var ballGeometry = new THREE.SphereGeometry(0.085 * R, 14, 10);
      for (var index = 0; index < p.balls; index += 1) {
        var angle = (index / p.balls) * TAU;
        orbit.add(place(new THREE.Mesh(ballGeometry, c.m("shell")), Math.cos(angle) * 0.71 * R, 0, Math.sin(angle) * 0.71 * R));
      }
      var cage = new THREE.Mesh(new THREE.TorusGeometry(0.71 * R, 0.015 * R, 8, 36), c.m("accent"));
      cage.rotation.x = HALF_PI; orbit.add(cage);
      c.anchor("inner_ring", 0.52 * R, 0, 0, inner); c.anchor("outer_ring", 0.9 * R, 0, 0); c.anchor("ball", 0.71 * R, 0, 0, orbit);
    }
  });

  define("spring", {
    axis: "y", defaultMotion: "oscillate", anchors: ["top", "bottom", "coil"],
    params: { coils: integer(8, 3, 20), radius: number(0.3, 0.1, 1), length: number(2, 0.5, 5), wire: number(0.04, 0.01, 0.08) },
    build: function (c, p) {
      var helix = new THREE.Curve();
      helix.getPoint = function (t, target) {
        var angle = t * p.coils * TAU;
        return (target || new THREE.Vector3()).set(Math.cos(angle) * p.radius, -p.length / 2 + t * p.length, Math.sin(angle) * p.radius);
      };
      c.body.add(new THREE.Mesh(new THREE.TubeGeometry(helix, p.coils * 14, p.wire, 8, false), c.main("metal")));
      c.oscillateScale = true;
      c.anchor("top", 0, p.length / 2, 0); c.anchor("bottom", 0, -p.length / 2, 0); c.anchor("coil", p.radius, 0, 0);
    }
  });

  define("pistonCylinder", {
    axis: "y", defaultMotion: "oscillate", container: true, anchors: ["cylinder", "head", "piston", "rod"],
    params: { bore: number(0.5, 0.2, 1.5), stroke: number(1.6, 0.5, 3) },
    build: function (c, p) {
      var wall = p.bore * 0.18, pistonLength = p.bore * 1.1, outer = p.bore + wall;
      var cylinderLength = p.stroke + pistonLength + wall + p.bore * 0.2;
      c.body.add(c.openShell([[outer, -cylinderLength / 2], [outer, cylinderLength / 2], [0, cylinderLength / 2], [0, cylinderLength / 2 - wall], [p.bore, cylinderLength / 2 - wall], [p.bore, -cylinderLength / 2], [outer, -cylinderLength / 2]], c.main("body"), 40));
      var mover = new THREE.Group();
      mover.position.y = cylinderLength / 2 - wall - pistonLength / 2 - p.stroke / 2;
      c.body.add(mover);
      mover.add(cylinderMesh(p.bore * 0.97, p.bore * 0.97, pistonLength, c.m("metal"), 36));
      [0.3, -0.3].forEach(function (offset) {
        var ring = new THREE.Mesh(new THREE.TorusGeometry(p.bore * 0.97, 0.02, 8, 36), c.m("dark"));
        ring.rotation.x = HALF_PI; ring.position.y = pistonLength * offset; mover.add(ring);
      });
      var rodLength = p.stroke * 0.55 + p.bore * 0.8;
      mover.add(place(cylinderMesh(p.bore * 0.14, p.bore * 0.14, rodLength, c.m("dark"), 16), 0, -pistonLength / 2 - rodLength / 2, 0));
      c.mover = mover; c.moverAmplitude = p.stroke * 0.45;
      c.anchor("cylinder", outer, 0, 0); c.anchor("head", 0, cylinderLength / 2, 0); c.anchor("piston", 0, 0, 0, mover); c.anchor("rod", 0, -pistonLength / 2 - rodLength / 2, 0, mover);
    }
  });

  define("crank", {
    axis: "z", defaultMotion: "spin", anchors: ["shaft", "pin", "rod", "web", "counterweight"],
    params: { throw: number(0.6, 0.2, 1.5), journal: number(0.15, 0.08, 0.4), rodLength: number(2, 0.8, 4) },
    build: function (c, p) {
      var T = p.throw, rj = p.journal, rodLength = p.rodLength;
      var rotor = c.spinner(1);
      rotor.add(cylinderMesh(rj, rj, 1.4, c.main("metal"), 24));
      [-1, 1].forEach(function (side) {
        rotor.add(place(boxMesh(T + rj * 2.2, 0.12, rj * 2.2, c.m("metal")), T / 2, side * 0.28, 0));
        rotor.add(place(boxMesh(rj * 3, 0.12, rj * 3.2, c.m("dark")), -T * 0.7, side * 0.28, 0));
      });
      rotor.add(place(cylinderMesh(rj * 0.8, rj * 0.8, 0.56, c.m("accent"), 20), T, 0, 0));
      var rod = cylinderMesh(rj * 0.45, rj * 0.45, 1, c.m("dark"), 12);
      var bigEnd = cylinderMesh(rj * 1.5, rj * 1.5, 0.22, c.m("dark"), 20);
      var wrist = cylinderMesh(rj * 0.9, rj * 0.9, 0.3, c.m("accent"), 16);
      c.body.add(rod); c.body.add(bigEnd); c.body.add(wrist);
      var direction = new THREE.Vector3();
      c.updaters.push(function (phase) {
        var angle = phase * 2, pinX = T * Math.cos(angle), pinZ = -T * Math.sin(angle);
        var wristZ = pinZ - Math.sqrt(Math.max(0, rodLength * rodLength - pinX * pinX));
        direction.set(-pinX, 0, wristZ - pinZ);
        var length = Math.max(direction.length(), 0.01);
        rod.position.set(pinX / 2, 0, (pinZ + wristZ) / 2);
        rod.scale.y = length;
        rod.quaternion.setFromUnitVectors(yAxis, direction.normalize());
        bigEnd.position.set(pinX, 0, pinZ);
        wrist.position.set(0, 0, wristZ);
      });
      c.updaters[0](0);
      c.anchor("shaft", 0, 0, 0, rotor); c.anchor("pin", T, 0, 0, rotor); c.anchor("rod", 0, 0, 0, rod); c.anchor("web", T / 2, 0.28, 0, rotor); c.anchor("counterweight", -T * 0.7, 0.28, 0, rotor);
    }
  });

  define("valve", {
    defaultMotion: "oscillate", anchors: ["body", "stem", "handle"],
    params: { style: choice("gate", ["gate", "ball", "poppet"]), diameter: number(0.5, 0.2, 1.5) },
    build: function (c, p) {
      var d = p.diameter;
      var mover = new THREE.Group();
      c.body.add(mover);
      c.mover = mover; c.moverAmplitude = d * 0.12;
      var handlePosition;
      if (p.style === "poppet") {
        mover.add(place(cylinderMesh(d * 0.12, d * 0.6, d * 0.22, c.main("metal"), 32), 0, 0, 0));
        mover.add(place(cylinderMesh(d * 0.07, d * 0.07, d * 1.6, c.m("dark"), 16), 0, d * 0.9, 0));
        mover.add(place(cylinderMesh(d * 0.2, d * 0.2, d * 0.1, c.m("accent"), 20), 0, d * 1.4, 0));
        c.body.add(place(latheMesh(ringProfile(d * 0.5, d * 0.78, d * 0.05), c.m("dark"), 32), 0, -d * 0.2, 0));
        handlePosition = [0, 0, 0];
        c.anchor("body", d * 0.78, -d * 0.2, 0);
      } else {
        var pipeBody = cylinderMesh(d * 0.5, d * 0.5, d * 2, c.main("metal"), 32);
        pipeBody.rotation.z = HALF_PI; c.body.add(pipeBody);
        [-1, 1].forEach(function (side) { var flange = cylinderMesh(d * 0.78, d * 0.78, d * 0.12, c.m("dark"), 32); flange.rotation.z = HALF_PI; flange.position.x = side * d * 0.95; c.body.add(flange); });
        if (p.style === "gate") {
          c.body.add(place(cylinderMesh(d * 0.4, d * 0.5, d * 0.7, c.m("metal"), 28), 0, d * 0.7, 0));
          mover.add(place(cylinderMesh(d * 0.07, d * 0.07, d * 1.1, c.m("dark"), 14), 0, d * 1.3, 0));
          var wheel = new THREE.Mesh(new THREE.TorusGeometry(d * 0.45, d * 0.05, 10, 32), c.m("accent"));
          wheel.rotation.x = HALF_PI; wheel.position.y = d * 1.9; mover.add(wheel);
          mover.add(place(boxMesh(d * 0.9, d * 0.05, d * 0.05, c.m("accent")), 0, d * 1.9, 0));
          mover.add(place(boxMesh(d * 0.05, d * 0.05, d * 0.9, c.m("accent")), 0, d * 1.9, 0));
          handlePosition = [0, d * 1.9, 0];
        } else {
          c.body.add(place(sphereMesh(d * 0.75, c.m("metal"), 28, 18), 0, 0, 0));
          mover.add(place(cylinderMesh(d * 0.08, d * 0.08, d * 0.6, c.m("dark"), 14), 0, d * 0.95, 0));
          mover.add(place(boxMesh(d * 1.4, d * 0.1, d * 0.14, c.m("accent")), d * 0.5, d * 1.3, 0));
          handlePosition = [d * 1.2, d * 1.3, 0];
        }
        c.anchor("body", 0, 0, d * 0.5);
      }
      c.anchor("stem", 0, d * 1.0, 0, mover); c.anchor("handle", handlePosition[0], handlePosition[1], handlePosition[2], mover);
    }
  });

  define("pipe", {
    anchors: ["start", "end", "middle"],
    params: { path: points([[-1.5, 0, 0], [0, 0, 0], [0, 1.5, 0]], 2, 12), radius: number(0.12, 0.03, 0.4), flanges: flag(true) },
    build: function (c, p) {
      var vectors = vectorsFrom(p.path);
      c.body.add(new THREE.Mesh(tubeGeometry(roundedPath(vectors, Math.max(0.25, p.radius * 3)), p.radius, 14), c.main("metal")));
      var sampler = polylineSampler(vectors);
      if (p.flanges) {
        [[0, 1], [vectors.length - 1, vectors.length - 2]].forEach(function (pair) {
          var flange = cylinderMesh(p.radius * 1.6, p.radius * 1.6, p.radius * 0.4, c.m("dark"), 24);
          flange.position.copy(vectors[pair[0]]);
          flange.quaternion.setFromUnitVectors(yAxis, new THREE.Vector3().subVectors(vectors[pair[0]], vectors[pair[1]]).normalize());
          c.body.add(flange);
        });
      }
      var middle = sampler(0.5, new THREE.Vector3());
      c.anchor("start", vectors[0].x, vectors[0].y, vectors[0].z); c.anchor("end", vectors[vectors.length - 1].x, vectors[vectors.length - 1].y, vectors[vectors.length - 1].z); c.anchor("middle", middle.x, middle.y, middle.z);
    }
  });

  define("coil", {
    anchors: ["inlet", "outlet", "bend", "fins"],
    params: { passes: integer(5, 2, 12), width: number(2.2, 0.5, 5), radius: number(0.05, 0.02, 0.15), fins: flag(true) },
    build: function (c, p) {
      var spacing = 0.3, top = (p.passes - 1) * spacing / 2, route = [];
      for (var pass = 0; pass < p.passes; pass += 1) {
        var y = top - pass * spacing, left = -p.width / 2, right = p.width / 2;
        route.push(pass % 2 === 0 ? [left, y, 0] : [right, y, 0]);
        route.push(pass % 2 === 0 ? [right, y, 0] : [left, y, 0]);
      }
      var vectors = vectorsFrom(route);
      c.body.add(new THREE.Mesh(tubeGeometry(roundedPath(vectors, spacing / 2), p.radius, 10), c.main("accent")));
      if (p.fins) {
        var finGeometry = new THREE.BoxGeometry(0.015, (p.passes - 1) * spacing + 0.3, 0.66);
        var finMaterial = c.m("metal");
        for (var fin = 0; fin < 12; fin += 1) { c.body.add(place(new THREE.Mesh(finGeometry, finMaterial), -p.width / 2 + 0.15 + (p.width - 0.3) * fin / 11, 0, 0)); }
      }
      c.anchor("inlet", route[0][0], route[0][1], 0); c.anchor("outlet", route[route.length - 1][0], route[route.length - 1][1], 0);
      c.anchor("bend", route[1][0], (route[1][1] + route[2][1]) / 2, 0); c.anchor("fins", -p.width / 2 + 0.15, 0, 0);
    }
  });

  define("compressor", {
    defaultMotion: "spin", container: true, anchors: ["housing", "inlet", "outlet", "mechanism", "motor"],
    params: { radius: number(0.8, 0.4, 2), height: number(1.4, 0.5, 3), style: choice("scroll", ["scroll", "piston"]) },
    build: function (c, p) {
      var R = p.radius, H = p.height, wall = R * 0.1, dome = Math.min(R * 0.5, H * 0.3);
      c.body.add(c.openShell(vesselShell(R, H, wall, dome), c.main("body"), 48));
      var rotor = c.spinner(1);
      var motorY = -H * 0.2;
      c.body.add(place(c.openShell(ringProfile(R * 0.4, R * 0.7, H * 0.12), c.m("accent"), 32), 0, motorY, 0));
      rotor.add(place(cylinderMesh(R * 0.36, R * 0.36, H * 0.26, c.m("metal"), 28), 0, motorY, 0));
      rotor.add(place(cylinderMesh(R * 0.07, R * 0.07, H * 0.5, c.m("dark"), 14), 0, motorY + H * 0.2, 0));
      var mechanismY = H * 0.2;
      if (p.style === "scroll") {
        var fixedScroll = new THREE.Mesh(spiralRibbon(R * 0.62, 2.2, R * 0.07, H * 0.18), c.m("dark"));
        fixedScroll.position.y = mechanismY; c.body.add(fixedScroll);
        var orbitScroll = c.spinner(0.5);
        var movingScroll = new THREE.Mesh(spiralRibbon(R * 0.62, 2.2, R * 0.07, H * 0.18), c.m("hot"));
        movingScroll.position.y = mechanismY; movingScroll.rotation.y = Math.PI; orbitScroll.add(movingScroll);
      } else {
        c.body.add(place(cylinderMesh(R * 0.22, R * 0.22, H * 0.3, c.m("metal"), 24), 0, mechanismY, 0));
        var mover = new THREE.Group(); mover.position.y = mechanismY; mover.add(cylinderMesh(R * 0.19, R * 0.19, H * 0.12, c.m("hot"), 24)); c.body.add(mover);
        c.mover = mover; c.moverAmplitude = H * 0.07;
      }
      var inlet = cylinderMesh(R * 0.07, R * 0.07, R * 0.6, c.m("metal"), 14); inlet.rotation.z = HALF_PI; inlet.position.set(R + R * 0.2, H * 0.12, 0); c.body.add(inlet);
      c.body.add(place(cylinderMesh(R * 0.07, R * 0.07, R * 0.5, c.m("metal"), 14), 0, H / 2 + R * 0.15, 0));
      c.anchor("housing", R, 0, 0); c.anchor("inlet", R + R * 0.5, H * 0.12, 0); c.anchor("outlet", 0, H / 2 + R * 0.4, 0);
      c.anchor("mechanism", 0, mechanismY, 0); c.anchor("motor", 0, motorY, 0);
    }
  });

  define("motor", {
    axis: "x", defaultMotion: "spin", container: true, anchors: ["housing", "rotor", "shaft", "windings", "terminal"],
    params: { radius: number(0.6, 0.3, 1.5), length: number(1.2, 0.5, 3), fins: integer(8, 0, 20) },
    build: function (c, p) {
      var R = p.radius, L = p.length, wall = R * 0.12;
      var outer = [[0, -L / 2], [R * 0.92, -L / 2], [R, -L / 2 + R * 0.08]];
      for (var fin = 0; fin < p.fins; fin += 1) {
        var y = -L / 2 + L * 0.12 + (L * 0.76) * (fin + 0.5) / p.fins;
        outer.push([R, y - 0.035], [R * 1.12, y - 0.02], [R * 1.12, y + 0.02], [R, y + 0.035]);
      }
      outer.push([R, L / 2 - R * 0.08], [R * 0.92, L / 2], [0, L / 2]);
      var inner = [[0, -L / 2 + wall], [R - wall, -L / 2 + wall], [R - wall, L / 2 - wall], [0, L / 2 - wall]];
      c.body.add(c.openShell(shellProfile(outer, inner), c.main("body"), 48));
      var windings = c.openShell(ringProfile(R * 0.55, R - wall * 1.05, L * 0.3), c.m("accent"), 40);
      c.body.add(windings);
      var rotor = c.spinner(1);
      rotor.add(cylinderMesh(R * 0.5, R * 0.5, L * 0.6, c.m("metal"), 32));
      rotor.add(cylinderMesh(R * 0.12, R * 0.12, L * 1.5, c.m("dark"), 20));
      c.body.add(place(boxMesh(R * 0.5, R * 0.3, R * 0.5, c.m("dark")), R * 1.0, L * 0.1, 0));
      c.anchor("housing", R, -L * 0.25, 0); c.anchor("rotor", 0, 0, 0, rotor); c.anchor("shaft", 0, L * 0.75, 0, rotor); c.anchor("windings", R * 0.8, 0, 0); c.anchor("terminal", R * 1.1, L * 0.1, 0);
    }
  });

  define("pump", {
    axis: "z", defaultMotion: "spin", container: true, anchors: ["casing", "impeller", "inlet", "outlet"],
    params: { radius: number(0.7, 0.3, 1.5), width: number(0.6, 0.3, 1.5) },
    build: function (c, p) {
      var R = p.radius, W = p.width, wall = R * 0.12;
      var outer = [[0, -W / 2], [R * 0.9, -W / 2], [R, -W / 2 + R * 0.1], [R, W / 2 - R * 0.1], [R * 0.9, W / 2], [0, W / 2]];
      var inner = [[0, -W / 2 + wall], [R - wall, -W / 2 + wall], [R - wall, W / 2 - wall], [0, W / 2 - wall]];
      c.body.add(c.openShell(shellProfile(outer, inner), c.main("body"), 48));
      c.body.add(place(cylinderMesh(R * 0.35, R * 0.35, R * 0.9, c.m("metal"), 24), 0, W / 2 + R * 0.4, 0));
      var outlet = cylinderMesh(R * 0.3, R * 0.3, R * 1.2, c.m("metal"), 24); outlet.rotation.x = HALF_PI; outlet.position.set(R * 0.95, 0, R * 0.55); c.body.add(outlet);
      var impeller = c.spinner(1);
      impeller.add(cylinderMesh(R * 0.7, R * 0.7, W * 0.12, c.m("accent"), 36));
      impeller.add(cylinderMesh(R * 0.16, R * 0.16, W * 0.6, c.m("dark"), 18));
      for (var vane = 0; vane < 7; vane += 1) {
        var pivot = new THREE.Group(); pivot.rotation.y = (vane / 7) * TAU;
        var blade = boxMesh(R * 0.55, W * 0.34, 0.03, c.m("metal")); blade.position.set(R * 0.42, 0, 0); blade.rotation.y = 0.5; pivot.add(blade); impeller.add(pivot);
      }
      c.anchor("casing", R, 0, 0); c.anchor("impeller", R * 0.4, 0, 0, impeller); c.anchor("inlet", 0, W / 2 + R * 0.85, 0); c.anchor("outlet", R * 0.95, 0, R * 1.15);
    }
  });

  define("chainDrive", {
    axis: "z", defaultMotion: "spin", anchors: ["sprocket_a", "sprocket_b", "chain"],
    params: { radiusA: number(0.6, 0.3, 1.5), radiusB: number(0.3, 0.15, 1.5), distance: number(2.5, 1, 6) },
    build: function (c, p) {
      var rA = p.radiusA, rB = p.radiusB, d = Math.max(p.distance, rA + rB + 0.2);
      var teethA = Math.round(clampNumber(rA * 28, 8, 42)), teethB = Math.round(clampNumber(rB * 28, 8, 42));
      [[-d / 2, rA, teethA, 1], [d / 2, rB, teethB, rA / rB]].forEach(function (spec) {
        var sprocket = c.spinner(spec[3]); sprocket.position.x = spec[0];
        sprocket.add(new THREE.Mesh(gearGeometry(spec[2], spec[1], 0.12, spec[1] * 0.2), c.main("metal")));
        sprocket.add(latheMesh(ringProfile(spec[1] * 0.2, spec[1] * 0.4, 0.1), c.m("dark"), 24));
      });
      var outline = stadiumPoints(rA * 0.92, rB * 0.92, d, 24).map(function (pair) { return new THREE.Vector3(pair[0], 0, -pair[1]); });
      outline.push(outline[0].clone());
      var sampler = polylineSampler(outline);
      var linkCount = Math.round(clampNumber(sampler.totalLength / 0.11, 16, 140));
      var linkGeometry = new THREE.BoxGeometry(0.09, 0.05, 0.05);
      var ahead = new THREE.Vector3(), here = new THREE.Vector3();
      for (var link = 0; link < linkCount; link += 1) {
        sampler(link / linkCount, here); sampler(link / linkCount + 0.004, ahead);
        var mesh = new THREE.Mesh(linkGeometry, c.m(link % 2 ? "dark" : "metal"));
        mesh.position.copy(here); mesh.rotation.y = Math.atan2(-(ahead.z - here.z), ahead.x - here.x);
        c.body.add(mesh);
      }
      c.anchor("sprocket_a", -d / 2, 0, 0); c.anchor("sprocket_b", d / 2, 0, 0); c.anchor("chain", 0, 0, -(rA + rB) / 2);
    }
  });

  define("beltDrive", {
    axis: "z", defaultMotion: "spin", anchors: ["pulley_a", "pulley_b", "belt"],
    params: { radiusA: number(0.6, 0.2, 1.5), radiusB: number(0.35, 0.2, 1.5), distance: number(2.5, 1, 6) },
    build: function (c, p) {
      var rA = p.radiusA, rB = p.radiusB, d = Math.max(p.distance, rA + rB + 0.2), beltWidth = 0.16, thickness = 0.05;
      [[-d / 2, rA, 1], [d / 2, rB, rA / rB]].forEach(function (spec) {
        var pulley = c.spinner(spec[2]); pulley.position.x = spec[0];
        var r = spec[1];
        pulley.add(latheMesh([[0, -0.1], [r, -0.1], [r * 0.92, -0.05], [r * 0.92, 0.05], [r, 0.1], [0, 0.1]], c.main("metal"), 40));
        pulley.add(cylinderMesh(r * 0.18, r * 0.18, 0.26, c.m("dark"), 18));
      });
      var toVectors = function (list) { return list.map(function (pair) { return new THREE.Vector2(pair[0], pair[1]); }); };
      var shape = new THREE.Shape(toVectors(stadiumPoints(rA + thickness, rB + thickness, d, 28)));
      shape.holes.push(new THREE.Path(toVectors(stadiumPoints(rA, rB, d, 28))));
      var geometry = new THREE.ExtrudeGeometry(shape, { depth: beltWidth, bevelEnabled: false, curveSegments: 4 });
      geometry.translate(0, 0, -beltWidth / 2); geometry.rotateX(-HALF_PI);
      c.body.add(new THREE.Mesh(geometry, c.m("dark")));
      c.anchor("pulley_a", -d / 2, 0, 0); c.anchor("pulley_b", d / 2, 0, 0); c.anchor("belt", 0, 0, -(rA + rB) / 2);
    }
  });

  define("wheel", {
    axis: "z", defaultMotion: "spin", anchors: ["hub", "rim", "tire", "spoke"],
    params: { radius: number(1, 0.3, 3), tire: number(0.18, 0.05, 0.4), spokes: integer(12, 0, 36), width: number(0.25, 0.1, 0.8) },
    build: function (c, p) {
      var R = p.radius, tireRadius = R * p.tire * 0.5, rimOuter = R - tireRadius * 2, rimInner = Math.max(rimOuter - 0.05, R * 0.2), hubRadius = R * 0.12;
      var rotor = c.spinner(1);
      var tire = new THREE.Mesh(new THREE.TorusGeometry(R - tireRadius, tireRadius, 16, 56), c.m("dark"));
      tire.rotation.x = HALF_PI; rotor.add(tire);
      rotor.add(latheMesh(ringProfile(rimInner, rimOuter, p.width / 2), c.main("metal"), 56));
      rotor.add(cylinderMesh(hubRadius, hubRadius, p.width * 1.4, c.m("dark"), 24));
      if (p.spokes === 0) { rotor.add(cylinderMesh(rimInner, rimInner, p.width * 0.4, c.m("body"), 56)); }
      for (var spoke = 0; spoke < p.spokes; spoke += 1) {
        var pivot = new THREE.Group(); pivot.rotation.y = (spoke / p.spokes) * TAU;
        var length = rimInner - hubRadius;
        var bar = cylinderMesh(Math.min(0.02, R * 0.025), Math.min(0.02, R * 0.025), length, c.m("metal"), 8);
        bar.rotation.z = HALF_PI; bar.position.x = hubRadius + length / 2; pivot.add(bar); rotor.add(pivot);
      }
      c.anchor("hub", 0, 0, 0, rotor); c.anchor("rim", rimOuter, 0, 0, rotor); c.anchor("tire", R, 0, 0, rotor); c.anchor("spoke", (hubRadius + rimInner) / 2, 0, 0, rotor);
    }
  });

  // ===========================================================================
  // Electrical
  // ===========================================================================

  define("battery", {
    axis: "y", anchors: ["positive", "negative", "body"],
    params: { radius: number(0.22, 0.1, 0.6), length: number(1.4, 0.4, 3) },
    build: function (c, p) {
      var R = p.radius, L = p.length;
      c.body.add(latheMesh([[R * 0.97, -L / 2 + 0.02], [R, -L / 2 + 0.05], [R, L / 2 - 0.08], [R * 0.97, L / 2 - 0.04]], c.main("accent"), 36));
      c.body.add(place(cylinderMesh(R * 0.95, R * 0.95, 0.04, c.m("metal"), 32), 0, -L / 2 + 0.02, 0));
      c.body.add(place(cylinderMesh(R * 0.95, R * 0.95, 0.08, c.m("metal"), 32), 0, L / 2 - 0.04, 0));
      c.body.add(place(cylinderMesh(R * 0.36, R * 0.36, 0.07, c.m("metal"), 20), 0, L / 2 + 0.015, 0));
      c.body.add(place(boxMesh(R * 0.7, 0.03, 0.02, c.m("dark")), 0, L * 0.3, R + 0.002));
      c.body.add(place(boxMesh(0.03, R * 0.7, 0.02, c.m("dark")), 0, L * 0.3, R + 0.002));
      c.anchor("positive", 0, L / 2 + 0.05, 0); c.anchor("negative", 0, -L / 2, 0); c.anchor("body", R, 0, 0);
    }
  });

  define("capacitor", {
    axis: "y", anchors: ["body", "positive_lead", "negative_lead", "vent"],
    params: { radius: number(0.25, 0.1, 0.6), height: number(0.6, 0.2, 1.5) },
    build: function (c, p) {
      var R = p.radius, H = p.height;
      c.body.add(latheMesh([[0, -H / 2], [R * 0.97, -H / 2], [R * 0.97, H / 2 - R * 0.1], [R * 0.85, H / 2], [0, H / 2]], c.main("metal"), 32));
      c.body.add(place(cylinderMesh(R * 1.02, R * 1.02, H * 0.82, c.m("cold"), 32), 0, -H * 0.04, 0));
      c.body.add(place(boxMesh(R * 0.28, H * 0.7, 0.02, c.m("shell")), 0, -H * 0.04, R * 1.03));
      [-1, 1].forEach(function (side) { c.body.add(place(cylinderMesh(0.015, 0.015, 0.5, c.m("metal"), 8), side * R * 0.4, -H / 2 - 0.25, 0)); });
      c.anchor("body", R, 0, 0); c.anchor("positive_lead", R * 0.4, -H / 2 - 0.4, 0); c.anchor("negative_lead", -R * 0.4, -H / 2 - 0.4, 0); c.anchor("vent", 0, H / 2, 0);
    }
  });

  define("wire", {
    anchors: ["start", "end", "middle"],
    params: { path: points([[-1.5, 0, 0], [-0.5, 0, 0], [-0.5, 1, 0], [1.5, 1, 0]], 2, 12), radius: number(0.03, 0.01, 0.1) },
    build: function (c, p) {
      var vectors = vectorsFrom(p.path);
      c.body.add(new THREE.Mesh(tubeGeometry(roundedPath(vectors, 0.25), p.radius, 10), c.main("hot")));
      [[0, 1], [vectors.length - 1, vectors.length - 2]].forEach(function (pair) {
        var tip = cylinderMesh(p.radius * 0.7, p.radius * 0.7, 0.14, c.m("accent"), 10);
        var direction = new THREE.Vector3().subVectors(vectors[pair[0]], vectors[pair[1]]).normalize();
        tip.position.copy(vectors[pair[0]]).addScaledVector(direction, 0.04);
        tip.quaternion.setFromUnitVectors(yAxis, direction);
        c.body.add(tip);
      });
      var middle = polylineSampler(vectors)(0.5, new THREE.Vector3());
      c.anchor("start", vectors[0].x, vectors[0].y, vectors[0].z); c.anchor("end", vectors[vectors.length - 1].x, vectors[vectors.length - 1].y, vectors[vectors.length - 1].z); c.anchor("middle", middle.x, middle.y, middle.z);
    }
  });

  define("chip", {
    anchors: ["board", "chip", "pins", "connector"],
    params: { width: number(2.4, 0.8, 5), depth: number(1.6, 0.6, 4), chips: integer(3, 1, 6) },
    build: function (c, p) {
      var W = p.width, D = p.depth, boardTop = 0.03;
      c.body.add(boxMesh(W, 0.06, D, c.main("fluid")));
      var columns = Math.min(p.chips, 3), rows = Math.ceil(p.chips / columns);
      var chipSize = Math.min(0.5, (W / columns) * 0.5, (D / rows) * 0.5);
      var pinGeometry = new THREE.BoxGeometry(0.02, 0.02, chipSize * 0.28);
      var firstChip = null;
      for (var index = 0; index < p.chips; index += 1) {
        var x = -W / 2 + W * ((index % columns) + 0.5) / columns, z = -D / 2 + D * (Math.floor(index / columns) + 0.5) / rows;
        var chip = place(boxMesh(chipSize, 0.08, chipSize, c.m("dark")), x, boardTop + 0.04, z);
        c.body.add(chip); if (!firstChip) { firstChip = chip; }
        for (var pin = 0; pin < 5; pin += 1) {
          var along = -chipSize / 2 + chipSize * (pin + 0.5) / 5;
          [-1, 1].forEach(function (side) { c.body.add(place(new THREE.Mesh(pinGeometry, c.m("metal")), x + along, boardTop + 0.01, z + side * (chipSize / 2 + chipSize * 0.1))); });
        }
      }
      for (var small = 0; small < 4; small += 1) { c.body.add(place(cylinderMesh(0.04, 0.04, 0.08, c.m("accent"), 12), -W / 2 + 0.2 + small * 0.12, boardTop + 0.04, D / 2 - 0.15)); }
      c.body.add(place(boxMesh(0.12, 0.1, D * 0.5, c.m("metal")), W / 2 - 0.1, boardTop + 0.05, 0));
      c.anchor("board", -W / 2 + 0.1, 0, -D / 2 + 0.1); c.anchor("chip", firstChip.position.x, boardTop + 0.1, firstChip.position.z); c.anchor("pins", firstChip.position.x, boardTop + 0.02, firstChip.position.z + chipSize * 0.6); c.anchor("connector", W / 2 - 0.1, boardTop + 0.1, 0);
    }
  });

  define("led", {
    axis: "y", anchors: ["dome", "anode", "cathode"],
    params: { radius: number(0.15, 0.08, 0.4), lit: flag(true), color: choice("red", ["red", "green", "blue", "yellow", "white"]) },
    build: function (c, p) {
      var R = p.radius, role = { red: "hot", green: "fluid", blue: "cold", yellow: "accent", white: "shell" }[p.color];
      var material = c.m(role);
      material.emissiveIntensity = p.lit ? 0.9 : 0.05;
      if (p.lit) { material.emissive = material.color.clone(); }
      var profile = [[R * 1.3, 0], [R * 1.3, R * 0.15], [R, R * 0.15], [R, R * 1.5]].concat(domeProfile(R, R * 1.5, R, 1, 10).slice(1));
      c.body.add(latheMesh(profile, material, 32));
      [[-R * 0.45, 5.5], [R * 0.45, 4.5]].forEach(function (leg) { c.body.add(place(cylinderMesh(0.012, 0.012, R * leg[1], c.m("metal"), 6), leg[0], -R * leg[1] / 2, 0)); });
      c.anchor("dome", 0, R * 2.5, 0); c.anchor("anode", -R * 0.45, -R * 5.5, 0); c.anchor("cathode", R * 0.45, -R * 4.5, 0);
    }
  });

  define("magnet", {
    axis: "y", anchors: ["north", "south", "body"],
    params: { style: choice("bar", ["bar", "horseshoe"]), width: number(0.6, 0.3, 1.5), length: number(2, 0.6, 4) },
    build: function (c, p) {
      var w = p.width, L = p.length;
      if (p.style === "bar") {
        c.body.add(place(boxMesh(w, L / 2, w * 0.6, c.m("hot")), 0, L / 4, 0));
        c.body.add(place(boxMesh(w, L / 2, w * 0.6, c.m("cold")), 0, -L / 4, 0));
        c.anchor("north", 0, L / 2, 0); c.anchor("south", 0, -L / 2, 0); c.anchor("body", w / 2, 0, w * 0.3);
      } else {
        var tube = w * 0.3, legLength = L * 0.35;
        var arc = new THREE.Mesh(new THREE.TorusGeometry(w, tube, 14, 36, Math.PI), c.main("metal")); arc.position.y = legLength / 2; c.body.add(arc);
        [[-1, "hot"], [1, "cold"]].forEach(function (leg) {
          c.body.add(place(cylinderMesh(tube, tube, legLength, c.m("metal"), 20), leg[0] * w, 0, 0));
          c.body.add(place(cylinderMesh(tube * 1.02, tube * 1.02, legLength * 0.35, c.m(leg[1]), 20), leg[0] * w, -legLength * 0.33, 0));
        });
        c.anchor("north", -w, -legLength / 2, 0); c.anchor("south", w, -legLength / 2, 0); c.anchor("body", 0, legLength / 2 + w, 0);
      }
    }
  });

  // ===========================================================================
  // Containers and flow
  // ===========================================================================

  define("tank", {
    axis: "y", container: true, anchors: ["top", "bottom", "inlet", "outlet", "liquid"],
    params: { radius: number(1, 0.3, 2.5), height: number(1.8, 0.4, 4), level: number(0, 0, 1) },
    build: function (c, p) {
      var R = p.radius, H = p.height, wall = R * 0.06, dome = Math.min(R * 0.3, H * 0.3);
      c.body.add(c.openShell(vesselShell(R, H, wall, dome), c.main("metal"), 48));
      var liquidHeight = Math.max(0.001, (H - 2 * dome) * p.level), liquidY = -H / 2 + dome + liquidHeight / 2;
      if (p.level > 0.01) {
        var liquidRadius = R - wall * 1.3;
        var liquid = c.openShell([[0, -liquidHeight / 2], [liquidRadius, -liquidHeight / 2], [liquidRadius, liquidHeight / 2], [0, liquidHeight / 2]], c.m("fluid"), 40);
        liquid.material.transparent = true; liquid.material.opacity = 0.6; liquid.material.depthWrite = false;
        liquid.position.y = liquidY; c.body.add(liquid);
      }
      c.body.add(place(cylinderMesh(R * 0.1, R * 0.1, R * 0.4, c.m("metal"), 16), R * 0.3, H / 2 + R * 0.1, 0));
      var outlet = cylinderMesh(R * 0.1, R * 0.1, R * 0.5, c.m("metal"), 16); outlet.rotation.z = HALF_PI; outlet.position.set(R + R * 0.15, -H / 2 + dome + 0.1, 0); c.body.add(outlet);
      c.anchor("top", 0, H / 2, 0); c.anchor("bottom", 0, -H / 2, 0); c.anchor("inlet", R * 0.3, H / 2 + R * 0.3, 0); c.anchor("outlet", R + R * 0.4, -H / 2 + dome + 0.1, 0); c.anchor("liquid", 0, liquidY, R * 0.5);
    }
  });

  // An in-line piston engine drawn as a section view: the front half of the block, head and valve cover is carved
  // away (inside the signed distance field, so it costs no boolean) to show the crankcase, the bores, the pistons on
  // their connecting rods and the crankshaft. Bolts and fins are merged copies (one draw call each). The crank throws,
  // pistons, rods and valves are driven by one updater, so neighbouring cylinders are really out of phase.
  define("engine", {
    defaultMotion: "spin", anchors: ["block", "head", "crankshaft", "piston", "spark_plug", "valve", "intake", "exhaust"],
    params: { cylinders: integer(4, 1, 8), bore: number(0.4, 0.25, 0.7), stroke: number(0.8, 0.4, 1.4) },
    build: function (c, p) {
      var N = p.cylinders, bore = p.bore, stroke = p.stroke, crankRadius = stroke / 2;
      var pitch = bore * 2.6, length = N * pitch + 0.7, depth = bore * 3.8;
      var rodLength = stroke * 1.8, pistonHeight = bore * 1.4;
      var wall = Math.max(0.2, bore * 0.5);
      var bottom = -(crankRadius + 0.45), blockTop = rodLength + crankRadius + pistonHeight / 2 + 0.16;
      var headHeight = 0.5, coverHeight = 0.26, headTop = blockTop + headHeight, coverTop = headTop + coverHeight;
      var cylinderX = function (index) { return (index - (N - 1) / 2) * pitch; };
      // A box covering everything in front of the section plane (z > 0): subtracted from every shell.
      var frontHalf = { shape: "box", at: [0, (bottom + coverTop) / 2, 3], size: [length + 4, coverTop - bottom + 4, 6], round: 0, blend: 0, op: "subtract" };

      var blockShapes = [
        { shape: "box", at: [0, (bottom + blockTop) / 2, 0], size: [length, blockTop - bottom, depth], round: 0.12, blend: 0 },
        { shape: "box", at: [0, (bottom + wall + 0.55) / 2, 0], size: [length - 2 * wall, 0.55 - (bottom + wall), depth - 2 * wall], round: 0.08, blend: 0.02, op: "subtract" }
      ];
      for (var index = 0; index < N; index++) {
        blockShapes.push({ shape: "capsule", from: [cylinderX(index), 0.5, 0], to: [cylinderX(index), blockTop + 0.2, 0], radius: bore * 1.04, blend: 0.02, op: "subtract" });
      }
      blockShapes.push(frontHalf);
      var block = sculptGeometry(blockShapes, { cellSize: Math.max(0.15, bore * 0.4) });
      var blockMesh = new THREE.Mesh(block.geometry, c.main("metal"));
      blockMesh.userData.engineBlock = true;
      c.body.add(blockMesh);

      var headShapes = [{ shape: "box", at: [0, blockTop + headHeight / 2, 0], size: [length, headHeight, depth], round: 0.1, blend: 0 }];
      for (var domeIndex = 0; domeIndex < N; domeIndex++) { headShapes.push({ shape: "sphere", at: [cylinderX(domeIndex), blockTop + 0.02, 0], radius: bore * 0.9, blend: 0.05, op: "subtract" }); }
      headShapes.push(frontHalf);
      c.body.add(new THREE.Mesh(sculptGeometry(headShapes, { cellSize: 0.14 }).geometry, c.m("body")));
      var coverShapes = [{ shape: "box", at: [0, headTop + coverHeight / 2, 0], size: [length - 0.5, coverHeight, depth - 0.5], round: 0.1, blend: 0 }, frontHalf];
      c.body.add(new THREE.Mesh(sculptGeometry(coverShapes, { cellSize: 0.1 }).geometry, c.m("dark")));

      // Repeated details, merged into one draw call each: head bolts along the back edge, and cooling fins on the right end.
      var detail = new THREE.Object3D();
      var boltCount = N + 1, boltMatrices = [];
      for (var boltIndex = 0; boltIndex < boltCount; boltIndex++) {
        detail.position.set(-length / 2 + 0.22 + boltIndex * (length - 0.44) / Math.max(1, boltCount - 1), headTop + 0.03, -depth / 2 + 0.16);
        detail.updateMatrix(); boltMatrices.push(detail.matrix.clone());
      }
      c.body.add(mergeCopies(new THREE.CylinderGeometry(0.07, 0.07, 0.1, 6), boltMatrices, c.m("metal")));
      var finMatrices = [];
      for (var finIndex = 0; finIndex < 5; finIndex++) {
        detail.position.set(length / 2 + 0.05, bottom + 0.35 + finIndex * 0.2, -depth * 0.25);
        detail.updateMatrix(); finMatrices.push(detail.matrix.clone());
      }
      c.body.add(mergeCopies(new THREE.BoxGeometry(0.12, 0.07, depth * 0.45), finMatrices, c.m("metal")));

      // Crankshaft: one main journal, and per cylinder a rotating throw (webs, pin, counterweight) and a rod.
      var journal = cylinderMesh(0.12, 0.12, length - 0.5, c.m("metal"), 20); journal.rotation.z = HALF_PI; c.body.add(journal);
      var throws = [], rods = [], pistons = [], valvesList = [];
      var rodGeometry = new THREE.CylinderGeometry(0.05, 0.05, 1, 10);
      for (var cylinderIndex = 0; cylinderIndex < N; cylinderIndex++) {
        var x = cylinderX(cylinderIndex);
        var throwGroup = new THREE.Group(); throwGroup.position.x = x; c.body.add(throwGroup);
        [-1, 1].forEach(function (side) {
          throwGroup.add(place(boxMesh(0.07, crankRadius + 0.2, 0.28, c.m("metal")), side * 0.15, crankRadius / 2, 0));
          throwGroup.add(place(boxMesh(0.07, 0.3, 0.34, c.m("dark")), side * 0.15, -0.28, 0));
        });
        var pin = cylinderMesh(0.09, 0.09, 0.3, c.m("accent"), 16); pin.rotation.z = HALF_PI; pin.position.y = crankRadius; throwGroup.add(pin);
        throws.push(throwGroup);
        var rod = new THREE.Mesh(rodGeometry, c.m("dark")); c.body.add(rod); rods.push(rod);
        var piston = new THREE.Group(); piston.position.x = x; c.body.add(piston);
        piston.add(cylinderMesh(bore * 0.96, bore * 0.96, pistonHeight, c.m("metal"), 28));
        [0.3, -0.3].forEach(function (offset) {
          var ring = new THREE.Mesh(new THREE.TorusGeometry(bore * 0.96, 0.02, 8, 28), c.m("dark"));
          ring.rotation.x = HALF_PI; ring.position.y = pistonHeight * offset; piston.add(ring);
        });
        pistons.push(piston);
        [-1, 1].forEach(function (side) {
          var valveGroup = new THREE.Group(); valveGroup.position.set(x + side * bore * 0.45, blockTop + 0.04, 0); c.body.add(valveGroup);
          valveGroup.add(place(cylinderMesh(0.03, 0.03, 0.55, c.m("metal"), 8), 0, 0.27, 0));
          valveGroup.add(cylinderMesh(bore * 0.32, bore * 0.32, 0.04, c.m("accent"), 16));
          valvesList.push({ group: valveGroup, restY: blockTop + 0.04, side: side });
        });
        // Spark plug through the cover, on the section plane.
        c.body.add(place(cylinderMesh(0.06, 0.06, coverTop - blockTop + 0.3, c.m("dark"), 10), x, (blockTop + coverTop + 0.3) / 2 - 0.0, 0));
        c.body.add(place(cylinderMesh(0.09, 0.09, 0.2, c.m("accent"), 12), x, coverTop + 0.32, 0));
      }
      var rodDirection = new THREE.Vector3(), pinPoint = new THREE.Vector3(), pistonPoint = new THREE.Vector3();
      c.updaters.push(function (phase) {
        var crankAngle = phase * 2;
        for (var each = 0; each < N; each++) {
          var angle = crankAngle + (each % 2) * Math.PI;
          var pinY = crankRadius * Math.cos(angle), pinZ = crankRadius * Math.sin(angle);
          var pistonY = pinY + Math.sqrt(Math.max(0, rodLength * rodLength - pinZ * pinZ));
          throws[each].rotation.x = angle;
          pistons[each].position.y = pistonY;
          pinPoint.set(cylinderX(each), pinY, pinZ); pistonPoint.set(cylinderX(each), pistonY, 0);
          rodDirection.subVectors(pistonPoint, pinPoint);
          var rodSpan = Math.max(rodDirection.length(), 0.01);
          rods[each].position.copy(pinPoint).add(pistonPoint).multiplyScalar(0.5);
          rods[each].scale.y = rodSpan;
          rods[each].quaternion.setFromUnitVectors(yAxis, rodDirection.normalize());
        }
        // Valves: the cam turns at half crank speed; the two valves of a cylinder open in turn.
        valvesList.forEach(function (valve, valveIndex) {
          var lift = 0.12 * Math.max(0, Math.sin(crankAngle / 2 + (Math.floor(valveIndex / 2) % 2) * Math.PI + (valve.side > 0 ? 0 : Math.PI / 2)));
          valve.group.position.y = valve.restY - lift;
        });
      });
      c.updaters[0](0);
      c.spinner(0); // the whole engine must not turn; only the updater above moves its parts
      c.anchor("block", 0, (bottom + blockTop) / 2, 0); c.anchor("head", 0, blockTop + headHeight / 2, 0); c.anchor("crankshaft", 0, 0, 0);
      c.anchor("piston", 0, 0, 0, pistons[0]); c.anchor("spark_plug", cylinderX(0), coverTop + 0.32, 0);
      c.anchor("valve", valvesList[0].group.position.x, blockTop + 0.3, 0);
      c.anchor("intake", -length / 2, blockTop + headHeight / 2, 0); c.anchor("exhaust", length / 2, blockTop + headHeight / 2, 0);
    }
  });

  // A machine or appliance body: a hollow, opaque, rounded shell with a wall thickness, opened by the automatic
  // cutaway when parts sit inside it. Glass only when the real object is glass (role: "glass"): the old glass box.
  define("chamber", {
    container: true, enclosure: true, seeThrough: false, anchors: ["wall", "center", "floor", "top"],
    params: { width: number(1.8, 0.6, 5), height: number(1.6, 0.6, 5), depth: number(1.4, 0.6, 5), wall: number(0.22, 0.05, 0.6) },
    build: function (c, p) {
      var W = p.width, H = p.height, D = p.depth;
      if (c.role === "glass") {
        c.seeThrough = true; c.glass = true;
        c.body.add(boxMesh(W, H, D, c.m("glass")));
        var bar = 0.035, frame = c.main("metal");
        [-1, 1].forEach(function (a) { [-1, 1].forEach(function (b) {
          c.body.add(place(boxMesh(bar, H, bar, frame), a * W / 2, 0, b * D / 2));
          c.body.add(place(boxMesh(W, bar, bar, frame), 0, a * H / 2, b * D / 2));
          c.body.add(place(boxMesh(bar, bar, D, frame), a * W / 2, b * H / 2, 0));
        }); });
      } else {
        var smallest = Math.min(W, H, D);
        // About 9k triangles however big the housing is: a wall of at least 1.5 cells, so it stays cheap to build and to cut open.
        var wall = Math.min(Math.max(p.wall, 0.075 * Math.max(W, H, D)), smallest / 4);
        var rounding = Math.min(smallest * 0.1, 0.35);
        var shell = sculptGeometry([
          { shape: "box", at: [0, 0, 0], size: [W, H, D], round: rounding, blend: 0 },
          { shape: "box", at: [0, 0, (wall + 0.5) / 2], size: [W - 2 * wall, H - 2 * wall, D - wall + 0.5], round: Math.max(rounding - wall * 0.6, 0.02), op: "subtract", blend: 0.03 }
        ], { cellSize: wall / 1.2 });
        c.body.add(new THREE.Mesh(shell.geometry, c.main("shell")));
        c.opened = true; c.facingAngle = 0; // the front (+z) wall is left out of the field: open toward the camera by construction
      }
      c.anchor("wall", W / 2, 0, 0); c.anchor("center", 0, 0, 0); c.anchor("floor", 0, -H / 2, 0); c.anchor("top", 0, H / 2, 0);
    }
  });

  define("nozzle", {
    axis: "x", container: true, anchors: ["inlet", "throat", "outlet"],
    params: { inletRadius: number(0.5, 0.15, 1.2), outletRadius: number(0.35, 0.05, 1.2), length: number(1.2, 0.4, 3) },
    build: function (c, p) {
      var L = p.length, throat = 0.55 * Math.min(p.inletRadius, p.outletRadius), wall = Math.max(0.04, p.inletRadius * 0.12);
      var inner = [[p.inletRadius, -L / 2], [(p.inletRadius + throat) / 2 + 0.01, -L / 2 + 0.2 * L], [throat, -L / 2 + 0.4 * L], [(throat + p.outletRadius) / 2, -L / 2 + 0.7 * L], [p.outletRadius, L / 2]];
      var outer = inner.map(function (pair) { return [pair[0] + wall, pair[1]]; });
      c.body.add(c.openShell(shellProfile(outer, inner), c.main("metal"), 44));
      c.body.add(latheMesh(ringProfile(p.inletRadius + wall * 0.5, p.inletRadius + wall * 2.6, 0.04), c.m("dark"), 40));
      c.body.add(place(latheMesh(ringProfile(p.outletRadius + wall * 0.5, p.outletRadius + wall * 2.2, 0.03), c.m("dark"), 40), 0, L / 2, 0));
      c.anchor("inlet", 0, -L / 2, 0); c.anchor("throat", 0, -L / 2 + 0.4 * L, 0); c.anchor("outlet", 0, L / 2, 0);
    }
  });

  define("duct", {
    anchors: ["inlet", "outlet", "middle"],
    params: { path: points([[-1.5, 0, 0], [0, 0, 0], [0, 1.2, 0], [1.5, 1.2, 0]], 2, 12), radius: number(0.3, 0.08, 0.8), ribs: flag(true) },
    build: function (c, p) {
      var vectors = vectorsFrom(p.path);
      var curve = roundedPath(vectors, Math.max(0.4, p.radius * 2));
      var material = c.main("body"); material.side = THREE.DoubleSide;
      c.body.add(new THREE.Mesh(tubeGeometry(curve, p.radius, 16), material));
      if (p.ribs) {
        var ribCount = Math.min(40, Math.floor(curve.getLength() / 0.3));
        var ribGeometry = new THREE.TorusGeometry(p.radius * 1.03, 0.02, 6, 20);
        var forward = new THREE.Vector3(0, 0, 1), tangent = new THREE.Vector3();
        for (var rib = 0; rib < ribCount; rib += 1) {
          var fraction = (rib + 0.5) / ribCount;
          var ribMesh = new THREE.Mesh(ribGeometry, c.m("metal"));
          ribMesh.position.copy(curve.getPointAt(fraction));
          curve.getTangentAt(fraction, tangent);
          ribMesh.quaternion.setFromUnitVectors(forward, tangent.normalize());
          c.body.add(ribMesh);
        }
      }
      var middle = curve.getPointAt(0.5);
      c.anchor("inlet", vectors[0].x, vectors[0].y, vectors[0].z); c.anchor("outlet", vectors[vectors.length - 1].x, vectors[vectors.length - 1].y, vectors[vectors.length - 1].z); c.anchor("middle", middle.x, middle.y, middle.z);
    }
  });

  // ---- Visualize kit kinds: open casing, combustor with flames, flame, jet plume, airflow -------------------

  // A casing is turned from 88 segments (the reference engine uses 84 to 88), so its rim and wall read as smooth round metal.
  var CASING_RADIAL_SEGMENTS = 88;
  define("cutawayShell", {
    axis: "x", container: true, enclosure: true, anchors: ["start", "end", "wall", "interior"],
    params: { length: number(2.4, 0.3, 8), radius: number(1, 0.2, 3), endRadius: number(0, 0, 3), wall: number(0.12, 0.02, 0.5), openDeg: number(130, 0, 300) },
    build: function (c, p) {
      var L = p.length, R = p.radius, endRadius = p.endRadius > 0.05 ? p.endRadius : R;
      var wall = Math.min(p.wall, Math.min(R, endRadius) * 0.6);
      c.opened = true;
      c.body.add(new THREE.Mesh(openShell([[R, -L / 2], [endRadius, L / 2], [endRadius - wall, L / 2], [R - wall, -L / 2]], { openDeg: p.openDeg, facing: c.facingAngle, segments: CASING_RADIAL_SEGMENTS }), c.main("shell")));
      c.radialSegments = CASING_RADIAL_SEGMENTS;
      var farWall = (R + endRadius) / 2 - wall / 2;
      c.anchor("start", 0, -L / 2, 0); c.anchor("end", 0, L / 2, 0); c.anchor("wall", -Math.sin(c.facingAngle) * farWall, 0, -Math.cos(c.facingAngle) * farWall); c.anchor("interior", 0, 0, 0);
    }
  });

  // The animated parts below read the motion phase as time; a spinner of ratio 0 keeps the body from turning.
  function shaderTime(materials, scale) {
    return function (phase) { materials.forEach(function (material) { material.uniforms.uTime.value = phase * scale; }); };
  }

  define("combustor", {
    axis: "x", defaultMotion: "spin", container: true, anchors: ["liner", "can", "flame", "core"],
    params: { radius: number(0.9, 0.3, 2.5), length: number(1.2, 0.4, 3), cans: integer(10, 4, 16), flame: flag(true) },
    build: function (c, p) {
      var R = p.radius, L = p.length, innerRadius = R * 0.42, wall = Math.max(0.02, (R - innerRadius) * 0.14);
      c.spinner(0);
      c.body.add(c.openShell([[R, -L / 2], [R, L / 2], [R - wall, L / 2], [R - wall, -L / 2]], c.main("metal"), 56));
      c.body.add(c.openShell([[innerRadius + wall, -L * 0.47], [innerRadius + wall, L * 0.47], [innerRadius, L * 0.47], [innerRadius, -L * 0.47]], c.m("dark"), 48));
      var ringRadius = (R + innerRadius) / 2, room = R - innerRadius - 2 * wall;
      var canRadius = Math.max(0.025, room * 0.26), flameRadius = Math.max(0.03, room * 0.34);
      var nozzles = [], flames = [], materials = [];
      for (var index = 0; index < p.cans; index += 1) {
        var angle = index / p.cans * TAU, x = Math.sin(angle) * ringRadius, z = Math.cos(angle) * ringRadius;
        nozzles.push(new THREE.Matrix4().makeTranslation(x, -L * 0.36, z));
        if (p.flame) {
          var flame = flameMesh(flameRadius, L * 0.76, -L * 0.25, index * 1.37, 1);
          flame.position.x = x; flame.position.z = z;
          c.body.add(flame); flames.push(flame); materials.push(flame.material);
        }
      }
      c.body.add(mergeCopies(new THREE.CylinderGeometry(canRadius, canRadius * 0.72, L * 0.24, 14), nozzles, c.m("dark")));
      c.updaters.push(shaderTime(materials, 1.7)); c.updaters[0](0);
      var farWall = R - wall / 2;
      c.anchor("liner", -Math.sin(c.facingAngle) * farWall, 0, -Math.cos(c.facingAngle) * farWall); c.anchor("can", 0, -L * 0.36, ringRadius); c.anchor("flame", 0, -L * 0.1, ringRadius); c.anchor("core", 0, 0, 0);
    }
  });

  define("flame", {
    axis: "y", defaultMotion: "spin", anchors: ["base", "tip", "core"],
    params: { length: number(1.2, 0.2, 4), radius: number(0.28, 0.05, 1), intensity: number(1, 0.3, 2) },
    build: function (c, p) {
      c.spinner(0);
      var flame = flameMesh(p.radius, p.length, -p.length / 2, 0, p.intensity);
      c.body.add(flame);
      c.updaters.push(shaderTime([flame.material], 1.7)); c.updaters[0](0);
      c.anchor("base", 0, -p.length / 2, 0); c.anchor("tip", 0, p.length / 2, 0); c.anchor("core", 0, -p.length * 0.2, 0);
    }
  });

  define("jetPlume", {
    axis: "x", defaultMotion: "spin", anchors: ["nozzle", "core", "tip"],
    params: { length: number(2.8, 0.6, 6), radius: number(0.5, 0.1, 1.5), intensity: number(1, 0.3, 2), diamonds: number(4.5, 0, 8) },
    build: function (c, p) {
      c.spinner(0);
      var L = p.length, startRadius = p.radius, endRadius = p.radius * 0.45;
      function shell(lengthScale, from, to) {
        return flowSurfaceGeometry(L * lengthScale, function (t) { return from + (to - from) * Math.pow(t, 0.85) + Math.sin(Math.pow(t, 0.7) * Math.PI) * from * 0.14; }, 40, 32);
      }
      function uniformsFor(opacity, isCore, flutter) {
        return { uTime: { value: 0 }, uIntensity: { value: p.intensity }, uOpacity: { value: opacity }, uIsCore: { value: isCore }, uMachFreq: { value: p.diamonds }, uFlutter: { value: flutter } };
      }
      var outer = new THREE.Mesh(shell(1, startRadius, endRadius * 1.18), shaderMaterial("hot", PLUME_VERTEX, PLUME_FRAGMENT, uniformsFor(0.92 * 0.62, 0, startRadius * 0.14)));
      outer.renderOrder = 5;
      var inner = new THREE.Mesh(shell(0.86, startRadius * 0.54, endRadius * 0.26), shaderMaterial("hot", PLUME_VERTEX, PLUME_FRAGMENT, uniformsFor(0.92 * 0.88, 1, startRadius * 0.06)));
      inner.renderOrder = 6; inner.position.y = -L / 2 + L * 0.43;
      // A wide, faint mixing layer around the jet: hot gas shearing into the cold air, so the plume has a soft volumetric edge
      // that widens and fades with distance instead of ending at the outer shell.
      var mixing = new THREE.Mesh(shell(1.12, startRadius * 1.35, endRadius * 2.1), shaderMaterial("hot", PLUME_VERTEX, PLUME_FRAGMENT, uniformsFor(0.92 * 0.22, 0, startRadius * 0.3)));
      mixing.renderOrder = 4; c.body.add(mixing);
      c.body.add(outer); c.body.add(inner);
      // 44 stretched sparks stream down the plume in the reference's three fire colours.
      var sparkCount = 44, sparkColors = [0xfff1c2, 0xff5e14, 0xdc2626];
      var sparks = new THREE.InstancedMesh(new THREE.SphereGeometry(startRadius * 0.05, 8, 6), new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.68, depthWrite: false }), sparkCount);
      sparks.frustumCulled = false; sparks.renderOrder = 7;
      sparks.material.userData.role = "hot";
      var sparkSeeds = [];
      for (var sparkIndex = 0; sparkIndex < sparkCount; sparkIndex += 1) {
        sparks.setColorAt(sparkIndex, new THREE.Color(sparkColors[sparkIndex % 3]));
        var seed = (sparkIndex * 0.6180339887) % 1;
        sparkSeeds.push({ start: seed, speed: 0.55 + ((sparkIndex * 0.37) % 1) * 0.6, angle: sparkIndex * 2.399963, reach: 0.15 + ((sparkIndex * 0.73) % 1) * 0.7 });
      }
      c.body.add(sparks);
      var sparkMatrix = new THREE.Matrix4(), sparkQuaternion = new THREE.Quaternion(), sparkPosition = new THREE.Vector3(), sparkScale = new THREE.Vector3(0.38, 3.8, 0.38);
      function moveSparks(phase) {
        sparkSeeds.forEach(function (spark, index) {
          var along = (spark.start + phase * 0.5 * spark.speed) % 1;
          var radius = (startRadius + (endRadius - startRadius) * along) * spark.reach;
          sparkPosition.set(Math.cos(spark.angle) * radius, -L / 2 + along * L * 0.95, Math.sin(spark.angle) * radius);
          sparkMatrix.compose(sparkPosition, sparkQuaternion, sparkScale);
          sparks.setMatrixAt(index, sparkMatrix);
        });
        sparks.instanceMatrix.needsUpdate = true;
      }
      c.updaters.push(shaderTime([outer.material, inner.material, mixing.material], 2.5)); c.updaters[0](0);
      c.updaters.push(moveSparks); moveSparks(0);
      c.anchor("nozzle", 0, -L / 2, 0); c.anchor("core", 0, -L * 0.2, 0); c.anchor("tip", 0, L / 2, 0);
    }
  });

  define("airflow", {
    axis: "x", defaultMotion: "spin", anchors: ["inlet", "outlet", "middle"],
    params: { length: number(3, 0.5, 8), radius: number(0.7, 0.15, 2), hollow: number(0.4, 0, 0.9), endRadius: number(0.8, 0.2, 1.6), swirl: number(0.7, 0, 2), color: choice("cold", ["cold", "hot", "fluid"]) },
    build: function (c, p) {
      c.spinner(0);
      var key = c.role === "hot" || c.role === "cold" || c.role === "fluid" ? c.role : p.color, colors = FLOW_COLORS[key];
      var L = p.length, R = p.radius, materials = [];
      [0.22, 0.56, 0.88].forEach(function (fraction, layer) {
        var geometry = flowSurfaceGeometry(L, function (t) {
          var taper = 1 + (p.endRadius - 1) * t, innerR = R * p.hollow * taper, outerR = R * taper;
          return innerR + fraction * (outerR - innerR) + R * 0.15 * (0.45 + 0.55 * fraction) * Math.exp(-Math.pow(t / 0.14, 2));
        }, 36, 32);
        var material = shaderMaterial(key, AIR_VERTEX, AIR_FRAGMENT, { uTime: { value: 0 }, uOpacity: { value: 0.42 * [0.42, 0.58, 0.48][layer] }, uLayerPhase: { value: layer * 1.43 }, uSwirl: { value: p.swirl }, uColor: { value: colors[0].clone() }, uSecondary: { value: colors[1].clone() } });
        var mesh = new THREE.Mesh(geometry, material); mesh.renderOrder = 3;
        c.body.add(mesh); materials.push(material);
      });
      c.updaters.push(shaderTime(materials, 1.2)); c.updaters[0](0);
      c.anchor("inlet", 0, -L / 2, 0); c.anchor("outlet", 0, L / 2, 0); c.anchor("middle", 0, 0, 0);
    }
  });

  define("cabinet", {
    container: true, enclosure: true, seeThrough: true, anchors: ["frame", "shelf", "door", "interior"],
    params: { width: number(1.8, 0.8, 4), height: number(2.6, 0.8, 5), depth: number(1.6, 0.6, 3), shelves: integer(2, 0, 6), door: flag(true) },
    build: function (c, p) {
      var W = p.width, H = p.height, D = p.depth, post = 0.05;
      var frame = c.m("metal"), panel = c.main("shell");
      [-1, 1].forEach(function (a) { [-1, 1].forEach(function (b) { c.body.add(place(boxMesh(post, H, post, frame), a * (W / 2 - post / 2), 0, b * (D / 2 - post / 2))); }); });
      c.body.add(c.housed(place(boxMesh(W, H, 0.04, panel), 0, 0, -D / 2 + 0.02)));
      c.body.add(c.housed(place(boxMesh(W, 0.05, D, panel), 0, H / 2 - 0.025, 0)));
      c.body.add(c.housed(place(boxMesh(W, 0.05, D, panel), 0, -H / 2 + 0.025, 0)));
      var firstShelf = null;
      for (var shelf = 0; shelf < p.shelves; shelf += 1) {
        var shelfMesh = place(boxMesh(W - 0.12, 0.03, D - 0.12, c.m("body")), 0, -H / 2 + H * (shelf + 1) / (p.shelves + 1), 0);
        c.body.add(shelfMesh); if (!firstShelf) { firstShelf = shelfMesh; }
      }
      var hinge = new THREE.Group(); hinge.position.set(-W / 2, 0, D / 2); hinge.rotation.y = p.door ? 1.45 : 0; c.body.add(hinge);
      if (p.door) {
        hinge.add(c.housed(place(boxMesh(W * 0.98, H * 0.96, 0.05, panel), W / 2, 0, 0.03)));
        hinge.add(place(boxMesh(0.04, H * 0.3, 0.05, frame), W * 0.93, 0, 0.08));
      }
      c.anchor("frame", W / 2 - post / 2, H / 2 - post / 2, D / 2 - post / 2); c.anchor("shelf", 0, firstShelf ? firstShelf.position.y : 0, 0); c.anchor("door", 0, 0, 0, hinge); c.anchor("interior", 0, 0, 0);
    }
  });

  // ===========================================================================
  // Natural and other
  // ===========================================================================

  define("cell", {
    defaultMotion: "pulse", container: true, seeThrough: true, anchors: ["membrane", "nucleus", "nucleolus", "organelle"],
    params: { radius: number(0.9, 0.3, 2), organelles: integer(4, 0, 8) },
    build: function (c, p) {
      var R = p.radius;
      c.body.add(sphereMesh(R, c.m("glass"), 40, 28));
      var nucleus = place(sphereMesh(R * 0.38, c.m("cold"), 28, 20), R * 0.1, R * 0.05, 0); c.body.add(nucleus);
      c.body.add(place(sphereMesh(R * 0.12, c.m("hot"), 16, 12), R * 0.2, R * 0.1, R * 0.1));
      var firstOrganelle = null;
      for (var index = 0; index < p.organelles; index += 1) {
        var angle = index * 2.4, tilt = (index % 3 - 1) * 0.5, orbit = R * (0.62 + 0.1 * (index % 2));
        var organelle = new THREE.Mesh(new THREE.CapsuleGeometry(R * 0.07, R * 0.16, 4, 10), c.m(index % 2 ? "organic" : "accent"));
        organelle.position.set(Math.cos(angle) * orbit, Math.sin(tilt) * R * 0.4, Math.sin(angle) * orbit); organelle.rotation.set(angle, 0, angle * 0.5);
        c.body.add(organelle); if (!firstOrganelle) { firstOrganelle = organelle; }
      }
      c.anchor("membrane", R, 0, 0); c.anchor("nucleus", R * 0.1, R * 0.05, R * 0.38); c.anchor("nucleolus", R * 0.2, R * 0.1, R * 0.22);
      c.anchor("organelle", firstOrganelle ? firstOrganelle.position.x : R * 0.6, firstOrganelle ? firstOrganelle.position.y : 0, firstOrganelle ? firstOrganelle.position.z : 0);
    }
  });

  define("planet", {
    container: false, anchors: ["crust", "mantle", "core"],
    params: { radius: number(1.4, 0.5, 3), layers: integer(4, 2, 6) },
    build: function (c, p) {
      var R = p.radius, roleList = ["body", "accent", "organic", "hot", "hot", "hot"];
      c.body.rotation.y = Math.PI; // the cut faces the viewer
      for (var layer = 0; layer < p.layers; layer += 1) {
        var outerRadius = R * (p.layers - layer) / p.layers, innerRadius = R * (p.layers - layer - 1) / p.layers;
        var role = layer === 0 && p.layers > 1 ? roleList[0] : roleList[Math.min(5, Math.round(layer * 5 / (p.layers - 1)))];
        var material = c.m(role + "");
        var sphere = new THREE.Mesh(new THREE.SphereGeometry(outerRadius, 48, 28, 0, Math.PI * 1.5), material);
        material.side = THREE.DoubleSide;
        c.body.add(sphere);
        var capA = new THREE.Mesh(new THREE.RingGeometry(innerRadius, outerRadius, 40, 1, HALF_PI, Math.PI), material);
        var capB = new THREE.Mesh(new THREE.RingGeometry(innerRadius, outerRadius, 40, 1, HALF_PI, Math.PI), material);
        capB.rotation.y = -HALF_PI;
        c.body.add(capA); c.body.add(capB);
      }
      c.anchor("crust", -R, 0, 0); c.anchor("mantle", -R * 0.65, 0, 0); c.anchor("core", -R * 0.15, 0, 0);
    }
  });

  define("wave", {
    defaultMotion: "oscillate", anchors: ["start", "end", "crest", "trough"],
    params: { amplitude: number(0.3, 0.05, 1), wavelength: number(1, 0.3, 3), length: number(4, 1, 8) },
    build: function (c, p) {
      var curve = new THREE.Curve();
      curve.getPoint = function (t, target) { var x = -p.length / 2 + t * p.length; return (target || new THREE.Vector3()).set(x, p.amplitude * Math.sin(TAU * (x + p.length / 2) / p.wavelength), 0); };
      var mover = new THREE.Group(); c.body.add(mover);
      mover.add(new THREE.Mesh(new THREE.TubeGeometry(curve, Math.min(400, Math.ceil(p.length / p.wavelength * 24)), 0.035, 8, false), c.main("cold")));
      c.mover = mover; c.moverAmplitude = p.wavelength * 0.5; c.oscillateAxis = "x";
      c.anchor("start", -p.length / 2, 0, 0, mover); c.anchor("end", p.length / 2, 0, 0, mover);
      c.anchor("crest", -p.length / 2 + p.wavelength / 4, p.amplitude, 0, mover); c.anchor("trough", -p.length / 2 + p.wavelength * 0.75, -p.amplitude, 0, mover);
    }
  });

  // Valve leaflets, the three cusps of the aortic and pulmonary valves, and the chordae tendineae (thin strands from the papillary
  // muscles to the free edges of the mitral and tricuspid leaflets). Returns the parts a cardiac cycle moves.
  function heartInternals(c) {
    var leafletMaterial = makeMaterial("tissue"); leafletMaterial.color.set(0xe9b9ae);
    leafletMaterial.side = THREE.DoubleSide;
    var valves = [];
    function atrioventricularValve(name, annulus, leafletCount, papillaryTips) {
      var group = new THREE.Group();
      group.position.set(annulus[0], annulus[1], annulus[2]);
      var tips = [];
      for (var index = 0; index < leafletCount; index += 1) {
        var span = leafletCount === 2 ? (index === 0 ? 2.5 : 1.8) : 1.9;
        var startAngle = index * (Math.PI * 2 / leafletCount);
        var geometry = new THREE.ConeGeometry(0.15, 0.2, 18, 1, true, startAngle, span);
        geometry.rotateX(Math.PI); // apex down: the free edge hangs into the ventricle
        geometry.translate(0, -0.12, 0);
        var leaflet = new THREE.Mesh(geometry, leafletMaterial);
        group.add(leaflet);
        var middleAngle = startAngle + span / 2;
        tips.push([annulus[0] + 0.04 * Math.sin(middleAngle), annulus[1] - 0.22, annulus[2] + 0.04 * Math.cos(middleAngle)]);
      }
      c.body.add(group);
      // Chordae: three strands from each papillary tip fan out to the leaflet edges.
      papillaryTips.forEach(function (tip, tipIndex) {
        tips.forEach(function (edge, edgeIndex) {
          if ((edgeIndex + tipIndex) % 2 === 1 && leafletCount === 2) { return; }
          [0, 1].forEach(function (strand) {
            var edgePoint = [edge[0] + (strand - 0.5) * 0.06, edge[1] + 0.02, edge[2] + (strand - 0.5) * 0.04];
            var middle = [(tip[0] + edgePoint[0]) / 2 + (strand - 0.5) * 0.02, (tip[1] + edgePoint[1]) / 2, (tip[2] + edgePoint[2]) / 2];
            c.body.add(sweepShape([tip, middle, edgePoint], [0.006, 0.005, 0.004], "tissue"));
          });
        });
      });
      valves.push({ name: name, group: group });
    }
    atrioventricularValve("mitral", [0.44, 0.2, -0.12], 2, [[0.3, -0.18, -0.02], [0.46, -0.18, 0.02]]);
    atrioventricularValve("tricuspid", [-0.42, 0.14, 0.06], 3, [[-0.34, -0.25, 0.1], [-0.4, -0.4, 0.22]]);
    // Semilunar valves: three bowl-shaped cusps in the root of the aorta and of the pulmonary trunk.
    [["aortic", [0.14, 0.3, -0.02]], ["pulmonary", [-0.2, 0.3, 0.1]]].forEach(function (valve) {
      var group = new THREE.Group();
      group.position.set(valve[1][0], valve[1][1], valve[1][2]);
      for (var cusp = 0; cusp < 3; cusp += 1) {
        var angle = cusp * Math.PI * 2 / 3;
        var bowl = new THREE.Mesh(new THREE.SphereGeometry(0.085, 14, 8, 0, Math.PI * 2, Math.PI / 2, Math.PI / 2 * 0.9), leafletMaterial);
        bowl.position.set(Math.sin(angle) * 0.06, -0.02, Math.cos(angle) * 0.06);
        bowl.scale.set(1, 1.1, 0.7);
        bowl.rotation.y = angle;
        group.add(bowl);
      }
      c.body.add(group);
      valves.push({ name: valve[0], group: group });
    });
    c.valves = valves;
  }

  // One heartbeat (phase 0..1): the atria squeeze first, then the ventricles (with a slight twist), then everything relaxes; the
  // mitral and tricuspid valves close as the ventricles squeeze and the aortic and pulmonary valves open. The chambers move by
  // a vertex-shader displacement of the tissue mesh (one uniform), the valves by their own groups.
  function heartCardiacCycle(c, tissue, baseScale) {
    // The tissue shader (see patchTissueShader) already carries the displacement; the heart only owns its uniform, so no extra
    // program is compiled when a heart appears.
    var contraction = { value: new THREE.Vector2(0, 0) };
    tissue.traverse(function (node) { if (node.isMesh && node.userData.isSculptSurface) { node.material.userData.heartContraction = contraction; } });
    function bump(time, start, end) { return time > start && time < end ? Math.sin(Math.PI * (time - start) / (end - start)) : 0; }
    var cycle = function (phase) {
      // phase is the pulse clock (the generic pulse uses sin(phase * 4)): one beat per 2 pi / 4 of it.
      var beat = ((phase * 4 / (Math.PI * 2)) % 1 + 1) % 1;
      var atrial = bump(beat, 0.0, 0.14), ventricular = bump(beat, 0.12, 0.7);
      contraction.value.set(atrial, ventricular);
      c.body.scale.setScalar(baseScale * (1 - 0.03 * ventricular));
      (c.valves || []).forEach(function (valve) {
        var isAtrioventricular = valve.name === "mitral" || valve.name === "tricuspid";
        // Atrioventricular valves hang closed while the ventricles squeeze and fall open against the wall as they fill.
        var openness = isAtrioventricular ? 1 - clampNumber(ventricular * 3, 0, 1) : clampNumber(ventricular * 3, 0, 1);
        if (isAtrioventricular) { valve.group.scale.set(1 + 0.3 * openness, 1 - 0.35 * openness, 1 + 0.3 * openness); }
        else { valve.group.scale.set(1 + 0.25 * openness, 1 - 0.7 * openness, 1 + 0.25 * openness); }
      });
    };
    cycle.state = contraction.value; // (atrial, ventricular) contraction, 0..1
    return cycle;
  }

  // The great vessels, the coronary arteries and veins, and the chamber centrelines of the heart.
  function heartVessels(c, groovePoints, surfacePoint, view, sectionZ) {
    // Vessel colour: real tissue, not primary red and blue. Absolute target colours (pinkish-cream adventitia with a red tint for
    // arteries, dusky purple-blue for veins), mottled, fading into the heart's own colour over the first fifth of the vessel so the
    // root merges with the organ instead of stopping at it.
    var VESSEL_TARGETS = { artery: [0.84, 0.55, 0.5], vein: [0.4, 0.42, 0.64], coronaryArtery: [0.74, 0.28, 0.27], coronaryVein: [0.42, 0.34, 0.56] };
    var HEART_SURFACE_COLOR = [0.79, 0.4, 0.36];
    function paintVessel(part, role, kind, path, seed, cutZ) {
      var curve = new THREE.CatmullRomCurve3(path.map(function (point) { return new THREE.Vector3(point[0], point[1], point[2]); }), false, "catmullrom", 0.5);
      var samples = curve.getSpacedPoints(48), base = new THREE.Color(ROLES[role].color), target = VESSEL_TARGETS[kind];
      var capColor = [0.9, 0.78, 0.7], probe = new THREE.Vector3();
      part.traverse(function (node) {
        if (!node.isMesh || !node.geometry.attributes.position) { return; }
        var positions = node.geometry.attributes.position, colors = new Float32Array(positions.count * 3);
        var capStart = node.geometry.userData.capVertexStart;
        for (var vertex = 0; vertex < positions.count; vertex += 1) {
          var x = positions.getX(vertex), y = positions.getY(vertex), z = positions.getZ(vertex);
          probe.set(x, y, z);
          var nearest = 0, nearestDistance = Infinity;
          for (var sampleIndex = 0; sampleIndex < samples.length; sampleIndex += 1) { var distance = probe.distanceToSquared(samples[sampleIndex]); if (distance < nearestDistance) { nearestDistance = distance; nearest = sampleIndex; } }
          var along = nearest / (samples.length - 1);
          var rootFade = clampNumber(1 - along / 0.2, 0, 1); rootFade = rootFade * rootFade * (3 - 2 * rootFade);
          var lightness = 1 + 0.1 * fractalNoise3(x * 5 + seed, y * 5, z * 5, 3);
          var tint = 0.07 * fractalNoise3(x * 2.5 - seed, y * 2.5 + 3.1, z * 2.5, 2);
          var isCap = capStart !== undefined && vertex >= capStart;
          var red = isCap ? capColor[0] : target[0] + (HEART_SURFACE_COLOR[0] - target[0]) * rootFade;
          var green = isCap ? capColor[1] : target[1] + (HEART_SURFACE_COLOR[1] - target[1]) * rootFade;
          var blue = isCap ? capColor[2] : target[2] + (HEART_SURFACE_COLOR[2] - target[2]) * rootFade;
          colors[vertex * 3] = clampNumber(red * lightness * (1 + tint), 0, 2.6) / base.r;
          colors[vertex * 3 + 1] = clampNumber(green * lightness, 0, 2.6) / base.g;
          colors[vertex * 3 + 2] = clampNumber(blue * lightness * (1 - tint), 0, 2.6) / base.b;
        }
        node.geometry.setAttribute("color", new THREE.BufferAttribute(colors, 3));
      });
    }
    var vesselCounter = 0;
    // flare: the first radius is widened (a fillet) so the root grows out of the heart instead of butting into it.
    // free end: a cut with a visible wall (a pale ring) around a dark lumen, unless the vessel tapers away softly.
    function vessel(name, path, radii, role, options) {
      var settings = options || {};
      var flared = radii.slice(); if (settings.flare) { flared[0] = radii[0] * 1.45; if (flared.length > 2) { flared[1] = radii[1] * 1.15; } }
      var part = sweepShape(path, flared, role);
      part.name = name;
      if (settings.cutZ !== undefined) {
        part.traverse(function (node) {
          if (!node.isMesh || !node.geometry.attributes.position) { return; }
          var geometry = node.geometry;
          if (!geometry.attributes.normal) { geometry.computeVertexNormals(); }
          var clipped = clipMeshAtPlaneZ(geometry.attributes.position.array, geometry.attributes.normal.array, geometry.index.array, settings.cutZ, new Float32Array(geometry.attributes.position.count).fill(1));
          var rebuilt = new THREE.BufferGeometry();
          rebuilt.setAttribute("position", new THREE.BufferAttribute(new Float32Array(clipped.positions), 3)); rebuilt.setAttribute("normal", new THREE.BufferAttribute(new Float32Array(clipped.normals), 3)); rebuilt.setIndex(new THREE.BufferAttribute(new Uint32Array(clipped.indices), 1));
          rebuilt.userData.capVertexStart = clipped.capVertexStart; rebuilt.computeBoundingBox(); rebuilt.computeBoundingSphere();
          node.geometry.dispose(); node.geometry = rebuilt;
          if (clipped.indices.length === 0) { node.visible = false; }
        });
      }
      paintVessel(part, role, settings.kind || (role === "vein" ? "vein" : "artery"), path, vesselCounter * 7.3, settings.cutZ);
      vesselCounter += 1;
      c.body.add(part);
      var last = path[path.length - 1], before = path[path.length - 2], endRadius = flared[flared.length - 1];
      if (!settings.taper && (settings.cutZ === undefined || last[2] < settings.cutZ - 0.01)) {
        var direction = new THREE.Vector3(last[0] - before[0], last[1] - before[1], last[2] - before[2]).normalize();
        var orient = new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0, 0, 1), direction);
        // wall: a pale annulus on the cut; lumen: a dark disc set back, with a short dark inner tube so the opening has depth
        var ringGeometry = new THREE.RingGeometry(endRadius * 0.72, endRadius * 1.0, 24);
        ringGeometry.setAttribute("color", new THREE.BufferAttribute(new Float32Array(ringGeometry.attributes.position.count * 3).fill(1), 3));
        var ringMaterial = makeMaterial("cartilage"); ringMaterial.side = THREE.DoubleSide; ringMaterial.color.set(0xe9c9b8);
        var ring = new THREE.Mesh(ringGeometry, ringMaterial); ring.position.set(last[0], last[1], last[2]); ring.quaternion.copy(orient); c.body.add(ring);
        var tubeGeometry = new THREE.CylinderGeometry(endRadius * 0.72, endRadius * 0.72, 0.16, 20, 1, true);
        tubeGeometry.rotateX(Math.PI / 2); tubeGeometry.translate(0, 0, -0.08);
        tubeGeometry.setAttribute("color", new THREE.BufferAttribute(new Float32Array(tubeGeometry.attributes.position.count * 3).fill(0.3), 3));
        var tubeMaterial = makeMaterial("dark"); tubeMaterial.side = THREE.BackSide;
        var tube = new THREE.Mesh(tubeGeometry, tubeMaterial); tube.position.copy(ring.position); tube.quaternion.copy(orient); c.body.add(tube);
      }
      c.centreline(settings.centreline || name, path, radii[0]);
      return part;
    }
    // Great vessels. The pulmonary arteries carry blood that still needs oxygen (dusky blue), the pulmonary veins fresh blood (red).
    // In a section the part of a vessel in front of the cut plane is cut away with the front of the heart (cutZ).
    var cutZ = view === "section" ? sectionZ : undefined;
    var tierOne = { flare: true, cutZ: cutZ }, tierTwo = { cutZ: cutZ };
    vessel("aorta", [[0.14, 0.45, -0.02], [0.14, 0.98, -0.03], [-0.02, 1.3, -0.08], [-0.32, 1.22, -0.16], [-0.46, 0.8, -0.2], [-0.5, 0.25, -0.26]], [0.15, 0.145, 0.14, 0.13, 0.12, 0.1], "artery", { flare: true, cutZ: cutZ, taper: false });
    vessel("brachiocephalic", [[0.06, 1.25, -0.05], [0.09, 1.38, -0.04], [0.11, 1.5, -0.03]], [0.075, 0.068, 0.055], "artery", tierTwo);
    vessel("left_carotid", [[-0.06, 1.28, -0.09], [-0.09, 1.4, -0.08], [-0.11, 1.5, -0.08]], [0.058, 0.052, 0.042], "artery", tierTwo);
    vessel("left_subclavian", [[-0.2, 1.25, -0.13], [-0.34, 1.35, -0.13], [-0.5, 1.4, -0.13]], [0.062, 0.056, 0.045], "artery", tierTwo);
    vessel("pulmonary_artery", [[-0.2, 0.45, 0.1], [-0.2, 0.88, 0.1], [-0.3, 1.14, 0.0], [-0.72, 1.24, -0.06], [-1.15, 1.16, -0.12]], [0.12, 0.115, 0.1, 0.085, 0.066], "vein", tierOne);
    vessel("left_pulmonary_artery", [[-0.28, 1.12, 0.0], [0.0, 1.27, -0.1], [0.55, 1.27, -0.2], [1.15, 1.14, -0.26]], [0.085, 0.077, 0.068, 0.058], "vein", tierTwo);
    vessel("vena_cava", [[-0.62, 1.4, 0.0], [-0.62, 1.14, 0.02], [-0.6, 0.8, 0.05], [-0.55, 0.45, 0.08]], [0.12, 0.12, 0.12, 0.12], "vein", { flare: false, cutZ: cutZ });
    vessel("inferior_vena_cava", [[-0.5, -0.75, -0.1], [-0.5, -0.5, -0.08], [-0.48, -0.1, -0.05]], [0.11, 0.11, 0.11], "vein", tierTwo);
    vessel("pulmonary_veins", [[1.68, 0.9, -0.3], [1.0, 0.65, -0.24], [0.5, 0.45, -0.18]], [0.065, 0.07, 0.078], "artery", tierTwo);
    vessel("pulmonary_veins_lower", [[1.68, 0.28, -0.36], [0.95, 0.42, -0.3], [0.52, 0.42, -0.2]], [0.058, 0.062, 0.07], "artery", tierTwo);
    vessel("pulmonary_veins_upper_back", [[0.25, 1.0, -0.7], [0.3, 0.85, -0.5], [0.4, 0.68, -0.34]], [0.06, 0.065, 0.072], "artery", tierTwo);
    vessel("pulmonary_veins_right_back", [[-0.35, 0.92, -0.7], [-0.1, 0.8, -0.52], [0.2, 0.62, -0.38]], [0.06, 0.065, 0.072], "artery", tierTwo);
    // Coronary arteries and veins lie in the surface grooves, so they belong to the intact view (a section removes the front of the heart).
    if (view === "intact") {
      var coronary = { kind: "coronaryArtery", taper: true }, coronaryVein = { kind: "coronaryVein", taper: true };
      vessel("coronary_lad", groovePoints.lad, [0.04, 0.034, 0.028, 0.022, 0.016], "artery", coronary);
      vessel("diagonal_1", [groovePoints.lad[1], surfacePoint([0.42, 0.0, 0.58]), surfacePoint([0.62, -0.22, 0.5])], [0.024, 0.02, 0.014], "artery", coronary);
      vessel("diagonal_2", [groovePoints.lad[2], surfacePoint([0.5, -0.5, 0.52]), surfacePoint([0.7, -0.72, 0.36])], [0.022, 0.018, 0.012], "artery", coronary);
      vessel("coronary_circumflex", groovePoints.circumflex, [0.036, 0.03, 0.024, 0.018], "artery", coronary);
      vessel("coronary_right", groovePoints.right_coronary, [0.04, 0.034, 0.028, 0.022, 0.016], "artery", coronary);
      vessel("marginal_right", [groovePoints.right_coronary[2], surfacePoint([-0.58, -0.35, 0.5]), surfacePoint([-0.45, -0.7, 0.42])], [0.022, 0.018, 0.012], "artery", coronary);
      vessel("great_cardiac_vein", groovePoints.cardiac_vein, [0.03, 0.028, 0.024, 0.018], "vein", coronaryVein);
    }
    // Chamber paths for the flows: the blood's way through each chamber, one after the other.
    c.centreline("right_atrium", [[-0.55, 0.45, 0.05], [-0.5, 0.15, 0.05], [-0.4, -0.05, 0.05]], 0.1);
    c.centreline("right_ventricle", [[-0.4, -0.05, 0.05], [-0.38, -0.45, 0.08], [-0.25, -0.1, 0.1], [-0.2, 0.4, 0.1]], 0.1);
    c.centreline("left_atrium", [[1.5, 0.85, -0.3], [1.0, 0.65, -0.24], [0.5, 0.45, -0.18]], 0.07);
    c.centreline("left_ventricle", [[0.5, 0.45, -0.18], [0.46, -0.2, -0.05], [0.42, -0.6, 0.0], [0.25, -0.1, -0.03], [0.14, 0.45, -0.02]], 0.1);
    c.anchor("left_ventricle", 0.38, -0.35, 0.0); c.anchor("right_ventricle", -0.33, -0.3, 0.1); c.anchor("left_atrium", 0.55, 0.55, -0.22); c.anchor("right_atrium", -0.5, 0.35, 0.05);
    c.anchor("aorta", 0.14, 0.98, -0.03); c.anchor("pulmonary_artery", -0.2, 0.88, 0.1); c.anchor("vena_cava", -0.62, 1.14, 0.02);
  }

  // The heart: a medical-illustration build. One sculpted organ (thick-walled left ventricle, thin right ventricle wrapped over the
  // front, septum, apex, two atria with frilly auricles) opened by two windows over the ventricles so the walls, trabeculae,
  // papillary muscles and valves show, grooves carrying the coronary vessels, lumpy yellow epicardial fat, the great vessels as
  // tapered sweeps with capped ends, and named centrelines that flow(heart, name) rides.
  var HEART_SCALE = 0.95;
  function heartBodyBlobs() {
    return [
      // Ventricles: the left wall is thick (0.2), the right thin (0.08); the right one lies over the front of the left.
      { shape: "ellipsoid", at: [0.3, -0.3, -0.05], radii: [0.55, 0.95, 0.55], rot: [0, 0, 0.5], wall: 0.24, name: "left_ventricle" },
      { shape: "ellipsoid", at: [-0.3, -0.2, 0.18], radii: [0.52, 0.8, 0.42], rot: [0, 0, 0.3], wall: 0.08, name: "right_ventricle" },
      { shape: "ellipsoid", at: [-0.03, -0.3, 0.08], radii: [0.1, 0.7, 0.34], rot: [0, 0, 0.4] },
      { shape: "ellipsoid", at: [0.66, -1.08, 0.04], radii: [0.2, 0.26, 0.2], rot: [0, 0, 0.5] },
      // Atria
      { shape: "ellipsoid", at: [0.5, 0.6, -0.28], radii: [0.42, 0.3, 0.32], wall: 0.06, name: "left_atrium" },
      { shape: "ellipsoid", at: [-0.55, 0.52, 0.08], radii: [0.34, 0.4, 0.32], wall: 0.06, name: "right_atrium" },
      // Auricles: a lobe with scalloped bumps along its edge (the frilly look)
      { shape: "capsule", from: [0.72, 0.62, 0.1], to: [0.5, 0.98, 0.3], radius: 0.1 },
      { shape: "sphere", at: [0.78, 0.74, 0.16], radius: 0.07 }, { shape: "sphere", at: [0.66, 0.9, 0.26], radius: 0.065 }, { shape: "sphere", at: [0.54, 1.02, 0.32], radius: 0.06 }, { shape: "sphere", at: [0.62, 0.66, 0.24], radius: 0.06 },
      { shape: "capsule", from: [-0.64, 0.8, 0.28], to: [-0.2, 0.92, 0.42], radius: 0.1 },
      { shape: "sphere", at: [-0.5, 0.92, 0.38], radius: 0.07 }, { shape: "sphere", at: [-0.34, 0.99, 0.42], radius: 0.065 }, { shape: "sphere", at: [-0.2, 0.84, 0.46], radius: 0.06 }, { shape: "sphere", at: [-0.62, 0.7, 0.4], radius: 0.06 },
      // Papillary muscles and the moderator band
      { shape: "capsule", from: [0.35, -0.55, -0.12], to: [0.3, -0.18, -0.02], radius: 0.065 },
      { shape: "capsule", from: [0.55, -0.55, -0.08], to: [0.46, -0.18, 0.02], radius: 0.055 },
      { shape: "capsule", from: [-0.1, -0.62, 0.12], to: [-0.4, -0.4, 0.22], radius: 0.04 },
      { shape: "capsule", from: [-0.3, -0.6, 0.0], to: [-0.34, -0.25, 0.1], radius: 0.05 },
      // Trabeculae carneae: ridges and knobs on the inner walls (they live in the hollow chambers)
      { shape: "capsule", from: [0.42, -0.75, -0.28], to: [0.52, -0.3, -0.3], radius: 0.03 },
      { shape: "capsule", from: [0.15, -0.75, -0.3], to: [0.3, -0.4, -0.38], radius: 0.035 },
      { shape: "capsule", from: [0.6, -0.35, -0.12], to: [0.66, -0.05, -0.1], radius: 0.03 },
      { shape: "capsule", from: [-0.55, -0.7, 0.05], to: [-0.62, -0.3, 0.12], radius: 0.03 },
      { shape: "capsule", from: [-0.45, -0.75, -0.08], to: [-0.2, -0.78, 0.02], radius: 0.03 },
      // Roots of the great vessels
      { shape: "capsule", from: [0.14, 0.2, -0.02], to: [0.13, 0.62, -0.03], radius: 0.17 },
      { shape: "capsule", from: [-0.2, 0.2, 0.12], to: [-0.2, 0.66, 0.1], radius: 0.15 },
      { shape: "capsule", from: [-0.6, 0.5, 0.05], to: [-0.62, 0.98, 0.02], radius: 0.14 },
      { shape: "capsule", from: [-0.47, -0.25, -0.1], to: [-0.5, -0.05, -0.05], radius: 0.13 }
    ];
  }
  // Openings: valves between chambers and through the vessel roots (always), and the two windows that open the ventricles.
  function heartOpenings() {
    return [
      { shape: "sphere", at: [0.44, 0.2, -0.12], radius: 0.2, op: "subtract" },
      { shape: "sphere", at: [-0.42, 0.14, 0.06], radius: 0.19, op: "subtract" },
      { shape: "capsule", from: [0.14, 0.15, -0.02], to: [0.13, 0.66, -0.03], radius: 0.09, op: "subtract" },
      { shape: "capsule", from: [-0.2, 0.15, 0.1], to: [-0.2, 0.68, 0.1], radius: 0.085, op: "subtract" }
    ];
  }
  define("heart", {
    defaultMotion: "pulse", container: false, anchors: ["left_ventricle", "right_ventricle", "left_atrium", "right_atrium", "aorta", "pulmonary_artery", "vena_cava"],
    params: { size: number(1, 0.4, 2.5), view: choice("section", ["section", "intact"]) },
    build: function (c, p) {
      // "section": a coronal four-chamber cut at z = SECTION_Z, the front of the heart removed, the cut face striated muscle.
      // "intact": the closed organ, with the coronary vessels and fat lying in its grooves.
      var view = p.view === "intact" ? "intact" : "section", SECTION_Z = 0.06;
      var bodyBlobs = heartBodyBlobs(), openings = heartOpenings();
      var closedField = prepareSculpt(bodyBlobs.concat(openings), { blend: 0.12, noise: { amp: 0.018, freq: 3, octaves: 3 } }, "draft").field;
      var heartCentre = new THREE.Vector3(0.05, -0.15, 0.0);
      // Where the heart's outside surface is, from a guess near it: march toward the centre until the field turns negative.
      function surfacePoint(guess) {
        var start = new THREE.Vector3(guess[0], guess[1], guess[2]);
        var toCentre = new THREE.Vector3().subVectors(heartCentre, start).normalize();
        var from = start.clone().addScaledVector(toCentre, -0.8), step = 0.02, previous = from.clone();
        for (var travelled = 0; travelled < 2.4; travelled += step) {
          var point = from.clone().addScaledVector(toCentre, travelled);
          if (closedField(point.x, point.y, point.z) < 0) {
            var low = previous, high = point;
            for (var bisection = 0; bisection < 8; bisection += 1) { var middle = low.clone().add(high).multiplyScalar(0.5); if (closedField(middle.x, middle.y, middle.z) < 0) { high = middle; } else { low = middle; } }
            return high.toArray();
          }
          previous = point;
        }
        return guess;
      }
      var grooveGuides = {
        lad: [[0.05, 0.55, 0.5], [0.12, 0.1, 0.62], [0.25, -0.35, 0.58], [0.42, -0.75, 0.42], [0.62, -1.1, 0.2]],
        cardiac_vein: [[0.1, 0.5, 0.45], [0.2, 0.05, 0.6], [0.34, -0.4, 0.55], [0.48, -0.8, 0.4]],
        circumflex: [[0.3, 0.55, 0.05], [0.62, 0.35, 0.0], [0.9, 0.05, -0.15], [0.95, -0.35, -0.2]],
        right_coronary: [[-0.05, 0.5, 0.35], [-0.4, 0.28, 0.45], [-0.72, 0.0, 0.4], [-0.82, -0.4, 0.3], [-0.65, -0.85, 0.2]]
      };
      var groovePoints = {};
      Object.keys(grooveGuides).forEach(function (name) { groovePoints[name] = grooveGuides[name].map(surfacePoint); });
      var grooves = [];
      if (view === "intact") {
        ["lad", "circumflex", "right_coronary"].forEach(function (name) {
          for (var index = 0; index + 1 < groovePoints[name].length; index += 1) { grooves.push({ shape: "capsule", from: groovePoints[name][index], to: groovePoints[name][index + 1], radius: 0.034, op: "subtract", blend: 0.04 }); }
        });
      }
      // Chambers, for painting the inner lining (a point on the surface inside one is an inner wall).
      var chambers = [{ at: [0.3, -0.3, -0.05], radii: [0.55 - 0.24, 0.95 - 0.24, 0.55 - 0.24], tilt: 0.5 }, { at: [-0.3, -0.2, 0.18], radii: [0.52 - 0.08, 0.8 - 0.08, 0.42 - 0.08], tilt: 0.3 }, { at: [0.5, 0.6, -0.28], radii: [0.36, 0.24, 0.26], tilt: 0 }, { at: [-0.55, 0.52, 0.08], radii: [0.28, 0.34, 0.26], tilt: 0 }];
      function insideChamber(x, y, z) {
        return chambers.some(function (chamber) {
          var offsetX = x - chamber.at[0], offsetY = y - chamber.at[1];
          var localX = offsetX * Math.cos(chamber.tilt) + offsetY * Math.sin(chamber.tilt), localY = -offsetX * Math.sin(chamber.tilt) + offsetY * Math.cos(chamber.tilt);
          var dx = localX / chamber.radii[0], dy = localY / chamber.radii[1], dz = (z - chamber.at[2]) / chamber.radii[2];
          return dx * dx + dy * dy + dz * dz < 1.25;
        });
      }
      function colorizer(x, y, z) {
        if (insideChamber(x, y, z) && !(view === "section" && Math.abs(z - SECTION_Z) < 0.004)) { return [1.12, 1.45, 1.5]; } // the lining of a chamber: paler, pinker
        return null;
      }
      var tissueOptions = { blend: 0.12, noise: { amp: 0.018, freq: 3, octaves: 3 }, colorizer: colorizer };
      if (view === "section") { tissueOptions.cutAtZ = SECTION_Z; }
      var tissue = sculptShape(bodyBlobs.concat(openings, grooves), tissueOptions, "organic");
      tissue.traverse(function (node) { if (node.isMesh && node.userData.isSculptSurface) { node.material.userData.cutPlaneZ = view === "section" ? SECTION_Z : 1e9; } });
      c.body.add(tissue);

      // Epicardial fat: a continuous lobulated layer. Lobules of many sizes (flattened against the heart's surface) are merged
      // into one sculpt, along the grooves in the intact view, and around the heart's outline at the cut in the section
      // (where the grooves cross the plane), plus a cuff around the roots of the great vessels.
      var fatBlobs = [], orient = new THREE.Quaternion(), zAxis = new THREE.Vector3(0, 0, 1);
      function lobule(centre, outward, size, seed) {
        orient.setFromUnitVectors(zAxis, outward);
        var euler = new THREE.Euler().setFromQuaternion(orient, "XYZ");
        var jitter = hashUnit(seed, Math.round(centre.x * 100), Math.round(centre.y * 100));
        var lump = size * (0.55 + jitter * 0.9);
        fatBlobs.push({ shape: "ellipsoid", at: centre.toArray(), radii: [lump, lump * (0.8 + jitter * 0.5), lump * 0.5], rot: [euler.x, euler.y, euler.z] });
      }
      function fatAlong(points, size, spacing) {
        var seed = 0;
        for (var index = 0; index + 1 < points.length; index += 1) {
          var from = new THREE.Vector3().fromArray(points[index]), to = new THREE.Vector3().fromArray(points[index + 1]);
          var tangent = new THREE.Vector3().subVectors(to, from), length = tangent.length(); tangent.normalize();
          for (var travelled = 0; travelled < length; travelled += spacing) {
            var along = from.clone().addScaledVector(tangent, travelled);
            var outward = new THREE.Vector3().subVectors(along, heartCentre).normalize();
            var sideways = new THREE.Vector3().crossVectors(outward, tangent).normalize();
            [-1, 0, 1].forEach(function (lane) {
              seed += 1;
              lobule(along.clone().addScaledVector(outward, 0.015).addScaledVector(sideways, lane * 0.055 + (hashUnit(seed, 3, 5) - 0.5) * 0.04), outward, size * (lane === 0 ? 1 : 0.8), seed);
            });
          }
        }
      }
      var sectionContrast = [];
      if (view === "intact") {
        fatAlong(groovePoints.lad, 0.06, 0.09); fatAlong(groovePoints.right_coronary, 0.065, 0.1);
        fatAlong([surfacePoint([0.95, 0.6, 0.15]), surfacePoint([0.6, 1.0, 0.2])], 0.055, 0.1);
      } else {
        // A continuous epicardial layer around the outline at the cut: a lobule every 7 degrees, thin on the ventricle walls and
        // thick (and bigger-lobed) in the AV and interventricular grooves and around the vessel roots.
        var grooveAngles = [165, 190, 330, 350, 300, 255, 80, 60, 100];
        for (var angleDegrees = 0, lobuleIndex = 0; angleDegrees < 360; angleDegrees += 7, lobuleIndex += 1) {
          var radians = angleDegrees * Math.PI / 180;
          var hit = new THREE.Vector3().fromArray(surfacePoint([heartCentre.x + Math.cos(radians) * 2, heartCentre.y + Math.sin(radians) * 2, SECTION_Z]));
          if (hit.distanceTo(heartCentre) > 1.75) { continue; } // no organ in this direction (the guess came back unchanged)
          var outward = new THREE.Vector3().subVectors(hit, heartCentre); outward.z = 0; outward.normalize();
          var nearestGroove = Math.min.apply(null, grooveAngles.map(function (angle) { var delta = Math.abs(((angleDegrees - angle + 540) % 360) - 180); return delta; }));
          var thickness = 0.012 + 0.045 * Math.max(0, 1 - nearestGroove / 28);
          var jitterSize = 0.8 + 0.6 * hashUnit(lobuleIndex, 7, 11);
          lobule(hit.clone().addScaledVector(outward, thickness * 0.3), outward, (0.03 + thickness * 0.6) * jitterSize, lobuleIndex + 3);
          if (nearestGroove < 20) { lobule(hit.clone().addScaledVector(outward, thickness * 0.5), outward, 0.055 * jitterSize, lobuleIndex + 91); }
          if (nearestGroove < 10 && lobuleIndex % 3 === 0) { sectionContrast.push({ at: hit.clone().addScaledVector(outward, 0.04), outward: outward, index: lobuleIndex }); }
        }
      }
      if (fatBlobs.length > 150) { fatBlobs.length = 150; }
      function fatColorizer(x, y, z) {
        var yellowness = 0.5 + 0.5 * fractalNoise3(x * 9 + 2, y * 9, z * 9, 2);
        return [0.98 + 0.06 * yellowness, 0.8 + 0.28 * (1 - yellowness), 0.5 + 0.5 * (1 - yellowness)]; // cream to deep yellow
      }
      var fatOptions = { blend: 0.1, noise: { amp: 0.014, freq: 8, octaves: 2 }, colorizer: fatColorizer };
      if (view === "section") { fatOptions.cutAtZ = SECTION_Z; }
      c.body.add(sculptShape(fatBlobs, fatOptions, "fat"));
      // Coronary vessels cut across, lying in the fat on the section: a pale wall ring around a dark red (or blue) lumen.
      if (view === "section") {
        sectionContrast.forEach(function (entry, index) {
          var isVein = index % 3 === 2, wallRadius = isVein ? 0.036 : 0.03;
          var wall = new THREE.Mesh(new THREE.CircleGeometry(wallRadius, 20), makeMaterial(isVein ? "vein" : "artery"));
          wall.position.set(entry.at.x, entry.at.y, SECTION_Z + 0.004);
          var lumenMaterial = makeMaterial("dark"), lumenGeometry = new THREE.CircleGeometry(wallRadius * 0.55, 16);
          lumenGeometry.setAttribute("color", new THREE.BufferAttribute(new Float32Array(lumenGeometry.attributes.position.count * 3).fill(0.3), 3));
          var lumen = new THREE.Mesh(lumenGeometry, lumenMaterial); lumen.position.set(entry.at.x, entry.at.y, SECTION_Z + 0.006);
          c.body.add(wall); c.body.add(lumen);
        });
      }
      heartInternals(c);
      var baseScale = p.size * HEART_SCALE;
      c.body.scale.setScalar(baseScale);
      c.cardiac = heartCardiacCycle(c, tissue, baseScale);
      c.cardiac(0);
      heartVessels(c, groovePoints, surfacePoint, view, SECTION_Z);
    }
  });

  // ===========================================================================
  // World: the registry of parts in a scene
  //
  // register() adds a part; checkHousings() cuts open every container that
  // fully encloses another part (the rule that keeps internals visible, not left
  // to the model); update() runs default and explicit motion and the 300 ms
  // build-up of new parts.
  // ===========================================================================

  function easeOut(progress) { return 1 - Math.pow(1 - progress, 3); }

  // Parts that move by themselves: let the grow-in finish, then compare two moments 0.4 s apart (headless and tests).
  function motionParts(world) {
    world.update(0); world.update(1000);
    var before = snapshotMotion(world.parts);
    world.update(1400);
    return changedParts(before, snapshotMotion(world.parts));
  }

  function createWorld(scene, options) {
    // With deferCuts, auto-opened housings are cut one mesh per frame inside a small time budget (see update).
    var deferCuts = !!(options && options.deferCuts);
    var cutJobs = [];
    var parts = [];
    var motions = new Map();
    var totalTriangles = 0;
    var idCounter = 0;

    function trianglesOf(part) {
      var triangles = 0;
      part.traverse(function (node) {
        if (node.isMesh) { triangles += (node.geometry.index ? node.geometry.index.count : node.geometry.attributes.position.count) / 3; }
      });
      return triangles;
    }

    // Bounds at the part's real size, even while it is still growing in.
    function boundsOf(part) {
      var data = part.userData;
      var saved = null;
      if (data.baseScale && data.growFactor !== undefined && data.growFactor < 1) { saved = part.scale.clone(); part.scale.copy(data.baseScale); }
      part.updateMatrixWorld(true);
      var box = new THREE.Box3();
      ownMeshes(part).forEach(function (mesh) { mesh.geometry.computeBoundingBox(); box.union(mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrixWorld)); });
      if (saved) { part.scale.copy(saved); part.updateMatrixWorld(true); }
      return box;
    }

    function openHousing(part) {
      if (!deferCuts) { cutaway(part, { wedge: true }); return; }
      part.userData.cutPending = true;
      var job = createCutawayJob(part, { wedge: true });
      job.part = part;
      job.framesToWait = 2; // the statement that made the part already used this frame's time
      cutJobs.push(job);
    }

    function volumeOf(box) { var size = box.getSize(new THREE.Vector3()); return size.x * size.y * size.z; }

    function register(part, options) {
      var settings = options || {};
      if (parts.length >= MAXIMUM_PARTS) { throw new Error("too many parts (the limit is " + MAXIMUM_PARTS + ")"); }
      var triangles = trianglesOf(part);
      if (totalTriangles + triangles > MAXIMUM_TOTAL_TRIANGLES) { throw new Error("the scene is too detailed"); }
      totalTriangles += triangles;
      idCounter += 1;
      part.userData.partId = "part" + idCounter;
      part.userData.triangles = triangles;
      if (settings.solid) { part.userData.solid = true; }
      part.userData.baseScale = part.scale.clone();
      part.userData.growFactor = undefined;
      part.userData.growStart = null;
      if (!part.parent) { scene.add(part); }
      parts.push(part);
      if (part.userData.defaultMotion) { motions.set(part, { motion: part.userData.defaultMotion, speed: 0.6, explicit: false }); }
      var data = part.userData;
      if (!data.solid && !data.seeThrough && (settings.housing || (data.container && data.housingMeshes))) { openHousing(part); }
      return part;
    }

    function unregister(part) {
      var index = parts.indexOf(part);
      if (index >= 0) { parts.splice(index, 1); totalTriangles = Math.max(0, totalTriangles - (part.userData.triangles || 0)); }
      motions.delete(part);
      if (part.parent) { part.parent.remove(part); }
      part.traverse(function (node) { if (node.geometry) { node.geometry.dispose(); } });
    }

    function checkHousings() {
      var cutNow = [];
      var boxes = parts.map(boundsOf);
      parts.forEach(function (outer, outerIndex) {
        var data = outer.userData;
        if (!data.container || data.seeThrough || data.solid || data.isCutAway || data.cutPending || data.isGhost) { return; }
        var outerBox = boxes[outerIndex];
        var size = outerBox.getSize(new THREE.Vector3());
        if (Math.min(size.x, size.y, size.z) < 0.25) { return; } // a plate is not a housing
        var roomy = outerBox.clone().expandByScalar(0.03 * Math.max(size.x, size.y, size.z));
        var outerVolume = volumeOf(outerBox);
        var enclosesSomething = parts.some(function (inner, innerIndex) {
          if (inner === outer) { return false; }
          var innerBox = boxes[innerIndex];
          return !innerBox.isEmpty() && roomy.containsBox(innerBox) && volumeOf(innerBox) < outerVolume * 0.7;
        });
        if (enclosesSomething) { openHousing(outer); cutNow.push(outer); }
      });
      return cutNow;
    }

    function animate(part, motion, options) {
      var settings = options || {};
      var speed = clampNumber(typeof settings.speed === "number" && isFinite(settings.speed) ? settings.speed : 1, 0.1, 6);
      var entry = { motion: motion, speed: speed, explicit: true };
      if (motion === "path") {
        entry.sampler = polylineSampler(vectorsFrom((Array.isArray(settings.path) ? settings.path : []).map(cleanPoint).filter(Boolean).slice(0, 12)));
        entry.seconds = clampNumber(typeof settings.seconds === "number" && isFinite(settings.seconds) ? settings.seconds : 4, 0.5, 60);
        entry.basePosition = part.position.clone();
      } else if (["spin", "oscillate", "pulse"].indexOf(motion) < 0) { return false; }
      motions.set(part, entry);
      return true;
    }

    function motionOf(part) { return motions.get(part) || null; }

    var lastSeconds = 0;

    // Cut at most ~10 ms worth of meshes per frame (always at least one), so opening a big part never stalls a frame.
    function runCutJobs() {
      var startedAt = performance.now();
      while (cutJobs.length) {
        var job = cutJobs[0];
        if (job.framesToWait > 0) { job.framesToWait -= 1; break; }
        if (job.step()) { cutJobs.shift(); job.part.userData.cutPending = false; }
        if (performance.now() - startedAt > 10) { break; }
      }
    }

    function update(nowMilliseconds) {
      var seconds = nowMilliseconds / 1000;
      lastSeconds = seconds;
      runCutJobs();
      parts.forEach(function (part) {
        var data = part.userData;
        if (data.growFactor !== 1) {
          if (data.growStart === null) { data.growStart = nowMilliseconds; }
          var progress = clampNumber((nowMilliseconds - data.growStart) / 300, 0, 1);
          data.growFactor = progress;
          part.scale.copy(data.baseScale).multiplyScalar(0.01 + 0.99 * easeOut(progress));
        }
      });
      motions.forEach(function (entry, part) {
        if (entry.motion === "path") {
          var travelled = seconds * entry.speed / entry.seconds;
          part.position.copy(entry.sampler(travelled, new THREE.Vector3()));
        } else { applyMotion(part, entry.motion, seconds * entry.speed); }
      });
    }

    // Bounds that hold for the whole motion: a spinning blade, a sliding piston or a pulsing heart reaches
    // farther than its box at any one instant, and framing must not put the object at the panel's edge.
    function envelopeOf(part) {
      var entry = motions.get(part);
      if (!entry || entry.motion === "path") { return boundsOf(part); }
      var envelope = new THREE.Box3();
      var steps = 16;
      for (var step = 0; step < steps; step += 1) {
        applyMotion(part, entry.motion, (step / steps) * Math.PI);
        envelope.union(boundsOf(part));
      }
      applyMotion(part, entry.motion, lastSeconds * entry.speed);
      return envelope;
    }

    function bounds() {
      var box = new THREE.Box3();
      parts.forEach(function (part) { box.union(boundsOf(part)); });
      return box;
    }

    // The box the camera frames: every part over its whole motion.
    function frameBounds() {
      var box = new THREE.Box3();
      parts.forEach(function (part) { box.union(envelopeOf(part)); });
      return box;
    }

    // Anything that changes shape or place on its own (motion, a part still growing in).
    function isAnimating() {
      var animating = false;
      motions.forEach(function (entry) { if (entry.motion && entry.motion !== "none") { animating = true; } });
      parts.forEach(function (part) { if (part.userData.growFactor !== 1) { animating = true; } });
      return animating;
    }

    // What the hero camera frames: the corners of every mesh's own box, solids only (the reference leaves air volumes,
    // flows and plumes out so the engine fills the panel), over the whole of each part's motion. Only air and fire
    // present: frame those.
    function framePoints() {
      var solids = solidPartsOf(parts), chosen = solids.length ? solids : parts;
      var points = [];
      function addMeshCorners(part) {
        var data = part.userData, saved = null;
        if (data.baseScale && data.growFactor !== undefined && data.growFactor < 1) { saved = part.scale.clone(); part.scale.copy(data.baseScale); }
        part.updateMatrixWorld(true);
        ownMeshes(part).forEach(function (mesh) {
          if (!mesh.geometry.boundingBox) { mesh.geometry.computeBoundingBox(); }
          var box = mesh.geometry.boundingBox;
          [box.min.x, box.max.x].forEach(function (x) { [box.min.y, box.max.y].forEach(function (y) { [box.min.z, box.max.z].forEach(function (z) {
            points.push(new THREE.Vector3(x, y, z).applyMatrix4(mesh.matrixWorld));
          }); }); });
        });
        if (saved) { part.scale.copy(saved); part.updateMatrixWorld(true); }
      }
      chosen.forEach(function (part) {
        var entry = motions.get(part);
        if (!entry || entry.motion === "path") { addMeshCorners(part); return; }
        for (var step = 0; step < 16; step += 1) { applyMotion(part, entry.motion, (step / 16) * Math.PI); addMeshCorners(part); }
        applyMotion(part, entry.motion, lastSeconds * entry.speed);
      });
      return points;
    }

    return { parts: parts, pendingCuts: function () { return cutJobs.length; }, register: register, unregister: unregister, checkHousings: checkHousings, animate: animate, motionOf: motionOf, update: update, bounds: bounds, frameBounds: frameBounds, framePoints: framePoints, isAnimating: isAnimating, boundsOf: boundsOf };
  }

  function describe() {
    var description = { roles: ROLE_NAMES.slice(), media: FLOW_MEDIA.slice(), kinds: {} };
    Object.keys(kinds).forEach(function (name) { description.kinds[name] = { params: JSON.parse(JSON.stringify(kinds[name].params)), anchors: kinds[name].anchors.slice() }; });
    return description;
  }

  global.LessonParts = {
    kinds: kinds, roles: ROLE_NAMES, build: build, clampParams: clampParams, describe: describe, isPaletteMaterial: isPaletteMaterial,
    fractalNoise: fractalNoise3, heartBodyBlobs: heartBodyBlobs, heartOpenings: heartOpenings, primitive: primitive, sculpt: sculptShape, sculptField: function (raw, options) { return prepareSculpt(raw, options, "draft").field; }, sculptGeometry: sculptGeometry, sculptBuildSlices: sculptBuildSlices, pendingSculptRefinements: pendingSculptRefinements, runSculptRefinements: runSculptRefinements, finishSculptRefinements: finishSculptRefinements, sculptLog: sculptLog, lathe: latheShape, extrude: extrudeShape, tube: tubeShape, sweep: sweepShape, surface: surfaceShape, subtract: subtract,
    cutaway: cutaway, applyGhost: applyGhost, clearGhost: clearGhost, applyMotion: applyMotion, createFlow: createFlow, flowMedia: FLOW_MEDIA, createWorld: createWorld,
    ownMeshes: ownMeshes, owningPart: outermostPartOf, addEdges: addEdges, makeMaterial: makeMaterial, EDGE_COLOR: EDGE_COLOR,
    fitCamera: fitCamera, fitOrthographic: fitOrthographic, HERO_VIEW_DIRECTION: HERO_VIEW_DIRECTION, ORTHOGRAPHIC_FRUSTUM_HEIGHT: ORTHOGRAPHIC_FRUSTUM_HEIGHT, projectedBounds: projectedBounds, floatingParts: floatingParts, attach: attach, partBounds: partBounds, triangleCount: triangleCount,
    createOcclusionBaker: createOcclusionBaker, setAmbientOcclusion: setAmbientOcclusion, ambientOcclusionEnabled: ambientOcclusionEnabled,
    jetDensity: jetDensity, softboxStudioScene: softboxStudioScene,
    frameStatistics: frameStatistics, objectAtPoint: objectAtPoint, pointerZoneAt: pointerZoneAt, surfaceAnchorNdc: surfaceAnchorNdc, labelReferencePoint: labelReferencePoint, fillFraction: fillFraction, solidFill: solidFill, solidPartsOf: solidPartsOf, flowSphereMarkers: flowSphereMarkers, contrastProbe: contrastProbe, darkPixelShare: darkPixelShare, labelDotOwnership: labelDotOwnership, escapingParts: escapingParts, inside: inside, snapshotMotion: snapshotMotion, changedParts: changedParts, motionParts: motionParts, glassEnclosures: glassEnclosures, edgeSourceGeometry: edgeSourceGeometry, openShell: openShell, airfoilBladeGeometry: airfoilBladeGeometry, cutawayLog: cutawayLog, flowSizeScaleForRadius: flowSizeScaleForRadius, clampPathToBounds: clampPathToBounds
  };
})(typeof window !== "undefined" ? window : globalThis);

// ===========================================================================
// 3b. The helper API the model's code calls (DOM-free; the page supplies hooks)
// ===========================================================================
(function (global) {
  "use strict";
  var THREE = global.THREE;
  var Parts = global.LessonParts;
  if (!THREE || !Parts) { return; }

  // hooks: say(sentence), photo(query), label(object, text), highlight(part), view(position, target), frameScene()
  function create(options) {
    var scene = options.scene, world = options.world, hooks = options.hooks;
    var flows = [];
      // ---- Options shared by every helper that makes a part ----

    function vectorOption(value, fallback) {
      if (Array.isArray(value) && value.length >= 3 && value.slice(0, 3).every(function (entry) { return typeof entry === "number" && isFinite(entry); })) { return value; }
      return fallback;
    }

    // Places, registers and returns a freshly built part.
    function addPart(part, options) {
      if (!part) { throw new Error("could not build that part"); }
      var settings = options && typeof options === "object" ? options : {};
      var at = vectorOption(settings.at, [0, 0, 0]), rotation = vectorOption(settings.rot, [0, 0, 0]);
      part.position.set(Math.max(-50, Math.min(50, at[0])), Math.max(-50, Math.min(50, at[1])), Math.max(-50, Math.min(50, at[2])));
      part.rotation.set(rotation[0], rotation[1], rotation[2]);
      if (typeof settings.scale === "number" && isFinite(settings.scale)) { part.scale.setScalar(Math.max(0.05, Math.min(20, settings.scale))); }
      else if (Array.isArray(settings.scale) && settings.scale.length >= 3) { part.scale.set(settings.scale[0] || 1, settings.scale[1] || 1, settings.scale[2] || 1); }
      var parent = settings.parent && settings.parent.isObject3D ? settings.parent : null;
      if (parent) { parent.add(part); }
      return world.register(part, { solid: !!settings.solid, housing: !!settings.housing });
    }

    function roleOf(options) { return options && typeof options === "object" && typeof options.role === "string" ? options.role : null; }

      // ---- The helper API ----

    // Joins the named centrelines of a part into one path (resampled smoothly to at most 12 points, the flow's limit).
      function flowAlongCentrelines(part, names, medium) {
        var centrelines = part.userData && part.userData.centrelines;
        var nameList = (Array.isArray(names) ? names : [names]).map(String);
        if (!centrelines || !nameList.length) { throw new Error("flow(part, name, medium): this part has no vessels to follow"); }
        var points = [];
        nameList.forEach(function (name) {
          var line = centrelines[name];
          if (!line) { throw new Error("flow: no vessel or chamber named \"" + name + "\"; try " + Object.keys(centrelines).join(", ")); }
          line.points.forEach(function (point) { if (!points.length || points[points.length - 1].distanceTo(point) > 1e-4) { points.push(point); } });
        });
        var curve = new THREE.CatmullRomCurve3(points, false, "catmullrom", 0.5);
        var body = part.userData.body;
        // The flow lives inside the body, in the body's own coordinates, so it grows, pulses and moves with the organ.
        // Its markers are kept at the scene's marker size by undoing the body's scale each frame (see updateFlows).
        var defaultMedium = /aorta|brachio|carotid|subclavian|left_|pulmonary_veins|coronary/.test(nameList[0]) && !/left_pulmonary_artery/.test(nameList[0]) ? "blood_red" : "blood_blue";
        // Blood that ends in the pulmonary artery is on its way to the lungs: it starts blue and turns red over the last third.
        var turnsRed = nameList[nameList.length - 1] === "pulmonary_artery" && nameList.length > 1;
        var created = Parts.createFlow(curve.getSpacedPoints(11).map(function (point) { return point.toArray(); }), Parts.flowMedia.indexOf(medium) >= 0 ? medium : defaultMedium, turnsRed ? { colorStart: 0x2563eb, colorEnd: 0xef4444, rampFrom: 0.62 } : null);
        body.add(created.group);
        flows.push({ flow: created, body: body });
        while (flows.length > 8) { var oldest = flows.shift(); (oldest.flow.group.parent || scene).remove(oldest.flow.group); oldest.flow.dispose(); }
        return created.group;
      }

    var api = {
      PI: Math.PI,
      console: { log: function () {}, warn: function () {}, error: function () {} },

      // Narration: closes the previous beat and starts the next. The app speaks it.
      say: function (text) {
        if (typeof text !== "string" || !text.trim()) { throw new Error("say needs a sentence"); }
        hooks.say(text.trim().slice(0, 600));
      },
      // A real photo for this beat: the app searches for it and shows it beside the object.
      photo: function (query) {
        if (typeof query !== "string" || !query.trim()) { throw new Error("photo needs a search phrase"); }
        hooks.photo(query.trim().slice(0, 100));
      },

      // Primitives
      box: function (width, height, depth, options) { return addPart(Parts.primitive("box", [width, height, depth], roleOf(options)), options); },
      sphere: function (radius, options) { return addPart(Parts.primitive("sphere", [radius], roleOf(options)), options); },
      cyl: function (radius, height, options) { return addPart(Parts.primitive("cylinder", [radius, height], roleOf(options)), options); },
      cone: function (radius, height, options) { return addPart(Parts.primitive("cone", [radius, height], roleOf(options)), options); },
      torus: function (radius, tube, options) { return addPart(Parts.primitive("torus", [radius, tube], roleOf(options)), options); },
      lathe: function (profile, options) { return addPart(Parts.lathe(profile, roleOf(options), options && options.segments), options); },
      extrude: function (outline, depth, options) { return addPart(Parts.extrude(outline, depth, options, roleOf(options)), options); },
      sculpt: function (shapes, options) { return addPart(Parts.sculpt(shapes, options && typeof options === "object" ? options : {}, roleOf(options)), options); },
      tube: function (path, radius, options) { return addPart(Parts.tube(path, radius, roleOf(options)), options); },
      sweep: function (path, radii, options) { return addPart(Parts.sweep(path, radii, roleOf(options)), options); },
      surface: function (callback, columns, rows, options) { return addPart(Parts.surface(callback, columns, rows, roleOf(options)), options); },

      // Booleans, housings and glass
      subtract: function (partA, partB, options) {
        var result = Parts.subtract(partA, partB);
        world.unregister(partA); world.unregister(partB);
        return addPart(result, options);
      },
      cutaway: function (part, options) {
        var outcome = Parts.cutaway(part, options && typeof options === "object" ? options : { wedge: true });
        return part;
      },
      housing: function (part) { if (!part.userData.isCutAway) { api.cutaway(part, { wedge: true }); } return part; },
      ghost: function (part, opacity) { Parts.applyGhost(part, opacity); return part; },
      group: function (items, options) {
        var group = new THREE.Group();
        (Array.isArray(items) ? items : []).forEach(function (item) { if (item && item.isObject3D) { if (item.parent) { item.parent.remove(item); } group.add(item); } });
        group.anchor = function (name) {
          var found = null;
          group.children.forEach(function (child) { if (!found && child.userData && child.userData.anchors && child.userData.anchors[name]) { found = child.userData.anchors[name]; } });
          return found || group;
        };
        var settings = options && typeof options === "object" ? options : {};
        var at = vectorOption(settings.at, [0, 0, 0]), rotation = vectorOption(settings.rot, [0, 0, 0]);
        group.position.set(at[0], at[1], at[2]); group.rotation.set(rotation[0], rotation[1], rotation[2]);
        if (typeof settings.scale === "number" && isFinite(settings.scale)) { group.scale.setScalar(Math.max(0.05, Math.min(20, settings.scale))); }
        scene.add(group);
        return group;
      },
      remove: function (part) {
        if (!part || !part.isObject3D) { return; }
        part.traverse(function (node) { if (node.userData && node.userData.partId !== undefined && world.parts.indexOf(node) >= 0) { world.unregister(node); } });
        if (part.parent) { part.parent.remove(part); }
      },

      // Motion and flow
      animate: function (part, motion, options) {
        if (!world.animate(part, motion, options)) { throw new Error("animate motion must be spin, oscillate, pulse or path"); }
        return part;
      },
      flow: function (path, medium, options) {
        // flow(part, "aorta" | ["vena_cava", "right_atrium", ...], medium): ride the part's stored centrelines. The flow is parented to
        // the part's body, so it moves and pulses with it and can never leave the vessel.
        if (path && path.isObject3D) { return flowAlongCentrelines(path, medium, options); }
        // A flow follows the parts: a point far from every part is pulled back next to them.
        var sceneBounds = world.bounds();
        var sceneRadius = sceneBounds.isEmpty() ? 3 : sceneBounds.getSize(new THREE.Vector3()).length() / 2;
        var cleanedPath = Array.isArray(path) ? Parts.clampPathToBounds(path.filter(function (point) { return Array.isArray(point) && point.length >= 3 && point.every(function (value) { return typeof value === "number" && isFinite(value); }); }), sceneBounds, 0.12 * sceneRadius) : path;
        // A flow that lies wholly inside a volume of air or plume would draw on top of that volume's own motion: skip it.
        var volumes = world.parts.filter(function (part) { return part.userData.kind === "airflow" || part.userData.kind === "jetPlume"; });
        var insideVolume = cleanedPath.length > 0 && volumes.some(function (volume) {
          var volumeBox = new THREE.Box3().setFromObject(volume);
          return cleanedPath.every(function (point) { return volumeBox.containsPoint(new THREE.Vector3(point[0], point[1], point[2])); });
        });
        if (insideVolume) { return new THREE.Group(); }
        var created = Parts.createFlow(cleanedPath, Parts.flowMedia.indexOf(medium) >= 0 ? medium : "air");
        scene.add(created.group);
        flows.push({ flow: created });
        while (flows.length > 8) { var oldest = flows.shift(); (oldest.flow.group.parent || scene).remove(oldest.flow.group); oldest.flow.dispose(); }
        return created.group;
      },

      // Annotation and camera
      label: function (target, text) {
        if (!target || !target.isObject3D) { throw new Error("label needs a part or an anchor"); }
        hooks.label(target, String(text).slice(0, 40));
      },
      // attach(part, "ownAnchorName", other.anchor("name")): move part so that anchor lands exactly on the target.
      attach: function (part, ownAnchorName, target) { Parts.attach(part, String(ownAnchorName), target); return part; },
      // inside(housing, part, [x, y, z]): put the part inside the housing, shrunk to fit, never through a wall.
      inside: function (housing, part, where) { return Parts.inside(housing, part, where); },
      // World position of a part or an anchor as [x, y, z], so pipes and flows can start and end exactly on a part.
    pos: function (target) {
      if (!target || !target.isObject3D) { throw new Error("pos needs a part or an anchor"); }
      target.updateWorldMatrix(true, false);
      var worldPosition = new THREE.Vector3().setFromMatrixPosition(target.matrixWorld);
      return [Number(worldPosition.x.toFixed(3)), Number(worldPosition.y.toFixed(3)), Number(worldPosition.z.toFixed(3))];
    },
    highlight: function (part) { if (part && part.isObject3D) { hooks.highlight(part); } },
      view: function (position, target) {
        var from = vectorOption(position, null), to = vectorOption(target, [0, 0.4, 0]);
        hooks.view(from ? new THREE.Vector3(from[0], from[1], from[2]) : null, new THREE.Vector3(to[0], to[1], to[2]));
      }
    };

    // One helper per library kind: gear({ teeth: 12, at: [0, 0, 0] }).
    Object.keys(Parts.kinds).forEach(function (kindName) {
      api[kindName] = function (options) {
        var settings = options && typeof options === "object" ? options : {};
        return addPart(Parts.build(kindName, settings, roleOf(settings)), settings);
      };
    });
    api.fan = api.bladeRing;
    api.piston = api.pistonCylinder;

    // ---- Recipes: a whole machine from one call, revealed a stage at a time ----------------------------------------
    // A recipe is deterministic (the numbers are tuned once, here) so the model only chooses the order of the stages:
    // `const e = turbofan({show: ["nacelle"]})` and then `reveal(e, "fan")` once per beat. The recipe object is a plain
    // holder; reveal() returns the stage's main part, which is what label() and attach() take.
    var RECIPES = {};
    var segmentGroupCounter = 0;
    // Tags casing segments of one recipe stage so the escape check treats them as a single housing.
    function segments(parts) {
      segmentGroupCounter += 1;
      parts.forEach(function (part) { part.userData.segmentGroup = "segments" + segmentGroupCounter; });
      return parts[0];
    }
    function defineRecipe(name, stageOrder, stageBuilders) { RECIPES[name] = { stageOrder: stageOrder, builders: stageBuilders }; }
    function startRecipe(name, options) {
      var definition = RECIPES[name], holder = new THREE.Group();
      var origin = vectorOption(options && options.at, [0, 0, 0]);
      holder.userData.recipe = { name: name, origin: origin, stages: {} };
      var shown = options && Array.isArray(options.show) ? options.show : [];
      shown.slice(0, definition.stageOrder.length).forEach(function (stageName) { revealStage(holder, stageName); });
      return holder;
    }
    function revealStage(holder, stageName) {
      var recipe = holder && holder.userData && holder.userData.recipe;
      if (!recipe) { throw new Error("reveal needs a recipe such as turbofan(...)"); }
      var definition = RECIPES[recipe.name];
      if (!definition.builders[stageName]) { throw new Error(recipe.name + " has no stage \"" + stageName + "\"; stages: " + definition.stageOrder.join(", ")); }
      if (!recipe.stages[stageName]) {
        recipe.stages[stageName] = definition.builders[stageName](function (point) { return [point[0] + recipe.origin[0], point[1] + recipe.origin[1], point[2] + recipe.origin[2]]; }, recipe, holder);
      }
      return recipe.stages[stageName];
    }
    api.reveal = function (recipe, stageName) { return revealStage(recipe, String(stageName)); };

    // A high-bypass turbofan seen from the upstream side: three casing segments, the fan, the bypass air, four
    // compressor rows, the burners, two turbine rows, the core casing with its shaft, and the exhaust with its plume.
    defineRecipe("turbofan", ["nacelle", "fan", "bypass", "compressor", "combustor", "turbine", "core", "exhaust"], {
      nacelle: function (at) {
        return segments([
          api.cutawayShell({ axis: "x", length: 1.97, radius: 1.84, endRadius: 1.78, wall: 0.18, openDeg: 148, role: "shell", at: at([-1.97, 0, 0]) }),
          api.cutawayShell({ axis: "x", length: 1.97, radius: 1.78, endRadius: 1.66, wall: 0.18, openDeg: 148, role: "body", at: at([0, 0, 0]) }),
          api.cutawayShell({ axis: "x", length: 1.97, radius: 1.66, endRadius: 1.5, wall: 0.18, openDeg: 148, role: "body", at: at([1.97, 0, 0]) })
        ]);
      },
      fan: function (at) { return api.bladeRing({ axis: "x", blades: 18, radius: 1.56, hub: 0.28, nose: true, twist: 0.8, tone: "shell", at: at([-2.14, 0, 0]) }); },
      bypass: function (at) { return api.airflow({ axis: "x", length: 7, radius: 1.56, hollow: 0.62, endRadius: 0.8, color: "cold", at: at([0, 0, 0]) }); },
      compressor: function (at) {
        var rows = [[-1.05, 24, 0.74, 0.35], [-0.7, 28, 0.71, 0.4], [-0.35, 32, 0.67, 0.5], [0, 34, 0.63, 0.59]], made = [];
        rows.forEach(function (row) { made.push(api.bladeRing({ axis: "x", blades: row[1], radius: row[2], hub: row[3], twist: 0.5, tone: "body", at: at([row[0], 0, 0]) })); });
        return made[1];
      },
      combustor: function (at) { return api.combustor({ axis: "x", radius: 0.64, length: 0.72, cans: 10, at: at([0.78, 0, 0]) }); },
      turbine: function (at) {
        var first = api.bladeRing({ axis: "x", blades: 26, radius: 0.6, hub: 0.45, twist: -0.5, tone: "dark", at: at([1.46, 0, 0]) });
        api.bladeRing({ axis: "x", blades: 22, radius: 0.63, hub: 0.4, twist: -0.5, tone: "dark", at: at([1.84, 0, 0]) });
        // The hot section runs dull and dark, with heat glowing at the rim of the first stage right behind the burners.
        api.torus(0.6, 0.012, { role: "hot", rot: [0, Math.PI / 2, 0], at: at([1.36, 0, 0]) });
        return first;
      },
      core: function (at) {
        var spool = api.shaft({ axis: "x", length: 4.2, radius: 0.145, collars: 4, at: at([-0.1, 0, 0]) });
        // Four tapering casing segments, light clay at the front running to graphite at the nozzle.
        segments([[-1.05, 0.94, 0.9, "body"], [0.1, 0.9, 0.78, "body"], [1.25, 0.78, 0.64, "metal"], [2.4, 0.64, 0.5, "dark"]].map(function (segment) {
          return api.cutawayShell({ axis: "x", length: 1.15, radius: segment[1], endRadius: segment[2], wall: 0.12, openDeg: 148, role: segment[3], at: at([segment[0], 0, 0]) });
        }));
        // Struts tie the core to the nacelle: a set of five behind the combustor and a set of four behind the turbine, all on the
        // closed side of the casings (the opening faces the camera, so a strut there would hang in the air).
        [[0.9, 0.72, 1.5, [95, 135, 180, 225, 265]], [1.3, 0.68, 1.4, [105, 160, 200, 255]]].forEach(function (strutSet) {
          var stationX = strutSet[0], innerRadius = strutSet[1], outerRadius = strutSet[2], centreRadius = (innerRadius + outerRadius) / 2;
          strutSet[3].forEach(function (degreesFromCamera) {
            var radians = degreesFromCamera * Math.PI / 180;
            api.box(0.08, outerRadius - innerRadius, 0.12, { role: "body", rot: [Math.PI / 2 - radians, 0, 0], at: at([stationX, centreRadius * Math.sin(radians), centreRadius * Math.cos(radians)]) }).userData.strut = true;
          });
        });
        return spool;
      },
      exhaust: function (at) {
        // The tail cone: a long ogive (rounded shoulder, slim tip) rather than a plain cone, with a rolled metal lip on the nozzle.
        api.lathe([[0.3, -0.55], [0.295, -0.4], [0.27, -0.15], [0.21, 0.15], [0.12, 0.4], [0.05, 0.54], [0.0, 0.6]], { role: "dark", segments: 28, rot: [0, 0, -Math.PI / 2], at: at([2.45, 0, 0]) });
        api.torus(0.5, 0.03, { role: "metal", rot: [0, Math.PI / 2, 0], at: at([2.97, 0, 0]) });
        return api.jetPlume({ axis: "x", length: 3.4, radius: 0.52, at: at([3.78, 0, 0]) });
      }
    });
    api.turbofan = function (options) { return startRecipe("turbofan", options); };

    // A refrigerator as a section: a 2.2 x 4.4 x 1.8 cabinet open at the front, two shelves and a freezer divider, the
    // evaporator on the upper back wall, a machine bay inside the footprint at the bottom rear holding the compressor,
    // the condenser flat on the right side, an expansion valve, and a closed refrigerant loop whose pipes change colour
    // with the state of the fluid (hot gas, warm liquid, cold liquid, cold gas).
    defineRecipe("fridge", ["cabinet", "shelves", "evaporator", "compressor", "condenser", "valve", "loop"], {
      cabinet: function (at) { return api.chamber({ width: 2.2, height: 4.4, depth: 1.8, wall: 0.16, role: "shell", at: at([0, 0, 0]) }); },
      shelves: function (at) {
        // Two shelves in the fresh-food space and the freezer divider above them, all inside the walls.
        // The shelves stop short of the back wall and stay above the machine bay, so the compressor is never hidden under one.
        [0.05, -0.55].forEach(function (shelfHeight) { api.box(1.9, 0.05, 1.1, { role: "body", at: at([0, shelfHeight, 0.3]) }); });
        return api.box(1.92, 0.09, 1.52, { role: "metal", at: at([0, 0.95, 0.05]) });
      },
      evaporator: function (at) { return api.coil({ passes: 4, width: 1.5, radius: 0.05, fins: true, role: "cold", at: at([0, 1.55, -0.4]) }); },
      compressor: function (at) {
        // The machine bay: a low shelf at the bottom rear, with the compressor dome standing on it.
        api.box(1.9, 0.06, 0.9, { role: "body", at: at([0, -1.78, -0.4]) });
        return api.compressor({ radius: 0.36, height: 0.7, style: "scroll", at: at([0.45, -1.4, -0.4]) });
      },
      condenser: function (at) { return api.coil({ passes: 6, width: 1.4, radius: 0.05, fins: true, role: "hot", rot: [0, Math.PI / 2, 0], at: at([1.55, -0.4, 0]) }); },
      valve: function (at) { return api.valve({ style: "poppet", diameter: 0.3, at: at([0.85, -1.15, -0.55]) }); },
      loop: function (at, recipe, holder) {
        // The loop joins four stages, so it builds any that are not there yet.
        var compressorPart = revealStage(holder, "compressor"), evaporatorPart = revealStage(holder, "evaporator"), condenserPart = revealStage(holder, "condenser"), valvePart = revealStage(holder, "valve");
        var pos = api.pos;
        // An L-shaped route between two points (up or down first, then across), without repeating a point.
        function route(from, to) {
          var corner = [from[0], to[1], from[2]], elbow = [to[0], to[1], from[2]];
          return [from, corner, elbow, to].filter(function (point, index, all) { return index === 0 || Math.hypot(point[0] - all[index - 1][0], point[1] - all[index - 1][1], point[2] - all[index - 1][2]) > 0.01; });
        }
        var hotGas = api.pipe({ path: route(pos(compressorPart.anchor("outlet")), pos(condenserPart.anchor("inlet"))), radius: 0.05, flanges: false, role: "hot" });
        var liquid = api.pipe({ path: route(pos(condenserPart.anchor("outlet")), pos(valvePart.anchor("body"))), radius: 0.05, flanges: false, role: "fluid" });
        var coldLiquid = api.pipe({ path: route(pos(valvePart.anchor("body")), pos(evaporatorPart.anchor("inlet"))), radius: 0.05, flanges: false, role: "cold" });
        var coldGas = api.pipe({ path: route(pos(evaporatorPart.anchor("outlet")), pos(compressorPart.anchor("inlet"))), radius: 0.05, flanges: false, role: "cold" });
        // The loop, in order, for the closure check: each element ends where the next one starts, and the last ends at the first's start.
        recipe.loop = [
          { part: compressorPart, from: "inlet", to: "outlet" }, { part: hotGas, from: "start", to: "end" },
          { part: condenserPart, from: "inlet", to: "outlet" }, { part: liquid, from: "start", to: "end" },
          { part: coldLiquid, from: "start", to: "end" }, { part: evaporatorPart, from: "inlet", to: "outlet" }, { part: coldGas, from: "start", to: "end" }
        ];
        return hotGas;
      }
    });
    api.fridge = function (options) { return startRecipe("fridge", options); };

    // Lungs: the trachea with eight cartilage rings, a right lung with three lobes and a left lung with two and a cardiac
    // notch (fissure grooves cut into both, front slice open), a three-generation bronchial tree inside, the diaphragm
    // dome that flattens in phase with the breathing lungs, and an alveoli inset: seven air sacs wrapped in red and blue
    // capillaries. Breathing is one slow pulse shared by the lungs and the diaphragm, and the air is an airflow volume.
    defineRecipe("lungs", ["trachea", "lungs", "bronchi", "diaphragm", "alveoli"], {
      trachea: function (at) {
        var windpipe = api.pipe({ path: [at([0, 3.3, 0]), at([0, 1.65, 0])], radius: 0.2, flanges: false, role: "shell" });
        for (var ringIndex = 0; ringIndex < 8; ringIndex += 1) { api.torus(0.215, 0.035, { role: "cartilage", rot: [Math.PI / 2, 0, 0], at: at([0, 3.15 - ringIndex * 0.19, 0]) }); }
        api.airflow({ axis: "y", length: 1.5, radius: 0.16, hollow: 0.2, color: "cold", at: at([0, 2.4, 0]) });
        return windpipe;
      },
      lungs: function (at) {
        function lung(side, lobes) {
          var centreX = side * 1.5;
          // Lobes as overlapping blobs: the upper lobe, (right lung only) the middle lobe, the lower lobe, and on the left the lingula.
          var shapes = [
            { shape: "ellipsoid", at: [centreX, 0.8, 0], radii: [0.95, 1.0, 0.85], name: "upper_lobe" },
            { shape: "ellipsoid", at: [centreX + side * 0.05, -1.0, -0.05], radii: [1.1, 0.88, 0.9], name: "lower_lobe" },
            { shape: "ellipsoid", at: [centreX + side * 0.15, 0.1, -0.35], radii: [0.9, 1.1, 0.5] },
            { shape: "ellipsoid", at: [centreX + side * 0.3, -0.45, 0.1], radii: [0.7, 0.9, 0.55] }
          ];
          if (lobes === 3) { shapes.push({ shape: "ellipsoid", at: [centreX + side * 0.05, -0.3, 0.12], radii: [1.0, 0.62, 0.78], name: "middle_lobe" }); }
          else { shapes.push({ shape: "ellipsoid", at: [centreX + side * 0.05, -0.45, 0.15], radii: [0.85, 0.7, 0.7], name: "lingula" }); }
          // Fissures between the lobes (smooth grooves), the left lung's cardiac notch where the heart sits, and the hilum
          // (the root where the bronchus, artery and veins enter, on the side facing the middle).
          shapes.push({ shape: "box", at: [centreX, lobes === 3 ? 0.18 : -0.18, 0.55], size: [2.8, 0.07, 1.6], rot: [0, 0, side * 0.35], op: "subtract", blend: 0.06 });
          if (lobes === 3) { shapes.push({ shape: "box", at: [centreX, -0.72, 0.55], size: [2.8, 0.07, 1.6], rot: [0, 0, side * -0.2], op: "subtract", blend: 0.06 }); }
          else { shapes.push({ shape: "sphere", at: [centreX - 0.95, -0.55, 0.25], radius: 0.55, op: "subtract", blend: 0.2 }); }
          shapes.push({ shape: "sphere", at: [side * 0.98, 0.62, 0.05], radius: 0.3, op: "subtract", blend: 0.15 });
          // Lung colour: pleural pink (the organic preset is a muscle red, so it is lifted), mottled dusky grey-blue where carbon and
          // blood show through, with darker polygonal lines where the lobules meet (the interlobular septa).
          function lungColorizer(x, y, z) {
            var mottle = Parts.fractalNoise(x * 2.3 + side * 5, y * 2.3, z * 2.3, 3);
            var lobules = Math.abs(Parts.fractalNoise(x * 6.5 + 11, y * 6.5, z * 6.5 + side * 3, 2));
            var septum = 1 - 0.2 * (1 - Math.min(1, lobules / 0.06));
            var dusk = Math.max(0, mottle - 0.1) * 0.5;
            return [(1.1 - dusk * 0.2) * septum, (1.5 - dusk * 0.4) * septum, (1.62 - dusk * 0.1) * septum];
          }
          // cutAtZ (not slice): both lungs, the diaphragm and the bronchi share one cut plane, z = 0, so the tree lies in the cut face.
          var lungMesh = api.sculpt(shapes, { blend: 0.2, role: "organic", cutAtZ: 0, noise: { amp: 0.02, freq: 2.6, octaves: 3 }, colorizer: lungColorizer });
          lungMesh.traverse(function (node) { if (node.isMesh && node.userData.isSculptSurface) { node.material.userData.cutPlaneZ = 0; node.material.userData.cutStyle = "sponge"; } });
          return lungMesh;
        }
        var rightLung = lung(1, 3), leftLung = lung(-1, 2);
        // Breathing: both lungs swell and relax together on one slow beat.
        api.animate(rightLung, "pulse", { speed: 0.5 }); api.animate(leftLung, "pulse", { speed: 0.5 });
        return rightLung;
      },
      bronchi: function (at) {
        // Four generations, each thinner than the last: the two main bronchi, the lobar branches (3 right, 2 left), the segmental
        // branches (two each) and the subsegmental twigs (two each). Every branch is one tapered sweep that starts where its parent ends.
        var tree = [], treeRoot = null;
        function directionRotated(direction, degrees) {
          var radians = degrees * Math.PI / 180;
          return [direction[0] * Math.cos(radians) - direction[1] * Math.sin(radians), direction[0] * Math.sin(radians) + direction[1] * Math.cos(radians)];
        }
        function addBranch(generation, parentIndex, start, middle, end, startRadius, endRadius, side) {
          var branch = { generation: generation, parent: parentIndex, side: side, start: new THREE.Vector3(start[0], start[1], start[2]), end: new THREE.Vector3(end[0], end[1], end[2]), startRadius: startRadius, endRadius: endRadius };
          var sweepPart = Parts.sweep([at(start), at(middle), at(end)], [startRadius, (startRadius + endRadius) / 2, endRadius], "body");
          if (!treeRoot) { treeRoot = sweepPart; } else { treeRoot.add(sweepPart); }
          tree.push(branch);
          return tree.length - 1;
        }
        function growChildren(generation, parentIndex, side, length, startRadius, endRadius) {
          var parent = tree[parentIndex];
          var direction = [parent.end.x - parent.start.x, parent.end.y - parent.start.y], size = Math.hypot(direction[0], direction[1]) || 1;
          direction = [direction[0] / size, direction[1] / size];
          [-34, 34].forEach(function (degrees) {
            var turned = directionRotated(direction, degrees);
            // Keep every twig inside the lung: x (signed by side) between 0.55 and 2.45, y between -1.8 and 1.7.
            var endX = side * Math.min(2.45, Math.max(0.55, side * (parent.end.x + turned[0] * length)));
            var endY = Math.min(1.7, Math.max(-1.8, parent.end.y + turned[1] * length));
            var endPoint = [endX, endY, 0.05];
            var startPoint = [parent.end.x, parent.end.y, parent.end.z];
            var middlePoint = [(startPoint[0] + endPoint[0]) / 2, (startPoint[1] + endPoint[1]) / 2, 0.05];
            var childIndex = addBranch(generation, parentIndex, startPoint, middlePoint, endPoint, startRadius, endRadius, side);
            if (generation < 4) { growChildren(generation + 1, childIndex, side, length * 0.62, endRadius * 0.92, endRadius * 0.62); }
          });
        }
        [1, -1].forEach(function (side) {
          var rootIndex = addBranch(1, -1, [0, 1.65, 0.05], [side * 0.3, 1.35, 0.05], [side * 1.0, 0.7, 0.05], 0.13, 0.09, side);
          // Lobar branches: three on the right, two on the left, each fanning out of the hilum.
          var lobarEnds = side > 0 ? [[1.5, 1.3], [1.75, 0.05], [1.45, -1.05]] : [[1.5, 1.25], [1.45, -1.0]];
          lobarEnds.forEach(function (lobarEnd) {
            var lobarIndex = addBranch(2, rootIndex, [side * 1.0, 0.7, 0.05], [side * (1.0 + lobarEnd[0]) / 2, (0.7 + lobarEnd[1]) / 2 + 0.05, 0.05], [side * lobarEnd[0], lobarEnd[1], 0.05], 0.075, 0.052, side);
            growChildren(3, lobarIndex, side, 0.5, 0.05, 0.034);
          });
        });
        // The pulmonary artery (dusky blue, carrying blood that needs oxygen) and vein (red) run beside every bronchus of the first
        // three generations, thinner than it, on opposite sides: the bronchus, artery and vein travel together in the lung.
        var companionVessels = [];
        tree.forEach(function (branch) {
          if (branch.generation > 3) { return; }
          var directionX = branch.end.x - branch.start.x, directionY = branch.end.y - branch.start.y, length = Math.hypot(directionX, directionY) || 1;
          var normalX = -directionY / length, normalY = directionX / length, gap = branch.startRadius + 0.045;
          [["vein", 1], ["artery", -1]].forEach(function (entry) {
            var role = entry[0], side = entry[1], radius = Math.max(0.018, branch.startRadius * 0.5), endRadius = Math.max(0.012, branch.endRadius * 0.5);
            function offsetPoint(point, along) { return [point.x + normalX * gap * side + directionX / length * along, point.y + normalY * gap * side + directionY / length * along, 0.06]; }
            var middle = { x: (branch.start.x + branch.end.x) / 2, y: (branch.start.y + branch.end.y) / 2 };
            var vesselPart = Parts.sweep([at(offsetPoint(branch.start, 0)), at(offsetPoint(middle, 0)), at(offsetPoint(branch.end, -0.03))], [radius, (radius + endRadius) / 2, endRadius], role, 8);
            // Real vessels are a dull dusky colour, not the saturated preset: pull each toward a pale tissue tone.
            vesselPart.traverse(function (node) { if (node.isMesh && node.material.color) { node.material.color.lerp(new THREE.Color(0xd8c0b4), 0.22); } });
            treeRoot.add(vesselPart); companionVessels.push(vesselPart);
          });
        });
        treeRoot.userData.companionVessels = companionVessels;
        treeRoot.userData.bronchialTree = tree;
        return addPart(treeRoot, {});
      },
      diaphragm: function (at) {
        // A thin dome of muscle under the lungs (a hollow ellipsoid with its lower half cut away, and its front cut like the lungs so the thin wall shows); it flattens (moves down)
        // as they fill, on the same beat. A sheet this thin cannot be mistaken for a floor.
        var dome = api.sculpt([
          { shape: "ellipsoid", at: at([0, -2.75, 0]), radii: [2.7, 1.0, 1.1], wall: 0.14, name: "muscle" },
          { shape: "box", at: at([0, -4.0, 0]), size: [8, 2.4, 4], op: "subtract" }
        ], { blend: 0.05, role: "muscle", cutAtZ: 0, detail: 1.5, noise: { amp: 0.012, freq: 2, octaves: 2 }, colorizer: function (x, y, z) {
          // The central tendon: a pale fibrous patch at the crown of the dome, with muscle around it.
          var fromCrown = Math.hypot(x / 1.1, (z + 0.05) / 0.7);
          var tendon = 1 - Math.min(1, Math.max(0, (fromCrown - 0.55) / 0.35));
          return [1 + 0.5 * tendon, 1 + 0.95 * tendon, 1 + 0.75 * tendon];
        } });
        dome.traverse(function (node) { if (node.isMesh && node.userData.isSculptSurface) { node.material.userData.cutPlaneZ = 0; } });
        api.animate(dome, "oscillate", { speed: 0.5 });
        return dome;
      },
      alveoli: function (at) {
        // An inset below the right lung: a terminal bronchiole ending in seven sacs, wrapped in red and blue capillaries.
        var origin = [4.1, -0.2, 0.4], sacRadius = 0.17, sacs = [];
        var stalk = api.pipe({ path: [at([origin[0], origin[1] + 0.7, origin[2]]), at([origin[0], origin[1] + 0.2, origin[2]])], radius: 0.05, flanges: false, role: "body" });
        for (var sacIndex = 0; sacIndex < 7; sacIndex += 1) {
          var angle = sacIndex / 7 * Math.PI * 2, ring = sacIndex === 0 ? 0 : 0.3;
          sacs.push(api.sphere(sacRadius, { role: "organic", at: at([origin[0] + Math.cos(angle) * ring, origin[1] + Math.sin(angle) * ring * 0.9, origin[2] + (sacIndex % 2) * 0.08]) }));
        }
        api.tube([at([origin[0] - 0.55, origin[1] - 0.2, origin[2]]), at([origin[0] - 0.2, origin[1] + 0.05, origin[2] + 0.2]), at([origin[0] + 0.25, origin[1] - 0.05, origin[2] + 0.2]), at([origin[0] + 0.55, origin[1] - 0.25, origin[2]])], 0.03, { role: "artery" });
        api.tube([at([origin[0] - 0.55, origin[1] + 0.25, origin[2]]), at([origin[0] - 0.2, origin[1] - 0.2, origin[2] + 0.2]), at([origin[0] + 0.25, origin[1] + 0.15, origin[2] + 0.2]), at([origin[0] + 0.55, origin[1] + 0.3, origin[2]])], 0.03, { role: "vein" });
        return sacs[0];
      }
    });
    api.lungs = function (options) { return startRecipe("lungs", options); };


    function updateFlows(nowMilliseconds) {
      if (!flows.length) { return; }
      var sceneBounds = world.bounds();
      var sizeScale = Parts.flowSizeScaleForRadius(sceneBounds.isEmpty() ? 3 : sceneBounds.getSize(new THREE.Vector3()).length() / 2);
      flows.forEach(function (entry) {
        var bodyScale = entry.body ? Math.max(entry.body.scale.x, 1e-3) : 1;
        entry.flow.setSizeScale(sizeScale / bodyScale); entry.flow.update(nowMilliseconds);
      });
    }

    return { api: api, updateFlows: updateFlows, flowCount: function () { return flows.length; } };
  }

  global.LessonApi = { create: create };
})(typeof window !== "undefined" ? window : globalThis);

// ===========================================================================
// 4. The page runtime (needs a DOM and WebGL; not loaded by the bun tests)
// ===========================================================================
(function () {
  "use strict";
  var THREE = window.THREE;
  var Parts = window.LessonParts;
  var canvas = typeof document !== "undefined" && document.getElementById ? document.getElementById("studio-canvas") : null;
  if (!THREE || !Parts || !canvas) { return; }
  var labelLayer = document.querySelector(".sd-callouts");
  var labelSvg = document.getElementById("sd-callout-svg");

  // ---- Scene: Visualize Engine A's studio light, a transparent background ---------------

  var renderer = new THREE.WebGLRenderer({ canvas: canvas, antialias: true, alpha: true, premultipliedAlpha: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.setClearColor(0x000000, 0);
  // Neutral keeps saturated reds red (ACES pushed them to orange and clipped the pale shell into the background).
  renderer.toneMapping = THREE.NeutralToneMapping;
  renderer.toneMappingExposure = 1.0;
  // A shader that fails to compile must show up as a page error (it otherwise just draws nothing).
  renderer.debug.onShaderError = function (context, program, vertexShader, fragmentShader) {
    postToApp({ type: "error", message: "shader compile failed: " + String(context.getProgramInfoLog(program) || "").slice(0, 300) + " " + String(context.getShaderInfoLog(fragmentShader) || "").slice(0, 300) });
  };

  var scene = new THREE.Scene(); // background stays null: the desktop shows through
  // Orthographic, like the reference studio: no perspective squash on a long object, parallel edges stay parallel, and
  // the framing is a zoom, not a distance. The frustum is 6.4 tall at zoom 1 (the reference's frustumSize).
  var halfFrustumHeight = Parts.ORTHOGRAPHIC_FRUSTUM_HEIGHT / 2;
  var camera = new THREE.OrthographicCamera(-halfFrustumHeight, halfFrustumHeight, halfFrustumHeight, -halfFrustumHeight, 0.1, 300);
  camera.position.copy(Parts.HERO_VIEW_DIRECTION).multiplyScalar(14);

  var controls = new THREE.OrbitControls(camera, canvas);
  controls.target.set(0, 0, 0);
  controls.enableDamping = true;
  controls.dampingFactor = 0.12;
  controls.enablePan = true;    // right-drag
  controls.enableZoom = false;  // the spec has no zoom; lesson-hologram.js leaves it off too
  controls.enableRotate = true; // left-drag
  controls.update();

  // Studio light: a generated soft-box studio (no file, no network) for soft reflections and fill,
  // plus a key and a rim light for form.
  var environmentGenerator = new THREE.PMREMGenerator(renderer);
  scene.environment = environmentGenerator.fromScene(Parts.softboxStudioScene(), 0.04).texture;
  scene.environmentIntensity = 0.72;
  environmentGenerator.dispose();
  // The reference studio's rig (Visualize Engine A): a warm key from the upper right, a cool
  // fill from the left, a rim from behind, and a hemisphere. There are no shadows at all (Tony's call): depth comes from
  // the lights, the tones and the contour lines, and the object floats free of any ground.
  scene.add(new THREE.HemisphereLight(0xf8f7f2, 0xc8c5bc, 0.25));
  var keyLight = new THREE.DirectionalLight(0xfff6ea, 1.85); keyLight.position.set(7.5, 11.5, 8.5); scene.add(keyLight);
  var fillLight = new THREE.DirectionalLight(0xdce8ff, 0.55); fillLight.position.set(-9, 5.5, 6); scene.add(fillLight);
  var rimLight = new THREE.DirectionalLight(0xcfe0ff, 0.85); rimLight.position.set(-4, 7.5, -10.5); scene.add(rimLight);

   // Compile every shader the lesson can need now, while nothing is on screen, so no part's first
  // appearance stalls a frame.
  (function warmUpShaders() {
    var warmGroup = new THREE.Group();
    var geometry = new THREE.BoxGeometry(0.01, 0.01, 0.01);
    Parts.roles.forEach(function (roleName) {
      [THREE.FrontSide, THREE.DoubleSide].forEach(function (side) {
        var material = Parts.makeMaterial(roleName);
        material.side = side;
        var warmMesh = new THREE.Mesh(geometry, material);
        warmGroup.add(warmMesh);
      });
    });
    // Organic sculpts carry vertex colours (soft variation, the cut face tint): that is its own program for the tissue presets.
    var colouredGeometry = new THREE.BoxGeometry(0.01, 0.01, 0.01);
    colouredGeometry.setAttribute("color", new THREE.BufferAttribute(new Float32Array(24 * 3).fill(1), 3));
    ["organic", "tissue", "muscle"].forEach(function (roleName) {
      var material = Parts.makeMaterial(roleName);
      material.vertexColors = true;
      warmGroup.add(new THREE.Mesh(colouredGeometry, material));
    });
    // The flame, plume and airflow shaders are the heaviest on the page: compile them now. Their materials are kept alive
    // (disposing the last user of a program would drop it again).
    var keptShaderParts = ["flame", "jetPlume", "airflow"].map(function (kindName) { return Parts.build(kindName, {}, null); });
    keptShaderParts.forEach(function (part) { warmGroup.add(part); });
    warmGroup.add(new THREE.Mesh(geometry, new THREE.MeshBasicMaterial({ color: 0xffffff })));
    warmGroup.add(new THREE.Mesh(geometry, new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.5 })));
    warmGroup.add(new THREE.LineSegments(new THREE.EdgesGeometry(geometry, 18), new THREE.LineBasicMaterial({ color: 0, transparent: true, opacity: 0.2 })));
    warmGroup.add(new THREE.Line(new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(), new THREE.Vector3(1, 0, 0)]), new THREE.LineBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.3 })));
    scene.add(warmGroup);
    renderer.compile(scene, camera);
    scene.remove(warmGroup);
    // The warm-up materials are kept alive on purpose: disposing the last user of a program drops it, and the first real
    // part would then pay the compile (hundreds of ms) in its first frame.
    window.__warmMaterials = warmGroup;
    // The first boolean pays for setting up the CSG library (about 20 ms); do it now, on a throwaway box.
    Parts.cutaway(Parts.primitive("box", [1, 1, 1], null), { wedge: true });
    Parts.cutawayLog.length = 0;
  })();

  canvas.__studioStage = { scene: scene, camera: camera, renderer: renderer, controls: controls };

  var world = Parts.createWorld(scene, { deferCuts: true });
  var occlusionBaker = Parts.createOcclusionBaker(world);

  // ---- State ------------------------------------------------------------------------

  var beats = [];              // {say, statements: [], started}
  var labels = [];             // {target, object, chip, line, halo, dot}
  var tweens = [];
  var cameraTween = null;
  var explicitViewThisBeat = false;
  var frameTimer = null;
  var labelCounter = 0;
  var stats = { statementsRun: 0, statementsSkipped: 0, skippedReasons: [], slowest: [], say: 0, autoCutaways: 0, firstStatementAt: null, lastStatementAt: null, firstFeedEpochMs: null, firstStatementScannedEpochMs: null, firstRunEpochMs: null };

  var studio = { steps: [], currentStep: -1, variant: null, pause: function () {}, seekStep: seekStep };
  window.__studio = studio;

  function postToApp(message) {
    try { window.webkit.messageHandlers.deskbuddyLesson.postMessage(message); } catch (ignored) { /* not inside the app */ }
  }

  // Which zone a point of the page is in (CSS pixels, top-left origin). The margin is a tenth of the panel.
  function pointerZoneOf(clientX, clientY) {
    var width = canvas.clientWidth, height = canvas.clientHeight;
    if (!width || !height) { return "outside"; }
    return Parts.pointerZoneAt(world.parts, camera, (clientX / width) * 2 - 1, 1 - (clientY / height) * 2, 0.2);
  }

  // The app decides at mouse-down, before the page sees the press, whether a left-drag orbits the object or moves the
  // panel, so it needs to know in advance whether the pointer is over the object: tell it whenever that changes. The
  // cursor follows: a rotate cursor over the object, an open hand over the empty space that moves the panel.
  var ROTATE_CURSOR = "url(\"data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='28' height='28' viewBox='0 0 28 28'><path d='M6 14a8 8 0 0 1 14-5.3M22 14a8 8 0 0 1-14 5.3' fill='none' stroke='white' stroke-width='4.2' stroke-linecap='round'/><path d='M6 14a8 8 0 0 1 14-5.3M22 14a8 8 0 0 1-14 5.3' fill='none' stroke='%232d3036' stroke-width='2' stroke-linecap='round'/><path d='M21.5 4.5v5.5h-5.5M6.5 23.5V18h5.5' fill='none' stroke='%232d3036' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'/></svg>\") 14 14, move";
  var lastPostedPointerOverObject = null;
  function trackPointerZone(event) {
    var zone = pointerZoneOf(event.clientX, event.clientY);
    var isOverObject = zone === "object";
    document.documentElement.style.cursor = isOverObject ? ROTATE_CURSOR : "grab";
    if (isOverObject !== lastPostedPointerOverObject) {
      lastPostedPointerOverObject = isOverObject;
      postToApp({ type: "pointerOverObject", isOver: isOverObject });
    }
  }
  window.addEventListener("pointermove", trackPointerZone, true);
  window.addEventListener("pointerdown", trackPointerZone, true);

  // ---- Statements: run one, in order, each inside its own try/catch ----------------------

  var sandbox = null;

  function runStatement(statement) {
    if (stats.firstRunEpochMs === null) { stats.firstRunEpochMs = Date.now(); }
    var startedAt = performance.now();
    var outcome = sandbox.run(statement);
    var now = performance.now();
    // Keep the five slowest statements, so a hitch can be traced to the code that caused it.
    stats.slowest.push({ ms: Math.round((now - startedAt) * 10) / 10, statement: statement.slice(0, 60) });
    stats.slowest.sort(function (a, b) { return b.ms - a.ms; });
    if (stats.slowest.length > 5) { stats.slowest.length = 5; }
    if (stats.firstStatementAt === null) { stats.firstStatementAt = now; }
    stats.lastStatementAt = now;
    if (outcome.ok) { stats.statementsRun += 1; }
    else {
      stats.statementsSkipped += 1;
      if (stats.skippedReasons.length < 40) { stats.skippedReasons.push(outcome.error + "  <-  " + statement.slice(0, 120)); }
    }
    stats.autoCutaways += world.checkHousings().length;
    scheduleFraming();
  }

  var scanner = window.LessonScanner.create();

  function handleStatement(statement) {
    if (stats.firstStatementScannedEpochMs === null) { stats.firstStatementScannedEpochMs = Date.now(); }
    if (/^say\s*\(/.test(statement)) { runStatement(statement); return; }
    var beat = beats[beats.length - 1];
    // Before the first say(): set-up code runs at once. After it: now if the narrator is already on that beat, else when it gets there.
    if (!beat || beat.started) { runStatement(statement); } else { beat.statements.push(statement); }
  }

  function feed(text) {
    if (typeof text !== "string") { return; }
    if (stats.firstFeedEpochMs === null) { stats.firstFeedEpochMs = Date.now(); }
    scanner.push(text).forEach(handleStatement);
  }

  function finish() {
    scanner.finish().forEach(handleStatement);
    postToApp({ type: "liveFinished", beats: beats.length });
  }

  function seekStep(stepIndex) {
    var beat = beats[stepIndex];
    if (!beat) { return; }
    studio.currentStep = stepIndex;
    clearLabels();
    explicitViewThisBeat = false;
    beat.started = true;
    var queued = beat.statements;
    beat.statements = [];
    queued.forEach(runStatement);
  }

  var built = window.LessonApi.create({
    scene: scene, world: world,
    hooks: {
      say: function (sentence) {
        var index = beats.length;
        beats.push({ say: sentence, statements: [], started: false });
        stats.say += 1;
        studio.steps.push({ step: index, title: "", narration: sentence, callouts: [] });
        postToApp({ type: "liveBeat", index: index, say: sentence });
      },
      photo: function (query) { postToApp({ type: "livePhoto", beatIndex: Math.max(0, beats.length - 1), query: query }); },
      label: function (target, text) { addLabel({ object: target, text: text }); },
      highlight: highlightPart,
      view: function (position, target) {
        explicitViewThisBeat = true;
        if (!position) { frameScene(); return; }
        // The model names a camera position and target: keep what a perspective camera there would have shown, as a zoom.
        var distance = new THREE.Vector3().subVectors(position, target).length();
        moveCamera(position, target, halfFrustumHeight / Math.max(distance * Math.tan(20 * Math.PI / 180), 0.05));
      }
    }
  });
  sandbox = window.LessonSandbox.create({ api: built.api });

  // ---- Camera ---------------------------------------------------------------------------------

  function easeOut(progress) { return 1 - Math.pow(1 - progress, 3); }
  function easeInOut(progress) { return progress < 0.5 ? 4 * progress * progress * progress : 1 - Math.pow(-2 * progress + 2, 3) / 2; }
  function startTween(durationMilliseconds, update) { tweens.push({ startTime: performance.now(), duration: durationMilliseconds, update: update }); }

  function moveCamera(toPosition, toTarget, toZoom) {
    cameraTween = { startTime: performance.now(), duration: 700, fromPosition: camera.position.clone(), toPosition: toPosition, fromTarget: controls.target.clone(), toTarget: toTarget, fromZoom: camera.zoom, toZoom: toZoom || camera.zoom };
  }
  // The user may turn the object; framing keeps working from whatever direction they chose, so a new part
  // never ends up outside the panel.

  // Keeps everything built so far in view: fit the bounding sphere of all parts, never a single part.
  function frameScene() {
    var box = world.frameBounds();
    if (box.isEmpty()) { return; }
    // The direction is the one the camera is heading for: while a framing tween is under way, position and target are each
    // part-way, and their difference is not a real viewing direction (framing again then would slowly turn the view).
    var direction = cameraTween ? new THREE.Vector3().subVectors(cameraTween.toPosition, cameraTween.toTarget) : new THREE.Vector3().subVectors(camera.position, controls.target);
    var framePoints = world.framePoints();
    var fit = Parts.fitOrthographic(framePoints, { aspect: (camera.right - camera.left) / (camera.top - camera.bottom), direction: direction, fill: 0.8 });
    moveCamera(fit.position, fit.target, fit.zoom);
  }

  function scheduleFraming() {
    if (explicitViewThisBeat) { return; }
    clearTimeout(frameTimer);
    frameTimer = setTimeout(function () { if (!explicitViewThisBeat) { frameScene(); } }, 60);
  }

  // ---- Highlight ------------------------------------------------------------------------------

  function highlightPart(part) {
    var materials = [];
    Parts.ownMeshes(part).forEach(function (mesh) {
      (Array.isArray(mesh.material) ? mesh.material : [mesh.material]).forEach(function (material) {
        if (material.emissive && materials.indexOf(material) < 0) { materials.push({ material: material, base: material.emissive.clone(), baseIntensity: material.emissiveIntensity }); }
      });
    });
    materials = materials.filter(function (entry, index, all) { return all.findIndex(function (other) { return other.material === entry.material; }) === index; });
    startTween(1100, function (progress) {
      var pulse = Math.sin(progress * Math.PI);
      materials.forEach(function (entry) { entry.material.emissive.setRGB(entry.base.r + 0.3 * pulse, entry.base.g + 0.26 * pulse, entry.base.b + 0.08 * pulse); entry.material.emissiveIntensity = 1; });
      if (progress >= 1) { materials.forEach(function (entry) { entry.material.emissive.copy(entry.base); entry.material.emissiveIntensity = entry.baseIntensity; }); }
    });
  }

  // ---- Labels (same DOM as the director's callouts) -----------------------------------------------

  var SVG_NAMESPACE = "http://www.w3.org/2000/svg";

  function addLabel(spec) {
    labelCounter += 1;
    var targetId = "label" + labelCounter;
    var chip = document.createElement("div");
    chip.className = "sd-callout-chip";
    chip.setAttribute("data-target", targetId);
    chip.setAttribute("data-visible", "false");
    chip.textContent = spec.text;
    labelLayer.appendChild(chip);

    var line = document.createElementNS(SVG_NAMESPACE, "path");
    line.setAttribute("class", "sd-callout-line");
    var halo = document.createElementNS(SVG_NAMESPACE, "circle");
    halo.setAttribute("class", "sd-callout-halo");
    halo.setAttribute("r", "5.5");
    var dot = document.createElementNS(SVG_NAMESPACE, "circle");
    dot.setAttribute("class", "sd-callout-dot");
    dot.setAttribute("r", "3");
    [line, halo, dot].forEach(function (node) { node.style.display = "none"; labelSvg.appendChild(node); });
    labels.push({ target: targetId, object: spec.object, chip: chip, line: line, halo: halo, dot: dot });
    // The label appears when the statement that creates it runs, which is as the voice reaches that part.
    if (window.__deskbuddyRevealLabels) { window.__deskbuddyRevealLabels([{ target: targetId, offsetSeconds: 0 }]); }
  }

  function clearLabels() {
    labels.forEach(function (label) { label.chip.remove(); });
    labels = [];
    while (labelSvg.firstChild) { labelSvg.removeChild(labelSvg.firstChild); }
  }

  var scratchVector = null;
  function projectToScreen(object) {
    scratchVector = scratchVector || new THREE.Vector3();
    scratchVector.copy(Parts.labelReferencePoint(object));
    scratchVector.project(camera);
    var width = canvas.clientWidth || window.innerWidth;
    var height = canvas.clientHeight || window.innerHeight;
    return { x: (scratchVector.x * 0.5 + 0.5) * width, y: (-scratchVector.y * 0.5 + 0.5) * height, inFront: scratchVector.z > -1 && scratchVector.z < 1 };
  }

  // The label's dot on its part's surface (see Parts.surfaceAnchorNdc). The raycast runs only when the part's projected
  // centre moved (an orbit, a motion), at most twice a frame, so a still scene costs nothing.
  var surfaceAnchorsRefreshedThisFrame = 0;
  function surfaceAnchorOf(label) {
    var centre = projectToScreen(label.object);
    if (!centre.inFront) { return centre; }
    var cached = label.surfaceAnchor;
    var moved = !cached || Math.abs(cached.centreX - centre.x) > 1 || Math.abs(cached.centreY - centre.y) > 1;
    if (moved && surfaceAnchorsRefreshedThisFrame < 2) {
      surfaceAnchorsRefreshedThisFrame += 1;
      var width = canvas.clientWidth || window.innerWidth, height = canvas.clientHeight || window.innerHeight;
      var found = Parts.surfaceAnchorNdc(label.object, camera, (centre.x / width) * 2 - 1, 1 - (centre.y / height) * 2, 0.35, world.parts);
      label.surfaceAnchor = { centreX: centre.x, centreY: centre.y, x: (found.ndcX * 0.5 + 0.5) * width, y: (-found.ndcY * 0.5 + 0.5) * height };
      cached = label.surfaceAnchor;
    }
    if (!cached) { return centre; }
    // between refreshes the dot keeps its offset from the centre, so it follows the part smoothly
    return { x: cached.x + (centre.x - cached.centreX), y: cached.y + (centre.y - cached.centreY), inFront: centre.inFront };
  }

  // Chip beside its part, leader line from the part to the chip's nearest edge,
  // like the director: recomputed every frame, so labels follow the part when
  // the object rotates, moves or animates.
  function layoutLabels() {
    var viewportWidth = window.innerWidth;
    var viewportHeight = window.innerHeight;
    var margin = 12;
    var placedBoxes = [];
    surfaceAnchorsRefreshedThisFrame = 0;
    labels.forEach(function (label) {
      var anchor = surfaceAnchorOf(label);
      var onScreen = anchor.inFront && anchor.x > -30 && anchor.x < viewportWidth + 30 && anchor.y > -30 && anchor.y < viewportHeight + 30;
      if (!onScreen) {
        label.chip.setAttribute("data-visible", "false");
        [label.line, label.halo, label.dot].forEach(function (node) { node.style.display = "none"; });
        return;
      }
      var width = label.chip.offsetWidth || 90;
      var height = label.chip.offsetHeight || 28;
      var placeLeft = anchor.x < viewportWidth * 0.5;
      var boxX = placeLeft ? anchor.x - 54 - width : anchor.x + 54;
      var boxY = anchor.y + (anchor.y < viewportHeight * 0.44 ? -44 : 36) - height / 2;
      boxX = Math.max(margin, Math.min(viewportWidth - width - margin, boxX));
      boxY = Math.max(margin, Math.min(viewportHeight - height - margin, boxY));
      // Two labels must not sit on each other: nudge down until clear.
      placedBoxes.forEach(function (other) {
        var overlapsX = boxX < other.x + other.width + 8 && boxX + width + 8 > other.x;
        var overlapsY = boxY < other.y + other.height + 8 && boxY + height + 8 > other.y;
        if (overlapsX && overlapsY) { boxY = Math.min(viewportHeight - height - margin, other.y + other.height + 8); }
      });
      placedBoxes.push({ x: boxX, y: boxY, width: width, height: height });

      label.chip.style.transform = "translate3d(" + boxX.toFixed(1) + "px," + boxY.toFixed(1) + "px,0)";
      label.chip.setAttribute("data-visible", "true");

      var edgeX = boxX + width / 2, edgeY = boxY + height / 2, elbowX = edgeX;
      if (anchor.x < boxX) { edgeX = boxX; elbowX = Math.max(anchor.x, boxX - 12); }
      else if (anchor.x > boxX + width) { edgeX = boxX + width; elbowX = Math.min(anchor.x, boxX + width + 12); }
      else { edgeY = anchor.y < boxY ? boxY : boxY + height; elbowX = edgeX; }
      label.line.setAttribute("d", "M" + anchor.x.toFixed(1) + "," + anchor.y.toFixed(1) + " L" + elbowX.toFixed(1) + "," + edgeY.toFixed(1) + " L" + edgeX.toFixed(1) + "," + edgeY.toFixed(1));
      label.halo.setAttribute("cx", anchor.x.toFixed(1)); label.halo.setAttribute("cy", anchor.y.toFixed(1));
      label.dot.setAttribute("cx", anchor.x.toFixed(1)); label.dot.setAttribute("cy", anchor.y.toFixed(1));
      [label.line, label.halo, label.dot].forEach(function (node) { node.style.display = ""; });
    });
  }

  // ---- Frame loop --------------------------------------------------------------------------------

  var lastCanvasWidth = 0, lastCanvasHeight = 0;
  // Resize only when the panel's size really changed. (Comparing canvas.width with a rounded
  // size resized the renderer on every frame whenever the size was fractional.)
  function resizeIfNeeded() {
    var width = canvas.clientWidth, height = canvas.clientHeight;
    if (!width || !height) { return; }
    if (width === lastCanvasWidth && height === lastCanvasHeight) { return; }
    lastCanvasWidth = width; lastCanvasHeight = height;
    renderer.setSize(width, height, false);
    var aspect = width / height;
    camera.left = -halfFrustumHeight * aspect; camera.right = halfFrustumHeight * aspect;
    camera.top = halfFrustumHeight; camera.bottom = -halfFrustumHeight;
    camera.updateProjectionMatrix();
    // The panel changed shape: fit the object to the new shape too.
    if (world.parts.length) { scheduleFraming(); }
  }

  // The ten slowest frames' own cost split into world update (cuts, motion), flows/tweens, and renderer.render, with
  // the renderer's geometry/texture/program counts before and after, so a spike can be traced to its cause.
  var slowFrames = [];
  function frame(nowMilliseconds) {
    var frameStartedAt = performance.now();
    var infoBefore = renderer.info.memory.geometries + "/" + renderer.info.memory.textures + "/" + (renderer.info.programs ? renderer.info.programs.length : 0);
    resizeIfNeeded();
    var cutsPendingBefore = world.pendingCuts();
    world.update(nowMilliseconds);
    // A few milliseconds a frame go to swapping in the dense organ meshes (the draft shows meanwhile).
    Parts.runSculptRefinements(5);
    // Once the scene has settled, the contact darkening of the hard parts is baked, a few ms a frame.
    if (!Parts.pendingSculptRefinements()) { occlusionBaker.update(3); }
    var updateFinishedAt = performance.now();
    built.updateFlows(nowMilliseconds);
    tweens = tweens.filter(function (tween) {
      var progress = Math.min(1, (nowMilliseconds - tween.startTime) / tween.duration);
      tween.update(progress);
      return progress < 1;
    });
    if (cameraTween) {
      var progress = easeInOut(Math.min(1, (nowMilliseconds - cameraTween.startTime) / cameraTween.duration));
      camera.position.lerpVectors(cameraTween.fromPosition, cameraTween.toPosition, progress);
      controls.target.lerpVectors(cameraTween.fromTarget, cameraTween.toTarget, progress);
      var nextZoom = cameraTween.fromZoom + (cameraTween.toZoom - cameraTween.fromZoom) * progress;
      if (Math.abs(nextZoom - camera.zoom) > 1e-6) { camera.zoom = nextZoom; camera.updateProjectionMatrix(); }
      if (progress >= 1) { cameraTween = null; }
    }
    controls.update();
    var renderStartedAt = performance.now();
    renderer.render(scene, camera);
    var renderFinishedAt = performance.now();
    layoutLabels();
    var frameMilliseconds = performance.now() - frameStartedAt;
    if (frameMilliseconds > 12 && (slowFrames.length < 10 || frameMilliseconds > slowFrames[slowFrames.length - 1].totalMs)) {
      slowFrames.push({ totalMs: Math.round(frameMilliseconds * 10) / 10, updateMs: Math.round((updateFinishedAt - frameStartedAt) * 10) / 10, cutsPendingBefore: cutsPendingBefore, renderMs: Math.round((renderFinishedAt - renderStartedAt) * 10) / 10, layoutMs: Math.round((performance.now() - renderFinishedAt) * 10) / 10, infoBefore: infoBefore, infoAfter: renderer.info.memory.geometries + "/" + renderer.info.memory.textures + "/" + (renderer.info.programs ? renderer.info.programs.length : 0), triangles: renderer.info.render.triangles });
      slowFrames.sort(function (a, b) { return b.totalMs - a.totalMs; });
      if (slowFrames.length > 10) { slowFrames.length = 10; }
    }
    requestAnimationFrame(frame);
  }
  requestAnimationFrame(frame);

  // ---- What the app and the test harness see --------------------------------------------------------

  window.__live = {
    slowFrames: function () { return slowFrames.slice(); },
    feed: feed,
    finish: finish,
    stats: function () {
      var partsByKind = {}, cutawaysCsg = 0, cutawaysGhost = 0;
      world.parts.forEach(function (part) {
        partsByKind[part.userData.kind] = (partsByKind[part.userData.kind] || 0) + 1;
        if (part.userData.cutMethod === "csg") { cutawaysCsg += 1; } else if (part.userData.cutMethod === "ghost") { cutawaysGhost += 1; }
      });
      return {
        statementsRun: stats.statementsRun, statementsSkipped: stats.statementsSkipped, skippedReasons: stats.skippedReasons.slice(),
        beats: beats.length, parts: world.parts.length, partsByKind: partsByKind, labels: labels.length,
        cutawaysCsg: cutawaysCsg, cutawaysGhost: cutawaysGhost, autoCutaways: stats.autoCutaways, slowestStatements: stats.slowest.slice(), lastStatementAtMs: stats.lastStatementAt, pendingCuts: world.pendingCuts(), timelineEpochMs: { firstFeed: stats.firstFeedEpochMs, firstStatementScanned: stats.firstStatementScannedEpochMs, firstRun: stats.firstRunEpochMs }
      };
    },
    // The app asks this (CSS pixels, top-left origin) to decide whether the panel takes mouse events here or lets
    // them through to the app underneath: only the object itself is interactive.
    isObjectAt: function (clientX, clientY) { return pointerZoneOf(clientX, clientY) === "object"; },
    // "object", "near" (the empty space around it: a drag there moves the panel) or "outside" (click-through).
    pointerZone: function (clientX, clientY) { return pointerZoneOf(clientX, clientY); },
    // For the harness: orbit the camera about the vertical axis through the target to one of three fixed poses
    // (0 = hero, 1 = turned 55 degrees to the right, 2 = turned 50 degrees to the left). The zoom is untouched.
    setPose: function (poseIndex) {
      var turnDegrees = [0, 55, -50][poseIndex] || 0;
      cameraTween = null;
      var offset = Parts.HERO_VIEW_DIRECTION.clone().multiplyScalar(camera.position.distanceTo(controls.target));
      offset.applyAxisAngle(new THREE.Vector3(0, 1, 0), turnDegrees * Math.PI / 180);
      camera.position.copy(controls.target).add(offset);
      camera.up.set(0, 1, 0);
      camera.lookAt(controls.target);
      // No damping while posing: a leftover orbit delta would carry the camera away from the pose after we set it.
      controls.enableDamping = false; controls.update(); controls.enableDamping = true;
      camera.updateMatrixWorld(true);
      return JSON.stringify({ turnDegrees: turnDegrees, position: camera.position.toArray().map(function (value) { return Math.round(value * 100) / 100; }), zoom: camera.zoom });
    },
    partCount: function () { return world.parts.length; },
    labelCount: function () { return labels.length; },
    // For the harness: for every label showing now, whether the camera ray through its dot hits the part it names.
    labelOwnership: function () {
      var entries = [];
      labels.forEach(function (label) {
        var anchor = projectToScreen(label.object);
        var width = canvas.clientWidth || window.innerWidth, height = canvas.clientHeight || window.innerHeight;
        if (!anchor.inFront || anchor.x < 0 || anchor.x > width || anchor.y < 0 || anchor.y > height) { return; }
        entries.push({ text: label.chip.textContent, object: label.object, ndcX: (anchor.x / width) * 2 - 1, ndcY: 1 - (anchor.y / height) * 2 });
      });
      return Parts.labelDotOwnership(entries, camera, world.parts);
    },
    // For the harness: the dark-pixel share of what the canvas shows right now (rendered and read in the same task, so
    // the drawing buffer is still valid).
    darkPixelShare: function () {
      renderer.render(scene, camera);
      var gl = renderer.getContext(), pixelWidth = gl.drawingBufferWidth, pixelHeight = gl.drawingBufferHeight;
      var bytes = new Uint8Array(pixelWidth * pixelHeight * 4);
      gl.readPixels(0, 0, pixelWidth, pixelHeight, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
      return Parts.darkPixelShare(bytes);
    },
    contrastProbe: function () { return Parts.contrastProbe(world.parts); },
    solidFill: function () { return Parts.solidFill(world.parts, camera); },
    flowSphereMarkers: function () { return Parts.flowSphereMarkers(scene); },
    // For tests and the harness: where a label's anchor is on screen right now.
    screenPositionOfLabel: function (index) { return labels[index] ? projectToScreen(labels[index].object) : null; }
  };
})();
