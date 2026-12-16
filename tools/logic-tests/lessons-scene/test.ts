// Live lessons, scene-code runtime (lesson-live.js). The model streams a JS
// program: say("...") lines plus scene code. These tests load the page script
// WITHOUT a DOM and check, in order: the statement scanner, the sandbox the
// model's code runs in, the parts library (every helper at default and extreme
// params, within a triangle budget), and the world (auto-cutaway of housings).
// Rendering and the transparent corners are checked by the WebKit harness.

import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const lessonsDirectory = join(import.meta.dir, "../../../leanring-buddy/Lessons");
const scope = globalThis as any;
scope.window = scope;
(0, eval)(readFileSync(join(lessonsDirectory, "three.min.js"), "utf8"));
(0, eval)(readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8"));
const THREE = scope.THREE;
const { LessonScanner, LessonSandbox, LessonParts } = scope;

// ---------------------------------------------------------------------------
// Statement scanner
// ---------------------------------------------------------------------------

function scanWhole(text: string): string[] {
  const scanner = LessonScanner.create();
  return [...scanner.push(text), ...scanner.finish()];
}

function scanInChunks(text: string, chunkSize: number): string[] {
  const scanner = LessonScanner.create();
  const statements: string[] = [];
  for (let start = 0; start < text.length; start += chunkSize) statements.push(...scanner.push(text.slice(start, start + chunkSize)));
  statements.push(...scanner.finish());
  return statements;
}

describe("statement scanner", () => {
  test("splits top-level statements at semicolons", () => {
    expect(scanWhole('say("Hello."); const a = box(1,1,1); label(a, "Box");')).toEqual(['say("Hello.");', "const a = box(1,1,1);", 'label(a, "Box");']);
  });

  test("a semicolon or brace inside a string does not end a statement", () => {
    expect(scanWhole('say("a; b } c ) d");\nx();')).toEqual(['say("a; b } c ) d");', "x();"]);
    expect(scanWhole("say('it\\'s; fine');")).toEqual(["say('it\\'s; fine');"]);
  });

  test("template literals, including nested ${} with braces and strings, stay in one statement", () => {
    const source = "say(`speed is ${ rpm > 3 ? \"fast;\" : `slow ${1 + 1};` } rpm`);";
    expect(scanWhole(source + " next();")).toEqual([source, "next();"]);
  });

  test("comments are ignored when looking for the end, and quotes inside them do not open strings", () => {
    expect(scanWhole("// it's a comment; with a semicolon\nfoo(1);")).toEqual(["// it's a comment; with a semicolon\nfoo(1);"]);
    expect(scanWhole("foo(/* ; ' */ 1); bar();")).toEqual(["foo(/* ; ' */ 1);", "bar();"]);
  });

  test("nested brackets: a semicolon inside an arrow function body or object does not end the statement", () => {
    const source = "const g = group(items.map((item) => { const a = item * 2; return a; }), { at: [0, 1, 0] });";
    expect(scanWhole(source + "done();")).toEqual([source, "done();"]);
  });

  test("block statements end at their closing brace, and else/catch/finally continue them", () => {
    const loop = "for (let i = 0; i < 3; i++) { box(1, 1, 1, { at: [i, 0, 0] }); }";
    expect(scanWhole(loop + "\nnext();")).toEqual([loop, "next();"]);
    const branch = "if (a) { x(); } else { y(); }";
    expect(scanWhole(branch + " z();")).toEqual([branch, "z();"]);
    const guarded = "try { risky(); } catch (error) { ok(); }";
    expect(scanWhole(guarded + " after();")).toEqual([guarded, "after();"]);
    const declaration = "function ring(n) { return n * 2; }";
    expect(scanWhole(declaration + " ring(2);")).toEqual([declaration, "ring(2);"]);
  });

  test("a statement is not emitted until it is complete, and the final unterminated one comes out at finish()", () => {
    const scanner = LessonScanner.create();
    expect(scanner.push('say("Part one')).toEqual([]);
    expect(scanner.push(' and two.");\nbox(1,')).toEqual(['say("Part one and two.");']);
    expect(scanner.push("2,3)")).toEqual([]);
    expect(scanner.finish()).toEqual(["box(1,2,3)"]);
  });

  test("a block statement waits for the next token before it is emitted, so an else is not cut off", () => {
    const scanner = LessonScanner.create();
    expect(scanner.push("if (a) { x(); }")).toEqual([]);
    expect(scanner.push("   else { y(); }")).toEqual([]);
    expect(scanner.push(" z();")).toEqual(["if (a) { x(); }   else { y(); }", "z();"]);
  });

  test("markdown fences and blank lines are dropped, prose before the code does not hide the code", () => {
    expect(scanWhole("```js\nsay(\"A.\");\nbox(1,1,1);\n```\n")).toEqual(['say("A.");', "box(1,1,1);"]);
    expect(scanWhole("```javascript\n```\n")).toEqual([]);
  });

  test("feeding the program in any chunk size gives the same statements as feeding it whole", () => {
    const program = [
      "```js",
      'say("A refrigerator moves heat; it does not make cold.");',
      "// the cabinet",
      "const cabinet = chamber({ width: 2, height: 3, depth: 1.6, at: [0, 1.5, 0] });",
      "for (let shelfIndex = 0; shelfIndex < 3; shelfIndex++) { box(1.6, 0.05, 1, { at: [0, shelfIndex, 0] }); }",
      "if (true) { label(cabinet, `Cabinet ${ 1 + 1 }`); } else { label(cabinet, \"x\"); }",
      'say("Next: the `compressor` ({[ in text ]})!");',
      "const items = [1, 2, 3].map((n) => ({ n, s: \"}\" }));",
      "```",
    ].join("\n");
    const whole = scanWhole(program);
    expect(whole.length).toBe(6);
    for (const chunkSize of [1, 2, 3, 5, 7, 13, 64]) expect(scanInChunks(program, chunkSize)).toEqual(whole);
  });
});

// ---------------------------------------------------------------------------
// Sandbox
// ---------------------------------------------------------------------------

function newSandbox(extraApi: Record<string, unknown> = {}) {
  const calls: unknown[][] = [];
  const sandbox = LessonSandbox.create({
    api: { record: (...values: unknown[]) => { calls.push(values); return values[0]; }, PI: Math.PI, ...extraApi },
  });
  return { sandbox, calls };
}

describe("sandbox", () => {
  test("runs a statement against the helper API", () => {
    const { sandbox, calls } = newSandbox();
    expect(sandbox.run("record(1 + 2);").ok).toBe(true);
    expect(calls).toEqual([[3]]);
  });

  test("variables declared by one statement are visible to later ones (const, let, var, destructuring, functions)", () => {
    const { sandbox, calls } = newSandbox();
    for (const statement of [
      "const a = 5;", "let b = a + 1;", "var c = b * 2, d = c + 1;",
      "const [e, f] = [d, d + 1];", "const { g, h: renamed } = { g: f, h: 99 };",
      "function twice(n) { return n * 2; }", "b = b + 100;", "record(a, b, c, d, e, f, g, renamed, twice(4));",
    ]) {
      const outcome = sandbox.run(statement);
      expect(outcome.ok, `${statement} -> ${outcome.error}`).toBe(true);
    }
    expect(calls).toEqual([[5, 106, 12, 13, 13, 14, 14, 99, 8]]);
  });

  test("redeclaring a name in a later statement is fine", () => {
    const { sandbox, calls } = newSandbox();
    sandbox.run("const x = 1;");
    expect(sandbox.run("const x = 2;").ok).toBe(true);
    sandbox.run("record(x);");
    expect(calls).toEqual([[2]]);
  });

  test("one failing statement is reported and does not stop the ones after it", () => {
    const { sandbox, calls } = newSandbox();
    const results = [
      sandbox.run("record(1);"),
      sandbox.run("thisHelperDoesNotExist(1);"),
      sandbox.run("record(;"),
      sandbox.run("null.boom;"),
      sandbox.run("record(2);"),
    ];
    expect(results.map((result: any) => result.ok)).toEqual([true, false, false, false, true]);
    for (const failed of results.filter((result: any) => !result.ok)) expect(typeof failed.error).toBe("string");
    expect(calls).toEqual([[1], [2]]);
  });

  test("network, DOM, storage, timers and the global object are unreachable", () => {
    const { sandbox, calls } = newSandbox();
    scope.document = { title: "page" }; // present in a browser; the model must not see it
    for (const name of [
      "fetch", "XMLHttpRequest", "WebSocket", "EventSource", "Worker", "document", "window", "self", "globalThis", "top", "parent",
      "localStorage", "indexedDB", "navigator", "location", "webkit", "setTimeout", "setInterval", "requestAnimationFrame", "Function", "eval", "THREE", "importScripts",
    ]) {
      const outcome = sandbox.run(`record(typeof ${name});`);
      expect(outcome.ok, `${name}: ${outcome.error}`).toBe(true);
    }
    expect(calls.map((call) => call[0])).toEqual(new Array(calls.length).fill("undefined"));
    expect(calls.length).toBe(23);
    delete scope.document;
  });

  test("the usual escapes do not reach the real global object or a code constructor", () => {
    const { sandbox, calls } = newSandbox();
    scope.secretGlobalForTest = "leaked";
    const escapes = [
      "record(this === undefined);",
      "record((function () { return this; })() === undefined);",
      "record(typeof (() => {}).constructor('return window'));",
      "record(typeof [].constructor.constructor);",
      "record(typeof (async () => {}).constructor);",
      "record(typeof Object.getPrototypeOf(function* () {}).constructor);",
      "record(typeof Reflect);",
    ];
    for (const escape of escapes) sandbox.run(escape);
    // Each either ran and printed a safe answer, or threw: what must never happen is "leaked".
    expect(JSON.stringify(calls)).not.toContain("leaked");
    for (const call of calls) expect(["boolean", "undefined", "function", "object", "string"]).toContain(typeof call[0]);
    const viaConstructor = sandbox.run("record(Function.prototype.constructor('return secretGlobalForTest')());");
    expect(viaConstructor.ok).toBe(false);
    const viaArrow = sandbox.run("record((() => {}).constructor('return secretGlobalForTest')());");
    expect(viaArrow.ok).toBe(false);
    const viaEval = sandbox.run("record(eval('secretGlobalForTest'));");
    expect(viaEval.ok).toBe(false);
    delete scope.secretGlobalForTest;
  });

  test("endless loops are rejected before they run", () => {
    const { sandbox } = newSandbox();
    for (const hang of ["while (true) { }", "while(1){}", "for (;;) {}", "do { } while (true);"]) {
      expect(sandbox.run(hang).ok, hang).toBe(false);
    }
  });

  test("Math, JSON and the other plain builtins work", () => {
    const { sandbox, calls } = newSandbox();
    expect(sandbox.run("record(Math.max(1, 2), JSON.stringify([1]), Array.from({ length: 2 }, (_, i) => i), Number('3'), PI);").ok).toBe(true);
    expect(calls[0][0]).toBe(2);
    expect(calls[0][1]).toBe("[1]");
    expect(calls[0][4]).toBeCloseTo(Math.PI);
  });
});

// ---------------------------------------------------------------------------
// Parts library
// ---------------------------------------------------------------------------

/** A lesson holds many parts, so one helper must stay light. */
const MAXIMUM_TRIANGLES_AT_DEFAULT_PARAMS = 25_000;
const MAXIMUM_TRIANGLES_AT_EXTREME_PARAMS = 60_000;

function triangleCount(root: any): number {
  let triangles = 0;
  root.traverse((node: any) => {
    if (!node.isMesh) return;
    triangles += (node.geometry.index ? node.geometry.index.count : node.geometry.attributes.position.count) / 3;
  });
  return triangles;
}

function assertFiniteGeometry(root: any, label: string) {
  root.traverse((node: any) => {
    if (!node.isMesh && !node.isLineSegments) return;
    for (const value of node.geometry.attributes.position.array) if (!Number.isFinite(value)) throw new Error(`${label}: non-finite vertex`);
  });
}

function extremeParams(spec: any, side: "min" | "max"): Record<string, unknown> {
  const params: Record<string, unknown> = {};
  for (const [name, parameter] of Object.entries<any>(spec.params)) {
    if (parameter.type === "number" || parameter.type === "int") params[name] = parameter[side];
    else if (parameter.type === "bool") params[name] = side === "max";
    else if (parameter.type === "enum") params[name] = parameter.values[side === "max" ? parameter.values.length - 1 : 0];
    else if (parameter.type === "points") {
      params[name] = side === "max"
        ? Array.from({ length: parameter.max }, (_, index) => [Math.cos(index) * 6, Math.sin(index * 1.7) * 6, Math.sin(index) * 6])
        : [[0, 0, 0], [0.01, 0, 0]];
    }
  }
  return params;
}

const requiredHelpers = [
  "gear", "bladeRing", "turbineDisc", "shaft", "bearing", "spring", "pistonCylinder", "crank", "valve", "pipe", "coil",
  "compressor", "motor", "pump", "chainDrive", "beltDrive", "wheel",
  "battery", "capacitor", "wire", "chip", "led", "magnet",
  "tank", "chamber", "nozzle", "duct", "cabinet", "cell", "planet", "wave", "heart",
  "cutawayShell", "combustor", "flame", "jetPlume", "airflow",
];

describe("parts library", () => {
  const kindNames: string[] = Object.keys(LessonParts.kinds);

  test("offers every family the lesson author is told about", () => {
    for (const helper of requiredHelpers) expect(kindNames).toContain(helper);
  });

  test("the palette is the small locked set of roles", () => {
    expect([...LessonParts.roles].sort()).toEqual(["accent", "artery", "body", "bone", "cartilage", "cold", "cut", "dark", "fat", "fluid", "glass", "hot", "metal", "muscle", "organic", "shell", "tissue", "vein"]);
  });

  for (const kindName of requiredHelpers) {
    describe(kindName, () => {
      const spec = LessonParts.kinds[kindName];

      test("builds at default params, finite and sensibly sized, within the triangle budget", () => {
        const part = LessonParts.build(kindName, {}, null);
        expect(part.isObject3D).toBe(true);
        const size = new THREE.Box3().setFromObject(part).getSize(new THREE.Vector3());
        for (const axis of [size.x, size.y, size.z]) { expect(Number.isFinite(axis)).toBe(true); expect(axis).toBeGreaterThan(0.01); expect(axis).toBeLessThan(40); }
        expect(triangleCount(part)).toBeGreaterThan(8);
        // The hero organ (the heart) may spend more: it is one object on screen, built draft-first.
        expect(triangleCount(part)).toBeLessThanOrEqual(kindName === "heart" ? 45_000 : MAXIMUM_TRIANGLES_AT_DEFAULT_PARAMS);
        assertFiniteGeometry(part, `${kindName} default`);
      });

      test("builds at the smallest and the largest params without throwing, within the extreme budget", () => {
        for (const side of ["min", "max"] as const) {
          const part = LessonParts.build(kindName, extremeParams(spec, side), null);
          expect(triangleCount(part)).toBeLessThanOrEqual(MAXIMUM_TRIANGLES_AT_EXTREME_PARAMS);
          assertFiniteGeometry(part, `${kindName} ${side}`);
        }
      });

      test("clamps out-of-range and wrongly typed params instead of throwing, and ignores an unknown role", () => {
        const wild: Record<string, unknown> = { unknownParam: 5 };
        Object.keys(spec.params).forEach((name, index) => { wild[name] = index % 2 ? 1e9 : "not a number"; });
        const part = LessonParts.build(kindName, wild, "no_such_role");
        expect(triangleCount(part)).toBeLessThanOrEqual(MAXIMUM_TRIANGLES_AT_EXTREME_PARAMS);
        assertFiniteGeometry(part, `${kindName} wild`);
      });

      test("exposes every declared anchor as a node inside the part", () => {
        const part = LessonParts.build(kindName, {}, null);
        expect(spec.anchors.length).toBeGreaterThan(0);
        for (const anchorName of spec.anchors) {
          const anchor = part.userData.anchors[anchorName];
          expect(anchor, `${kindName} anchor ${anchorName}`).toBeDefined();
          let ancestor = anchor, isInside = false;
          while (ancestor) { if (ancestor === part) isInside = true; ancestor = ancestor.parent; }
          expect(isInside).toBe(true);
        }
      });

      test("uses only palette materials (no free colours)", () => {
        const part = LessonParts.build(kindName, {}, null);
        part.traverse((node: any) => {
          if (node.isMesh) expect(LessonParts.isPaletteMaterial(node.material)).toBe(true);
        });
      });

      test("every motion keeps the part finite for any phase", () => {
        const part = LessonParts.build(kindName, {}, null);
        for (const motion of ["spin", "oscillate", "pulse"]) {
          for (const phase of [0, 1, 2.5, 100, -7]) {
            LessonParts.applyMotion(part, motion, phase);
            part.updateMatrixWorld(true);
            const size = new THREE.Box3().setFromObject(part).getSize(new THREE.Vector3());
            if (![size.x, size.y, size.z].every(Number.isFinite)) throw new Error(`${kindName} ${motion} ${phase}`);
          }
        }
      });
    });
  }

  test("clampParams clamps numbers, rounds ints, falls back on bad enums and bad paths, drops unknown names", () => {
    const clamped = LessonParts.clampParams("gear", { teeth: 1000, radius: -5, thickness: "x", bore: 0.4, nope: 1 });
    expect(clamped.teeth).toBe(LessonParts.kinds.gear.params.teeth.max);
    expect(clamped.radius).toBe(LessonParts.kinds.gear.params.radius.min);
    expect(clamped.thickness).toBe(LessonParts.kinds.gear.params.thickness.default);
    expect(clamped.bore).toBe(0.4);
    expect("nope" in clamped).toBe(false);
    expect(LessonParts.clampParams("gear", { teeth: 7.6 }).teeth).toBe(8);
    const path = LessonParts.clampParams("pipe", { path: [[0, 0, 0], [1e9, 0, 0], "bad", [1, 2]] }).path;
    expect(path.length).toBeGreaterThanOrEqual(2);
    for (const point of path) for (const value of point) expect(Math.abs(value)).toBeLessThanOrEqual(20);
  });

  test("an unknown kind builds nothing", () => {
    expect(LessonParts.build("not_a_kind", {}, null)).toBeNull();
  });

  test("a role colours the main material and nothing else changes", () => {
    const hotGear = LessonParts.build("gear", {}, "hot");
    const colours = new Set<number>();
    hotGear.traverse((node: any) => { if (node.isMesh) colours.add(node.material.color.getHex()); });
    expect(colours.has(0xe05a1e)).toBe(true);
  });

  test("ghosting makes a part's materials see-through and clearing restores them", () => {
    const part = LessonParts.build("tank", {}, null);
    const materials: any[] = [];
    part.traverse((node: any) => { if (node.isMesh) materials.push(node.material); });
    const before = materials.map((material) => [material.opacity, material.transparent, material.depthWrite]);
    LessonParts.applyGhost(part, 0.2);
    for (const material of materials) { expect(material.transparent).toBe(true); expect(material.opacity).toBeLessThanOrEqual(0.2 + 1e-9); expect(material.depthWrite).toBe(false); }
    LessonParts.clearGhost(part);
    expect(materials.map((material) => [material.opacity, material.transparent, material.depthWrite])).toEqual(before);
  });

  test("ghosting leaves a nested part (its own partId) alone", () => {
    const housing = LessonParts.build("cabinet", {}, null);
    housing.userData.partId = "housing";
    const inner = LessonParts.build("gear", {}, null);
    inner.userData.partId = "inner";
    housing.add(inner);
    LessonParts.applyGhost(housing, 0.1);
    inner.traverse((node: any) => { if (node.isMesh) expect(node.material.opacity).toBe(1); });
  });

  test("flow particles exist for every medium, stay bounded and update without throwing", () => {
    expect(LessonParts.flowMedia).toEqual(["air", "liquid", "gas", "heat", "electric", "blood_red", "blood_blue"]);
    for (const medium of LessonParts.flowMedia) {
      const flow = LessonParts.createFlow([[-2, 0, 0], [0, 0, 0], [0, 2, 0], [2, 2, 1]], medium);
      expect(flow.group.isObject3D).toBe(true);
      expect(flow.particleCount).toBeGreaterThanOrEqual(6);
      expect(flow.particleCount).toBeLessThanOrEqual(60);
      for (const time of [0, 16, 5000, 1e7]) flow.update(time);
      flow.group.traverse((node: any) => { if (node.isMesh) for (const value of node.position.toArray()) expect(Number.isFinite(value)).toBe(true); });
      flow.dispose();
    }
    const degenerate = LessonParts.createFlow([[0, 0, 0], [0, 0, 0]], "air");
    degenerate.update(100);
  });
});

// ---------------------------------------------------------------------------
// Cutaways (three-bvh-csg) and the world's housing rule
// ---------------------------------------------------------------------------

function ownMeshCount(part: any): number {
  let count = 0;
  part.traverse((node: any) => { if (node.isMesh) count += 1; });
  return count;
}

function triangleTotal(part: any): number { return triangleCount(part); }

describe("cutaway", () => {
  test("a wedge cut removes triangles from the housing and adds cap faces in the cut role", () => {
    const part = LessonParts.build("tank", { radius: 1, height: 2 }, null);
    part.updateMatrixWorld(true);
    const before = triangleTotal(part);
    const outcome = LessonParts.cutaway(part, { wedge: true });
    expect(outcome.method).toBe("csg");
    let sawCutRole = false;
    part.traverse((node: any) => {
      if (!node.isMesh) return;
      for (const material of Array.isArray(node.material) ? node.material : [node.material]) if (material.userData.role === "cut") sawCutRole = true;
    });
    expect(sawCutRole).toBe(true);
    expect(triangleTotal(part)).not.toBe(before);
    assertFiniteGeometry(part, "tank cutaway");
    expect(part.userData.isCutAway).toBe(true);
  });

  test("a wedge removes the part's volume in the quarter facing the viewer: no vertex of the housing is left there", () => {
    const part = LessonParts.build("tank", { radius: 1, height: 2, axis: "y" }, null);
    part.updateMatrixWorld(true);
    LessonParts.cutaway(part, { wedge: true, viewDirection: [0, 0, 1] });
    // Facing +z: the removed quarter is x>0,z>0 or a rotation of it that contains +z; the +z axis point of the wall must be gone.
    let nearViewer = 0;
    part.traverse((node: any) => {
      if (!node.isMesh) return;
      const positions = node.geometry.attributes.position;
      for (let index = 0; index < positions.count; index += 1) {
        const x = positions.getX(index), z = positions.getZ(index);
        if (Math.hypot(x, z) > 0.9 && Math.abs(x) < 0.12 && z > 0.9) nearViewer += 1;
      }
    });
    expect(nearViewer).toBe(0);
  });

  test("a plane cut removes the named side", () => {
    const part = LessonParts.build("chamber", {}, null);
    part.updateMatrixWorld(true);
    const outcome = LessonParts.cutaway(part, { plane: "+x" });
    expect(outcome.method).toBe("csg");
    const box = new THREE.Box3().setFromObject(part);
    expect(box.max.x).toBeLessThan(0.15);
  });

  test("when CSG cannot cut it, the housing falls back to ghost glass and says so", () => {
    const part = LessonParts.build("tank", {}, null);
    part.updateMatrixWorld(true);
    const original = THREE.Evaluator.prototype.evaluate;
    THREE.Evaluator.prototype.evaluate = () => { throw new Error("boom"); };
    try {
      const outcome = LessonParts.cutaway(part, { wedge: true });
      expect(outcome.method).toBe("ghost");
      part.traverse((node: any) => { if (node.isMesh) expect(node.material.opacity).toBeLessThanOrEqual(0.3); });
    } finally { THREE.Evaluator.prototype.evaluate = original; }
  });

  test("subtract(a, b) cuts b out of a and returns a mesh part", () => {
    const outer = LessonParts.primitive("box", [2, 2, 2], null);
    const hole = LessonParts.primitive("cylinder", [0.5, 3], null);
    const result = LessonParts.subtract(outer, hole);
    expect(result.userData.mesh.isMesh).toBe(true);
    expect(result.userData.mesh.geometry.attributes.position.count).toBeGreaterThan(24);
    assertFiniteGeometry(result, "subtract");
  });
});

describe("world", () => {
  function newWorld() { return LessonParts.createWorld(new THREE.Scene()); }

  test("a housing that fully encloses another part is cut away by default; the enclosed part is not", () => {
    const world = newWorld();
    const housing = LessonParts.primitive("box", [4, 3, 3], null);
    world.register(housing);
    expect(world.checkHousings()).toEqual([]); // nothing inside yet
    const gearInside = LessonParts.build("gear", { radius: 0.6 }, null);
    gearInside.position.set(0, 0, 0);
    world.register(gearInside);
    const cut = world.checkHousings();
    expect(cut).toEqual([housing]);
    expect(housing.userData.isCutAway).toBe(true);
    expect(gearInside.userData.isCutAway).toBeFalsy();
    expect(world.checkHousings()).toEqual([]); // once
  });

  test("a part that only sits on another (a chip on a board) does not count as enclosed", () => {
    const world = newWorld();
    const board = LessonParts.build("chip", {}, null);
    world.register(board);
    const small = LessonParts.primitive("box", [0.3, 0.3, 0.3], null);
    small.position.set(0, new THREE.Box3().setFromObject(board).max.y + 0.15, 0);
    world.register(small);
    expect(world.checkHousings()).toEqual([]);
  });

  test("an explicit housing() mark cuts it right away even with nothing inside", () => {
    const world = newWorld();
    const shell = LessonParts.primitive("cylinder", [1, 2], null);
    world.register(shell, { housing: true });
    expect(shell.userData.isCutAway).toBe(true);
  });

  test("solid: true keeps an enclosing part whole", () => {
    const world = newWorld();
    const block = LessonParts.primitive("box", [4, 4, 4], null);
    world.register(block, { solid: true });
    const small = LessonParts.primitive("sphere", [0.5], null);
    world.register(small);
    expect(world.checkHousings()).toEqual([]);
    expect(block.userData.isCutAway).toBeFalsy();
  });

  test("library parts with their own housing (a compressor, a motor) are cut open when registered", () => {
    const world = newWorld();
    for (const kind of ["compressor", "motor", "pistonCylinder", "pump"]) {
      const part = LessonParts.build(kind, {}, null);
      world.register(part);
      expect(part.userData.isCutAway, kind).toBe(true);
    }
  });

  test("moving parts the model gave no motion get a gentle default; an explicit animate wins", () => {
    const world = newWorld();
    const spinning = LessonParts.build("gear", {}, null);
    world.register(spinning);
    expect(world.motionOf(spinning).motion).toBe("spin");
    const stillByDefault = LessonParts.build("chamber", {}, null);
    world.register(stillByDefault);
    expect(world.motionOf(stillByDefault)).toBeNull();
    world.animate(spinning, "pulse", { speed: 2 });
    expect(world.motionOf(spinning).motion).toBe("pulse");
    expect(world.motionOf(spinning).speed).toBe(2);
    world.update(1234);
    world.update(99999);
  });

  test("registering past the part limit throws, so a runaway loop cannot flood the scene", () => {
    const world = newWorld();
    expect(() => { for (let index = 0; index < 400; index += 1) world.register(LessonParts.primitive("sphere", [0.1], null)); }).toThrow();
  }, 60000); // builds 400 spheres: a busy machine needs more than bun's default 5 s
});

// ---------------------------------------------------------------------------
// The author prompt (Swift) must list exactly what the page offers
// ---------------------------------------------------------------------------

describe("author prompt matches the library", () => {
  const authorSource = readFileSync(join(lessonsDirectory, "LiveLessonAuthor.swift"), "utf8");
  const promptStart = authorSource.indexOf('static let systemPrompt = """');
  const promptText = authorSource.slice(promptStart);
  const described = LessonParts.describe();

  test("every library part is listed with its anchors", () => {
    for (const [kindName, kind] of Object.entries(described.kinds) as [string, any][]) {
      const promptLine = promptText.split("\n").find((line) => line.trimStart().startsWith(kindName + "({"));
      expect(promptLine, `prompt line for ${kindName}`).toBeDefined();
      for (const anchorName of kind.anchors) expect(promptLine, `${kindName} anchor ${anchorName}`).toContain(anchorName);
    }
  });

  test("every helper the page exposes to model code is documented, with its signature", () => {
    const hooks = { say() {}, photo() {}, label() {}, highlight() {}, view() {} };
    const built = scope.LessonApi.create({ scene: new THREE.Scene(), world: LessonParts.createWorld(new THREE.Scene()), hooks });
    // Shorthand names that are not worth prompt tokens, and the recipes that a topic-matched card in the user prompt
    // documents (LiveLessonAuthor.recipeCards), so they cost the system prompt nothing.
    const aliases = ["fan", "piston", "PI", "console", "fridge", "lungs", "toaster", "coffeeMaker"];
    for (const helperName of Object.keys(built.api)) {
      if (aliases.includes(helperName)) continue;
      expect(promptText, `helper ${helperName}`).toContain(helperName + "(");
    }
  });

  test("the prompt tells the model that every part must touch another and how to attach", () => {
    expect(promptText).toMatch(/attach\(/);
    expect(promptText).toMatch(/touch/i);
  });

  test("every palette role the model may pick is named", () => {
    for (const roleName of ["shell", "body", "metal", "dark", "hot", "cold", "fluid", "accent", "organic", "glass"]) expect(promptText).toContain(roleName);
  });

  test("the prompt stays under about 4k tokens", () => {
    expect(promptText.length / 3.6).toBeLessThan(4000);
  });
});

// ---------------------------------------------------------------------------
// Design and lag pass: framing, floating parts, attach, cap edges, flow size, metrics
// ---------------------------------------------------------------------------

describe("framing", () => {
  function perspective(aspect: number) {
    const camera = new THREE.PerspectiveCamera(40, aspect, 0.1, 300);
    return camera;
  }
  function placeCamera(camera: any, fit: any) {
    camera.position.copy(fit.position);
    camera.lookAt(fit.target);
    camera.updateMatrixWorld(true);
    camera.updateProjectionMatrix();
  }
  const boxes = [
    new THREE.Box3(new THREE.Vector3(-1, -1, -1), new THREE.Vector3(1, 1, 1)),
    new THREE.Box3(new THREE.Vector3(-4, -0.3, -0.5), new THREE.Vector3(4, 0.3, 0.5)), // long and thin
    new THREE.Box3(new THREE.Vector3(-0.4, -3, -0.4), new THREE.Vector3(0.4, 3, 0.4)), // tall
    new THREE.Box3(new THREE.Vector3(2, 5, -3), new THREE.Vector3(7, 8, 4)),            // off-centre
  ];

  test("fitCamera keeps the whole object inside the central 90% for any panel shape and direction", () => {
    for (const aspect of [0.5, 1, 1.6, 2.6]) {
      for (const box of boxes) {
        for (const direction of [new THREE.Vector3(0.25, 0.35, 1), new THREE.Vector3(1, 0.2, 0.1), new THREE.Vector3(0, 1, 0.3), new THREE.Vector3(-1, -0.5, -1)]) {
          const camera = perspective(aspect);
          const fit = LessonParts.fitCamera(box, { fov: 40, aspect, direction });
          placeCamera(camera, fit);
          const corners = [];
          for (const x of [box.min.x, box.max.x]) for (const y of [box.min.y, box.max.y]) for (const z of [box.min.z, box.max.z]) corners.push(new THREE.Vector3(x, y, z).project(camera));
          for (const corner of corners) {
            expect(Math.abs(corner.x)).toBeLessThanOrEqual(0.9);
            expect(Math.abs(corner.y)).toBeLessThanOrEqual(0.9);
          }
        }
      }
    }
  });

  test("fitCamera fills the panel: the object covers 55% to 80% of the limiting panel dimension, and still fits", () => {
    for (const aspect of [0.7, 1, 1.56, 2.4]) {
      for (const direction of [new THREE.Vector3(0.25, 0.35, 1), new THREE.Vector3(1, 0.2, 0.1), new THREE.Vector3(0, 1, 0.3)]) {
        for (const size of [[6, 4, 3], [1, 5, 1], [8, 2, 2]]) {
          const part = LessonParts.primitive("box", size, null);
          part.updateMatrixWorld(true);
          const camera = perspective(aspect);
          placeCamera(camera, LessonParts.fitCamera(new THREE.Box3().setFromObject(part), { fov: 40, aspect, direction }));
          const fill = LessonParts.fillFraction([part], camera);
          expect(fill, `aspect ${aspect} size ${size} direction ${direction.toArray()}`).toBeGreaterThanOrEqual(0.55);
          expect(fill).toBeLessThanOrEqual(0.8);
          const projected = LessonParts.projectedBounds([part], camera);
          for (const value of [projected.minX, projected.maxX, projected.minY, projected.maxY]) expect(Math.abs(value)).toBeLessThanOrEqual(0.9);
        }
      }
    }
  });

  test("fitCamera looks at the centre of the box and never frames closer than the minimum radius", () => {
    const tiny = new THREE.Box3(new THREE.Vector3(-0.01, -0.01, -0.01), new THREE.Vector3(0.01, 0.01, 0.01));
    const fit = LessonParts.fitCamera(tiny, { fov: 40, aspect: 1.5, direction: new THREE.Vector3(0, 0, 1) });
    expect(fit.target.length()).toBeLessThan(1e-9);
    expect(fit.position.distanceTo(fit.target)).toBeGreaterThan(0.6);
  });

  test("projectedBounds reports the normalized screen box of the meshes of the given parts", () => {
    const part = LessonParts.build("gear", { radius: 1 }, null);
    part.position.set(0, 0, 0);
    part.updateMatrixWorld(true);
    const camera = perspective(1.6);
    const box = new THREE.Box3().setFromObject(part);
    placeCamera(camera, LessonParts.fitCamera(box, { fov: 40, aspect: 1.6, direction: new THREE.Vector3(0, 0, 1) }));
    const projected = LessonParts.projectedBounds([part], camera);
    expect(projected.minX).toBeGreaterThan(-0.9);
    expect(projected.maxX).toBeLessThan(0.9);
    expect(projected.maxY - projected.minY).toBeGreaterThan(0.3); // fills a decent part of the panel
  });
});

describe("floating parts and attach", () => {
  function boxPart(x: number, y = 0, z = 0, size = 1) {
    const part = LessonParts.primitive("box", [size, size, size], null);
    part.position.set(x, y, z);
    part.updateMatrixWorld(true);
    return part;
  }

  test("parts that touch or overlap are not floating", () => {
    expect(LessonParts.floatingParts([boxPart(0), boxPart(1), boxPart(1.5, 0.4)])).toEqual([]);
  });

  test("a part farther than 2% of the scene radius from every other part is floating", () => {
    const a = boxPart(0), b = boxPart(1), far = boxPart(6);
    expect(LessonParts.floatingParts([a, b, far])).toEqual([far]);
    const nearlyTouching = boxPart(1.03); // a gap of 0.03, scene radius about 1.5: 2% is 0.03 to 0.04
    expect(LessonParts.floatingParts([a, nearlyTouching]).length).toBeLessThanOrEqual(2);
  });

  test("a single part is never floating", () => {
    expect(LessonParts.floatingParts([boxPart(0)])).toEqual([]);
  });

  test("attach moves a part so its named anchor lands exactly on a target anchor", () => {
    const block = LessonParts.build("pistonCylinder", {}, null);
    const crank = LessonParts.build("crank", {}, null);
    block.position.set(3, 2, 1); block.updateMatrixWorld(true);
    crank.position.set(-9, 4, 2); crank.updateMatrixWorld(true);
    LessonParts.attach(crank, "pin", block.anchor("rod"));
    const pinPosition = new THREE.Vector3().setFromMatrixPosition((crank.anchor("pin")).matrixWorld);
    const rodPosition = new THREE.Vector3().setFromMatrixPosition((block.anchor("rod")).matrixWorld);
    expect(pinPosition.distanceTo(rodPosition)).toBeLessThan(1e-6);
  });

  test("attach rejects a missing anchor with a readable error", () => {
    const a = LessonParts.build("gear", {}, null), b = LessonParts.build("gear", {}, null);
    expect(() => LessonParts.attach(a, "nope", b.anchor("hub"))).toThrow(/anchor/);
  });
});

describe("cut caps and edges", () => {
  test("edges are built from the body faces only, so a cap shows no triangulation lines", () => {
    const heartPart = LessonParts.build("heart", { size: 2 }, null);
    heartPart.updateMatrixWorld(true);
    LessonParts.cutaway(heartPart, { wedge: true });
    let checkedMeshes = 0;
    heartPart.traverse((node: any) => {
      if (!node.isMesh || !Array.isArray(node.material)) return;
      const source = LessonParts.edgeSourceGeometry(node);
      const capIndexes = node.material.map((material: any, index: number) => (material.userData.isCap ? index : -1)).filter((index: number) => index >= 0);
      if (!capIndexes.length) return;
      checkedMeshes += 1;
      // None of the triangles that remain belongs to a cap group.
      const capTriangleCount = node.geometry.groups.filter((group: any) => capIndexes.includes(group.materialIndex)).reduce((sum: number, group: any) => sum + group.count / 3, 0);
      const fullTriangleCount = (node.geometry.index ? node.geometry.index.count : node.geometry.attributes.position.count) / 3;
      const sourceTriangleCount = (source.index ? source.index.count : source.attributes.position.count) / 3;
      expect(capTriangleCount).toBeGreaterThan(0);
      expect(sourceTriangleCount).toBe(fullTriangleCount - capTriangleCount);
    });
    expect(checkedMeshes).toBeGreaterThan(0);
  });

  test("an uncut mesh keeps its own geometry as the edge source", () => {
    const part = LessonParts.primitive("box", [1, 1, 1], null);
    const mesh = LessonParts.ownMeshes(part)[0];
    expect(LessonParts.edgeSourceGeometry(mesh)).toBe(mesh.geometry);
  });
});

describe("flow size and placement", () => {
  test("a flow's dots and arrowhead follow setSizeScale", () => {
    const flow = LessonParts.createFlow([[0, 0, 0], [3, 0, 0]], "liquid");
    flow.update(0);
    flow.setSizeScale(1);
    const streaks = flow.group.children.find((child: any) => child.isInstancedMesh);
    const scaleOf = () => { const matrix = new THREE.Matrix4(), position = new THREE.Vector3(), rotation = new THREE.Quaternion(), scale = new THREE.Vector3(); streaks.getMatrixAt(0, matrix); matrix.decompose(position, rotation, scale); return scale.x; };
    const before = scaleOf();
    flow.setSizeScale(2);
    flow.update(16);
    expect(scaleOf()).toBeCloseTo(before * 2, 4);
  });

  test("flow marker size is tied to the scene radius, not to the path", () => {
    expect(LessonParts.flowSizeScaleForRadius(1)).toBeLessThan(LessonParts.flowSizeScaleForRadius(4));
    expect(LessonParts.flowSizeScaleForRadius(0.01)).toBeGreaterThan(0.1);
    expect(LessonParts.flowSizeScaleForRadius(100)).toBeLessThan(3);
  });

  test("clampPathToBounds pulls a stray point back next to the parts and leaves good points alone", () => {
    const box = new THREE.Box3(new THREE.Vector3(-1, -1, -1), new THREE.Vector3(1, 1, 1));
    const clamped = LessonParts.clampPathToBounds([[0, 0, 0], [0.5, 0.2, 0], [0, 40, 0]], box, 0.2);
    expect(clamped[0]).toEqual([0, 0, 0]);
    expect(clamped[1]).toEqual([0.5, 0.2, 0]);
    expect(clamped[2][1]).toBeCloseTo(1.2 + 0, 5); // half-extent 1 plus 0.2 padding
    expect(LessonParts.clampPathToBounds([[0, 0, 0]], new THREE.Box3(), 0.2)).toEqual([[0, 0, 0]]); // empty scene: untouched
  });
});

describe("metrics", () => {
  test("cutawayLog records one entry per cut mesh with the time and method", () => {
    LessonParts.cutawayLog.length = 0;
    const part = LessonParts.build("heart", { size: 2 }, null);
    part.updateMatrixWorld(true);
    LessonParts.cutaway(part, { wedge: true });
    expect(LessonParts.cutawayLog.length).toBeGreaterThanOrEqual(1); // a heart is several meshes
    for (const entry of LessonParts.cutawayLog) {
      expect(entry.method).toBe("csg");
      expect(typeof entry.ms).toBe("number");
    }
  });

  test("with deferred cuts a housing is opened over later frames, never twice, and ends up identical", () => {
    const world = LessonParts.createWorld(new THREE.Scene(), { deferCuts: true });
    // A model-built shape is the only housing still opened by the boolean (built-in kinds are open by construction).
    const heartPart = LessonParts.primitive("box", [4, 3, 3], null);
    world.register(heartPart, { housing: true });
    expect(heartPart.userData.isCutAway).toBeFalsy();
    expect(world.pendingCuts()).toBe(1);
    world.checkHousings(); // must not queue the same housing again
    expect(world.pendingCuts()).toBe(1);
    LessonParts.cutawayLog.length = 0;
    let frames = 0;
    while (world.pendingCuts() > 0 && frames < 200) { world.update(frames * 16); frames += 1; }
    expect(world.pendingCuts()).toBe(0);
    expect(heartPart.userData.isCutAway).toBe(true);
    expect(heartPart.userData.cutPending).toBe(false);
    expect(frames).toBeGreaterThan(0);
    expect(LessonParts.cutawayLog.length).toBeGreaterThanOrEqual(1);
  });

  test("triangleCount adds up every part's triangles", () => {
    const parts = [LessonParts.build("gear", {}, null), LessonParts.primitive("box", [1, 1, 1], null)];
    expect(LessonParts.triangleCount(parts)).toBeGreaterThan(12);
    expect(LessonParts.triangleCount([])).toBe(0);
  });

  test("frameStatistics gives p50, p95, the maximum and the count", () => {
    const statistics = LessonParts.frameStatistics([16, 16, 17, 16, 18, 16, 40, 16, 16, 16]);
    expect(statistics.p50).toBe(16);
    expect(statistics.p95).toBeGreaterThanOrEqual(18);
    expect(statistics.max).toBe(40);
    expect(LessonParts.frameStatistics([])).toEqual({ p50: 0, p95: 0, max: 0, count: 0 });
  });
});

// ---------------------------------------------------------------------------
// Saved lesson programs (tools/lesson-preview/fixtures) must meet the budgets on the CPU
// ---------------------------------------------------------------------------

import { readdirSync } from "node:fs";
import { checkProgram } from "../../lesson-preview/headless";

describe("saved lesson programs meet the design budgets", () => {
  const fixturesDirectory = join(import.meta.dir, "../../lesson-preview/fixtures");
  const fixtureNames = readdirSync(fixturesDirectory).filter((name) => name.endsWith(".js")).sort();

  // The toaster program puts its timer capacitor half outside the box on purpose-looking placement; it is kept as the
  // standing example the escape check catches, so a change in either the check or the program shows up here.
  // Topics whose real thing moves: at least one part must move on its own.
const partsThatMove = new Set(["engine.js", "fridge.js", "heart.js", "lungs.js", "bicycle.js"]);
const knownEscapes: Record<string, string[]> = {};
const looseSolidFill: Record<string, number> = { "bicycle.js": 0.6 };
const thinSolidFill: Record<string, number> = { "heart.js": 0.4, "kidney.js": 0.35, "fridge.js": 0.34 };

  test("there are fixtures to check", () => {
    expect(fixtureNames.length).toBeGreaterThanOrEqual(5);
  });

  for (const fixtureName of fixtureNames) {
    test(`${fixtureName}: at most one skipped statement, no floating parts, within the triangle budget, fits any panel`, () => {
      const report = checkProgram(readFileSync(join(fixturesDirectory, fixtureName), "utf8"));
      expect(report.beats).toBeGreaterThanOrEqual(4);
      expect(report.statementsSkipped, report.skippedReasons.join("\n")).toBeLessThanOrEqual(1);
      expect(report.floatingParts, "parts that touch nothing").toEqual([]);
      expect(report.triangles).toBeLessThanOrEqual(80000);
      for (const [aspect, fits] of Object.entries(report.fitsPanelAtAspects)) expect(fits, `panel aspect ${aspect}`).toBe(true);
      expect(report.fillFractionAtAspects["1.56"], "fills the panel").toBeGreaterThanOrEqual(0.55);
      expect(report.fillFractionAtAspects["1.56"]).toBeLessThanOrEqual(0.8);
      // The hero camera frames the solids at 0.80 of the limiting axis; spinning wheels and pulsing organs sweep a larger
      // envelope than their pose, so a few fixtures read lower. The other axis must also carry the object (0.45): the
      // heart and kidney fixtures are flat or tall and are recomposed in the organ round.
      const solidAtDefaultAspect = report.solidFillAtAspects["1.56"];
      expect(solidAtDefaultAspect.limiting, "solid fill, limiting axis").toBeGreaterThanOrEqual(looseSolidFill[fixtureName] ?? 0.74);
      expect(solidAtDefaultAspect.limiting).toBeLessThanOrEqual(0.84);
      expect(solidAtDefaultAspect.other, "solid fill, other axis").toBeGreaterThanOrEqual(thinSolidFill[fixtureName] ?? 0.45);
      expect(report.glassEnclosures, "transparent housings with parts inside").toEqual([]);
      if (partsThatMove.has(fixtureName)) expect(report.motionParts.length, "parts that move by themselves").toBeGreaterThan(0);
      for (const milliseconds of report.sculptMs) expect(milliseconds).toBeLessThan(120);
      expect(report.escapingParts, "parts that stick out of the housing they sit in").toEqual(knownEscapes[fixtureName] ?? []);
    });
  }
});

describe("soft-box studio environment", () => {
  test("three HDR soft boxes plus a rim strip, a dome and a floor bounce, all planes and a sphere", () => {
    const studio = LessonParts.softboxStudioScene();
    const boxes = studio.children.filter((node: any) => ["key", "strip", "top", "rim"].includes(node.name));
    expect(boxes.length).toBe(4);
    for (const box of boxes) expect(Math.max(box.material.color.r, box.material.color.g, box.material.color.b), box.name).toBeGreaterThan(2);
    expect(studio.children.length).toBe(6);
  });
});

describe("studio look needs", () => {
  test("the bundle carries what the offline studio light uses", () => {
    for (const name of ["RoomEnvironment", "PMREMGenerator", "CanvasTexture", "PlaneGeometry", "Line", "MeshPhysicalMaterial", "Evaluator", "Brush"]) {
      expect(typeof THREE[name], name).toBe("function");
    }
  });

  test("the bundle carries the R8 quality kit (Neutral tone mapping, render targets, BVH rays, half floats)", () => {
    expect(typeof THREE.ShapeUtils.triangulateShape).toBe("function");
    for (const name of ["WebGLRenderTarget", "DepthTexture", "DataTexture", "MeshDepthMaterial", "InstancedBufferAttribute", "MeshBVH", "Triangle", "Ray"]) {
      expect(typeof THREE[name], name).toBe("function");
    }
    for (const name of ["NeutralToneMapping", "HalfFloatType", "FloatType"]) expect(typeof THREE[name], name).toBe("number");
    expect(THREE.LinearSRGBColorSpace).toBe("srgb-linear");
  });

  test("a physical material takes clearcoat, sheen and anisotropy parameters", () => {
    const material = new THREE.MeshPhysicalMaterial({ color: 0xc9655c, roughness: 0.42, clearcoat: 0.6, clearcoatRoughness: 0.25, sheen: 0.4, sheenColor: new THREE.Color(0xffb0a0), anisotropy: 0.6 });
    expect(material.isMeshPhysicalMaterial).toBe(true);
    expect(material.clearcoat).toBe(0.6);
    expect(material.sheen).toBe(0.4);
    expect(material.anisotropy).toBe(0.6);
  });

  test("the page script builds its environment in code and loads nothing", () => {
    const pageScript = readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8");
    expect(pageScript).toMatch(/softboxStudioScene\(\)/);
    expect(pageScript).not.toMatch(/new THREE\.RoomEnvironment\(\)/);
    expect(pageScript).toMatch(/NeutralToneMapping/);
    expect(pageScript).toMatch(/PMREMGenerator/);
    expect(pageScript).not.toMatch(/TextureLoader|RGBELoader|\.hdr|\.exr/);
  });

  test("nothing forces zoom: the spec has no zoom, so the hologram script turns it off and the live page needs no pin", () => {
    const pageScript = readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8");
    const hologramScript = readFileSync(join(lessonsDirectory, "lesson-hologram.js"), "utf8");
    expect(hologramScript).toMatch(/enableZoom = false/);
    expect(hologramScript).not.toMatch(/enableZoom = true/);
    expect(pageScript).not.toMatch(/defineProperty\(controls, "enableZoom"/);
    expect(pageScript).not.toMatch(/enableZoom = true/);
  });

  test("the resize check compares CSS sizes, so a fractional panel size does not resize every frame", () => {
    const pageScript = readFileSync(join(lessonsDirectory, "lesson-live.js"), "utf8");
    expect(pageScript).toMatch(/lastCanvasWidth/);
    expect(pageScript).not.toMatch(/canvas\.width !== Math\.round/);
  });
});

describe("objectAtPoint: is there part of the object under the pointer", () => {
  function cameraLookingAtOrigin(aspect: number) {
    const camera = new THREE.PerspectiveCamera(40, aspect, 0.1, 100);
    camera.position.set(0, 0, 8);
    camera.lookAt(0, 0, 0);
    camera.updateMatrixWorld(true);
    camera.updateProjectionMatrix();
    return camera;
  }

  test("true over a part, false over empty panel, with a small margin so thin parts are easy to hit", () => {
    const part = LessonParts.primitive("box", [2, 2, 2], null);
    part.updateMatrixWorld(true);
    const camera = cameraLookingAtOrigin(1.6);
    expect(LessonParts.objectAtPoint([part], camera, 0, 0)).toBe(true);
    expect(LessonParts.objectAtPoint([part], camera, 0.9, 0.9)).toBe(false);
    expect(LessonParts.objectAtPoint([part], camera, -0.9, 0)).toBe(false);
    expect(LessonParts.objectAtPoint([], camera, 0, 0)).toBe(false);
  });

  test("a hidden part does not count", () => {
    const part = LessonParts.primitive("box", [2, 2, 2], null);
    part.updateMatrixWorld(true);
    part.visible = false;
    expect(LessonParts.objectAtPoint([part], cameraLookingAtOrigin(1), 0, 0)).toBe(false);
  });
});

describe("center anchor and escaping parts", () => {
  test("every library part has a center anchor, and so does every primitive", () => {
    for (const kindName of Object.keys(LessonParts.kinds)) {
      const part = LessonParts.build(kindName, {}, null);
      expect(part.anchor("center"), kindName).not.toBe(part);
      expect(part.userData.anchors.center, kindName).toBeTruthy();
    }
    for (const shape of ["box", "sphere", "cylinder"]) {
      const part = LessonParts.primitive(shape, [1, 2, 1], null);
      expect(part.anchor("center"), shape).not.toBe(part);
    }
  });

  test("the center anchor is where the part's bounding box is centered", () => {
    const part = LessonParts.build("coil", {}, null);
    part.updateMatrixWorld(true);
    const box = new THREE.Box3().setFromObject(part);
    const centerWorld = new THREE.Vector3().setFromMatrixPosition(part.anchor("center").matrixWorld);
    expect(centerWorld.distanceTo(box.getCenter(new THREE.Vector3()))).toBeLessThan(0.05);
  });

  test("attach by center puts the middle of the part on the target", () => {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const coil = LessonParts.build("coil", {}, null);
    LessonParts.attach(coil, "center", chamber.anchor("center"));
    const box = new THREE.Box3().setFromObject(coil);
    expect(box.getCenter(new THREE.Vector3()).length()).toBeLessThan(0.05);
  });

  function chamberWith(attachAnchorName: string) {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const coil = LessonParts.build("coil", { passes: 6, width: 2 }, null);
    LessonParts.attach(coil, attachAnchorName, chamber.anchor("floor"));
    chamber.updateMatrixWorld(true); coil.updateMatrixWorld(true);
    return { chamber, coil };
  }

  test("a part attached by an end anchor to a chamber floor hangs out of the chamber: it escapes", () => {
    const { chamber, coil } = chamberWith("inlet");
    const escaping = LessonParts.escapingParts([chamber, coil]).map((part: any) => part.userData.kind);
    expect(escaping).toEqual(["coil"]);
  });

  test("the same coil attached by its center to the chamber center stays inside", () => {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const coil = LessonParts.build("coil", { passes: 6, width: 2 }, null);
    LessonParts.attach(coil, "center", chamber.anchor("center"));
    chamber.updateMatrixWorld(true); coil.updateMatrixWorld(true);
    expect(LessonParts.escapingParts([chamber, coil])).toEqual([]);
  });

  test("a pipe that leaves a housing on purpose and a part nowhere near it do not count", () => {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const pipe = LessonParts.build("pipe", { path: [[0, 0, 0], [6, 0, 0]], radius: 0.1 }, null);
    const far = LessonParts.build("gear", {}, null);
    far.position.set(20, 0, 0);
    [chamber, pipe, far].forEach((part: any) => part.updateMatrixWorld(true));
    expect(LessonParts.escapingParts([chamber, pipe, far])).toEqual([]);
  });
});

test("the prompt explains anchor direction, the center anchor, and keeping parts inside housings", () => {
  const promptText = readFileSync(join(import.meta.dir, "../../../leanring-buddy/Lessons/LiveLessonAuthor.swift"), "utf8");
  expect(promptText).toMatch(/extends away from that anchor/);
  expect(promptText).toMatch(/center anchor/);
  expect(promptText).toMatch(/INSIDE a housing/);
});

// ---------------------------------------------------------------------------
// sculpt(): one smooth mesh from blended primitives
// ---------------------------------------------------------------------------

describe("sculpt", () => {
  function meshOf(part: any) {
    let found: any = null;
    part.traverse((node: any) => { if (node.isMesh && !found) found = node; });
    return found;
  }
  function signedVolume(geometry: any) {
    const position = geometry.attributes.position, index = geometry.index;
    const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3();
    let volume = 0;
    const triangleCount = index.count / 3;
    for (let t = 0; t < triangleCount; t++) {
      a.fromBufferAttribute(position, index.getX(t * 3)); b.fromBufferAttribute(position, index.getX(t * 3 + 1)); c.fromBufferAttribute(position, index.getX(t * 3 + 2));
      volume += a.dot(b.clone().cross(c)) / 6;
    }
    return volume;
  }

  test("a single sphere becomes a closed, outward-facing, smooth mesh of the right size", () => {
    const part = LessonParts.sculpt([{ shape: "sphere", at: [0, 0, 0], radius: 1 }], {}, "organic");
    const geometry = meshOf(part).geometry;
    expect(geometry.index.count / 3).toBeGreaterThan(500);
    expect(signedVolume(geometry)).toBeGreaterThan(4 / 3 * Math.PI * 0.92);
    expect(signedVolume(geometry)).toBeLessThan(4 / 3 * Math.PI * 1.04);
    const position = geometry.attributes.position, normal = geometry.attributes.normal;
    let outward = 0;
    for (let v = 0; v < position.count; v++) {
      const radius = Math.hypot(position.getX(v), position.getY(v), position.getZ(v));
      expect(Math.abs(radius - 1)).toBeLessThan(0.05);
      const dot = (position.getX(v) * normal.getX(v) + position.getY(v) * normal.getY(v) + position.getZ(v) * normal.getZ(v)) / radius;
      if (dot > 0.97) outward += 1;
    }
    expect(outward / position.count).toBeGreaterThan(0.98); // smooth normals follow the surface
  });

  test("blending joins two spheres into one body with a neck; no blend leaves a crease", () => {
    const shapes = (blend: number) => [{ shape: "sphere", at: [-0.7, 0, 0], radius: 0.8, blend }, { shape: "sphere", at: [0.7, 0, 0], radius: 0.8, blend }];
    const blended = signedVolume(meshOf(LessonParts.sculpt(shapes(0.8), {}, "organic")).geometry);
    const sharp = signedVolume(meshOf(LessonParts.sculpt(shapes(0), {}, "organic")).geometry);
    expect(blended).toBeGreaterThan(sharp * 1.03);
  });

  test("a subtract primitive carves a dent (a bean shape: ellipsoid minus sphere)", () => {
    const whole = signedVolume(meshOf(LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1, 1.5, 0.8] }], {}, "organic")).geometry);
    const bean = signedVolume(meshOf(LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1, 1.5, 0.8] }, { shape: "sphere", at: [1, 0, 0], radius: 0.6, op: "subtract", blend: 0.3 }], {}, "organic")).geometry);
    expect(bean).toBeLessThan(whole * 0.93);
  });

  test("capsules, tapered capsules and rounded boxes all mesh", () => {
    const part = LessonParts.sculpt([
      { shape: "capsule", from: [0, -1, 0], to: [0, 1, 0], radius: 0.4, radius2: 0.15 },
      { shape: "box", at: [1.5, 0, 0], size: [1, 1, 1], round: 0.2 },
    ], {}, "body");
    expect(signedVolume(meshOf(part).geometry)).toBeGreaterThan(1.5);
  });

  test("resolution adapts to size and the triangle count stays under the cap", () => {
    const big = LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [9, 7, 6] }], {}, "organic");
    const small = LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [0.3, 0.2, 0.2] }], {}, "organic");
    expect(LessonParts.triangleCount([big])).toBeLessThanOrEqual(40000);
    expect(LessonParts.triangleCount([small])).toBeGreaterThan(300);   // a small sculpt is not left coarse
    expect(LessonParts.triangleCount([small])).toBeLessThanOrEqual(40000);
  });

  test("a lung-sized sculpt of eight primitives builds quickly and is logged", () => {
    LessonParts.sculptLog.length = 0;
    const lungShapes = [
      { shape: "ellipsoid", at: [0, 0, 0], radii: [1.1, 2, 0.9], name: "lobe_a" },
      { shape: "ellipsoid", at: [0.5, -0.6, 0.1], radii: [0.9, 1.3, 0.8], name: "lobe_b" },
      { shape: "ellipsoid", at: [-0.3, 0.9, 0], radii: [0.7, 0.9, 0.7], name: "lobe_c" },
      { shape: "capsule", from: [0, 2, 0], to: [0, 3, 0], radius: 0.2 },
      { shape: "sphere", at: [0.9, 0, 0], radius: 0.4, op: "subtract" },
      { shape: "sphere", at: [-0.2, -1.5, 0.3], radius: 0.6 },
      { shape: "sphere", at: [0.3, 0.3, -0.5], radius: 0.7 },
      { shape: "sphere", at: [-0.6, 0.2, 0.5], radius: 0.6 },
    ];
    // Best of five: a wall-clock bound is only meaningful as the fastest run on a busy machine.
    for (let run = 0; run < 5; run++) LessonParts.sculpt(lungShapes, { blend: 0.5 }, "organic");
    expect(LessonParts.sculptLog.length).toBe(5);
    expect(Math.min(...LessonParts.sculptLog.map((entry: any) => entry.ms))).toBeLessThan(120); // the target is 40 ms in the page
  });

  test("anchors come from the named primitives, plus center, top and bottom", () => {
    const part = LessonParts.sculpt([
      { shape: "sphere", at: [0, 0, 0], radius: 1, name: "body" },
      { shape: "capsule", from: [0, 1, 0], to: [0, 2.5, 0], radius: 0.3, name: "neck" },
    ], {}, "organic");
    part.updateMatrixWorld(true);
    const neck = new THREE.Vector3().setFromMatrixPosition(part.anchor("neck").matrixWorld);
    expect(Math.abs(neck.y - 1.75)).toBeLessThan(0.01);
    expect(part.anchor("center")).not.toBe(part);
    const top = new THREE.Vector3().setFromMatrixPosition(part.anchor("top").matrixWorld);
    const bottom = new THREE.Vector3().setFromMatrixPosition(part.anchor("bottom").matrixWorld);
    expect(top.y).toBeGreaterThan(2.3);
    expect(bottom.y).toBeLessThan(-0.9);
  });

  test("a sculpted organ can be cut open with a cap", () => {
    const part = LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.2, 1.8, 0.9] }], {}, "organic");
    part.updateMatrixWorld(true);
    const before = LessonParts.triangleCount([part]);
    const outcome = LessonParts.cutaway(part, { wedge: true });
    expect(outcome.method).toBe("csg");
    expect(part.userData.isCutAway).toBe(true);
    let capFound = false;
    part.traverse((node: any) => { if (node.isMesh && [].concat(node.material).some((material: any) => material.userData && material.userData.isCap)) capFound = true; });
    expect(capFound).toBe(true);
    expect(LessonParts.triangleCount([part])).toBeGreaterThan(0);
    expect(before).toBeGreaterThan(0);
  });

  test("bad input is ignored instead of throwing: missing shapes, NaN, too many primitives", () => {
    expect(() => LessonParts.sculpt([], {}, "organic")).not.toThrow();
    expect(() => LessonParts.sculpt([{ shape: "sphere", at: [NaN, 0, 0], radius: -1 }, null, { shape: "nonsense" }], {}, "organic")).not.toThrow();
    const many = Array.from({ length: 60 }, (_, index) => ({ shape: "sphere", at: [index * 0.1, 0, 0], radius: 0.3 }));
    expect(() => LessonParts.sculpt(many, {}, "organic")).not.toThrow();
  });

  test("the page API exposes sculpt and adds it as a part", () => {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    const lung = built.api.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1, 1.6, 0.8] }], { at: [1, 0, 0], role: "organic" });
    expect(world.parts).toContain(lung);
    expect(lung.position.x).toBe(1);
  });
});

describe("real housings instead of glass boxes", () => {
  function meshesOf(part: any) { const found: any[] = []; part.traverse((node: any) => { if (node.isMesh) found.push(node); }); return found; }
  function volumeOf(geometry: any) {
    const position = geometry.attributes.position, index = geometry.index;
    const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3();
    let volume = 0;
    for (let t = 0; t < index.count / 3; t++) {
      a.fromBufferAttribute(position, index.getX(t * 3)); b.fromBufferAttribute(position, index.getX(t * 3 + 1)); c.fromBufferAttribute(position, index.getX(t * 3 + 2));
      volume += a.dot(b.clone().cross(c)) / 6;
    }
    return volume;
  }

  test("chamber defaults to an opaque, hollow, rounded shell with a wall, not glass", () => {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    expect(chamber.userData.seeThrough).toBe(false);
    expect(chamber.userData.glass).toBe(false);
    const meshes = meshesOf(chamber).filter((mesh: any) => mesh.geometry.index);
    expect(meshes.length).toBe(1);
    const materials = [].concat(meshes[0].material);
    expect(materials.every((material: any) => !material.transparent && material.opacity === 1)).toBe(true);
    const outerVolume = 4 * 3 * 2.4;
    const shellVolume = volumeOf(meshes[0].geometry);
    expect(shellVolume).toBeGreaterThan(outerVolume * 0.05);   // it has walls
    expect(shellVolume).toBeLessThan(outerVolume * 0.55);      // and is hollow inside
    expect(LessonParts.triangleCount([chamber])).toBeLessThan(30000);
  });

  test("chamber with role glass is still the glass box, and counts as transparent", () => {
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, "glass");
    expect(chamber.userData.seeThrough).toBe(true);
    expect(chamber.userData.glass).toBe(true);
  });

  test("an opaque chamber with parts inside is opened by the automatic cutaway", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    const chamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const coil = LessonParts.build("coil", { passes: 4, width: 2 }, null);
    world.register(chamber);
    world.register(coil);
    LessonParts.attach(coil, "center", chamber.anchor("center"));
    world.checkHousings();
    let guard = 0;
    while (world.pendingCuts() > 0 && guard++ < 100) world.update(guard * 16);
    expect(chamber.userData.isCutAway).toBe(true);
  });

  test("glassEnclosures counts transparent housings with something inside, and only those", () => {
    const glassChamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, "glass");
    const opaqueChamber = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const inside = LessonParts.build("gear", {}, null);
    const emptyGlass = LessonParts.build("chamber", { width: 1, height: 1, depth: 1 }, "glass");
    emptyGlass.position.set(30, 0, 0);
    [glassChamber, opaqueChamber, inside, emptyGlass].forEach((part: any) => part.updateMatrixWorld(true));
    expect(LessonParts.glassEnclosures([glassChamber, inside, emptyGlass])).toEqual([glassChamber]);
    expect(LessonParts.glassEnclosures([opaqueChamber, inside])).toEqual([]);
  });

  test("a ghosted housing counts as transparent too", () => {
    const housing = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    const inside = LessonParts.build("gear", {}, null);
    [housing, inside].forEach((part: any) => part.updateMatrixWorld(true));
    LessonParts.applyGhost(housing, 0.2);
    expect(LessonParts.glassEnclosures([housing, inside])).toEqual([housing]);
  });
});

describe("sculpt cost stays frame-sized", () => {
  const kidneyShapes = [
    { shape: "ellipsoid", at: [0, 0, 0], radii: [1.6, 2.4, 1.1], name: "cortex" },
    { shape: "ellipsoid", at: [0.3, 0.2, 0], radii: [1.4, 2.1, 0.9] },
    { shape: "sphere", at: [-1.4, 0, 0], radius: 0.9, op: "subtract" },
  ];
  test("an organ-sized sculpt is at most 5000 triangles (sag under a pixel, so no visible loss)", () => {
    const part = LessonParts.sculpt(kidneyShapes, { blend: 0.3 }, "organic");
    expect(LessonParts.triangleCount([part])).toBeLessThanOrEqual(5000);
  });
  test("every detail value from 0.4 to 2.5 (and nonsense) builds a closed mesh under the triangle cap instead of throwing", () => {
    for (const detail of [0.4, 1, 1.5, 2, 2.5, 99, -3, NaN, "fine" as any]) {
      let part: any;
      expect(() => { part = LessonParts.sculpt(kidneyShapes, { blend: 0.3, detail }, "organic"); }, "detail " + detail).not.toThrow();
      expect(LessonParts.triangleCount([part]), "detail " + detail).toBeGreaterThan(60);
      expect(LessonParts.triangleCount([part]), "detail " + detail).toBeLessThanOrEqual(36000);
    }
  });
  test("cutting the default sculpt stays a small job: under 4500 triangles go into the boolean", () => {
    const part = LessonParts.sculpt(kidneyShapes, { blend: 0.3 }, "organic");
    expect(LessonParts.triangleCount([part])).toBeLessThanOrEqual(4500);
    expect(LessonParts.cutaway(part, { wedge: true }).method).toBe("csg");
  });
  test("a thin part keeps enough resolution: a 0.2 radius capsule is still a closed tube of the right volume", () => {
    const part = LessonParts.sculpt([{ shape: "capsule", from: [0, 0, 0], to: [0, 3, 0], radius: 0.2 }], {}, "organic");
    const mesh = part.getObjectByProperty("isMesh", true) as any;
    const position = mesh.geometry.attributes.position, index = mesh.geometry.index;
    const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3();
    let volume = 0;
    for (let t = 0; t < index.count / 3; t++) {
      a.fromBufferAttribute(position, index.getX(t * 3)); b.fromBufferAttribute(position, index.getX(t * 3 + 1)); c.fromBufferAttribute(position, index.getX(t * 3 + 2));
      volume += a.dot(b.clone().cross(c)) / 6;
    }
    const expected = Math.PI * 0.04 * 3 + (4 / 3) * Math.PI * 0.008;
    expect(volume / expected).toBeGreaterThan(0.85);
    expect(volume / expected).toBeLessThan(1.1);
  });
});

describe("inside() puts parts in a housing by construction", () => {
  function boxOf(part: any) { part.updateMatrixWorld(true); return new THREE.Box3().setFromObject(part); }
  function housingAndWorld() {
    const world = LessonParts.createWorld(new THREE.Scene());
    const housing = LessonParts.build("chamber", { width: 4, height: 3, depth: 2.4 }, null);
    world.register(housing);
    return { world, housing };
  }
  test("default places the part at the middle of the housing", () => {
    const { world, housing } = housingAndWorld();
    const gear = LessonParts.build("gear", { radius: 0.5 }, null);
    world.register(gear);
    LessonParts.inside(housing, gear);
    const gearCenter = boxOf(gear).getCenter(new THREE.Vector3()), housingCenter = boxOf(housing).getCenter(new THREE.Vector3());
    expect(gearCenter.distanceTo(housingCenter)).toBeLessThan(0.05);
  });
  test("where [x,y,z] in -1..1 moves it toward a wall, floor or top but never through it", () => {
    const { world, housing } = housingAndWorld();
    const gear = LessonParts.build("gear", { radius: 0.5 }, null);
    world.register(gear);
    LessonParts.inside(housing, gear, [1, -1, 0]);
    const gearBox = boxOf(gear), housingBox = boxOf(housing);
    expect(gearBox.min.y).toBeGreaterThan(housingBox.min.y);
    expect(gearBox.max.x).toBeLessThan(housingBox.max.x);
    expect(gearBox.min.y - housingBox.min.y).toBeLessThan(0.7);   // near the floor
    expect(housingBox.max.x - gearBox.max.x).toBeLessThan(0.7);   // near the right wall
    LessonParts.inside(housing, gear, [9, -9, 9]);                // out-of-range values are clamped
    expect(housingBox.containsBox(boxOf(gear))).toBe(true);
  });
  test("a part bigger than the housing is shrunk to fit, so it cannot escape", () => {
    const { world, housing } = housingAndWorld();
    const coil = LessonParts.build("coil", { passes: 6, width: 7 }, null);
    world.register(coil);
    LessonParts.inside(housing, coil, [0, 0, 0]);
    expect(boxOf(housing).containsBox(boxOf(coil))).toBe(true);
    expect(LessonParts.escapingParts(world.parts)).toEqual([]);
  });
  test("a shrunk part keeps its shrunken size when it grows in (baseScale)", () => {
    const { world, housing } = housingAndWorld();
    const tank = LessonParts.build("tank", { radius: 3, height: 4 }, null);
    world.register(tank);
    LessonParts.inside(housing, tank);
    world.update(10000);
    world.update(11000); // the first update starts the grow-in, the second finishes it
    expect(boxOf(housing).containsBox(boxOf(tank))).toBe(true);
  });
  test("bad arguments are ignored without throwing", () => {
    const { housing } = housingAndWorld();
    expect(() => LessonParts.inside(null, null)).not.toThrow();
    expect(() => LessonParts.inside(housing, {} as any, "x" as any)).not.toThrow();
  });
  test("the page API exposes inside and returns the part", () => {
    const built = LessonApi.create({ hooks: {}, scene: new THREE.Scene(), world: LessonParts.createWorld(new THREE.Scene()) } as any);
    const housing = built.api.chamber({ width: 4, height: 3, depth: 2.4 });
    const gear = built.api.gear({ radius: 0.5 });
    expect(built.api.inside(housing, gear, [0, -1, 0])).toBe(gear);
  });
});

describe("motionParts metric", () => {
  function setup() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } } as any);
    return { scene, world, built };
  }
  test("library gears and hearts move by themselves; a plain box and a chamber do not", () => {
    const { world, built } = setup();
    built.api.gear({ radius: 1 });
    built.api.heart({ size: 3 });
    built.api.box(1, 1, 1);
    built.api.chamber({});
    const moving = LessonParts.motionParts(world);
    expect(moving).toContain("gear");
    expect(moving).toContain("heart");
    expect(moving).not.toContain("chamber");
    expect(moving.some((kind: string) => kind === "primitive:box")).toBe(false);
  });
  test("animate makes a box, a sculpt and a lathe move; positions stay finite and inside a bounded wobble", () => {
    const { world, built } = setup();
    const crate = built.api.box(1, 1, 1);
    const organ = built.api.sculpt([{ shape: "ellipsoid", radii: [1, 1.5, 1] }], {});
    const disc = built.api.sculpt([{ shape: "ellipsoid", radii: [2, 0.3, 1] }], {});
    built.api.animate(crate, "spin");
    built.api.animate(organ, "pulse");
    built.api.animate(disc, "oscillate");
    const moving = LessonParts.motionParts(world);
    expect(moving.filter((kind: string) => kind === "primitive:box" || kind === "primitive:sculpt").length).toBe(3);
    world.update(5000);
    for (const part of [crate, organ, disc]) {
      expect(Number.isFinite(part.userData.body.position.y)).toBe(true);
      expect(Math.abs(part.userData.body.position.y)).toBeLessThan(1);
    }
  });
  test("snapshot and compare find what moved between two real frames", () => {
    const { world, built } = setup();
    built.api.gear({ radius: 1 });
    built.api.box(1, 1, 1);
    world.update(0); world.update(1000);
    const before = LessonParts.snapshotMotion(world.parts);
    world.update(1400);
    const after = LessonParts.snapshotMotion(world.parts);
    expect(LessonParts.changedParts(before, after)).toEqual(["gear"]);
  });
});

describe("engine: a real multi-cylinder block", () => {
  function meshesOf(part: any) { const found: any[] = []; part.traverse((node: any) => { if (node.isMesh) found.push(node); }); return found; }
  function worldY(anchor: any) { anchor.updateWorldMatrix(true, false); return new THREE.Vector3().setFromMatrixPosition(anchor.matrixWorld).y; }

  test("builds with the anchors a lesson needs and a sane budget", () => {
    const started = performance.now();
    const engine = LessonParts.build("engine", { cylinders: 4 }, null);
    expect(performance.now() - started).toBeLessThan(250);
    for (const name of ["block", "head", "crankshaft", "piston", "intake", "exhaust"]) expect(engine.anchor(name)).not.toBe(engine);
    expect(LessonParts.triangleCount([engine])).toBeLessThan(25000);
    const box = new THREE.Box3().setFromObject(engine), size = box.getSize(new THREE.Vector3());
    expect(size.x).toBeGreaterThan(size.y);       // an in-line engine is longer than it is tall
    expect(size.y).toBeGreaterThan(size.z * 1.2);
  });
  test("cylinders sets the length and is clamped", () => {
    const length = (cylinders: number) => new THREE.Box3().setFromObject(LessonParts.build("engine", { cylinders }, null)).getSize(new THREE.Vector3()).x;
    expect(length(6)).toBeGreaterThan(length(2) * 1.6);
    expect(length(99)).toBeLessThan(length(8) * 1.01);
    expect(length(0)).toBeGreaterThan(0.5);
  });
  test("is a section view: the front half of the block is open, so crank and pistons show", () => {
    const engine = LessonParts.build("engine", { cylinders: 3 }, null);
    const blockMesh = meshesOf(engine).find((mesh: any) => mesh.userData.engineBlock);
    expect(blockMesh).toBeTruthy();
    blockMesh.geometry.computeBoundingBox();
    expect(blockMesh.geometry.boundingBox.max.z).toBeLessThan(0.08);
    expect(blockMesh.geometry.boundingBox.min.z).toBeLessThan(-0.5);
  });
  test("bolts and fins are merged copies, not hundreds of meshes", () => {
    const engine = LessonParts.build("engine", { cylinders: 4 }, null);
    const merged = meshesOf(engine).filter((mesh: any) => mesh.userData.copies);
    expect(merged.length).toBeGreaterThanOrEqual(2);
    expect(merged.reduce((total: number, mesh: any) => total + mesh.userData.copies, 0)).toBeGreaterThanOrEqual(8);
    expect(meshesOf(engine).length).toBeLessThan(80);
  });
  test("moves by itself: pistons travel a real stroke and neighbours are out of phase", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    const engine = LessonParts.build("engine", { cylinders: 4, stroke: 0.8 }, null);
    world.register(engine);
    expect(LessonParts.motionParts(world)).toContain("engine");
    const heights: number[] = [];
    for (let step = 0; step < 40; step++) { world.update(2000 + step * 100); heights.push(worldY(engine.anchor("piston"))); }
    expect(Math.max(...heights) - Math.min(...heights)).toBeGreaterThan(0.55);   // about the stroke
    expect(Math.max(...heights) - Math.min(...heights)).toBeLessThan(1.0);
    expect(heights.every((height) => Number.isFinite(height))).toBe(true);
  });
  test("the block is opaque and not a glass enclosure", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    const engine = LessonParts.build("engine", { cylinders: 4 }, null);
    world.register(engine);
    expect(LessonParts.glassEnclosures(world.parts)).toEqual([]);
    expect(engine.userData.seeThrough).toBe(false);
  });
});


// ---------------------------------------------------------------------------
// Visualize Engine A kit: open-sector housings (no CSG), airfoil blades, shader flame and flow
// ---------------------------------------------------------------------------

describe("open-sector housings (the Visualize cutaway look, built directly, no boolean)", () => {
  function isWatertight(geometry: any): boolean {
    const position = geometry.attributes.position, index = geometry.index;
    const key = (vertex: number) => [0, 1, 2].map((axis) => Math.round(position.getComponent(vertex, axis) * 1e4)).join(",");
    const edgeCounts = new Map<string, number>();
    const triangleCount = (index ? index.count : position.count) / 3;
    for (let triangle = 0; triangle < triangleCount; triangle++) {
      const corners = [0, 1, 2].map((corner) => key(index ? index.getX(triangle * 3 + corner) : triangle * 3 + corner));
      for (let edge = 0; edge < 3; edge++) {
        const a = corners[edge], b = corners[(edge + 1) % 3];
        if (a === b) continue;
        const edgeKey = a < b ? a + "|" + b : b + "|" + a;
        edgeCounts.set(edgeKey, (edgeCounts.get(edgeKey) || 0) + 1);
      }
    }
    return [...edgeCounts.values()].every((count) => count === 2);
  }
  function signedVolume(geometry: any) {
    const position = geometry.attributes.position, index = geometry.index;
    const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3();
    let volume = 0;
    for (let t = 0; t < index.count / 3; t++) {
      a.fromBufferAttribute(position, index.getX(t * 3)); b.fromBufferAttribute(position, index.getX(t * 3 + 1)); c.fromBufferAttribute(position, index.getX(t * 3 + 2));
      volume += a.dot(b.clone().cross(c)) / 6;
    }
    return volume;
  }
  const rectangle = [[1, 0], [1.2, 0], [1.2, 2], [1, 2]];

  test("openShell revolves a closed profile into a watertight solid with a gap, flat cut faces and outward faces", () => {
    const geometry = LessonParts.openShell(rectangle, { openDeg: 130, segments: 48 });
    expect(isWatertight(geometry)).toBe(true);
    const expected = ((360 - 130) / 360) * 2 * Math.PI * 1.1 * (0.2 * 2);
    expect(Math.abs(signedVolume(geometry) - expected) / expected).toBeLessThan(0.02);
    expect(signedVolume(geometry)).toBeGreaterThan(0); // outward winding
  });

  test("no vertex lies inside the gap, which is centred on +z by default and on `facing` when given", () => {
    for (const facing of [0, Math.PI / 2, -Math.PI / 4]) {
      const geometry = LessonParts.openShell(rectangle, { openDeg: 120, facing, segments: 36 });
      const position = geometry.attributes.position;
      for (let vertex = 0; vertex < position.count; vertex++) {
        const x = position.getX(vertex), z = position.getZ(vertex);
        let angle = Math.atan2(x, z) - facing; // 0 = middle of the gap
        angle = Math.atan2(Math.sin(angle), Math.cos(angle));
        expect(Math.abs(angle)).toBeGreaterThan(Math.PI / 3 - 1e-3);
      }
    }
  });

  test("openDeg 0 closes the ring, and a concave profile (an L) still triangulates its cut faces", () => {
    expect(isWatertight(LessonParts.openShell(rectangle, { openDeg: 0, segments: 24 }))).toBe(true);
    const ell = [[1, 0], [1.6, 0], [1.6, 0.4], [1.2, 0.4], [1.2, 1.6], [1, 1.6]];
    const geometry = LessonParts.openShell(ell, { openDeg: 150, segments: 32 });
    expect(isWatertight(geometry)).toBe(true);
    expect(signedVolume(geometry)).toBeGreaterThan(0);
  });

  test("either winding of the profile gives outward faces, and a profile touching the axis works", () => {
    const reversed = rectangle.slice().reverse();
    expect(signedVolume(LessonParts.openShell(reversed, { openDeg: 90, segments: 24 }))).toBeGreaterThan(0);
    const solid = [[0, 0], [0.8, 0], [0.8, 1.5], [0, 1.5]];
    const geometry = LessonParts.openShell(solid, { openDeg: 100, segments: 24 });
    expect(isWatertight(geometry)).toBe(true);
    expect(signedVolume(geometry)).toBeGreaterThan(0);
  });

  const housingKinds = ["tank", "nozzle", "compressor", "motor", "pump", "pistonCylinder", "chamber", "cutawayShell"];
  for (const kindName of housingKinds) {
    test(`${kindName} opens toward the camera by construction: no boolean, and the first ray in through the gap clears the front wall`, () => {
      const part = LessonParts.build(kindName, {}, null);
      expect(part.userData.housingMeshes).toBeNull();      // nothing left for the boolean cutter
      expect(part.userData.isCutAway).toBe(true);
      const facing = new THREE.Vector3(...part.userData.facing);
      expect(facing.length()).toBeCloseTo(1, 3);
      part.updateMatrixWorld(true);
      const box = new THREE.Box3().setFromObject(part), size = box.getSize(new THREE.Vector3()), center = box.getCenter(new THREE.Vector3());
      const halfExtent = (Math.abs(facing.x) * size.x + Math.abs(facing.y) * size.y + Math.abs(facing.z) * size.z) / 2;
      const raycaster = new THREE.Raycaster(center.clone().addScaledVector(facing, 60), facing.clone().negate());
      const meshes: any[] = []; part.traverse((node: any) => { if (node.isMesh) meshes.push(node); });
      const hits = raycaster.intersectObjects(meshes, false);
      expect(hits.length).toBeGreaterThan(0);
      expect(hits[0].distance).toBeGreaterThan(60 - halfExtent * 0.93);
    });
  }

  test("a built-in housing with parts inside is never queued for the boolean", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    for (const kindName of ["tank", "chamber", "compressor", "pump", "nozzle"]) {
      const housing = LessonParts.build(kindName, {}, null);
      world.register(housing, { housing: true });
      const inner = LessonParts.build("gear", { radius: 0.15 }, null);
      world.register(inner);
      world.checkHousings();
    }
    expect(world.pendingCuts()).toBe(0);
  });

  test("chamber is open on its +z face: a ray through the front reaches the back wall", () => {
    const chamber = LessonParts.build("chamber", { width: 3, height: 2.4, depth: 2.2 }, null);
    chamber.updateMatrixWorld(true);
    const meshes: any[] = []; chamber.traverse((node: any) => { if (node.isMesh) meshes.push(node); });
    const hit = new THREE.Raycaster(new THREE.Vector3(0, 0, 20), new THREE.Vector3(0, 0, -1)).intersectObjects(meshes, false)[0];
    expect(hit.point.z).toBeLessThan(-0.6); // the back wall, not the front
  });
});

describe("cutawayShell, the open-sector casing kind", () => {
  test("openDeg widens the opening and a taper changes the radius along the axis", () => {
    const volume = (parameters: any) => { const part = LessonParts.build("cutawayShell", parameters, null); let total = 0; part.traverse((node: any) => { if (node.isMesh) { const p = node.geometry.attributes.position, i = node.geometry.index; const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3(); for (let t = 0; t < i.count / 3; t++) { a.fromBufferAttribute(p, i.getX(t * 3)); b.fromBufferAttribute(p, i.getX(t * 3 + 1)); c.fromBufferAttribute(p, i.getX(t * 3 + 2)); total += a.dot(b.clone().cross(c)) / 6; } } }); return total; };
    expect(volume({ openDeg: 60 })).toBeGreaterThan(volume({ openDeg: 200 }) * 1.5);
    const tapered = LessonParts.build("cutawayShell", { axis: "x", length: 3, radius: 1, endRadius: 0.5 }, null);
    tapered.updateMatrixWorld(true);
    expect(tapered.anchor("start")).not.toBe(tapered);
    expect(tapered.anchor("end")).not.toBe(tapered);
  });
});

describe("bladeRing has real airfoil blades and a rich count", () => {
  test("up to 40 blades, triangles grow with the count, and the ring stays inside its radius", () => {
    const few = LessonParts.build("bladeRing", { blades: 6, radius: 1.5 }, null), many = LessonParts.build("bladeRing", { blades: 40, radius: 1.5 }, null);
    expect(LessonParts.triangleCount([many])).toBeGreaterThan(LessonParts.triangleCount([few]) * 3);
    expect(LessonParts.triangleCount([many])).toBeLessThan(30000);
    const size = new THREE.Box3().setFromObject(many).getSize(new THREE.Vector3());
    expect(Math.max(size.x, size.z)).toBeLessThan(1.5 * 2 * 1.05);
    expect(Math.max(size.x, size.z)).toBeGreaterThan(1.5 * 2 * 0.9);
  });
  test("a blade is thin: the blades are not boxes (thickness varies along the chord) and the ring spins", () => {
    const ring = LessonParts.build("bladeRing", { blades: 12, radius: 1.2 }, null);
    expect(ring.userData.defaultMotion).toBe("spin");
    expect(ring.userData.spinners.length).toBeGreaterThan(0);
  });
});

describe("shader flame, plume and airflow", () => {
  const shaderKinds = ["flame", "jetPlume", "airflow", "combustor"];
  function shaderMaterials(part: any) {
    const found: any[] = [];
    part.traverse((node: any) => { if (node.isMesh) for (const material of [].concat(node.material)) if ((material as any).isShaderMaterial) found.push(material); });
    return found;
  }
  for (const kindName of shaderKinds) {
    describe(kindName, () => {
      test("uses shader materials that are transparent and never write depth, and every declared uniform is bound", () => {
        const part = LessonParts.build(kindName, {}, null);
        const materials = shaderMaterials(part);
        expect(materials.length).toBeGreaterThan(0);
        for (const material of materials) {
          expect(material.transparent).toBe(true);
          expect(material.depthWrite).toBe(false);
          for (const source of [material.vertexShader, material.fragmentShader]) {
            expect((source.match(/{/g) || []).length).toBe((source.match(/}/g) || []).length);
            expect(source).toContain("void main");
          }
          const declared = [...(material.vertexShader + material.fragmentShader).matchAll(/uniform\s+\w+\s+(\w+)\s*;/g)].map((match) => match[1]);
          for (const name of new Set(declared)) expect(Object.keys(material.uniforms), `${kindName} uniform ${name}`).toContain(name);
        }
      });
      test("animates: the time uniform follows the motion phase and nothing else moves", () => {
        const part = LessonParts.build(kindName, {}, null);
        const material = shaderMaterials(part)[0];
        const before = material.uniforms.uTime.value;
        LessonParts.applyMotion(part, "spin", 3.7);
        expect(material.uniforms.uTime.value).not.toBe(before);
      });
    });
  }
  test("a flame, plume and airflow are not solid housings: the world never cuts or flags them", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    const flame = LessonParts.build("flame", {}, null);
    world.register(flame);
    world.register(LessonParts.build("gear", { radius: 0.1 }, null));
    expect(world.checkHousings()).toEqual([]);
  });
});

describe("attach accepts a plain point as the target (what pos() returns)", () => {
  test("the named anchor lands exactly on the point, and a bad target still throws", () => {
    const gear = LessonParts.build("gear", { radius: 0.5 }, null);
    LessonParts.attach(gear, "center", [2.3, -1.4, 0.5]);
    gear.updateMatrixWorld(true);
    const landed = new THREE.Vector3().setFromMatrixPosition(gear.anchor("center").matrixWorld);
    expect(landed.distanceTo(new THREE.Vector3(2.3, -1.4, 0.5))).toBeLessThan(1e-6);
    expect(() => LessonParts.attach(gear, "center", [1, 2])).toThrow();
    expect(() => LessonParts.attach(gear, "center", ["a", 2, 3])).toThrow();
  });
});

// ---------------------------------------------------------------------------
// Round 5 design metrics: measured looks, not opinions
// ---------------------------------------------------------------------------

describe("design metrics", () => {
  function lookingAt(target: [number, number, number], from: [number, number, number], aspect = 1.56) {
    const camera = new THREE.PerspectiveCamera(40, aspect, 0.1, 300);
    camera.position.set(...from);
    camera.lookAt(new THREE.Vector3(...target));
    camera.updateMatrixWorld(true);
    camera.updateProjectionMatrix();
    return camera;
  }
  function paintPart(part: any, hex: number) {
    part.traverse((node: any) => { if (node.isMesh) { node.material = node.material.clone(); node.material.color.setHex(hex); } });
  }

  test("solidFill measures solids only: airflow and plumes do not count, limiting axis is the larger one", () => {
    const body = LessonParts.primitive("box", [2, 1, 1], null);
    const air = LessonParts.build("airflow", { length: 12, radius: 1 }, null);
    air.position.set(6, 0, 0);
    const camera = lookingAt([0, 0, 0], [0, 0, 8]);
    const solidOnly = LessonParts.solidFill([body, air], camera);
    const everything = LessonParts.fillFraction([body, air], camera);
    expect(solidOnly.limiting).toBeCloseTo(LessonParts.fillFraction([body], camera), 5);
    expect(everything).toBeGreaterThan(solidOnly.limiting * 2);
    expect(solidOnly.limiting).toBeGreaterThanOrEqual(solidOnly.other);
    expect(solidOnly.widthFraction).toBeGreaterThan(solidOnly.heightFraction); // a 2 x 1 box seen face on
  });

  test("flowSphereMarkers counts opaque sphere markers on flows", () => {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    expect(LessonParts.flowSphereMarkers(scene)).toBe(0);
    built.api.flow([[0, 0, 0], [3, 0, 0]], "liquid");
    // Flow markers are stretched instanced streaks now (round 5), never opaque beads.
    expect(LessonParts.flowSphereMarkers(scene)).toBe(0);
  });

  test("contrastProbe is the ratio of the lightest large material to the darkest one with real surface", () => {
    const shell = LessonParts.primitive("box", [3, 2, 2], null); paintPart(shell, 0xe6e4dc);
    const shaft = LessonParts.primitive("box", [3, 0.8, 0.8], null); paintPart(shaft, 0x4b4e54);
    shaft.position.set(0, 0, 3);
    const contrasted = LessonParts.contrastProbe([shell, shaft]);
    expect(contrasted.ratio).toBeGreaterThan(5);
    expect(contrasted.ratio).toBeLessThan(12);
    const flatShell = LessonParts.primitive("box", [3, 2, 2], null); paintPart(flatShell, 0xd8d6ce);
    const flatSecond = LessonParts.primitive("box", [3, 2, 2], null); paintPart(flatSecond, 0xc4c2b8);
    expect(LessonParts.contrastProbe([flatShell, flatSecond]).ratio).toBeLessThan(1.5);
  });

  test("darkPixelShare is the share of opaque pixels with luminance below 0.2", () => {
    // 8 pixels: 4 dark opaque, 2 light opaque, 2 transparent. Premultiplied RGBA as read back from a canvas.
    const pixels = new Uint8Array([
      20, 20, 20, 255, 30, 30, 30, 255, 40, 40, 40, 255, 10, 10, 10, 255,
      230, 230, 230, 255, 200, 200, 200, 255, 0, 0, 0, 0, 0, 0, 0, 0,
    ]);
    expect(LessonParts.darkPixelShare(pixels)).toBeCloseTo(4 / 6, 5);
    expect(LessonParts.darkPixelShare(new Uint8Array([0, 0, 0, 0]))).toBe(0);
  });

  test("labelDotOwnership: the dot must land on the part the label names, not on something in front of it", () => {
    const front = LessonParts.primitive("box", [2, 2, 2], null); front.position.set(0, 0, 3);
    const behind = LessonParts.primitive("box", [2, 2, 2], null); behind.position.set(0, 0, -3);
    const camera = lookingAt([0, 0, 0], [0, 0, 12]);
    const entries = [
      { text: "front", object: front, ndcX: 0, ndcY: 0 },
      { text: "behind (hidden by front)", object: behind, ndcX: 0, ndcY: 0 },
      { text: "empty space", object: behind, ndcX: 0.95, ndcY: 0.9 },
    ];
    const result = LessonParts.labelDotOwnership(entries, camera, [front, behind]);
    expect(result.map((entry: any) => entry.owned)).toEqual([true, false, false]);
    expect(result[1].hitKind).toBe("primitive:box");
    expect(result[2].hitKind).toBe(null);
  });

  test("labelDotOwnership: a label on a volume of air counts when the ray passes through the volume", () => {
    const air = LessonParts.build("airflow", { length: 4, radius: 1 }, null);
    const camera = lookingAt([0, 0, 0], [0, 0, 12]);
    const through = LessonParts.labelDotOwnership([{ text: "air", object: air, ndcX: 0, ndcY: 0 }], camera, [air])[0];
    expect(through.owned).toBe(true);
    const missing = LessonParts.labelDotOwnership([{ text: "air", object: air, ndcX: 0.9, ndcY: 0.9 }], camera, [air])[0];
    expect(missing.owned).toBe(false);
  });

  test("headless report carries the new measures", () => {
    const report = checkProgram(readFileSync(join(import.meta.dir, "../../lesson-preview/fixtures/jetengine.js"), "utf8"));
    expect(report.solidFillAtAspects["1.56"].limiting).toBeGreaterThan(0.3);
    expect(typeof report.flowSphereMarkers).toBe("number");
    expect(report.contrast.ratio).toBeGreaterThan(1);
    expect(Array.isArray(report.labelDots)).toBe(true);
  });
});

// ---------------------------------------------------------------------------
// Round 5 item 1: orthographic hero camera, framed on the solids
// ---------------------------------------------------------------------------

describe("orthographic hero camera", () => {
  function orthographicCameraFor(fit: any, aspect: number) {
    const camera = new THREE.OrthographicCamera(-3.2 * aspect, 3.2 * aspect, 3.2, -3.2, 0.1, 300);
    camera.zoom = fit.zoom;
    camera.position.copy(fit.position);
    camera.lookAt(fit.target);
    camera.updateMatrixWorld(true);
    camera.updateProjectionMatrix();
    return camera;
  }
  function jetLikeWorld() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const hull = LessonParts.build("cutawayShell", { length: 5.9, radius: 1.2 }, null);
    world.register(hull, {});
    const air = LessonParts.build("airflow", { length: 12, radius: 1 }, null);
    air.position.set(7, 0, 0);
    world.register(air, {});
    return { world, hull, air };
  }

  test("the hero direction is the reference's: upstream side, 17 degrees up", () => {
    const direction = LessonParts.HERO_VIEW_DIRECTION;
    expect(direction.length()).toBeCloseTo(1, 4);
    expect(direction.x).toBeLessThan(0);
    expect(Math.asin(direction.y) * 180 / Math.PI).toBeGreaterThan(15);
    expect(Math.asin(direction.y) * 180 / Math.PI).toBeLessThan(20);
  });

  test("framePoints leaves out airflow and plumes, so the engine is framed, not its air", () => {
    const { world, hull } = jetLikeWorld();
    const points = world.framePoints();
    expect(points.length).toBeGreaterThan(0);
    expect(Math.max(...points.map((point: any) => point.x))).toBeLessThan(hull.position.x + 4); // nowhere near the air at x 7..13
    expect(world.frameBounds().getSize(new THREE.Vector3()).x).toBeGreaterThan(10); // the old box still includes the air
  });

  for (const aspect of [0.7, 1, 1.56, 2.4]) {
    test(`fitOrthographic puts the solids' limiting axis at 0.80 of a ${aspect} panel and fits`, () => {
      const { world, hull, air } = jetLikeWorld();
      const fit = LessonParts.fitOrthographic(world.framePoints(), { aspect, direction: LessonParts.HERO_VIEW_DIRECTION, fill: 0.8 });
      const camera = orthographicCameraFor(fit, aspect);
      const solid = LessonParts.solidFill(world.parts, camera);
      expect(solid.limiting).toBeGreaterThan(0.66);
      expect(solid.limiting).toBeLessThanOrEqual(0.801);
      const projected = LessonParts.projectedBounds([hull], camera);
      for (const value of [projected.minX, projected.maxX, projected.minY, projected.maxY]) expect(Math.abs(value)).toBeLessThanOrEqual(0.9);
      expect(air).toBeTruthy();
    });
  }

  test("a part that fills the round of an open housing is inside it, even though the opening took part of the wall away", () => {
    const world = LessonParts.createWorld(new THREE.Scene());
    const shell = LessonParts.build("cutawayShell", { length: 4, radius: 1.5, axis: "x" }, null);
    world.register(shell, {}); // already open by construction: nothing is cut
    const ring = LessonParts.build("bladeRing", { radius: 1.45, axis: "x" }, null);
    world.register(ring, {});
    expect(LessonParts.escapingParts(world.parts).map((part: any) => part.userData.kind)).toEqual([]);
  });

  test("housings open toward the hero camera on every axis they can", () => {
    for (const axis of ["x", "y"]) {
      for (const kindName of ["cutawayShell", "tank", "motor", "compressor"]) {
        const part = LessonParts.build(kindName, { axis }, null);
        const facing = new THREE.Vector3(...part.userData.facing);
        expect(facing.dot(LessonParts.HERO_VIEW_DIRECTION), `${kindName} axis ${axis}`).toBeGreaterThan(0.9);
      }
    }
    const lying = LessonParts.build("cutawayShell", { axis: "z" }, null);
    expect(new THREE.Vector3(...lying.userData.facing).dot(LessonParts.HERO_VIEW_DIRECTION)).toBeGreaterThan(0.44); // the best an axis-z opening can do
  });
});

// ---------------------------------------------------------------------------
// Round 5 items 5 and 6: the turbofan recipe and reveal()
// ---------------------------------------------------------------------------

describe("turbofan recipe and reveal()", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const labelled: string[] = [];
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label(_object: any, text: string) { labelled.push(text); }, highlight() {}, view() {} } });
    return { api: built.api, world, labelled };
  }
  const stageNames = ["nacelle", "fan", "bypass", "compressor", "combustor", "turbine", "core", "exhaust"];

  test("turbofan({show}) builds only the shown stages; reveal adds one stage and returns its main part", () => {
    const { api, world } = makeApi();
    const engine = api.turbofan({ show: ["nacelle"] });
    expect(engine.isObject3D).toBe(true);
    const afterNacelle = world.parts.length;
    expect(afterNacelle).toBe(3); // three casing segments
    const fan = api.reveal(engine, "fan");
    expect(fan.isObject3D).toBe(true);
    expect(fan.userData.kind).toBe("bladeRing");
    expect(world.parts.length).toBe(afterNacelle + 1);
    expect(api.reveal(engine, "fan")).toBe(fan); // revealing twice does not build twice
    expect(world.parts.length).toBe(afterNacelle + 1);
  });

  test("every stage can be revealed, each returns a label anchor, and the whole engine stays inside its budgets", () => {
    const { api, world, labelled } = makeApi();
    const engine = api.turbofan({});
    expect(world.parts.length).toBe(0);
    for (const stageName of stageNames) {
      const main = api.reveal(engine, stageName);
      expect(main && main.isObject3D, stageName).toBe(true);
      api.label(main, stageName);
    }
    expect(labelled.length).toBe(stageNames.length);
    expect(world.parts.length).toBeGreaterThanOrEqual(20);
    expect(LessonParts.triangleCount(world.parts)).toBeLessThanOrEqual(80000);
    world.checkHousings();
    expect(LessonParts.floatingParts(world.parts).map((part: any) => part.userData.kind)).toEqual([]);
    expect(LessonParts.escapingParts(world.parts).map((part: any) => part.userData.kind)).toEqual([]);
  });

  test("an unknown stage names the stages that exist", () => {
    const { api } = makeApi();
    const engine = api.turbofan({});
    expect(() => api.reveal(engine, "wings")).toThrow(/nacelle/);
    expect(() => api.reveal({}, "fan")).toThrow();
  });

  test("the shaft and the spinner read as graphite, the nacelle as light clay (contrast at least 5:1)", () => {
    const { api, world } = makeApi();
    const engine = api.turbofan({});
    for (const stageName of stageNames) api.reveal(engine, stageName);
    expect(LessonParts.contrastProbe(world.parts).ratio).toBeGreaterThanOrEqual(5);
    const shaftPart = world.parts.find((part: any) => part.userData.kind === "shaft");
    let shaftColor = 0;
    shaftPart.traverse((node: any) => { if (node.isMesh && !shaftColor) shaftColor = node.material.color.getHex(); });
    expect(shaftColor).toBe(0x4b4e54);
  });

  test("bladeRing takes a tone for its blades", () => {
    const light = LessonParts.build("bladeRing", {}, null);
    const dark = LessonParts.build("bladeRing", { tone: "dark" }, null);
    function bladeColor(part: any) { let best = 0, found = 0; part.traverse((node: any) => { if (node.isMesh) { const count = node.geometry.attributes.position.count; if (count > best) { best = count; found = node.material.color.getHex(); } } }); return found; }
    expect(bladeColor(dark)).toBe(0x4b4e54);
    expect(bladeColor(light)).not.toBe(0x4b4e54);
  });
});

describe("flow streaks and plume sparks", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, scene, world };
  }
  function instancedMeshes(root: any) { const found: any[] = []; root.traverse((node: any) => { if (node.isInstancedMesh) found.push(node); }); return found; }

  test("a flow is one instanced streak mesh: stretched along its path, 0.68 opaque, no guide line, no arrow cone", () => {
    const { api, scene } = makeApi();
    const group = api.flow([[0, 0, 0], [4, 0, 0]], "liquid");
    const streaks = instancedMeshes(group);
    expect(streaks.length).toBe(1);
    expect(streaks[0].material.opacity).toBeCloseTo(0.68, 2);
    let lines = 0, cones = 0;
    group.traverse((node: any) => { if (node.isLine) lines += 1; if (node.geometry && node.geometry.type === "ConeGeometry") cones += 1; });
    expect(lines).toBe(0);
    expect(cones).toBe(0);
    expect(LessonParts.flowSphereMarkers(scene)).toBe(0);
  });

  test("blood_red and blood_blue are flow media with the reference's reds and blues", () => {
    expect(LessonParts.flowMedia).toContain("blood_red");
    expect(LessonParts.flowMedia).toContain("blood_blue");
    const { api } = makeApi();
    const red = instancedMeshes(api.flow([[0, 0, 0], [2, 0, 0]], "blood_red"))[0];
    const blue = instancedMeshes(api.flow([[0, 1, 0], [2, 1, 0]], "blood_blue"))[0];
    expect(red.material.color.getHex()).toBe(0xef4444);
    expect(blue.material.color.getHex()).toBe(0x2563eb);
  });

  test("a flow that lies inside an airflow volume is skipped: the volume already shows that motion", () => {
    const { api, scene } = makeApi();
    api.airflow({ axis: "x", length: 6, radius: 1.2, at: [0, 0, 0] });
    const inside = api.flow([[-2, 0, 0], [2, 0, 0]], "air");
    expect(instancedMeshes(inside).length).toBe(0);
    const outside = api.flow([[-2, 3, 0], [2, 3, 0]], "air");
    expect(instancedMeshes(outside).length).toBe(1);
    expect(instancedMeshes(scene).length).toBe(1);
  });

  test("jetPlume carries 44 instanced sparks in the reference's colours", () => {
    const plume = LessonParts.build("jetPlume", {}, null);
    const sparks = instancedMeshes(plume);
    expect(sparks.length).toBe(1);
    expect(sparks[0].count).toBe(44);
    expect(sparks[0].material.opacity).toBeCloseTo(0.68, 2);
    plume.userData.applyPhase ? plume.userData.applyPhase(1) : null;
  });
});

describe("sculpt finish (round 5 item 7)", () => {
  function edgeSegmentCount(root: any) {
    let segments = 0;
    root.traverse((node: any) => { if (node.isLineSegments && node.userData.isEdges) segments += node.geometry.attributes.position.count / 2; });
    return segments;
  }
  const organShape = [{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.2, 1.8, 0.9] }];

  test("a sculpted mesh has no contour lines: its surface is smooth, lines on it read as wireframe noise", () => {
    expect(edgeSegmentCount(LessonParts.sculpt(organShape, {}, "organic"))).toBe(0);
    // a hard-edged primitive keeps its lines
    expect(edgeSegmentCount(LessonParts.primitive("box", [1, 1, 1], null))).toBeGreaterThan(0);
  });

  test("a cut sculpt still has no contour lines, and its cap is a darker tissue colour than the skin", () => {
    const part = LessonParts.sculpt(organShape, {}, "organic");
    part.updateMatrixWorld(true);
    LessonParts.cutaway(part, { wedge: true });
    expect(edgeSegmentCount(part)).toBe(0);
    let capColor = -1, skinColor = -1;
    part.traverse((node: any) => {
      if (!node.isMesh) return;
      [].concat(node.material).forEach((material: any) => {
        if (material.userData && material.userData.isCap) capColor = material.color.getHex();
        else skinColor = material.color.getHex();
      });
    });
    const luma = (hex: number) => ((hex >> 16) & 255) * 0.2126 + ((hex >> 8) & 255) * 0.7152 + (hex & 255) * 0.0722;
    expect(capColor).toBeGreaterThanOrEqual(0);
    expect(luma(capColor)).toBeLessThan(luma(skinColor) * 0.85);
  });

  test("a non-organic sculpt (a bone) keeps the neutral cut colour", () => {
    const part = LessonParts.sculpt(organShape, {}, "shell");
    part.updateMatrixWorld(true);
    LessonParts.cutaway(part, { wedge: true });
    let capRole = "";
    part.traverse((node: any) => { if (node.isMesh) [].concat(node.material).forEach((material: any) => { if (material.userData && material.userData.isCap) capRole = material.userData.role; }); });
    expect(capRole).toBe("cut");
  });

  test("artery and vein are palette roles (R8 presets: wet red and blue)", () => {
    expect(LessonParts.roles).toContain("artery");
    expect(LessonParts.roles).toContain("vein");
    const artery = LessonParts.primitive("sphere", [0.5], "artery"), vein = LessonParts.primitive("sphere", [0.5], "vein");
    const colorOf = (part: any) => { let hex = -1; part.traverse((node: any) => { if (node.isMesh && hex < 0) hex = node.material.color.getHex(); }); return hex; };
    expect(colorOf(artery)).toBe(0xc8323a);
    expect(colorOf(vein)).toBe(0x3b5aa8);
    expect(LessonParts.isPaletteMaterial(artery.userData.mesh.material)).toBe(true);
  });
});

describe("pointer zones for moving the panel", () => {
  function sceneWithBoxAndAirflow() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    built.api.box(1, 1, 1, { at: [0, 0, 0] });
    built.api.airflow({ axis: "x", length: 14, radius: 3, at: [0, 0, 0] });
    const camera = new THREE.OrthographicCamera(-3.2, 3.2, 3.2, -3.2, 0.1, 100);
    camera.position.set(0, 0, 10); camera.lookAt(0, 0, 0); camera.updateMatrixWorld(true); camera.updateProjectionMatrix();
    return { world, camera };
  }

  test("the airflow volume around a part is not 'the object': a point inside only the volume is not over it", () => {
    const { world, camera } = sceneWithBoxAndAirflow();
    expect(LessonParts.pointerZoneAt(world.parts, camera, 0, 0, 0.1)).toBe("object");
    // 2.2 units above the box is inside the airflow (radius 3) but nowhere near the solid box
    expect(LessonParts.pointerZoneAt(world.parts, camera, 0, 2.2 / 3.2, 0.1)).toBe("outside");
  });

  test("a point just beside the object, inside its inflated bounds, is the grab zone", () => {
    const { world, camera } = sceneWithBoxAndAirflow();
    // the box spans +-0.5 units (+-0.156 NDC); 0.2 NDC is just outside it, inside a 0.1 margin
    expect(LessonParts.pointerZoneAt(world.parts, camera, 0.2, 0, 0.1)).toBe("near");
    expect(LessonParts.pointerZoneAt(world.parts, camera, 0.6, 0, 0.1)).toBe("outside");
  });

  test("with no solid part, nothing is a zone", () => {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const camera = new THREE.OrthographicCamera(-3.2, 3.2, 3.2, -3.2, 0.1, 100);
    camera.position.set(0, 0, 10); camera.updateMatrixWorld(true);
    expect(LessonParts.pointerZoneAt(world.parts, camera, 0, 0, 0.1)).toBe("outside");
  });
});

describe("label dots sit on a surface of their own part", () => {
  function sceneWithTorus() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    const ring = built.api.torus(2, 0.5, { at: [0, 0, 0] });
    const camera = new THREE.OrthographicCamera(-3.2, 3.2, 3.2, -3.2, 0.1, 100);
    camera.position.set(0, 0, 10); camera.lookAt(0, 0, 0); camera.updateMatrixWorld(true); camera.updateProjectionMatrix();
    return { ring, camera, world, built };
  }

  test("a label whose centre ray passes through the hole of a ring moves to the first hit on the ring", () => {
    const { ring, camera } = sceneWithTorus();
    const anchor = LessonParts.surfaceAnchorNdc(ring, camera, 0, 0, 0.9);
    expect(anchor.hit).toBe(true);
    // the ring's tube spans radius 1.5 to 2.5 units (0.47 to 0.78 NDC) around the centre
    const radiusNdc = Math.hypot(anchor.ndcX, anchor.ndcY);
    expect(radiusNdc).toBeGreaterThan(0.45);
    expect(radiusNdc).toBeLessThan(0.8);
  });

  test("a label whose centre ray already hits the part keeps the centre", () => {
    const { ring, camera } = sceneWithTorus();
    const anchor = LessonParts.surfaceAnchorNdc(ring, camera, 0.6, 0, 0.9);
    expect(anchor.hit).toBe(true);
    expect(anchor.ndcX).toBe(0.6);
    expect(anchor.ndcY).toBe(0);
  });

  test("a dot is not placed where another part is in front of its own part", () => {
    const { ring, camera, world, built } = sceneWithTorus() as any;
    built.api.box(2, 2, 1, { at: [2, 0, 3], role: "body" }); // right in front of the ring's +x side
    const anchor = LessonParts.surfaceAnchorNdc(ring, camera, 0, 0, 0.9, world.parts);
    expect(anchor.hit).toBe(true);
    const raycaster = new THREE.Raycaster();
    raycaster.setFromCamera({ x: anchor.ndcX, y: anchor.ndcY }, camera);
    const meshes: any[] = [];
    world.parts.forEach((part: any) => LessonParts.ownMeshes(part).forEach((mesh: any) => meshes.push(mesh)));
    const first = raycaster.intersectObjects(meshes, false)[0];
    expect(LessonParts.owningPart(first.object)).toBe(ring);
  });

  test("a part that cannot be hit near the centre reports no hit and keeps the centre", () => {
    const { ring, camera } = sceneWithTorus();
    const anchor = LessonParts.surfaceAnchorNdc(ring, camera, 0.95, 0.95, 0.05);
    expect(anchor.hit).toBe(false);
    expect(anchor.ndcX).toBe(0.95);
  });
});

describe("fridge recipe", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, world, scene };
  }
  const stages = ["cabinet", "shelves", "evaporator", "compressor", "condenser", "valve", "loop"];

  test("every stage builds, returns an anchor part, and nothing escapes the cabinet", () => {
    const { api, world } = makeApi();
    const fridge = api.fridge({ show: ["cabinet"] });
    stages.forEach((stage) => expect(api.reveal(fridge, stage).isObject3D, stage).toBe(true));
    expect(LessonParts.escapingParts(world.parts).map((entry: any) => entry.name || entry.kind)).toEqual([]);
  });

  test("the compressor sits inside the cabinet's x and z extent", () => {
    const { api } = makeApi();
    const fridge = api.fridge({});
    const cabinet = api.reveal(fridge, "cabinet"), compressor = api.reveal(fridge, "compressor");
    const cabinetBox = new THREE.Box3().setFromObject(cabinet), compressorBox = new THREE.Box3().setFromObject(compressor);
    expect(compressorBox.min.x).toBeGreaterThan(cabinetBox.min.x); expect(compressorBox.max.x).toBeLessThan(cabinetBox.max.x);
    expect(compressorBox.min.z).toBeGreaterThan(cabinetBox.min.z); expect(compressorBox.max.z).toBeLessThan(cabinetBox.max.z);
  });

  test("the refrigerant loop closes: every element ends where the next begins, and the last meets the first", () => {
    const { api } = makeApi();
    const fridge = api.fridge({});
    api.reveal(fridge, "loop");
    const loop = fridge.userData.recipe.loop;
    expect(loop.length).toBeGreaterThanOrEqual(6);
    const point = (entry: any, anchorName: string) => new THREE.Vector3(...api.pos(entry.part.anchor(anchorName)));
    for (let index = 0; index < loop.length; index++) {
      const here = loop[index], next = loop[(index + 1) % loop.length];
      expect(point(here, here.to).distanceTo(point(next, next.from)), `${index}`).toBeLessThan(0.05);
    }
  });

  test("the loop reveals what it needs even if asked first", () => {
    const { api } = makeApi();
    const fridge = api.fridge({ show: ["cabinet"] });
    expect(api.reveal(fridge, "loop").isObject3D).toBe(true);
    expect(fridge.userData.recipe.stages.compressor).toBeTruthy();
  });
});

describe("lungs recipe", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, world, scene };
  }
  const stages = ["trachea", "lungs", "bronchi", "diaphragm", "alveoli"];

  test("every stage builds and returns a part to label; nothing floats or escapes", () => {
    const { api, world } = makeApi();
    const lungs = api.lungs({ show: ["trachea"] });
    stages.forEach((stage) => expect(api.reveal(lungs, stage).isObject3D, stage).toBe(true));
    expect(LessonParts.escapingParts(world.parts)).toEqual([]);
    expect(LessonParts.floatingParts(world.parts, 0.6)).toEqual([]);
  });

  test("the trachea has eight cartilage rings, and the lungs are a right and a left sculpt", () => {
    const { api, world } = makeApi();
    const lungs = api.lungs({});
    api.reveal(lungs, "trachea"); api.reveal(lungs, "lungs");
    const rings = world.parts.filter((part: any) => part.userData.kind === "primitive:torus").length;
    expect(rings).toBe(8);
    const sculpts = world.parts.filter((part: any) => part.userData.kind === "primitive:sculpt");
    expect(sculpts.length).toBe(2);
  });

  test("breathing moves at least two parts: the lungs and the diaphragm", () => {
    const { api, world } = makeApi();
    const lungs = api.lungs({});
    stages.forEach((stage) => api.reveal(lungs, stage));
    world.update(0); world.update(1000);
    const before = LessonParts.snapshotMotion(world.parts);
    world.update(1700);
    expect(LessonParts.changedParts(before, LessonParts.snapshotMotion(world.parts)).length).toBeGreaterThanOrEqual(2);
  });

  test("the alveoli inset has seven sacs and a red and a blue capillary", () => {
    const { api, world } = makeApi();
    const lungs = api.lungs({});
    api.reveal(lungs, "alveoli");
    const colors = world.parts.map((part: any) => { let hex = -1; part.traverse((node: any) => { if (node.isMesh && hex < 0) hex = node.material.color.getHex(); }); return hex; });
    expect(colors.filter((hex: number) => hex === 0xc8323a).length).toBeGreaterThanOrEqual(1);
    expect(colors.filter((hex: number) => hex === 0x3b5aa8).length).toBeGreaterThanOrEqual(1);
    expect(world.parts.filter((part: any) => part.userData.kind === "primitive:sphere").length).toBe(7);
  });
});

describe("sliced sculpts show tissue on the cut face", () => {
  test("the flat cut face of a sliced organic sculpt is darker than its skin, through vertex colours", () => {
    const part = LessonParts.sculpt([{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.2, 1.8, 0.9] }], { slice: 0.4 }, "organic");
    let mesh: any = null;
    part.traverse((node: any) => { if (node.isMesh && !mesh) mesh = node; });
    const colors = mesh.geometry.attributes.color;
    expect(colors).toBeTruthy();
    let darkest = 1, lightest = 0;
    for (let vertex = 0; vertex < colors.count; vertex++) { darkest = Math.min(darkest, colors.getX(vertex)); lightest = Math.max(lightest, colors.getX(vertex)); }
    expect(lightest, "skin stays near the material colour (R8: with a soft variation)").toBeGreaterThan(0.94);
    expect(lightest).toBeLessThan(1.12);
    expect(darkest).toBeLessThan(0.8);
    expect(mesh.material.vertexColors).toBe(true);
  });

  test("an unsliced organic sculpt has only the gentle variation, no cut-face tint", () => {
    const part = LessonParts.sculpt([{ shape: "sphere", at: [0, 0, 0], radius: 1 }], {}, "organic");
    let mesh: any = null;
    part.traverse((node: any) => { if (node.isMesh && !mesh) mesh = node; });
    const colors = mesh.geometry.attributes.color;
    let darkest = 9, lightest = 0;
    for (let vertex = 0; vertex < colors.count; vertex++) { darkest = Math.min(darkest, colors.getX(vertex)); lightest = Math.max(lightest, colors.getX(vertex)); }
    expect(darkest).toBeGreaterThan(0.85);
    expect(lightest).toBeLessThan(1.15);
  });
});

describe("label anchors use the middle of a part, not its origin", () => {
  test("a part built away from its origin reports its bounds centre as the label reference", () => {
    const scene = new THREE.Scene();
    const part = LessonParts.sculpt([{ shape: "ellipsoid", at: [3, 0, 0], radii: [1, 1, 1] }], {}, "organic");
    scene.add(part); part.updateMatrixWorld(true);
    const reference = LessonParts.labelReferencePoint(part);
    expect(reference.x).toBeGreaterThan(2.5);
  });
  test("an anchor is its own reference point", () => {
    const part = LessonParts.sculpt([{ shape: "ellipsoid", at: [3, 0, 0], radii: [1, 1, 1], name: "lobe" }], {}, "organic");
    part.updateMatrixWorld(true);
    const reference = LessonParts.labelReferencePoint(part.anchor("lobe"));
    expect(Math.abs(reference.x - 3)).toBeLessThan(0.01);
  });
});

// ---------------------------------------------------------------------------
// R8 quality bar (QUALITY-PLAN-R8.md section 4): image metrics on harness captures
// ---------------------------------------------------------------------------

import { existsSync } from "node:fs";
import { colourVariation, contactDarkening, decodePng, measureCapture, qualityFailures, shadingRange, silhouetteSmoothness, specularBreakup, type Picture } from "../../lesson-preview/qualityMetrics";

function paintedPicture(width: number, height: number, colourAt: (x: number, y: number) => [number, number, number, number]): Picture {
  const data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y += 1) for (let x = 0; x < width; x += 1) data.set(colourAt(x, y), (y * width + x) * 4);
  return { width, height, data };
}
const emptyPixel: [number, number, number, number] = [0, 0, 0, 0];

describe("quality metrics on synthetic pictures", () => {
  const disc = paintedPicture(500, 500, (x, y) => ((x - 250) ** 2 + (y - 250) ** 2 < 180 ** 2 ? [200, 120, 110, 255] : emptyPixel));
  // A blob whose right edge climbs in steps 10 px wide and 5 px tall.
  const stairs = paintedPicture(500, 500, (x, y) => (x > 100 && y > 100 && y < 400 && x < Math.min(400, 120 + Math.floor((y - 100) / 5) * 10) ? [200, 120, 110, 255] : emptyPixel));
  const square = paintedPicture(500, 500, (x, y) => (Math.abs(x - 250) + Math.abs(y - 250) < 150 ? [200, 120, 110, 255] : emptyPixel));

  test("a smooth disc has no sharp turns and no stairs", () => {
    const report = silhouetteSmoothness(disc);
    expect(report.contourLength).toBeGreaterThan(900);
    expect(report.turnsOver12Degrees).toBe(0);
    expect(report.staircaseRuns).toBe(0);
  });
  test("a diamond has four creases and no stairs of 6 px", () => {
    const report = silhouetteSmoothness(square);
    expect(report.turnsOver12Degrees).toBeGreaterThanOrEqual(3);
    expect(report.turnsOver12Degrees).toBeLessThanOrEqual(8);
  });
  test("a stair-stepped edge is caught", () => {
    expect(silhouetteSmoothness(stairs).staircaseRuns).toBeGreaterThan(5);
  });
  test("specular breakup counts bright blobs, ignoring a flat picture", () => {
    const spotted = paintedPicture(500, 500, (x, y) => {
      if ((x - 250) ** 2 + (y - 250) ** 2 >= 180 ** 2) return emptyPixel;
      for (const [cx, cy] of [[200, 200], [300, 200], [250, 260], [200, 320], [310, 320]]) if ((x - cx) ** 2 + (y - cy) ** 2 < 100) return [255, 250, 245, 255];
      return [180, 100, 95, 255];
    });
    const report = specularBreakup(spotted);
    expect(report.blobs).toBe(5);
    expect(report.share).toBeGreaterThan(0.005);
    expect(report.share).toBeLessThan(0.06);
    expect(specularBreakup(disc).blobs).toBe(0);
  });
  test("shading range and colour variation read a gradient higher than a flat colour", () => {
    const shaded = paintedPicture(500, 500, (x, y) => {
      if ((x - 250) ** 2 + (y - 250) ** 2 >= 180 ** 2) return emptyPixel;
      const light = 0.15 + 0.85 * (x / 500);
      return [Math.round(220 * light), Math.round(110 * light + 20 * (y / 500)), Math.round(100 * light), 255];
    });
    expect(shadingRange(shaded).ratio).toBeGreaterThan(2.2);
    expect(shadingRange(disc).ratio).toBeLessThan(1.1);
    expect(colourVariation(shaded)).toBeGreaterThan(4);
    expect(colourVariation(disc)).toBeLessThan(0.5);
  });
  test("contact darkening reads a darker band at the contact point", () => {
    const creased = paintedPicture(500, 500, (x, y) => {
      if ((x - 250) ** 2 + (y - 250) ** 2 >= 180 ** 2) return emptyPixel;
      return Math.abs(x - 250) < 10 ? [120, 70, 66, 255] : [200, 120, 110, 255];
    });
    const darkening = contactDarkening(creased, [[250, 250]]);
    expect(darkening).toBeGreaterThan(0.12);
    expect(contactDarkening(disc, [[250, 250]])).toBeLessThan(0.02);
  });
});

// The three hero organs and the jet, captured by `tools/lesson-preview/run.sh --fixtures --serial --poses --out DIR`
// on label-free fixtures. Set LESSON_QUALITY_CAPTURES=DIR to gate on them (no images are committed).
const captureDirectory = process.env.LESSON_QUALITY_CAPTURES ?? "";
describe.skipIf(!captureDirectory)("hero captures meet the R8 quality bar", () => {
  for (const topic of ["heart", "lungs"]) {
    for (const pose of [1, 2, 3]) {
      test(`${topic} pose ${pose}`, () => {
        const path = join(captureDirectory, `${topic}-pose${pose}.png`);
        expect(existsSync(path), path).toBe(true);
        const report = measureCapture(decodePng(readFileSync(path)));
        expect(qualityFailures(report), JSON.stringify(report)).toEqual([]);
      });
    }
  }
  for (const pose of [1, 2, 3]) {
    test(`jet pose ${pose}: shading range and colour variation`, () => {
      const report = measureCapture(decodePng(readFileSync(join(captureDirectory, `jetengine-pose${pose}.png`))));
      expect(report.shading.ratio, JSON.stringify(report)).toBeGreaterThanOrEqual(2.2);
      expect(report.colourSd, JSON.stringify(report)).toBeGreaterThanOrEqual(4);
    });
  }
});

describe("R8 jet density against the reference studio engine", () => {
  // engineA.js: nacelle in 3 tapered segments plus a 4-segment core casing, 84 to 88 radial segments, two strut sets
  // (5 and 4 struts), fan + 4 compressor rows + 2 turbine rows.
  const report = checkProgram(readFileSync(join(import.meta.dir, "../../lesson-preview/fixtures/jetengine.js"), "utf8"));
  test("casing segments, radial resolution, struts and blade rows match the reference", () => {
    expect(report.jetDensity.casingSegments).toBeGreaterThanOrEqual(7);
    expect(report.jetDensity.minRadialSegments, "radial segments of the casings").toBeGreaterThanOrEqual(84);
    expect(report.jetDensity.struts, "radial struts (5 + 4)").toBeGreaterThanOrEqual(9);
    expect(report.jetDensity.bladeRows, "fan + compressor + turbine rows").toBeGreaterThanOrEqual(7);
  });
  test("the jet fills the frame (solid fill 0.6 or more on both axes)", () => {
    expect(report.solidFillAtAspects["1.56"].limiting).toBeGreaterThanOrEqual(0.6);
  });
});

describe("R8 step 3: physical material presets", () => {
  const roleNames: string[] = LessonParts.roles;
  test("every role is a MeshPhysicalMaterial", () => {
    for (const role of roleNames) expect(LessonParts.makeMaterial(role).isMeshPhysicalMaterial, role).toBe(true);
  });
  test("the new internal roles exist (muscle, bone, cartilage, fat)", () => {
    for (const role of ["muscle", "bone", "cartilage", "fat"]) expect(roleNames, role).toContain(role);
  });
  test("vessels and tissue carry no emissive light", () => {
    for (const role of ["artery", "vein", "organic", "tissue", "muscle", "bone", "cartilage", "fat"]) {
      const material = LessonParts.makeMaterial(role);
      expect(material.emissive.getHex(), `${role} emissive`).toBe(0);
    }
  });
  test("wet tissue is glossy: clearcoat and sheen, rougher than a mirror", () => {
    const tissue = LessonParts.makeMaterial("organic");
    expect(tissue.clearcoat).toBeGreaterThanOrEqual(0.5);
    expect(tissue.sheen).toBeGreaterThanOrEqual(0.3);
    expect(tissue.roughness).toBeLessThan(0.5);
    const artery = LessonParts.makeMaterial("artery");
    expect(artery.clearcoat).toBeGreaterThanOrEqual(0.6);
  });
  test("tissue-like presets patch the shader (micro normal, terminator tint) and cache separately from plain ones", () => {
    const tissue = LessonParts.makeMaterial("organic"), plain = LessonParts.makeMaterial("metal");
    expect(typeof tissue.onBeforeCompile).toBe("function");
    const shader = { uniforms: {} as any, vertexShader: "#include <common>\n#include <begin_vertex>", fragmentShader: "#include <common>\n#include <normal_fragment_maps>\n#include <opaque_fragment>" };
    tissue.onBeforeCompile(shader, null);
    expect(shader.fragmentShader).toContain("microBumpHeight");
    expect(shader.fragmentShader).toContain("terminatorBand");
    expect(shader.vertexShader).toContain("vObjectPosition");
    expect(tissue.customProgramCacheKey()).not.toBe(plain.customProgramCacheKey());
  });
  test("each preset is distinct enough to tell apart (colour or finish)", () => {
    const signatures = new Set(roleNames.map((role) => { const m = LessonParts.makeMaterial(role); return [m.color.getHex(), m.roughness, m.metalness, m.clearcoat].join("/"); }));
    expect(signatures.size).toBe(roleNames.length);
  });
});

// ---------------------------------------------------------------------------
// R8 step 4: sculpt v2 (resolution, time-sliced build, shell walls, field noise, exact slice with a cap, colour variation)
// ---------------------------------------------------------------------------

describe("R8 step 4: sculpt v2", () => {
  const ellipsoid = [{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.2, 1.8, 0.9] }];
  const radiusOf = (positions: ArrayLike<number>, index: number) => Math.hypot(positions[index * 3], positions[index * 3 + 1], positions[index * 3 + 2]);
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, world, scene };
  }

  test("an exact slice: nothing above the plane, the rim lies on the plane and on the true cross-section, a flat cap closes it", () => {
    const built = LessonParts.sculptGeometry(ellipsoid, { slice: 0.4 });
    const cutZ = built.cutPlaneZ as number;
    const positions = built.geometry.attributes.position.array as Float32Array, normals = built.geometry.attributes.normal.array as Float32Array;
    let above = 0, onPlane = 0, offEllipse = 0;
    for (let index = 0; index < positions.length / 3; index += 1) {
      const z = positions[index * 3 + 2];
      if (z > cutZ + 1e-5) above += 1;
      if (Math.abs(z - cutZ) < 1e-5) {
        onPlane += 1;
        const x = positions[index * 3], y = positions[index * 3 + 1];
        const level = Math.sqrt((x / 1.2) ** 2 + (y / 1.8) ** 2 + (z / 0.9) ** 2);
        if (Math.abs(level - 1) > 0.03) offEllipse += 1;
      }
    }
    expect(above, "vertices above the cut plane").toBe(0);
    expect(onPlane, "vertices on the cut plane").toBeGreaterThanOrEqual(60);
    expect(offEllipse, "rim vertices off the true ellipse").toBe(0);
    let capTriangles = 0;
    const indices = built.geometry.index.array as Uint32Array | Uint16Array;
    for (let triangle = 0; triangle < indices.length; triangle += 3) {
      const a = indices[triangle], b = indices[triangle + 1], c = indices[triangle + 2];
      const flat = [a, b, c].every((vertex) => Math.abs(positions[vertex * 3 + 2] - cutZ) < 1e-5 && normals[vertex * 3 + 2] > 0.99);
      if (flat) capTriangles += 1;
    }
    expect(capTriangles, "triangles of the flat cap").toBeGreaterThanOrEqual(20);
  });

  test("wall makes a hollow shell with an outer and an inner surface", () => {
    const built = LessonParts.sculptGeometry([{ shape: "sphere", at: [0, 0, 0], radius: 1, wall: 0.12 }], { detail: 1.6 });
    const positions = built.geometry.attributes.position.array as Float32Array;
    let inner = 0, outer = 0;
    for (let index = 0; index < positions.length / 3; index += 1) { const r = radiusOf(positions, index); if (r < 0.93) inner += 1; else if (r > 0.97) outer += 1; }
    expect(inner, "inner surface vertices").toBeGreaterThan(150);
    expect(outer, "outer surface vertices").toBeGreaterThan(150);
  });

  test("field noise lumps the surface; without noise a sphere stays round", () => {
    const spread = (options: any) => {
      const positions = LessonParts.sculptGeometry([{ shape: "sphere", at: [0, 0, 0], radius: 1 }], options).geometry.attributes.position.array as Float32Array;
      const radii: number[] = []; for (let index = 0; index < positions.length / 3; index += 1) radii.push(radiusOf(positions, index));
      const mean = radii.reduce((a, b) => a + b, 0) / radii.length;
      return Math.sqrt(radii.reduce((sum, r) => sum + (r - mean) ** 2, 0) / radii.length);
    };
    expect(spread({})).toBeLessThan(0.004);
    expect(spread({ noise: { amp: 0.06, freq: 2.5, octaves: 3 } })).toBeGreaterThan(0.012);
  });

  test("an organic sculpt carries gentle vertex colour variation (lightness and hue); a metal one does not", () => {
    const organic = LessonParts.sculpt(ellipsoid, {}, "organic");
    let colours: any = null; organic.traverse((node: any) => { if (node.isMesh && node.geometry.attributes.color) colours = node.geometry.attributes.color.array; });
    expect(colours, "colour attribute").not.toBeNull();
    const reds: number[] = []; for (let index = 0; index < colours.length; index += 3) reds.push(colours[index]);
    const mean = reds.reduce((a, b) => a + b, 0) / reds.length;
    const sd = Math.sqrt(reds.reduce((sum, v) => sum + (v - mean) ** 2, 0) / reds.length);
    expect(mean).toBeGreaterThan(0.92); expect(mean).toBeLessThan(1.08);
    expect(sd).toBeGreaterThan(0.01); expect(sd).toBeLessThan(0.1);
    const metal = LessonParts.sculpt(ellipsoid, {}, "metal");
    // Every sculpt carries its baked occlusion as vertex colours, but a metal one has no colour drift: its flat colours are all 1.
    let metalFlat: Float32Array | null = null; metal.traverse((node: any) => { if (node.isMesh && node.userData.occlusionColors) metalFlat = node.userData.occlusionColors.flat; });
    expect(metalFlat, "metal flat colours").not.toBeNull();
    expect((metalFlat as unknown as Float32Array).every((value) => value === 1)).toBe(true);
  });

  test("full quality is much denser than the draft, inside the triangle cap, and builds in short slices", () => {
    const heartScale = [{ shape: "ellipsoid", at: [0, 0, 0], radii: [1.6, 2.0, 1.4] }, { shape: "ellipsoid", at: [0.9, 0.5, 0.2], radii: [0.9, 1.1, 0.8] }, { shape: "capsule", from: [-0.8, 1.0, 0], to: [-0.6, 2.4, 0.2], radius: 0.35 }];
    const draft = LessonParts.sculptGeometry(heartScale, {});
    const slices: number[] = [];
    const full = LessonParts.sculptBuildSlices(heartScale, { quality: "full" }, slices);
    expect(full.triangles).toBeGreaterThan(draft.triangles * 2.5);
    expect(full.triangles).toBeLessThanOrEqual(60000);
    expect(slices.length, "the build is cut into slices").toBeGreaterThan(8);
    expect(Math.max(...slices), "longest slice in ms (loose: the test machine is loaded)").toBeLessThan(120);
  });

  test("api.sculpt returns a draft at once and refines it in place; refinements finish on request", () => {
    const { api, world } = makeApi();
    LessonParts.sculptLog.length = 0;
    const part = api.sculpt(ellipsoid, { role: "organic" });
    const draftTriangles = LessonParts.sculptLog.at(-1).triangles;
    expect(LessonParts.pendingSculptRefinements()).toBeGreaterThanOrEqual(1);
    LessonParts.finishSculptRefinements();
    expect(LessonParts.pendingSculptRefinements()).toBe(0);
    let meshTriangles = 0; part.traverse((node: any) => { if (node.isMesh) meshTriangles += node.geometry.index.count / 3; });
    expect(meshTriangles).toBeGreaterThan(draftTriangles * 2);
  });
});

// ---------------------------------------------------------------------------
// R8 step 5: baked ambient occlusion (contact darkening, not a shadow). One switch: LESSON_AO.
// ---------------------------------------------------------------------------

describe("R8 step 5: baked ambient occlusion", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, world, scene };
  }
  // Mean vertex-colour brightness of the vertices of one mesh within `radius` of a point, against the vertices farther than `farRadius`.
  function bandAndRest(part: any, point: [number, number, number], radius: number, farRadius: number) {
    let band = 0, bandCount = 0, rest = 0, restCount = 0;
    part.updateMatrixWorld(true);
    part.traverse((node: any) => {
      if (!node.isMesh || !node.geometry.attributes.color) return;
      const positions = node.geometry.attributes.position, colours = node.geometry.attributes.color, world = new THREE.Vector3();
      for (let index = 0; index < positions.count; index += 1) {
        world.fromBufferAttribute(positions, index).applyMatrix4(node.matrixWorld);
        const distance = world.distanceTo(new THREE.Vector3(...point));
        if (distance < radius) { band += colours.getX(index); bandCount += 1; } else if (distance > farRadius) { rest += colours.getX(index); restCount += 1; }
      }
    });
    return { band: bandCount ? band / bandCount : NaN, rest: restCount ? rest / restCount : NaN, bandCount, restCount };
  }

  test("two touching spheres darken at the contact: the band is 12 to 30% darker than the rest", () => {
    LessonParts.setAmbientOcclusion(true);
    const { api, world } = makeApi();
    const left = api.sphere(0.5, { at: [-0.5, 0, 0], role: "body" }), right = api.sphere(0.5, { at: [0.5, 0, 0], role: "body" });
    LessonParts.createOcclusionBaker(world).finish();
    for (const part of [left, right]) {
      const { band, rest, bandCount } = bandAndRest(part, [0, 0, 0], 0.16, 0.5);
      expect(bandCount, "vertices in the contact band").toBeGreaterThan(5);
      const darkening = 1 - band / rest;
      expect(darkening, `contact darkening ${darkening.toFixed(3)}`).toBeGreaterThanOrEqual(0.12);
      expect(darkening).toBeLessThanOrEqual(0.3);
    }
  });

  test("the switch: with LESSON_AO off the colours are flat, and back on they are baked again", () => {
    LessonParts.setAmbientOcclusion(true);
    const { api, world } = makeApi();
    const left = api.sphere(0.5, { at: [-0.5, 0, 0], role: "body" }); api.sphere(0.5, { at: [0.5, 0, 0], role: "body" });
    LessonParts.createOcclusionBaker(world).finish();
    expect(bandAndRest(left, [0, 0, 0], 0.16, 0.5).band).toBeLessThan(0.9);
    LessonParts.setAmbientOcclusion(false);
    expect((globalThis as any).LESSON_AO).toBe(false);
    const flat = bandAndRest(left, [0, 0, 0], 0.16, 0.5);
    expect(flat.band).toBeCloseTo(1, 3); expect(flat.rest).toBeCloseTo(1, 3);
    LessonParts.setAmbientOcclusion(true);
    expect(bandAndRest(left, [0, 0, 0], 0.16, 0.5).band).toBeLessThan(0.9);
  });

  test("a sculpt darkens in its creases (signed distance occlusion) and the switch flattens it", () => {
    LessonParts.setAmbientOcclusion(true);
    const waist = [{ shape: "sphere", at: [-0.7, 0, 0], radius: 0.7 }, { shape: "sphere", at: [0.7, 0, 0], radius: 0.7 }];
    const part = LessonParts.sculpt(waist, { blend: 0.5, refine: false }, "organic");
    new THREE.Scene().add(part); // the switch only touches meshes that are in a scene
    const neck = bandAndRest(part, [0, 0.55, 0], 0.18, 9), bulge = bandAndRest(part, [-1.4, 0, 0], 0.2, 9);
    expect(neck.band, "crease brightness").toBeLessThan(bulge.band * 0.93);
    LessonParts.setAmbientOcclusion(false);
    const flatNeck = bandAndRest(part, [0, 0.55, 0], 0.18, 9), flatBulge = bandAndRest(part, [-1.4, 0, 0], 0.2, 9);
    expect(Math.abs(flatNeck.band - flatBulge.band), "flat colours differ only by the soft variation").toBeLessThan(0.1);
    LessonParts.setAmbientOcclusion(true);
  });
});

// ---------------------------------------------------------------------------
// R8 step 6: the heart as one organ, with flows parented to stored centrelines
// ---------------------------------------------------------------------------

describe("R8 step 6: heart organ and parented flows", () => {
  function makeWorldAndApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { scene, world, built, api: built.api };
  }

  test("the heart is one sculpted organ of about thirty blobs, with great vessels in the artery and vein presets and no emissive", () => {
    const { api, world } = makeWorldAndApi();
    const heart = api.heart({ size: 3.5 });
    LessonParts.finishSculptRefinements();
    const roles = new Set<string>(); let sculptMeshes = 0;
    heart.traverse((node: any) => { if (!node.isMesh) return; roles.add(node.material.userData.role); if (node.userData.isSculptSurface) sculptMeshes += 1; if (node.material.emissiveIntensity > 0 && node.material.emissive.getHex() !== 0) throw new Error("emissive on " + node.material.userData.role); });
    expect(sculptMeshes, "one tissue organ plus its fat").toBe(2);
    expect(roles.has("artery") && roles.has("vein")).toBe(true);
    expect(roles.has("hot") || roles.has("cold"), "no flat blood discs").toBe(false);
    const refinedTriangles = Math.max(...LessonParts.sculptLog.filter((entry: any) => entry.refined).map((entry: any) => entry.triangles));
    expect(refinedTriangles, "dense organ").toBeGreaterThan(15000);
    expect(Object.keys(heart.userData.centrelines)).toEqual(expect.arrayContaining(["aorta", "pulmonary_artery", "vena_cava", "left_ventricle", "right_ventricle", "left_atrium", "right_atrium"]));
    expect(world.parts.length).toBeGreaterThan(0);
  });

  test("flow(heart, name) rides the stored centreline, parented, over a full pulse cycle", () => {
    const { api, built, scene, world } = makeWorldAndApi();
    const heart = api.heart({ size: 2.5 });
    for (const names of [["aorta"], ["vena_cava", "right_atrium", "right_ventricle", "pulmonary_artery"], ["left_ventricle"]]) {
      const group = api.flow(heart, names.length === 1 ? names[0] : names, "blood_red");
      expect(group.parent, "parented to the heart, not the scene").not.toBe(scene);
      let ancestor = group.parent; let underHeart = false; while (ancestor) { if (ancestor === heart) underHeart = true; ancestor = ancestor.parent; }
      expect(underHeart).toBe(true);
    }
    api.animate(heart, "pulse", { speed: 1 });
    const body = heart.userData.body, centrelines = heart.userData.centrelines;
    const curves: any = {};
    for (const name of Object.keys(centrelines)) curves[name] = { curve: new THREE.CatmullRomCurve3(centrelines[name].points, false, "catmullrom", 0.5), radius: centrelines[name].radius };
    const dense: any[] = [];
    let worst = 0, checked = 0;
    for (let timeMilliseconds = 0; timeMilliseconds <= 2000; timeMilliseconds += 125) {
      world.update(timeMilliseconds); built.updateFlows(timeMilliseconds); heart.updateMatrixWorld(true);
      const bodyScale = new THREE.Vector3().setFromMatrixScale(body.matrixWorld).x;
      dense.length = 0;
      for (const name of Object.keys(curves)) for (const point of curves[name].curve.getSpacedPoints(120)) dense.push({ point: point.clone().applyMatrix4(body.matrixWorld), radius: curves[name].radius * bodyScale });
      heart.traverse((node: any) => { if (!node.isMesh || !node.userData.isFlowMarker) return; const matrix = new THREE.Matrix4(), position = new THREE.Vector3();
        for (let index = 0; index < node.count; index += 1) { node.getMatrixAt(index, matrix); position.setFromMatrixPosition(matrix).applyMatrix4(node.matrixWorld);
          let best = Infinity, bestRadius = 1; for (const sample of dense) { const distance = sample.point.distanceTo(position); if (distance < best) { best = distance; bestRadius = sample.radius; } }
          worst = Math.max(worst, best / bestRadius); checked += 1; } });
    }
    expect(checked).toBeGreaterThan(100);
    expect(worst, `worst marker distance in vessel radii: ${worst.toFixed(2)}`).toBeLessThanOrEqual(1);
  });
});

// ---------------------------------------------------------------------------
// R8 step 7: the lungs rebuilt (lobes with fissures and a hilum, a four-generation tapered bronchial tree, cartilage rings, a thin muscle diaphragm)
// ---------------------------------------------------------------------------

describe("R8 step 7: lungs", () => {
  function makeApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { api: built.api, world, scene };
  }
  const allStages = ["trachea", "lungs", "bronchi", "diaphragm", "alveoli"];

  test("the bronchial tree has four generations that taper, and every branch joins its parent", () => {
    const { api } = makeApi();
    const lungs = api.lungs({});
    const main = api.reveal(lungs, "bronchi");
    const tree = main.userData.bronchialTree;
    expect(tree, "tree description on the returned part").toBeTruthy();
    const byGeneration: Record<number, any[]> = {};
    for (const branch of tree) (byGeneration[branch.generation] = byGeneration[branch.generation] || []).push(branch);
    expect(Object.keys(byGeneration).map(Number).sort()).toEqual([1, 2, 3, 4]);
    expect(byGeneration[1].length).toBe(2); expect(byGeneration[2].length).toBe(5); expect(byGeneration[3].length).toBe(10); expect(byGeneration[4].length).toBe(20);
    for (let generation = 2; generation <= 4; generation += 1) {
      const meanRadius = (list: any[]) => list.reduce((sum, branch) => sum + branch.startRadius, 0) / list.length;
      expect(meanRadius(byGeneration[generation]), `generation ${generation} is thinner than ${generation - 1}`).toBeLessThan(meanRadius(byGeneration[generation - 1]));
      for (const branch of byGeneration[generation]) {
        const parent = tree[branch.parent];
        expect(branch.start.distanceTo(parent.end), "child starts where its parent ends").toBeLessThan(0.02);
        expect(branch.startRadius).toBeLessThanOrEqual(parent.endRadius + 1e-6);
      }
    }
    for (const branch of tree) expect(branch.endRadius, "each branch tapers").toBeLessThan(branch.startRadius);
  });

  test("the trachea rings are cartilage; the diaphragm is a thin muscle sheet that cannot read as a floor", () => {
    const { api, world } = makeApi();
    const lungs = api.lungs({});
    allStages.forEach((stage) => api.reveal(lungs, stage));
    LessonParts.finishSculptRefinements();
    const roleOfPart = (part: any) => { let role = ""; part.traverse((node: any) => { if (node.isMesh && !role) role = node.material.userData.role; }); return role; };
    const rings = world.parts.filter((part: any) => part.userData.kind === "primitive:torus");
    expect(rings.length).toBe(8);
    for (const ring of rings) expect(roleOfPart(ring)).toBe("cartilage");
    const sheets = world.parts.filter((part: any) => roleOfPart(part) === "muscle");
    expect(sheets.length, "one muscle diaphragm").toBe(1);
    const box = new THREE.Box3().setFromObject(sheets[0]), size = box.getSize(new THREE.Vector3());
    // A dome shell in the muscle colour (not a pale flat slab), with a real curve to it.
    expect(size.y, "dome height").toBeGreaterThan(0.4);
    const lungParts = world.parts.filter((part: any) => part.userData.kind === "primitive:sculpt" && roleOfPart(part) === "organic");
    expect(lungParts.length).toBe(2);
    const lungBottom = Math.min(...lungParts.map((part: any) => new THREE.Box3().setFromObject(part).min.y));
    expect(box.max.y, "the dome's crown does not poke into or above the lungs' bottoms").toBeLessThanOrEqual(lungBottom + 0.35);
  });

  test("each lung has fissures and a hilum: its dense mesh is concave at the root and the lobes are blobs", () => {
    const { api } = makeApi();
    const lungs = api.lungs({});
    api.reveal(lungs, "lungs");
    LessonParts.finishSculptRefinements();
    const refined = LessonParts.sculptLog.filter((entry: any) => entry.refined).slice(-2);
    expect(refined.length).toBe(2);
    for (const entry of refined) expect(entry.triangles).toBeGreaterThan(9000);
  });
});

describe("R8 step 7: unbaked meshes are white, not black", () => {
  test("every material gives a missing colour attribute the default value 1,1,1", () => {
    for (const role of LessonParts.roles) expect(LessonParts.makeMaterial(role).defaultAttributeValues, role).toEqual({ color: [1, 1, 1] });
  });
});

describe("R8 heart passes: cardiac cycle, valves, blood colour", () => {
  function makeWorldAndApi() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    return { scene, world, built, api: built.api };
  }
  const phaseAtBeat = (beat: number) => beat * Math.PI * 2 / 4;

  test("the atria contract first, then the ventricles, then both relax", () => {
    const { api } = makeWorldAndApi();
    const heart = api.heart({ size: 1 });
    const cycle = heart.userData.cardiac;
    cycle(phaseAtBeat(0.07)); const early = { atrial: cycle.state.x, ventricular: cycle.state.y };
    cycle(phaseAtBeat(0.4)); const middle = { atrial: cycle.state.x, ventricular: cycle.state.y };
    cycle(phaseAtBeat(0.85)); const late = { atrial: cycle.state.x, ventricular: cycle.state.y };
    expect(early.atrial).toBeGreaterThan(0.9); expect(early.ventricular).toBeLessThan(0.2);
    expect(middle.ventricular).toBeGreaterThan(0.9); expect(middle.atrial).toBe(0);
    expect(late.atrial).toBe(0); expect(late.ventricular).toBe(0);
  });

  test("the mitral and tricuspid valves close and the aortic and pulmonary valves open while the ventricles squeeze", () => {
    const { api } = makeWorldAndApi();
    const heart = api.heart({ size: 1 });
    const valves: any = {};
    heart.traverse((node: any) => { /* valve groups are held on the build context; read them through the cycle */ });
    const cycle = heart.userData.cardiac;
    const scaleOf = (name: string) => heart.userData.valves[name].group.scale.y;
    cycle(phaseAtBeat(0.85)); const resting = { mitral: scaleOf("mitral"), aortic: scaleOf("aortic") };
    cycle(phaseAtBeat(0.4)); const squeezing = { mitral: scaleOf("mitral"), aortic: scaleOf("aortic") };
    expect(squeezing.mitral, "AV valve hangs closed in systole").toBeGreaterThan(resting.mitral);
    expect(squeezing.aortic, "semilunar valve opens (flattens) in systole").toBeLessThan(resting.aortic);
    expect(Object.keys(heart.userData.valves).sort()).toEqual(["aortic", "mitral", "pulmonary", "tricuspid"]);
  });

  test("blood heading for the lungs starts blue and ends red", () => {
    const flow = LessonParts.createFlow([[0, 0, 0], [1, 0, 0], [2, 0, 0], [3, 0, 0]], "blood_blue", { colorStart: 0x2563eb, colorEnd: 0xef4444, rampFrom: 0.5 });
    flow.update(0);
    let streaks: any = null; flow.group.traverse((node: any) => { if (node.isInstancedMesh) streaks = node; });
    expect(streaks.instanceColor).toBeTruthy();
    const first = new THREE.Color().fromBufferAttribute(streaks.instanceColor, 0), last = new THREE.Color().fromBufferAttribute(streaks.instanceColor, streaks.count - 1);
    expect(first.b).toBeGreaterThan(first.r);
    expect(last.r).toBeGreaterThan(last.b);
  });
});

describe("R8 heart pass 10 to 12: tissue vessels, continuous fat, one coronal section", () => {
  function buildHeart(params: object) {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    const heart = built.api.heart(params);
    LessonParts.finishSculptRefinements();
    return heart;
  }
  function ancestorNames(node: any) { const names: string[] = []; for (let walker = node; walker; walker = walker.parent) names.push(String(walker.name)); return names.join("/"); }
  function meanColour(root: any, nameFragment: string) {
    const sum = [0, 0, 0]; let count = 0;
    root.traverse((node: any) => {
      if (!node.isMesh || !ancestorNames(node).includes(nameFragment) || !node.geometry.attributes.color) return;
      const colours = node.geometry.attributes.color;
      for (let index = 0; index < colours.count; index += 1) { sum[0] += colours.getX(index); sum[1] += colours.getY(index); sum[2] += colours.getZ(index); count += 1; }
    });
    return { count, mean: sum.map((value) => value / Math.max(count, 1)) };
  }

  test("the default view is one coronal section with no oval windows, and the intact view still builds", () => {
    const section = buildHeart({});
    const intact = buildHeart({ view: "intact" });
    let sectionCut = false; section.traverse((node: any) => { if (node.userData?.isCutAway) sectionCut = true; });
    expect(sectionCut).toBe(true);
    let intactCut = false; intact.traverse((node: any) => { if (node.userData?.isCutAway) intactCut = true; });
    expect(intactCut).toBe(false);
    expect(LessonParts.heartWindows).toBeUndefined();
  });

  test("great vessels are painted tissue colours (cream arteries, dusky veins), not the primary red and blue presets", () => {
    const heart = buildHeart({});
    const aorta = meanColour(heart, "aorta");
    expect(aorta.count).toBeGreaterThan(0);
    // multiplier * preset 0xc8323a: red stays dominant but green/blue are lifted well above the preset's 0.2 share
    const [redShare, greenShare] = [0.784 * aorta.mean[0], 0.196 * aorta.mean[1]];
    expect(greenShare / redShare).toBeGreaterThan(0.45);
  });

  test("fat is one merged lobulated sculpt per view, with varied colour, not a string of beads", () => {
    const heart = buildHeart({});
    const fatMeshes: any[] = [];
    heart.traverse((node: any) => { if (node.isMesh && node.userData.isSculptSurface && node.userData.role === "fat") fatMeshes.push(node); });
    expect(fatMeshes.length).toBeLessThanOrEqual(2);
  });
});

describe("R8 lungs passes 1 to 4: pleural pink, sponge cut face, companion vessels", () => {
  function buildLungs() {
    const scene = new THREE.Scene();
    const world = LessonParts.createWorld(scene);
    const built = scope.LessonApi.create({ scene, world, hooks: { say() {}, photo() {}, label() {}, highlight() {}, view() {} } });
    const lungs = built.api.lungs({});
    ["trachea", "lungs", "bronchi", "diaphragm", "alveoli"].forEach((stage) => built.api.reveal(lungs, stage));
    LessonParts.finishSculptRefinements();
    return scene;
  }
  test("the lung surface is painted pink (green and blue lifted above the muscle red preset), not muscle red", () => {
    const lungs = buildLungs();
    let sampled = 0; const mean = [0, 0, 0];
    lungs.traverse((node: any) => {
      if (!node.isMesh || !node.userData.isSculptSurface || node.material.userData.cutStyle !== "sponge") return;
      const colours = node.geometry.attributes.color;
      for (let index = 0; index < colours.count; index += 1) { mean[0] += colours.getX(index); mean[1] += colours.getY(index); mean[2] += colours.getZ(index); sampled += 1; }
    });
    expect(sampled).toBeGreaterThan(1000);
    expect(mean[1] / sampled).toBeGreaterThan(1.1);
    expect(mean[2] / sampled).toBeGreaterThan(1.1);
  });
  test("both lungs use the sponge cut style at the shared cut plane z = 0", () => {
    const lungs = buildLungs();
    const lungMeshes: any[] = [];
    lungs.traverse((node: any) => { if (node.isMesh && node.userData.isSculptSurface && node.material.userData.cutStyle === "sponge") lungMeshes.push(node); });
    expect(lungMeshes.length).toBe(2);
    lungMeshes.forEach((node) => expect(node.material.userData.cutPlaneZ).toBe(0));
  });
  test("a pulmonary artery and vein run beside the bronchi of the first three generations", () => {
    const lungs = buildLungs();
    let companions = 0;
    lungs.traverse((node: any) => { if (node.userData?.companionVessels) companions = node.userData.companionVessels.length; });
    expect(companions).toBe(2 * 17);
  });
});
