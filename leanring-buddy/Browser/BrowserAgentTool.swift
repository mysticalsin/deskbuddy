//
//  BrowserAgentTool.swift
//  leanring-buddy
//
//  The agent-facing `browser` tool (contract §2.1), served on
//  `/mcp/agent/<jobId>`. Validates the call, answers `status` itself, fills
//  the turn metadata from the calling job, sends the command through
//  `BrowserBridge`, and shapes the result: screenshots become image content
//  (and a saved JPEG with `save:true`), uploads are checked against the job
//  workspace and staged in chunks first, errors carry a classification code.
//
//  The job comes from a provider closure rather than `AgentJobsController`,
//  so the logic tests can drive this class without AppKit.
//

import Foundation

@MainActor
final class BrowserAgentTool {
    let bridge: BrowserBridge
    /// The calling job's title, turn number, progress line and workspace;
    /// nil when the job is unknown.
    let jobContextProvider: (_ jobID: String) -> BrowserJobContext?
    /// Contract timeouts by default; the logic tests pass shorter ones.
    let timeoutSecondsForOperation: (_ operation: String) -> Double

    init(
        bridge: BrowserBridge,
        jobContextProvider: @escaping (_ jobID: String) -> BrowserJobContext?,
        timeoutSecondsForOperation: @escaping (_ operation: String) -> Double = BrowserAgentToolLogic.timeoutSeconds(forOperation:)
    ) {
        self.bridge = bridge
        self.jobContextProvider = jobContextProvider
        self.timeoutSecondsForOperation = timeoutSecondsForOperation
    }

    /// The MCP tool definition for one job's endpoint.
    nonisolated static func toolDefinition(jobID: String, browserAgentTool: BrowserAgentTool) -> LocalMCPToolDefinition {
        LocalMCPToolDefinition(
            name: "browser",
            description: BrowserAgentToolLogic.toolDescription,
            inputSchema: BrowserAgentToolLogic.inputSchema,
            handler: { toolArguments in
                await browserAgentTool.handle(jobID: jobID, arguments: toolArguments)
            }
        )
    }

    func handle(jobID: String, arguments: LocalMCPJSONValue) async -> LocalMCPToolResult {
        let operation: String
        let parameters: [String: LocalMCPJSONValue]
        switch BrowserAgentToolLogic.validate(arguments: arguments) {
        case .invalid(let message):
            return .failure(message)
        case .valid(let validOperation, let validParameters):
            operation = validOperation
            parameters = validParameters
        }

        if operation == "status" {
            return .success(bridge.statusResult())
        }

        guard let jobContext = jobContextProvider(jobID) else {
            return .failure("This browser tool belongs to job \(jobID), which Deskbuddy no longer knows.")
        }
        guard bridge.isConnectedNow else {
            return BrowserAgentToolLogic.classifiedFailure(BrowserAgentToolLogic.notConnectedMessage)
        }

        let taskID = bridge.taskID(forJobID: jobID, turnNumber: jobContext.turnNumber)
        if let stopReason = bridge.stopReason(taskID: taskID) {
            return BrowserAgentToolLogic.classifiedFailure(BrowserAgentToolLogic.accessStoppedMessage(reason: stopReason))
        }

        switch operation {
        case "upload":
            return await performUpload(parameters: parameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
        case "screenshot":
            return await performScreenshot(parameters: parameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
        default:
            let commandOutcome = await sendTaskCommand(operation: operation, parameters: parameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
            return toolResult(for: commandOutcome, operation: operation)
        }
    }

    // MARK: - Commands

    private func sendTaskCommand(
        operation: String,
        parameters: [String: LocalMCPJSONValue],
        taskID: String,
        jobID: String,
        jobContext: BrowserJobContext
    ) async -> BrowserBridge.CommandOutcome {
        bridge.markBrowserUsed(jobID: jobID, taskID: taskID)
        let timeoutSeconds = timeoutSecondsForOperation(operation)
        let commandOutcome = await bridge.sendCommand(operation: operation, taskID: taskID, timeoutSeconds: timeoutSeconds) { commandID in
            BrowserAgentToolLogic.makeCommand(
                commandID: commandID,
                operation: operation,
                parameters: parameters,
                taskID: taskID,
                jobID: jobID,
                jobContext: jobContext
            )
        }
        if commandOutcome == .timedOut {
            // Contract §2.1: a timeout ends the turn's browser access. The
            // extension only detaches (no tidy), and later calls this turn
            // fail fast with access_stopped.
            bridge.end(task: taskID, tidy: false, reason: "the browser did not answer in time")
        }
        return commandOutcome
    }

    private func toolResult(for commandOutcome: BrowserBridge.CommandOutcome, operation: String) -> LocalMCPToolResult {
        switch commandOutcome {
        case .result(let resultValue):
            return .success(resultValue)
        case .failure(let message):
            return BrowserAgentToolLogic.classifiedFailure(message)
        case .timedOut:
            return BrowserAgentToolLogic.classifiedFailure(
                BrowserAgentToolLogic.timeoutMessage(operation: operation, timeoutSeconds: timeoutSecondsForOperation(operation))
            )
        }
    }

    // MARK: - Screenshot

    private func performScreenshot(
        parameters: [String: LocalMCPJSONValue],
        taskID: String,
        jobID: String,
        jobContext: BrowserJobContext
    ) async -> LocalMCPToolResult {
        let shouldSaveScreenshot = parameters["save"]?.boolValue == true
        let commandOutcome = await sendTaskCommand(operation: "screenshot", parameters: parameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
        guard case .result(let resultValue) = commandOutcome else {
            return toolResult(for: commandOutcome, operation: "screenshot")
        }
        guard let screenshotParts = BrowserAgentToolLogic.screenshotParts(fromResult: resultValue) else {
            return .success(resultValue)
        }

        var structuredResult = screenshotParts.resultWithoutImage
        if shouldSaveScreenshot {
            let outputFolderURL = jobContext.workspaceURL.appendingPathComponent("output", isDirectory: true)
            let base64JPEG = screenshotParts.base64JPEG
            let savedFileResult = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
                Self.saveScreenshot(base64JPEG: base64JPEG, outputFolderURL: outputFolderURL)
            }.value
            switch savedFileResult {
            case .success(let savedPath):
                structuredResult["savedPath"] = .string(savedPath)
            case .failure(let saveError):
                structuredResult["saveError"] = .string("Couldn't save the screenshot: \(saveError.localizedDescription)")
            }
        }
        return .success(.object(structuredResult), extraContent: [.image(base64Data: screenshotParts.base64JPEG, mimeType: screenshotParts.mimeType)])
    }

    nonisolated private static func saveScreenshot(base64JPEG: String, outputFolderURL: URL) -> Result<String, Error> {
        guard let jpegData = Data(base64Encoded: base64JPEG) else {
            return .failure(CocoaError(.fileWriteInapplicableStringEncoding))
        }
        do {
            try FileManager.default.createDirectory(at: outputFolderURL, withIntermediateDirectories: true)
            let screenshotFileURL = BrowserAgentToolLogic.screenshotFileURL(outputFolderURL: outputFolderURL, date: Date()) { candidateURL in
                FileManager.default.fileExists(atPath: candidateURL.path)
            }
            try jpegData.write(to: screenshotFileURL, options: .withoutOverwriting)
            return .success(screenshotFileURL.path)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Upload

    private func performUpload(
        parameters: [String: LocalMCPJSONValue],
        taskID: String,
        jobID: String,
        jobContext: BrowserJobContext
    ) async -> LocalMCPToolResult {
        let requestedPaths = (parameters["paths"]?.arrayValue ?? []).compactMap(\.stringValue)
        let uploadFiles: [BrowserUploadFile]
        switch BrowserAgentToolLogic.checkUploadPaths(requestedPaths, workspaceURL: jobContext.workspaceURL) {
        case .refused(let message):
            return .failure(message)
        case .allowed(let allowedFiles):
            uploadFiles = allowedFiles
        }

        let stageID = "stage-\(UUID().uuidString.lowercased())"
        for (fileIndex, uploadFile) in uploadFiles.enumerated() {
            let fileURL = uploadFile.fileURL
            // Up to 100 MB: read off the main actor.
            let fileReadResult = await Task.detached(priority: .userInitiated) { () -> Result<Data, Error> in
                Result { try Data(contentsOf: fileURL, options: .mappedIfSafe) }
            }.value
            guard case .success(let fileData) = fileReadResult, fileData.count == uploadFile.byteCount else {
                return .failure("Couldn't read \(uploadFile.fileName) for upload (it may have changed). Nothing was uploaded.")
            }

            let chunkRanges = BrowserAgentToolLogic.chunkRanges(byteCount: fileData.count)
            for (chunkIndex, chunkRange) in chunkRanges.enumerated() {
                let stageParameters = BrowserAgentToolLogic.stageFileParameters(
                    stageID: stageID,
                    fileIndex: fileIndex,
                    uploadFile: uploadFile,
                    chunkIndex: chunkIndex,
                    chunkCount: chunkRanges.count,
                    chunkData: fileData.subdata(in: chunkRange)
                )
                let stageOutcome = await sendTaskCommand(operation: "stage_file", parameters: stageParameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
                if case .result = stageOutcome { continue }
                return toolResult(for: stageOutcome, operation: "upload")
            }
        }

        let uploadParameters = BrowserAgentToolLogic.uploadParametersAfterStaging(parameters, stageID: stageID)
        let uploadOutcome = await sendTaskCommand(operation: "upload", parameters: uploadParameters, taskID: taskID, jobID: jobID, jobContext: jobContext)
        return toolResult(for: uploadOutcome, operation: "upload")
    }
}
