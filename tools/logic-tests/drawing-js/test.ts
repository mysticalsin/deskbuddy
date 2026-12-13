// Logic tests for leanring-buddy/Drawing/deskbuddy-draw.js.
// Run: ~/.bun/bin/bun test tools/logic-tests/drawing-js
//
// The engine is loaded as plain JS text (the same way JavaScriptCore loads it
// in the app) rather than imported as a module.

import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const engineSourcePath = join(import.meta.dir, "../../../leanring-buddy/Drawing/deskbuddy-draw.js");
const engineSource = readFileSync(engineSourcePath, "utf8");
const deskbuddyDraw = new Function(engineSource + "\nreturn deskbuddyDraw;")();

type Mark = {
  kind: string;
  strokes: number[][][];
  anchor: number[] | null;
  frame: number[] | null;
  label: string | null;
  labelPosition: number[] | null;
  labelAlignment: string | null;
  style: { tone: string; opacity: number; lineWidth: number; bandHeight: number | null; tiltDegrees: number | null };
  screenIndex: number | null;
  query?: string | null;
};
type Beat = { text: string; marks: Mark[] };
type RunResult = { beats?: Beat[]; error?: string; line?: number | null };

function runProgram(programSource: string, options?: { seed?: number }): RunResult {
  const resultJSON = deskbuddyDraw.run(programSource, options);
  expect(typeof resultJSON).toBe("string");
  return JSON.parse(resultJSON);
}

function onlyMark(programSource: string): Mark {
  const result = runProgram(programSource);
  expect(result.error).toBeUndefined();
  expect(result.beats!.length).toBe(1);
  expect(result.beats![0].marks.length).toBe(1);
  return result.beats![0].marks[0];
}

function expectEveryPointIsFinite(mark: Mark) {
  for (const stroke of mark.strokes) {
    expect(stroke.length).toBeGreaterThanOrEqual(2);
    for (const point of stroke) {
      expect(point.length).toBe(2);
      expect(Number.isFinite(point[0]) && Number.isFinite(point[1])).toBe(true);
    }
  }
}

describe("primitives", () => {
  test("arrow draws a shaft and two head strokes ending at the target", () => {
    const mark = onlyMark('arrow(100, 100, 400, 300, {label: "save"})');
    expect(mark.kind).toBe("arrow");
    expect(mark.strokes.length).toBe(3);
    expectEveryPointIsFinite(mark);
    const shaft = mark.strokes[0];
    expect(shaft[0]).toEqual([100, 100]);
    expect(shaft[shaft.length - 1]).toEqual([400, 300]);
    expect(mark.label).toBe("save");
    expect(mark.labelPosition).toEqual([100, 100]);
    expect(mark.labelAlignment).toBe("right");
  });

  test("circle loops around its centre at roughly the radius", () => {
    const mark = onlyMark('circle(500, 400, 50, {label: "here"})');
    expect(mark.kind).toBe("circle");
    expect(mark.strokes.length).toBe(1);
    expectEveryPointIsFinite(mark);
    for (const [pointX, pointY] of mark.strokes[0]) {
      const distanceFromCentre = Math.hypot(pointX - 500, pointY - 400);
      expect(distanceFromCentre).toBeGreaterThan(40);
      expect(distanceFromCentre).toBeLessThan(62);
    }
    expect(mark.frame).toEqual([450, 350, 100, 100]);
    expect(mark.label).toBe("here");
  });

  test("box traces its rectangle and labels above it", () => {
    const mark = onlyMark('box(200, 300, 160, 40, {label: "toolbar"})');
    expect(mark.kind).toBe("box");
    expectEveryPointIsFinite(mark);
    expect(mark.frame).toEqual([200, 300, 160, 40]);
    expect(mark.labelAlignment).toBe("above");
    const allX = mark.strokes[0].map((point) => point[0]);
    expect(Math.min(...allX)).toBeLessThan(205);
    expect(Math.max(...allX)).toBeGreaterThan(355);
  });

  test("underline, highlight, check and cross produce strokes", () => {
    const underline = onlyMark("underline(100, 300, 250)");
    expect(underline.kind).toBe("underline");
    expectEveryPointIsFinite(underline);

    const highlight = onlyMark("highlight(10, 20, 300, 24)");
    expect(highlight.kind).toBe("highlight");
    expect(highlight.style.bandHeight).toBe(24);
    expect(highlight.style.opacity).toBeLessThan(1);
    expect(highlight.style.tone).toBe("marker");
    expect(highlight.frame).toEqual([10, 20, 300, 24]);

    const check = onlyMark("check(50, 60)");
    expect(check.kind).toBe("check");
    expect(check.strokes.length).toBe(1);
    expect(check.style.tone).toBe("leaf");

    const cross = onlyMark("cross(50, 60)");
    expect(cross.kind).toBe("cross");
    expect(cross.strokes.length).toBe(2);
    expect(cross.style.tone).toBe("red");
  });

  test("label, point, number and note carry their text", () => {
    const label = onlyMark('label(120, 80, "Inspector")');
    expect(label.kind).toBe("label");
    expect(label.label).toBe("Inspector");
    expect(label.labelAlignment).toBe("center");

    const point = onlyMark('point(640, 400, "run button")');
    expect(point.kind).toBe("point");
    expect(point.anchor).toEqual([640, 400]);
    expect(point.label).toBe("run button");
    expect(point.strokes).toEqual([]);

    const number = onlyMark("number(30, 40, 2)");
    expect(number.kind).toBe("number");
    expect(number.label).toBe("2");

    const note = onlyMark('note(900, 120, "Remember to save first")');
    expect(note.kind).toBe("note");
    expect(note.label).toBe("Remember to save first");
    expect(note.style.tiltDegrees).not.toBeNull();
  });

  test("photo() carries its frame, query and caption", () => {
    const photo = onlyMark('photo(100, 200, 240, 180, "golden gate bridge", "San Francisco")');
    expect(photo.kind).toBe("photo");
    expect(photo.frame).toEqual([100, 200, 240, 180]);
    expect(photo.query).toBe("golden gate bridge");
    expect(photo.label).toBe("San Francisco");
    expect(photo.anchor).toEqual([220, 290]);
    expect(photo.strokes).toEqual([]);
    expect(photo.style.tiltDegrees).not.toBeNull();
    expect(Math.abs(photo.style.tiltDegrees!)).toBeLessThanOrEqual(3);
  });

  test("photo() caption is optional and text is tidied", () => {
    const photo = onlyMark('photo(10, 20, 100, 80, "  red   panda ")');
    expect(photo.query).toBe("red panda");
    expect(photo.label).toBeNull();
  });

  test("photo() rejects bad arguments with a readable error", () => {
    expect(runProgram('photo(10, 20, 0, 80, "cat")').error).toContain("width");
    expect(runProgram('photo(10, 20, 100, -5, "cat")').error).toContain("height");
    expect(runProgram('photo("a", 20, 100, 80, "cat")').error).toContain("x");
    expect(runProgram("photo(10, 20, 100, 80)").error).toContain("query");
    expect(runProgram('photo(10, 20, 100, 80, "   ")').error).toContain("query");
  });

  test("other marks have no query", () => {
    expect(onlyMark("circle(10, 10, 5)").query ?? null).toBeNull();
  });

  test("clear() becomes an ordered clear mark", () => {
    const result = runProgram('say("one"); circle(10, 10, 5); say("two"); clear(); box(1, 1, 5, 5)');
    expect(result.beats![1].marks.map((mark) => mark.kind)).toEqual(["clear", "box"]);
  });

  test("a bare string is accepted as a label", () => {
    expect(onlyMark('circle(10, 10, 5, "save")').label).toBe("save");
  });
});

describe("beats", () => {
  test("say() starts a beat and owns the marks after it", () => {
    const result = runProgram(`
      say("First, open the File menu.");
      circle(30, 10, 20);
      arrow(200, 200, 40, 20);
      say("Then pick Export.");
      box(30, 200, 120, 24, {label: "Export"});
    `);
    expect(result.beats!.map((beat) => beat.text)).toEqual(["First, open the File menu.", "Then pick Export."]);
    expect(result.beats![0].marks.map((mark) => mark.kind)).toEqual(["circle", "arrow"]);
    expect(result.beats![1].marks.map((mark) => mark.kind)).toEqual(["box"]);
  });

  test("marks before the first say() join the first beat", () => {
    const result = runProgram('circle(30, 10, 20); say("Look here."); check(1, 1)');
    expect(result.beats!.length).toBe(1);
    expect(result.beats![0].marks.map((mark) => mark.kind)).toEqual(["circle", "check"]);
  });

  test("a program without say() is one silent beat", () => {
    const result = runProgram("circle(30, 10, 20); cross(5, 5)");
    expect(result.beats).toEqual([expect.objectContaining({ text: "" })]);
    expect(result.beats![0].marks.length).toBe(2);
  });

  test("loops and helpers work like normal JS", () => {
    const result = runProgram('say("Steps"); for (let step = 1; step <= 3; step++) { number(40, step * 50, step); }');
    expect(result.beats![0].marks.map((mark) => mark.label)).toEqual(["1", "2", "3"]);
  });
});

describe("screen selection", () => {
  test("screen(n) sets a zero-based screenIndex on later marks only", () => {
    const result = runProgram('say("a"); circle(1, 1, 5); screen(2); box(1, 1, 5, 5); screen(1); check(1, 1)');
    expect(result.beats![0].marks.map((mark) => mark.screenIndex)).toEqual([null, 1, 0]);
  });

  test("screen() rejects nonsense", () => {
    expect(runProgram("screen(0)").error).toContain("screen(n)");
    expect(runProgram("screen(1.5)").error).toContain("screen(n)");
  });
});

describe("errors", () => {
  test("syntax errors report the broken line", () => {
    const result = runProgram('say("one");\nsay("two");\nvar broken = ;\nsay("three");');
    expect(result.error).toContain("SyntaxError");
    expect(result.line).toBe(3);
  });

  test("an unterminated call reports where it starts", () => {
    const result = runProgram('say("one");\ncircle(10, 10, 5;\nsay("three");');
    expect(result.error).toContain("SyntaxError");
    expect(result.line).toBe(2);
  });

  test("runtime errors report the program line", () => {
    const result = runProgram('say("one");\n\nnull.boom;');
    expect(result.error).toContain("TypeError");
    expect(result.line).toBe(3);
  });

  test("bad DSL arguments explain themselves with the program line", () => {
    const result = runProgram('say("one");\ncircle(10, "ten", 5);');
    expect(result.error).toContain("circle(x, y, radius, {label})");
    expect(result.error).toContain("y must be a number");
    expect(result.line).toBe(2);
  });

  test("runaway mark counts are cut off", () => {
    const result = runProgram("for (let index = 0; index < 1000; index++) { check(index, index); }");
    expect(result.error).toContain("too many marks");
  });
});

describe("determinism", () => {
  const program = 'say("x"); arrow(10, 20, 300, 200); circle(400, 300, 60); box(5, 5, 100, 50); underline(10, 200, 90)';

  test("the same program draws identical paths every time", () => {
    expect(runProgram(program)).toEqual(runProgram(program));
  });

  test("the same explicit seed gives the same paths, a different seed changes them", () => {
    expect(runProgram(program, { seed: 7 })).toEqual(runProgram(program, { seed: 7 }));
    expect(JSON.stringify(runProgram(program, { seed: 7 }))).not.toEqual(JSON.stringify(runProgram(program, { seed: 8 })));
  });

  test("strokes are wobbly, not ruler straight", () => {
    const shaft = onlyMark("arrow(0, 100, 600, 100)").strokes[0];
    const largestSidewaysOffset = Math.max(...shaft.map((point) => Math.abs(point[1] - 100)));
    expect(largestSidewaysOffset).toBeGreaterThan(1);
    expect(largestSidewaysOffset).toBeLessThan(40);
  });
});

describe("sandbox", () => {
  // The app runs programs in a fresh JavaScriptCore context that has no
  // network, timers or native bridges at all. These tests check that the
  // DSL also hides the host's globals when the host does have them (bun).
  test("host globals are not reachable by name", () => {
    const result = runProgram(
      'say([typeof fetch, typeof require, typeof globalThis, typeof process, typeof Bun, typeof Function, typeof console, typeof setTimeout].join(","))'
    );
    expect(result.beats![0].text).toBe("undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined");
  });

  test("`this` does not leak the global object", () => {
    const result = runProgram('say(String(this) + "," + (function () { return typeof this; })())');
    expect(result.beats![0].text).toBe("undefined,undefined");
  });

  test("the Function constructor and eval cannot be reached through objects", () => {
    expect(runProgram('[].constructor.constructor("return fetch")()').error).toContain("TypeError");
    expect(runProgram('(() => 0).constructor("return this")()').error).toContain("TypeError");
    expect(runProgram('(async function () {}).constructor("return this")').error).toContain("TypeError");
    expect(runProgram('eval("1")').error).toContain("TypeError");
    expect(runProgram('(0, eval)("this")').error).toContain("TypeError");
  });

  test("a program cannot close the wrapper function and run at global scope", () => {
    expect(runProgram('}); fetch("https://example.com"); (function () {').error).toContain("SyntaxError");
    expect(JSON.parse(deskbuddyDraw.prepare("})\n(function () {")).error).toContain("SyntaxError");
  });

  test("prepare() + runPrepared() match run()", () => {
    const program = 'say("x"); circle(10, 10, 5)';
    const prepared = JSON.parse(deskbuddyDraw.prepare(program));
    const programFunction = (0, eval)(prepared.wrapperSource);
    expect(JSON.parse(deskbuddyDraw.runPrepared(programFunction, program))).toEqual(runProgram(program));
  });

  test("dynamic import is refused", () => {
    const result = runProgram('say("x");\nimport("fs")');
    expect(result.error).toContain("import()");
    expect(result.line).toBe(2);
  });

  test("the host's own globals are restored after a run", () => {
    runProgram('say("x")');
    runProgram("throw new Error('x')");
    expect(typeof eval).toBe("function");
    expect((() => 0).constructor).toBe(Function);
    expect(typeof globalThis.fetch).toBe("function");
  });
});
