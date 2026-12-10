//
//  main.swift
//  deskbuddy-browser-host
//
//  Chrome launches this program when the Deskbuddy extension calls
//  `chrome.runtime.connectNative("com.deskbuddy.browser")`. It relays between
//  the extension (stdin/stdout, native-messaging frames) and the Deskbuddy
//  app's local MCP server (`POST /mcp/host`), per docs/P4-CONTRACTS.md §3:
//
//    - the main thread reads frames from stdin until it closes, then exits;
//    - after `hello`, a poll thread loops `browser_poll` and writes `ready`
//      changes and host → extension messages to stdout;
//    - extension frames after `hello` go to `browser_reply` on their own
//      serial queue, so a reply never waits behind a 25 s long poll;
//    - all stdout writes go through one serial queue so frames never
//      interleave.
//
//  Logs go to stderr only (stdout is the protocol channel). Tokens are never
//  logged.
//

import DeskbuddyBrowserHostCore
import Foundation

// MARK: - Logging

func logToStandardError(_ logMessage: String) {
    FileHandle.standardError.write(Data("deskbuddy-browser-host: \(logMessage)\n".utf8))
}

// MARK: - Stdout frame writer

/// Serialises every frame written to stdout. Uses write(2) directly so a
/// closed pipe surfaces as an error instead of a Foundation exception.
final class StandardOutputFrameWriter {
    private let writeQueue = DispatchQueue(label: "com.deskbuddy.browser-host.stdout")

    func sendFrame(jsonPayload: Data, describedAs frameDescription: String) {
        writeQueue.async {
            let encodedFrame: Data
            do {
                encodedFrame = try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: jsonPayload)
            } catch {
                // Chrome closes the port on a host → extension frame of 1 MB
                // or more, which would drop every in-flight command, so the
                // oversize one is dropped on its own instead.
                logToStandardError("dropped \(frameDescription): \(jsonPayload.count) bytes is over the 1 MB host → extension limit")
                return
            }
            Self.writeAllBytes(encodedFrame)
        }
    }

    /// Blocks until every queued frame has been written.
    func flushPendingFrames() {
        writeQueue.sync {}
    }

    private static func writeAllBytes(_ bytesToWrite: Data) {
        bytesToWrite.withUnsafeBytes { rawBuffer in
            guard var remainingBytePointer = rawBuffer.baseAddress else { return }
            var remainingByteCount = rawBuffer.count
            while remainingByteCount > 0 {
                let writtenByteCount = write(STDOUT_FILENO, remainingBytePointer, remainingByteCount)
                if writtenByteCount < 0 {
                    if errno == EINTR { continue }
                    logToStandardError("stdout write failed (errno \(errno)); Chrome has probably closed the port")
                    return
                }
                remainingBytePointer = remainingBytePointer.advanced(by: writtenByteCount)
                remainingByteCount -= writtenByteCount
            }
        }
    }
}

// MARK: - App HTTP client

enum AppRequestError: Error, CustomStringConvertible {
    case connectionFileUnavailable(String)
    case transportFailure(String)
    case unexpectedHTTPStatus(Int)
    case toolCallFailed(HostToolCallError)

    var description: String {
        switch self {
        case .connectionFileUnavailable(let reason): return "connection.json unavailable (\(reason))"
        case .transportFailure(let reason): return "request failed (\(reason))"
        case .unexpectedHTTPStatus(let statusCode): return "app answered HTTP \(statusCode)"
        case .toolCallFailed(let toolCallError): return "tool call failed (\(toolCallError))"
        }
    }
}

/// Synchronous `tools/call` requests to the app. Each caller (poll thread,
/// reply queue) blocks only itself; URLSession runs the requests on its own
/// queue, so a long poll and a reply proceed side by side.
final class AppHostEndpointClient {
    private let connectionFileURL: URL
    private let urlSession: URLSession
    private let requestIdentifierLock = NSLock()
    private var nextRequestIdentifier = 1

    init(connectionFileURL: URL) {
        self.connectionFileURL = connectionFileURL
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration.urlCache = nil
        // Loopback only; never route through a system proxy.
        sessionConfiguration.connectionProxyDictionary = [:]
        self.urlSession = URLSession(configuration: sessionConfiguration)
    }

    func makeRequestIdentifier() -> Int {
        requestIdentifierLock.lock()
        defer { requestIdentifierLock.unlock() }
        let requestIdentifier = nextRequestIdentifier
        nextRequestIdentifier += 1
        return requestIdentifier
    }

    /// Reads `connection.json` fresh on every call so an app restart (new
    /// port and token) is picked up by the next attempt.
    func readConnectionInfo() throws -> BridgeConnectionInfo {
        let connectionFileData: Data
        do {
            connectionFileData = try Data(contentsOf: connectionFileURL)
        } catch {
            throw AppRequestError.connectionFileUnavailable("cannot read it")
        }
        do {
            return try BridgeConnectionInfoParser.parse(connectionFileData: connectionFileData)
        } catch {
            throw AppRequestError.connectionFileUnavailable("\(error)")
        }
    }

    func callTool(requestBody: Data, timeoutSeconds: TimeInterval) throws -> [String: Any] {
        let connectionInfo = try readConnectionInfo()
        var urlRequest = URLRequest(url: connectionInfo.hostEndpointURL, timeoutInterval: timeoutSeconds)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = requestBody
        for (headerName, headerValue) in HostMCPProtocol.requestHeaders(bearerToken: connectionInfo.bearerToken) {
            urlRequest.setValue(headerValue, forHTTPHeaderField: headerName)
        }

        let requestFinishedSemaphore = DispatchSemaphore(value: 0)
        var responseBody: Data?
        var httpResponse: HTTPURLResponse?
        var transportError: Error?
        let dataTask = urlSession.dataTask(with: urlRequest) { receivedBody, receivedResponse, receivedError in
            responseBody = receivedBody
            httpResponse = receivedResponse as? HTTPURLResponse
            transportError = receivedError
            requestFinishedSemaphore.signal()
        }
        dataTask.resume()
        requestFinishedSemaphore.wait()

        if let transportError {
            throw AppRequestError.transportFailure(transportError.localizedDescription)
        }
        guard let httpResponse, httpResponse.statusCode == 200 else {
            throw AppRequestError.unexpectedHTTPStatus(httpResponse?.statusCode ?? 0)
        }
        do {
            return try HostToolCallResultUnwrapper.unwrapToolResultObject(fromResponseBody: responseBody ?? Data())
        } catch let toolCallError as HostToolCallError {
            throw AppRequestError.toolCallFailed(toolCallError)
        }
    }
}

// MARK: - Poll loop

/// Loops `browser_poll` forever on its own thread (the process exits when
/// stdin closes). Pushes `ready` only when `{selected, app}` changes.
final class BrowserPollLoop {
    /// Pause between attempts while the app cannot be reached (contract §3.3).
    static let unreachableRetryIntervalSeconds: TimeInterval = 2
    /// Comfortably longer than the 25 s the app may hold a poll open.
    static let pollRequestTimeoutSeconds: TimeInterval = 40

    private let profileID: String
    private let appHostEndpointClient: AppHostEndpointClient
    private let standardOutputFrameWriter: StandardOutputFrameWriter
    private var readyStateTracker = BridgeReadyStateTracker()
    private var lastLoggedFailureDescription: String?

    init(profileID: String, appHostEndpointClient: AppHostEndpointClient, standardOutputFrameWriter: StandardOutputFrameWriter) {
        self.profileID = profileID
        self.appHostEndpointClient = appHostEndpointClient
        self.standardOutputFrameWriter = standardOutputFrameWriter
    }

    func startOnBackgroundThread() {
        let pollThread = Thread { [self] in self.runForever() }
        pollThread.name = "browser-poll"
        pollThread.start()
    }

    private func runForever() {
        while true {
            do {
                let pollRequestBody = try HostMCPProtocol.browserPollRequestBody(
                    requestID: appHostEndpointClient.makeRequestIdentifier(),
                    profileID: profileID
                )
                let pollToolResult = try appHostEndpointClient.callTool(
                    requestBody: pollRequestBody,
                    timeoutSeconds: Self.pollRequestTimeoutSeconds
                )
                if lastLoggedFailureDescription != nil {
                    logToStandardError("app reachable again")
                    lastLoggedFailureDescription = nil
                }
                handle(pollResult: BrowserPollResultParser.parse(toolResultObject: pollToolResult))
            } catch {
                handleAppUnreachable(failureDescription: "\(error)")
                Thread.sleep(forTimeInterval: Self.unreachableRetryIntervalSeconds)
            }
        }
    }

    private func handle(pollResult: BrowserPollResult) {
        if let readyStateToSend = readyStateTracker.readyStateToSend(afterObserving: pollResult.readyState) {
            standardOutputFrameWriter.sendFrame(jsonPayload: readyStateToSend.readyMessageJSONData(), describedAs: "ready")
        }
        if pollResult.droppedNonObjectMessageCount > 0 {
            logToStandardError("dropped \(pollResult.droppedNonObjectMessageCount) queued message(s) that were not JSON objects")
        }
        for extensionMessageJSONPayload in pollResult.extensionMessageJSONPayloads {
            standardOutputFrameWriter.sendFrame(jsonPayload: extensionMessageJSONPayload, describedAs: "host → extension message")
        }
    }

    /// Tells the extension once that the app is gone; later failures only
    /// retry. The same failure is logged once, not every 2 s.
    private func handleAppUnreachable(failureDescription: String) {
        if failureDescription != lastLoggedFailureDescription {
            logToStandardError("app unreachable: \(failureDescription); retrying every \(Int(Self.unreachableRetryIntervalSeconds)) s")
            lastLoggedFailureDescription = failureDescription
        }
        if let readyStateToSend = readyStateTracker.readyStateToSend(afterObserving: .appUnreachable) {
            standardOutputFrameWriter.sendFrame(jsonPayload: readyStateToSend.readyMessageJSONData(), describedAs: "ready")
        }
    }
}

// MARK: - Reply forwarding

/// Sends extension messages to `browser_reply` one at a time, in arrival order.
final class ExtensionReplyForwarder {
    static let replyRequestTimeoutSeconds: TimeInterval = 30

    private let profileID: String
    private let appHostEndpointClient: AppHostEndpointClient
    private let replyQueue = DispatchQueue(label: "com.deskbuddy.browser-host.replies")
    private let pendingRepliesGroup = DispatchGroup()

    init(profileID: String, appHostEndpointClient: AppHostEndpointClient) {
        self.profileID = profileID
        self.appHostEndpointClient = appHostEndpointClient
    }

    func forward(extensionMessage: [String: Any], messageType: String?) {
        // Serialise now, on the reading thread, so the queued work only holds
        // Data and the message cannot be touched after it is handed off.
        let replyRequestBody: Data
        do {
            replyRequestBody = try HostMCPProtocol.browserReplyRequestBody(
                requestID: appHostEndpointClient.makeRequestIdentifier(),
                profileID: profileID,
                extensionMessage: extensionMessage
            )
        } catch {
            logToStandardError("could not encode a \(messageType ?? "untyped") message for browser_reply: \(error)")
            return
        }
        replyQueue.async(group: pendingRepliesGroup) { [appHostEndpointClient] in
            do {
                _ = try appHostEndpointClient.callTool(requestBody: replyRequestBody, timeoutSeconds: Self.replyRequestTimeoutSeconds)
            } catch {
                // The app answers commands with its own timeouts, so a lost
                // reply surfaces there; retrying could deliver it twice.
                logToStandardError("browser_reply for a \(messageType ?? "untyped") message failed: \(error)")
            }
        }
    }

    /// Waits (bounded) for queued replies, so a `stop` sent just before
    /// Chrome closes the port still reaches the app.
    func waitForPendingReplies(timeoutSeconds: TimeInterval) {
        _ = pendingRepliesGroup.wait(timeout: .now() + timeoutSeconds)
    }
}

// MARK: - Opening the app

/// `openApp` from the popup or welcome page: open the app's browser settings.
func openDeskbuddyBrowserSettings() {
    let openProcess = Process()
    openProcess.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    openProcess.arguments = [DeskbuddySupportPaths.openAppSettingsURLString]
    // Keep stdout clean: it is the protocol channel.
    openProcess.standardOutput = FileHandle.standardError
    openProcess.standardError = FileHandle.standardError
    do {
        try openProcess.run()
    } catch {
        logToStandardError("could not run /usr/bin/open \(DeskbuddySupportPaths.openAppSettingsURLString): \(error)")
    }
}

// MARK: - Main

// A closed stdout must not kill the process before it has a chance to exit
// cleanly; failed writes are logged instead.
signal(SIGPIPE, SIG_IGN)

let supportDirectoryURL = DeskbuddySupportPaths.supportDirectoryURL(
    environment: ProcessInfo.processInfo.environment,
    homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
)
let standardOutputFrameWriter = StandardOutputFrameWriter()

// Origin check (contract §3.2): Chrome passes the caller origin first.
let callerOriginArgument = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil
let extensionIDsFileContents = try? String(
    contentsOf: DeskbuddySupportPaths.extensionIDsFileURL(supportDirectoryURL: supportDirectoryURL),
    encoding: .utf8
)
guard ExtensionOriginAllowList.isCallerOriginAllowed(
    callerOrigin: callerOriginArgument,
    extensionIDsFileContents: extensionIDsFileContents
) else {
    logToStandardError("caller origin \(callerOriginArgument ?? "<none>") is not in BrowserBridge/extension-ids.txt; refusing")
    standardOutputFrameWriter.sendFrame(jsonPayload: BridgeReadyState.appUnreachable.readyMessageJSONData(), describedAs: "ready")
    standardOutputFrameWriter.flushPendingFrames()
    exit(1)
}

let appHostEndpointClient = AppHostEndpointClient(
    connectionFileURL: DeskbuddySupportPaths.connectionFileURL(supportDirectoryURL: supportDirectoryURL)
)
var extensionReplyForwarder: ExtensionReplyForwarder?
var frameDecoder = NativeMessagingFrameDecoder()
let standardInputReadBufferByteCount = 64 * 1024
var standardInputReadBuffer = [UInt8](repeating: 0, count: standardInputReadBufferByteCount)

func handleExtensionFrame(framePayload: Data) {
    switch ExtensionFrameClassifier.classify(framePayload: framePayload) {
    case .notAJSONObject:
        logToStandardError("ignored a frame that is not a JSON object (\(framePayload.count) bytes)")

    case .hello(let profileID, let protocolVersion):
        guard extensionReplyForwarder == nil else {
            logToStandardError("ignored a repeated hello")
            return
        }
        if protocolVersion != HostMCPProtocol.bridgeProtocolVersion {
            logToStandardError("hello announced protocol \(protocolVersion.map(String.init) ?? "<none>"); this host speaks \(HostMCPProtocol.bridgeProtocolVersion)")
        }
        extensionReplyForwarder = ExtensionReplyForwarder(profileID: profileID, appHostEndpointClient: appHostEndpointClient)
        BrowserPollLoop(
            profileID: profileID,
            appHostEndpointClient: appHostEndpointClient,
            standardOutputFrameWriter: standardOutputFrameWriter
        ).startOnBackgroundThread()

    case .relayedMessage(let messageObject, let messageType):
        guard let extensionReplyForwarder else {
            logToStandardError("ignored a \(messageType ?? "untyped") message that arrived before hello")
            return
        }
        if messageType == ExtensionFrameClassifier.openAppMessageType {
            openDeskbuddyBrowserSettings()
        }
        extensionReplyForwarder.forward(extensionMessage: messageObject, messageType: messageType)
    }
}

readLoop: while true {
    let readByteCount = read(STDIN_FILENO, &standardInputReadBuffer, standardInputReadBufferByteCount)
    if readByteCount < 0 {
        if errno == EINTR { continue }
        logToStandardError("stdin read failed (errno \(errno))")
        break readLoop
    }
    if readByteCount == 0 {
        break readLoop
    }
    frameDecoder.appendReceivedBytes(Data(standardInputReadBuffer[0..<readByteCount]))
    do {
        while let framePayload = try frameDecoder.nextCompleteFrame() {
            handleExtensionFrame(framePayload: framePayload)
        }
    } catch {
        // After an oversize length prefix the stream cannot be resynchronised.
        logToStandardError("\(error); closing")
        standardOutputFrameWriter.flushPendingFrames()
        exit(1)
    }
}

// stdin closed: Chrome disconnected the port (contract §3.5).
extensionReplyForwarder?.waitForPendingReplies(timeoutSeconds: 3)
standardOutputFrameWriter.flushPendingFrames()
exit(0)
