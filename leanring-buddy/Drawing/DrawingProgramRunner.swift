//
//  DrawingProgramRunner.swift
//  leanring-buddy
//
//  Runs a model-written drawing program through deskbuddy-draw.js inside
//  JavaScriptCore and decodes the resulting beats.
//
//  Safety: every program gets a brand-new JSContext (in its own virtual
//  machine) that contains only the drawing engine. Nothing from the host is
//  exposed: no native callbacks, no network, no timers, no file access.
//  Execution is capped at 500 ms. When the private-but-exported
//  JSContextGroupSetExecutionTimeLimit is available, JavaScriptCore itself
//  terminates a runaway program; either way the caller stops waiting at the
//  deadline and abandons the background run.
//

import Darwin
import Foundation
import JavaScriptCore

nonisolated final class DrawingProgramRunner: Sendable {

    enum RunOutcome: Equatable, Sendable {
        case beats([DrawingBeat])
        /// The program had a syntax or runtime error; `line` is 1-based in the program.
        case programError(message: String, line: Int?)
        case timedOut
        /// The engine itself could not be loaded or returned something unreadable.
        case engineFailure(String)
    }

    static let executionTimeLimit: TimeInterval = 0.5
    static let engineResourceName = "deskbuddy-draw"

    private let engineSource: String

    init(engineSource: String) {
        self.engineSource = engineSource
    }

    /// Loads deskbuddy-draw.js from the app bundle (synchronized folders copy it as a resource).
    static func loadingEngineFromBundle(_ bundle: Bundle = .main) -> DrawingProgramRunner? {
        let engineURL = bundle.url(forResource: engineResourceName, withExtension: "js")
            ?? bundle.url(forResource: engineResourceName, withExtension: "js", subdirectory: "Drawing")
        guard let engineURL, let engineSource = try? String(contentsOf: engineURL, encoding: .utf8) else {
            return nil
        }
        return DrawingProgramRunner(engineSource: engineSource)
    }

    /// Runs the program on a background thread and returns within roughly the time limit.
    func run(programSource: String, seed: UInt32? = nil) async -> RunOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.runBlockingWithDeadline(programSource: programSource, seed: seed))
            }
        }
    }

    /// Blocks the calling thread (never call it on the main thread) until the
    /// program finishes or the deadline passes.
    func runBlockingWithDeadline(programSource: String, seed: UInt32? = nil) -> RunOutcome {
        let outcomeBox = DrawingRunOutcomeBox()
        let finishedSignal = DispatchSemaphore(value: 0)
        let engineSource = self.engineSource

        // A dedicated thread per run: if JavaScriptCore cannot terminate a
        // runaway program, only that abandoned thread keeps spinning.
        let executionThread = Thread {
            outcomeBox.store(Self.evaluate(programSource: programSource, seed: seed, engineSource: engineSource))
            finishedSignal.signal()
        }
        executionThread.name = "deskbuddy.drawing-program"
        executionThread.stackSize = 4 * 1024 * 1024
        executionThread.start()

        // A small grace period on top of the limit covers context creation
        // and loading the engine, which happen before the program starts.
        let deadline = DispatchTime.now() + Self.executionTimeLimit + 0.25
        if finishedSignal.wait(timeout: deadline) == .timedOut {
            return .timedOut
        }
        return outcomeBox.load() ?? .engineFailure("no result")
    }

    // MARK: - Evaluation

    private static func evaluate(programSource: String, seed: UInt32?, engineSource: String) -> RunOutcome {
        guard let virtualMachine = JSVirtualMachine(), let context = JSContext(virtualMachine: virtualMachine) else {
            return .engineFailure("could not create a JavaScript context")
        }

        var lastExceptionDescription: String?
        context.exceptionHandler = { _, exception in
            lastExceptionDescription = exception?.toString()
        }

        let didInstallEngineTimeLimit = installExecutionTimeLimit(on: context, seconds: executionTimeLimit)

        context.evaluateScript(engineSource, withSourceURL: URL(string: "deskbuddy-draw.js"))
        guard lastExceptionDescription == nil,
              let engine = context.objectForKeyedSubscript("deskbuddyDraw"),
              engine.isObject else {
            return .engineFailure("engine failed to load: \(lastExceptionDescription ?? "deskbuddyDraw missing")")
        }

        // Step 1: the engine checks the program and hands back a wrapper
        // function source (or a syntax error with its line).
        guard let preparedJSON = engine.invokeMethod("prepare", withArguments: [programSource])?.toString(),
              let preparedData = preparedJSON.data(using: .utf8),
              let prepared = try? JSONDecoder().decode(PreparedProgram.self, from: preparedData) else {
            return .engineFailure("engine could not prepare the program: \(lastExceptionDescription ?? "bad JSON")")
        }
        if let errorMessage = prepared.error {
            return .programError(message: errorMessage, line: prepared.line)
        }
        guard let wrapperSource = prepared.wrapperSource else {
            return .engineFailure("engine returned no wrapper source")
        }

        // Step 2: evaluate the wrapper with a source URL. JavaScriptCore only
        // records line positions for code evaluated this way, which is how
        // runtime errors get mapped back to the program's lines.
        let programFunction = context.evaluateScript(wrapperSource, withSourceURL: URL(string: "deskbuddy-program.js"))
        if let lastExceptionDescription {
            return .engineFailure("wrapper failed to compile: \(lastExceptionDescription)")
        }

        // Step 3: run it with the drawing functions.
        var runArguments: [Any] = [programFunction as Any, programSource]
        if let seed {
            runArguments.append(["seed": NSNumber(value: seed)])
        }
        let resultValue = engine.invokeMethod("runPrepared", withArguments: runArguments)

        if let lastExceptionDescription {
            // The engine catches program errors itself, so an exception here
            // means JavaScriptCore stopped the run (the time limit).
            if didInstallEngineTimeLimit && lastExceptionDescription.lowercased().contains("terminated") {
                return .timedOut
            }
            return .engineFailure(lastExceptionDescription)
        }
        guard let resultValue, resultValue.isString, let resultJSON = resultValue.toString() else {
            return .engineFailure("engine returned no JSON")
        }
        return decodeEngineResult(resultJSON)
    }

    static func decodeEngineResult(_ resultJSON: String) -> RunOutcome {
        guard let resultData = resultJSON.data(using: .utf8),
              let engineResult = try? JSONDecoder().decode(EngineResult.self, from: resultData) else {
            return .engineFailure("could not decode engine result")
        }
        if let errorMessage = engineResult.error {
            return .programError(message: errorMessage, line: engineResult.line)
        }
        return .beats(engineResult.beats ?? [])
    }

    private struct PreparedProgram: Decodable {
        let wrapperSource: String?
        let error: String?
        let line: Int?
    }

    private struct EngineResult: Decodable {
        let beats: [DrawingBeat]?
        let error: String?
        let line: Int?
    }

    // MARK: - JavaScriptCore Time Limit Bridge

    /// `JSContextGroupSetExecutionTimeLimit(group, limit, callback, context)`
    /// lives in JSContextRefPrivate.h, so it is looked up at runtime instead
    /// of linked. With a NULL callback the script is terminated
    /// unconditionally once the limit is exceeded.
    private typealias SetExecutionTimeLimitFunction = @convention(c) (
        OpaquePointer?, Double, UnsafeRawPointer?, UnsafeMutableRawPointer?
    ) -> Void

    private static func installExecutionTimeLimit(on context: JSContext, seconds: TimeInterval) -> Bool {
        let defaultSymbolSearchHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbolAddress = dlsym(defaultSymbolSearchHandle, "JSContextGroupSetExecutionTimeLimit"),
              let globalContextReference = context.jsGlobalContextRef else {
            return false
        }
        let setExecutionTimeLimit = unsafeBitCast(symbolAddress, to: SetExecutionTimeLimitFunction.self)
        setExecutionTimeLimit(JSContextGetGroup(globalContextReference), seconds, nil, nil)
        return true
    }
}

/// Hands the result from the execution thread to the waiting thread.
nonisolated private final class DrawingRunOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: DrawingProgramRunner.RunOutcome?

    func store(_ newOutcome: DrawingProgramRunner.RunOutcome) {
        lock.lock()
        outcome = newOutcome
        lock.unlock()
    }

    func load() -> DrawingProgramRunner.RunOutcome? {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }
}
