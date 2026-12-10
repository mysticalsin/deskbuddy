//
//  AgentHarnessProcess.swift
//  leanring-buddy
//
//  Launches and supervises the local agent harness (the Bun job runner).
//  The harness prints `{"ready":true,"port":N}` as its first stdout line and
//  exits when its stdin closes, so this keeps a stdin pipe open for as long
//  as the harness should live; if Deskbuddy itself dies, the pipe closes and
//  the harness follows. A crash is restarted with backoff (1, 2, 4 … 30 s).
//
//  Overrides (UserDefaults):
//  - `HarnessExecutablePath`: the harness binary, or a `.ts` entry point run
//    with `bun run`. Default `~/Library/Application Support/Deskbuddy/bin/deskbuddy-harness`.
//  - `BunExecutablePath`: Bun for `.ts` entry points. Default `~/.bun/bin/bun`.
//

import Foundation

@MainActor
final class AgentHarnessProcess {

    enum HarnessProcessError: LocalizedError, Equatable {
        case executableMissing(path: String)
        case bunMissing(path: String)
        case launchFailed(message: String)
        case readyLineTimedOut
        case exitedBeforeReady
        case stopped

        var errorDescription: String? {
            switch self {
            case .executableMissing(let path):
                return "The agent helper isn't installed at \(path). Run scripts/build-harness.sh --install"
            case .bunMissing(let path):
                return "Bun isn't installed at \(path), so the agent helper's TypeScript entry point can't run. Install Bun or set BunExecutablePath."
            case .launchFailed(let message):
                return "Couldn't start the agent helper: \(message)"
            case .readyLineTimedOut:
                return "The agent helper didn't report ready within 10 seconds."
            case .exitedBeforeReady:
                return "The agent helper quit while starting up."
            case .stopped:
                return "The agent helper was stopped."
            }
        }
    }

    enum State: Equatable {
        case stopped
        case starting
        case running(AgentHarnessConnection)
        case waitingToRestart(delaySeconds: Double)
        case failed(message: String)
    }

    static let harnessExecutablePathDefaultsKey = "HarnessExecutablePath"
    static let bunExecutablePathDefaultsKey = "BunExecutablePath"
    static let readyLineTimeoutSeconds: Double = 10
    /// A harness that stayed up this long before crashing restarts quickly
    /// again (the backoff counter resets).
    static let stableUptimeSecondsBeforeBackoffReset: Double = 60

    static var deskbuddyApplicationSupportURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deskbuddy", isDirectory: true)
    }

    static var harnessStateDirectoryURL: URL {
        deskbuddyApplicationSupportURL
            .appendingPathComponent("AgentHarness", isDirectory: true)
            .appendingPathComponent("h1-local", isDirectory: true)
    }

    static var configuredHarnessExecutablePath: String {
        if let overridePath = UserDefaults.standard.string(forKey: harnessExecutablePathDefaultsKey),
           !overridePath.trimmingCharacters(in: .whitespaces).isEmpty {
            return (overridePath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        }
        return deskbuddyApplicationSupportURL
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("deskbuddy-harness", isDirectory: false)
            .path
    }

    static var configuredBunExecutablePath: String {
        if let overridePath = UserDefaults.standard.string(forKey: bunExecutablePathDefaultsKey),
           !overridePath.trimmingCharacters(in: .whitespaces).isEmpty {
            return (overridePath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        }
        return (("~/.bun/bin/bun") as NSString).expandingTildeInPath
    }

    /// 32 random bytes as hex; the same token survives restarts.
    let token: String = AgentHarnessProcess.makeBearerToken()

    private(set) var state: State = .stopped {
        didSet {
            if state != oldValue {
                onStateChange?(state)
            }
        }
    }

    /// Called on the main actor whenever `state` changes.
    var onStateChange: ((State) -> Void)?

    var baseURL: URL? {
        if case .running(let connection) = state {
            return connection.baseURL
        }
        return nil
    }

    var connection: AgentHarnessConnection? {
        if case .running(let connection) = state {
            return connection
        }
        return nil
    }

    private var runningHarnessProcess: Process?
    /// Kept open on purpose: closing it tells the harness to exit.
    private var harnessStandardInputPipe: Pipe?
    private var startupTask: Task<AgentHarnessConnection, Error>?
    private var startupGeneration = 0
    private var isHarnessWanted = false
    private var restartAttemptNumber = 0
    private var harnessReadyDate: Date?

    // MARK: - Public API

    /// Starts the harness in the background if it isn't running.
    func start() {
        Task { _ = try? await ensureRunning() }
    }

    /// The running harness's connection, launching it (or waiting for a
    /// launch or scheduled restart in progress) when needed.
    func ensureRunning() async throws -> AgentHarnessConnection {
        isHarnessWanted = true
        if let connection {
            return connection
        }
        if let startupTask {
            return try await startupTask.value
        }
        return try await makeStartupTask(delayBeforeLaunchSeconds: 0).value
    }

    func stop() {
        isHarnessWanted = false
        startupTask?.cancel()
        startupTask = nil
        startupGeneration += 1
        restartAttemptNumber = 0
        terminateRunningHarness()
        state = .stopped
    }

    // MARK: - Launch

    /// Creates the one in-flight launch that every `ensureRunning()` caller
    /// awaits. The generation check keeps an older launch that finishes late
    /// from clearing a newer one (a restart scheduled while it failed).
    private func makeStartupTask(delayBeforeLaunchSeconds: Double) -> Task<AgentHarnessConnection, Error> {
        startupGeneration += 1
        let generationOfThisStartup = startupGeneration
        let newStartupTask = Task {
            defer {
                if self.startupGeneration == generationOfThisStartup {
                    self.startupTask = nil
                }
            }
            if delayBeforeLaunchSeconds > 0 {
                try await Task.sleep(for: .seconds(delayBeforeLaunchSeconds))
                guard self.isHarnessWanted else { throw HarnessProcessError.stopped }
            }
            return try await self.launchAndWaitForReadyLine()
        }
        startupTask = newStartupTask
        return newStartupTask
    }

    private func launchAndWaitForReadyLine() async throws -> AgentHarnessConnection {
        state = .starting

        do {
            let connection = try await launchHarnessProcess()
            harnessReadyDate = Date()
            state = .running(connection)
            return connection
        } catch {
            if case .starting = state {
                state = .failed(message: error.localizedDescription)
            }
            throw error
        }
    }

    private func launchHarnessProcess() async throws -> AgentHarnessConnection {
        let harnessExecutablePath = Self.configuredHarnessExecutablePath
        let bunExecutablePath = Self.configuredBunExecutablePath
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: harnessExecutablePath) else {
            throw HarnessProcessError.executableMissing(path: harnessExecutablePath)
        }
        let launchCommand = AgentHarnessLaunchCommand.resolve(
            harnessExecutablePath: harnessExecutablePath,
            bunExecutablePath: bunExecutablePath
        )
        if launchCommand.executablePath == bunExecutablePath && !fileManager.isExecutableFile(atPath: bunExecutablePath) {
            throw HarnessProcessError.bunMissing(path: bunExecutablePath)
        }
        guard fileManager.isExecutableFile(atPath: launchCommand.executablePath) else {
            throw HarnessProcessError.launchFailed(message: "\(launchCommand.executablePath) is not executable.")
        }

        try? fileManager.createDirectory(at: Self.harnessStateDirectoryURL, withIntermediateDirectories: true)

        let harnessProcess = Process()
        harnessProcess.executableURL = URL(fileURLWithPath: launchCommand.executablePath)
        harnessProcess.arguments = launchCommand.arguments
        harnessProcess.currentDirectoryURL = URL(fileURLWithPath: harnessExecutablePath).deletingLastPathComponent()

        var harnessEnvironment = ProcessInfo.processInfo.environment
        harnessEnvironment["DESKBUDDY_HARNESS_TOKEN"] = token
        harnessEnvironment["DESKBUDDY_HARNESS_STATE"] = Self.harnessStateDirectoryURL.path
        harnessProcess.environment = harnessEnvironment

        let standardInputPipe = Pipe()
        let standardOutputPipe = Pipe()
        let standardErrorPipe = Pipe()
        harnessProcess.standardInput = standardInputPipe
        harnessProcess.standardOutput = standardOutputPipe
        harnessProcess.standardError = standardErrorPipe

        let readyLineReader = AgentHarnessReadyLineReader()
        standardOutputPipe.fileHandleForReading.readabilityHandler = { @Sendable fileHandle in
            let availableData = fileHandle.availableData
            if availableData.isEmpty {
                fileHandle.readabilityHandler = nil
            }
            readyLineReader.consume(availableData)
        }
        // Drained so a chatty harness never blocks on a full stderr pipe.
        standardErrorPipe.fileHandleForReading.readabilityHandler = { @Sendable fileHandle in
            let availableData = fileHandle.availableData
            if availableData.isEmpty {
                fileHandle.readabilityHandler = nil
                return
            }
            #if DEBUG
            if let errorText = String(data: availableData, encoding: .utf8) {
                print("🧰 Agent harness stderr: \(errorText.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            #endif
        }

        harnessProcess.terminationHandler = { @Sendable [weak self] terminatedProcess in
            let terminationStatus = terminatedProcess.terminationStatus
            readyLineReader.failIfStillWaiting(with: HarnessProcessError.exitedBeforeReady)
            Task { @MainActor [weak self] in
                self?.handleHarnessTermination(of: terminatedProcess, terminationStatus: terminationStatus)
            }
        }

        do {
            try harnessProcess.run()
        } catch {
            throw HarnessProcessError.launchFailed(message: error.localizedDescription)
        }
        runningHarnessProcess = harnessProcess
        harnessStandardInputPipe = standardInputPipe

        let readyLineTimeoutTask = Task {
            try? await Task.sleep(for: .seconds(Self.readyLineTimeoutSeconds))
            readyLineReader.failIfStillWaiting(with: HarnessProcessError.readyLineTimedOut)
        }
        defer { readyLineTimeoutTask.cancel() }

        do {
            let harnessPort = try await readyLineReader.waitForPort()
            guard let harnessBaseURL = URL(string: "http://127.0.0.1:\(harnessPort)") else {
                throw HarnessProcessError.launchFailed(message: "invalid port \(harnessPort)")
            }
            return AgentHarnessConnection(baseURL: harnessBaseURL, bearerToken: token)
        } catch {
            // A harness that never became ready is not reusable.
            if harnessProcess.isRunning {
                harnessProcess.terminate()
            }
            throw error
        }
    }

    // MARK: - Crash handling

    private func handleHarnessTermination(of terminatedProcess: Process, terminationStatus: Int32) {
        // A process replaced by a newer launch, or one we stopped on purpose.
        guard terminatedProcess === runningHarnessProcess else { return }
        runningHarnessProcess = nil
        harnessStandardInputPipe = nil

        guard isHarnessWanted else {
            state = .stopped
            return
        }

        if let harnessReadyDate,
           Date().timeIntervalSince(harnessReadyDate) >= Self.stableUptimeSecondsBeforeBackoffReset {
            restartAttemptNumber = 0
        }
        harnessReadyDate = nil
        restartAttemptNumber += 1
        let restartDelaySeconds = AgentHarnessRestartBackoff.delaySeconds(forRestartAttemptNumber: restartAttemptNumber)
        print("🧰 Agent harness exited with status \(terminationStatus); restarting in \(Int(restartDelaySeconds)) s")

        // The pending launch is the startup task, so callers of
        // `ensureRunning()` during the backoff wait for it instead of
        // launching a second harness.
        state = .waitingToRestart(delaySeconds: restartDelaySeconds)
        _ = makeStartupTask(delayBeforeLaunchSeconds: restartDelaySeconds)
    }

    private func terminateRunningHarness() {
        guard let harnessProcess = runningHarnessProcess else { return }
        runningHarnessProcess = nil
        // Closing stdin is the harness's clean shutdown signal; terminate is
        // the fallback if it is still around shortly after.
        try? harnessStandardInputPipe?.fileHandleForWriting.close()
        harnessStandardInputPipe = nil
        Task {
            try? await Task.sleep(for: .seconds(2))
            if harnessProcess.isRunning {
                harnessProcess.terminate()
            }
        }
    }

    private static func makeBearerToken() -> String {
        var systemRandomNumberGenerator = SystemRandomNumberGenerator()
        return (0..<32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &systemRandomNumberGenerator)) }
            .joined()
    }
}

/// Collects harness stdout until the ready line arrives, from the pipe's
/// background thread, and hands the port to one waiting caller.
private nonisolated final class AgentHarnessReadyLineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var bufferedOutput = Data()
    private var resolvedResult: Result<Int, Error>?
    private var waitingContinuation: CheckedContinuation<Int, Error>?

    func consume(_ outputData: Data) {
        lock.lock()
        if outputData.isEmpty {
            lock.unlock()
            failIfStillWaiting(with: AgentHarnessProcess.HarnessProcessError.exitedBeforeReady)
            return
        }
        guard resolvedResult == nil else {
            lock.unlock()
            #if DEBUG
            if let logText = String(data: outputData, encoding: .utf8) {
                print("🧰 Agent harness: \(logText.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            #endif
            return
        }
        bufferedOutput.append(outputData)
        var foundPort: Int?
        while let newlineIndex = bufferedOutput.firstIndex(of: UInt8(ascii: "\n")) {
            let lineData = bufferedOutput[bufferedOutput.startIndex..<newlineIndex]
            bufferedOutput.removeSubrange(bufferedOutput.startIndex...newlineIndex)
            if let lineText = String(data: lineData, encoding: .utf8),
               let port = AgentHarnessReadyLineParser.port(fromReadyLine: lineText) {
                foundPort = port
                break
            }
        }
        lock.unlock()
        if let foundPort {
            resolve(with: .success(foundPort))
        }
    }

    func failIfStillWaiting(with error: Error) {
        resolve(with: .failure(error))
    }

    func waitForPort() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let resolvedResult {
                lock.unlock()
                continuation.resume(with: resolvedResult)
                return
            }
            waitingContinuation = continuation
            lock.unlock()
        }
    }

    /// First result wins; later ones are ignored.
    private func resolve(with result: Result<Int, Error>) {
        lock.lock()
        guard resolvedResult == nil else {
            lock.unlock()
            return
        }
        resolvedResult = result
        bufferedOutput.removeAll()
        let continuationToResume = waitingContinuation
        waitingContinuation = nil
        lock.unlock()
        continuationToResume?.resume(with: result)
    }
}
