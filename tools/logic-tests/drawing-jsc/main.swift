// JavaScriptCore smoke test for leanring-buddy/Drawing/deskbuddy-draw.js.
// Proves the engine works in JSC itself (as in the app), not only in bun:
// 1. raw JSContext: load the engine, run a sample program, print the beat count
// 2. DrawingProgramRunner: decoded beats, error lines and the 500 ms watchdog
// Compiled by tools/logic-tests/run.sh together with the files in sources.txt.

import Foundation
import JavaScriptCore

var failureCount = 0
func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description)")
        failureCount += 1
    }
}

let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let engineURL = repositoryRoot.appendingPathComponent("leanring-buddy/Drawing/deskbuddy-draw.js")
guard let engineSource = try? String(contentsOf: engineURL, encoding: .utf8) else {
    print("FAIL could not read \(engineURL.path)")
    exit(1)
}

let sampleProgram = """
say("This is the save button.");
circle(1100, 42, 24, {label: "save"});
say("And this arrow shows where the export menu lives.");
arrow(800, 300, 1040, 60, {label: "export"});
note(900, 400, "Tip: cmd+S saves too");
"""

// MARK: 1. Raw JSContext

print("== raw JSContext")
let rawContext = JSContext()!
var rawException: String?
rawContext.exceptionHandler = { _, exception in rawException = exception?.toString() }
rawContext.evaluateScript(engineSource)
let rawResultJSON = rawContext.objectForKeyedSubscript("deskbuddyDraw")
    .invokeMethod("run", withArguments: [sampleProgram])?.toString() ?? ""
let rawResult = (try? JSONSerialization.jsonObject(with: Data(rawResultJSON.utf8))) as? [String: Any]
let rawBeats = rawResult?["beats"] as? [[String: Any]] ?? []
print("JSON beat count: \(rawBeats.count)")
check(rawException == nil, "engine loads without exceptions (\(rawException ?? "none"))")
check(rawBeats.count == 2, "sample program yields 2 beats")

let typeProbeJSON = rawContext.objectForKeyedSubscript("deskbuddyDraw")
    .invokeMethod("run", withArguments: ["say([typeof fetch, typeof XMLHttpRequest, typeof globalThis, typeof setTimeout].join(','))"])?.toString() ?? ""
check(typeProbeJSON.contains("undefined,undefined,undefined,undefined"), "no host globals reachable in JSC: \(typeProbeJSON)")

// MARK: 2. DrawingProgramRunner

print("== DrawingProgramRunner")
let runner = DrawingProgramRunner(engineSource: engineSource)

switch runner.runBlockingWithDeadline(programSource: sampleProgram) {
case .beats(let beats):
    check(beats.count == 2, "runner decodes 2 beats")
    check(beats[0].marks.first?.kind == .circle, "first mark is a circle")
    check(beats[1].marks.map(\.kind) == [.arrow, .note], "second beat holds arrow + note")
    check((beats[1].marks.first?.strokes.count ?? 0) == 3, "arrow has shaft + two head strokes")
default:
    check(false, "runner returned beats for the sample program")
}

let firstRun = runner.runBlockingWithDeadline(programSource: sampleProgram)
let secondRun = runner.runBlockingWithDeadline(programSource: sampleProgram)
check(firstRun == secondRun, "same program, same paths across fresh contexts")

switch runner.runBlockingWithDeadline(programSource: "say(\"a\");\nvar broken = ;") {
case .programError(let message, let line):
    check(message.contains("SyntaxError") && line == 2, "syntax error reported on line 2 (\(message), line \(line.map(String.init) ?? "nil"))")
default:
    check(false, "syntax error is a programError")
}

switch runner.runBlockingWithDeadline(programSource: "say(\"a\");\n\ncircle(1, 2);") {
case .programError(let message, let line):
    check(line == 3, "runtime error reported on line 3 (\(message), line \(line.map(String.init) ?? "nil"))")
default:
    check(false, "runtime error is a programError")
}

switch runner.runBlockingWithDeadline(programSource: "}); globalThis.leaked = 1; (function () {") {
case .programError(let message, _):
    check(message.contains("SyntaxError"), "a program cannot close the wrapper and escape (\(message))")
default:
    check(false, "a program cannot close the wrapper and escape")
}

let loopStartTime = Date()
let infiniteLoopOutcome = runner.runBlockingWithDeadline(programSource: "say(\"spin\"); while (true) {}")
let loopElapsedSeconds = Date().timeIntervalSince(loopStartTime)
check(infiniteLoopOutcome == .timedOut, "infinite loop times out")
check(loopElapsedSeconds < 1.0, String(format: "watchdog returns in %.2f s (< 1.0 s)", loopElapsedSeconds))

// Afterwards the runner still works (the abandoned run did not wedge anything).
if case .beats(let beats) = runner.runBlockingWithDeadline(programSource: "say(\"after\"); check(5, 5)") {
    check(beats.count == 1, "runner still works after a timeout")
} else {
    check(false, "runner still works after a timeout")
}

if failureCount > 0 {
    print("drawing-jsc: \(failureCount) FAILED")
    exit(1)
}
print("drawing-jsc: all checks passed")
