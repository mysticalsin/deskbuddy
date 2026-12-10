//
//  LocalMCPServer.swift
//  leanring-buddy
//
//  The app's local MCP server (contract §2): plain HTTP/1.1 on
//  `127.0.0.1:<random port>` through Network.framework, a fresh random bearer
//  token every launch, and `BrowserBridge/connection.json` (0600) so the
//  native browser host can find the port and token.
//
//  Every request runs in its own Task, so a browser long poll that waits up
//  to 25 s never holds up another connection. Connections are kept alive
//  between requests unless the client asks to close.
//
//  Socket state is confined to one serial queue (`serverQueue`); that is what
//  makes the `@unchecked Sendable` safe.
//

import Foundation
import Network
import Security

nonisolated enum LocalMCPServerError: LocalizedError {
    case listenerFailed(String)
    case alreadyStopped

    var errorDescription: String? {
        switch self {
        case .listenerFailed(let reason): return "The local MCP server couldn't start: \(reason)"
        case .alreadyStopped: return "The local MCP server was stopped before it started."
        }
    }
}

nonisolated final class LocalMCPServer: @unchecked Sendable {
    /// Keep-alive clients are local and few (the harness and one browser
    /// host); the cap only guards against a runaway client.
    static let maximumOpenConnectionCount = 64
    static let receiveChunkByteCount = 256 * 1024

    let bearerToken: String
    let connectionFileURL: URL?
    let serverVersion: String

    private let toolRegistryForEndpoint: @Sendable (LocalMCPEndpoint) async -> LocalMCPToolRegistry?
    private let serverQueue = DispatchQueue(label: "com.deskbuddy.local-mcp-server")

    // Guarded by serverQueue.
    private var listener: NWListener?
    private var openConnectionsByIdentifier: [ObjectIdentifier: NWConnection] = [:]
    private var listeningPort: UInt16?
    private var hasBeenStopped = false
    /// Callers of `start()` waiting for the listener to become ready.
    private var pendingStartContinuations: [CheckedContinuation<UInt16, Error>] = []

    /// `connectionFileURL` nil skips writing `connection.json` (tests).
    init(
        connectionFileURL: URL?,
        serverVersion: String,
        bearerToken: String = LocalMCPServer.makeRandomBearerToken(),
        toolRegistryForEndpoint: @escaping @Sendable (LocalMCPEndpoint) async -> LocalMCPToolRegistry?
    ) {
        self.connectionFileURL = connectionFileURL
        self.serverVersion = serverVersion
        self.bearerToken = bearerToken
        self.toolRegistryForEndpoint = toolRegistryForEndpoint
    }

    /// The port once listening, else nil.
    var port: UInt16? {
        serverQueue.sync { listeningPort }
    }

    // MARK: - Lifecycle

    /// Starts listening and writes `connection.json`. Returns the port.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (startContinuation: CheckedContinuation<UInt16, Error>) in
            serverQueue.async {
                self.startOnServerQueue(startContinuation: startContinuation)
            }
        }
    }

    /// Closes the listener and every connection, and removes
    /// `connection.json` if it still holds this launch's token.
    func stop() {
        serverQueue.sync {
            hasBeenStopped = true
            resumePendingStartContinuations(with: .failure(LocalMCPServerError.alreadyStopped))
            listener?.cancel()
            listener = nil
            listeningPort = nil
            for openConnection in openConnectionsByIdentifier.values {
                openConnection.cancel()
            }
            openConnectionsByIdentifier.removeAll()
        }
        if let connectionFileURL {
            LocalMCPConnectionFile.remove(at: connectionFileURL, ifTokenMatches: bearerToken)
        }
    }

    private func startOnServerQueue(startContinuation: CheckedContinuation<UInt16, Error>) {
        guard !hasBeenStopped else {
            startContinuation.resume(throwing: LocalMCPServerError.alreadyStopped)
            return
        }
        if let listeningPort {
            startContinuation.resume(returning: listeningPort)
            return
        }
        pendingStartContinuations.append(startContinuation)
        // A second start() while the first is still coming up just waits.
        guard listener == nil else { return }

        let listenerParameters = NWParameters.tcp
        // Loopback only: nothing off this Mac can even open a connection.
        listenerParameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listenerParameters.acceptLocalOnly = true

        let newListener: NWListener
        do {
            newListener = try NWListener(using: listenerParameters)
        } catch {
            resumePendingStartContinuations(with: .failure(LocalMCPServerError.listenerFailed(error.localizedDescription)))
            return
        }

        newListener.stateUpdateHandler = { [weak self] listenerState in
            self?.handleListenerStateChange(listenerState)
        }
        newListener.newConnectionHandler = { [weak self] newConnection in
            self?.acceptConnection(newConnection)
        }
        listener = newListener
        newListener.start(queue: serverQueue)
    }

    /// Runs on serverQueue (the listener was started on it).
    private func handleListenerStateChange(_ listenerState: NWListener.State) {
        switch listenerState {
        case .ready:
            guard listeningPort == nil, let readyPort = listener?.port?.rawValue else { return }
            listeningPort = readyPort
            if let connectionFileURL {
                do {
                    try LocalMCPConnectionFile.write(
                        port: Int(readyPort),
                        token: bearerToken,
                        processIdentifier: Int(ProcessInfo.processInfo.processIdentifier),
                        to: connectionFileURL
                    )
                } catch {
                    print("🌐 LocalMCPServer: couldn't write \(connectionFileURL.path): \(error.localizedDescription)")
                }
            }
            print("🌐 LocalMCPServer: listening on 127.0.0.1:\(readyPort)")
            resumePendingStartContinuations(with: .success(readyPort))
        case .failed(let listenerError):
            print("🌐 LocalMCPServer: listener failed: \(listenerError.localizedDescription)")
            listeningPort = nil
            listener?.cancel()
            listener = nil
            resumePendingStartContinuations(with: .failure(LocalMCPServerError.listenerFailed(listenerError.localizedDescription)))
        case .cancelled:
            resumePendingStartContinuations(with: .failure(LocalMCPServerError.alreadyStopped))
        default:
            break
        }
    }

    private func resumePendingStartContinuations(with startResult: Result<UInt16, Error>) {
        let continuationsToResume = pendingStartContinuations
        pendingStartContinuations.removeAll()
        for pendingStartContinuation in continuationsToResume {
            pendingStartContinuation.resume(with: startResult)
        }
    }

    // MARK: - Connections (all on serverQueue)

    private func acceptConnection(_ newConnection: NWConnection) {
        guard openConnectionsByIdentifier.count < Self.maximumOpenConnectionCount else {
            newConnection.cancel()
            return
        }
        let connectionIdentifier = ObjectIdentifier(newConnection)
        openConnectionsByIdentifier[connectionIdentifier] = newConnection
        newConnection.stateUpdateHandler = { [weak self] connectionState in
            switch connectionState {
            case .failed, .cancelled:
                self?.openConnectionsByIdentifier[connectionIdentifier] = nil
            default:
                break
            }
        }
        newConnection.start(queue: serverQueue)
        readNextRequest(on: newConnection, bufferedBytes: Data())
    }

    /// Parses what is buffered; reads more from the socket only when the
    /// buffer doesn't hold a whole request yet.
    private func readNextRequest(on connection: NWConnection, bufferedBytes: Data) {
        switch LocalMCPHTTPRequestParser.parse(bufferedBytes) {
        case .complete(let request, let consumedByteCount):
            let remainingBytes = Data(bufferedBytes.dropFirst(consumedByteCount))
            serve(request: request, on: connection, remainingBytes: remainingBytes)
        case .failure(let statusCode, let message):
            send(response: .error(statusCode: statusCode, message: message), on: connection, keepAlive: false, remainingBytes: Data())
        case .needsMoreData:
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.receiveChunkByteCount) { [weak self] receivedData, _, isComplete, receiveError in
                guard let self else { return }
                if receiveError != nil {
                    connection.cancel()
                    return
                }
                var updatedBuffer = bufferedBytes
                if let receivedData { updatedBuffer.append(receivedData) }
                if isComplete && (receivedData?.isEmpty ?? true) {
                    // The client closed its side without sending a whole request.
                    connection.cancel()
                    return
                }
                self.readNextRequest(on: connection, bufferedBytes: updatedBuffer)
            }
        }
    }

    private func serve(request: LocalMCPHTTPRequest, on connection: NWConnection, remainingBytes: Data) {
        let expectedBearerToken = bearerToken
        let serverVersion = serverVersion
        let toolRegistryForEndpoint = toolRegistryForEndpoint
        Task { [weak self] in
            let response = await LocalMCPRequestRouter.response(
                for: request,
                expectedBearerToken: expectedBearerToken,
                serverVersion: serverVersion,
                toolRegistryForEndpoint: toolRegistryForEndpoint
            )
            guard let server = self else {
                connection.cancel()
                return
            }
            server.serverQueue.async {
                server.send(response: response, on: connection, keepAlive: request.wantsKeepAlive, remainingBytes: remainingBytes)
            }
        }
    }

    private func send(response: LocalMCPHTTPResponse, on connection: NWConnection, keepAlive: Bool, remainingBytes: Data) {
        connection.send(content: response.serialized(keepAlive: keepAlive), completion: .contentProcessed { [weak self] sendError in
            guard let self else { return }
            if sendError != nil || !keepAlive {
                connection.cancel()
                return
            }
            self.readNextRequest(on: connection, bufferedBytes: remainingBytes)
        })
    }

    // MARK: - Token

    /// 32 random bytes as 64 lowercase hex characters.
    static func makeRandomBearerToken() -> String {
        var randomBytes = [UInt8](repeating: 0, count: 32)
        let randomStatus = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        if randomStatus != errSecSuccess {
            // SecRandomCopyBytes does not fail in practice; the system
            // generator is cryptographically secure on Apple platforms too.
            var systemRandomNumberGenerator = SystemRandomNumberGenerator()
            randomBytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &systemRandomNumberGenerator) }
        }
        return randomBytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - connection.json

/// `{"port": <int>, "token": "<64 hex>", "pid": <int>}`, readable by the user
/// only (0600) in a folder only the user can enter (0700).
nonisolated enum LocalMCPConnectionFile {
    struct Contents: Codable, Equatable {
        let port: Int
        let token: String
        let pid: Int
    }

    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deskbuddy", isDirectory: true)
            .appendingPathComponent("BrowserBridge", isDirectory: true)
            .appendingPathComponent("connection.json", isDirectory: false)
    }

    /// Writes to a temporary file created 0600 from the first byte, then
    /// renames it over the old one, so a reader never sees a half-written
    /// file or a moment where the token is readable by others.
    static func write(port: Int, token: String, processIdentifier: Int, to fileURL: URL) throws {
        let folderURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderURL.path)

        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        let fileData = try jsonEncoder.encode(Contents(port: port, token: token, pid: processIdentifier))

        let temporaryFileURL = folderURL.appendingPathComponent(".connection-\(UUID().uuidString).tmp")
        let fileDescriptor = open(temporaryFileURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fileDescriptor >= 0 else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporaryFileURL.path])
        }
        let writtenByteCount = fileData.withUnsafeBytes { rawBuffer in
            Foundation.write(fileDescriptor, rawBuffer.baseAddress, rawBuffer.count)
        }
        close(fileDescriptor)
        guard writtenByteCount == fileData.count else {
            unlink(temporaryFileURL.path)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporaryFileURL.path])
        }
        guard rename(temporaryFileURL.path, fileURL.path) == 0 else {
            unlink(temporaryFileURL.path)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: fileURL.path])
        }
    }

    static func read(from fileURL: URL) -> Contents? {
        guard let fileData = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Contents.self, from: fileData)
    }

    /// Leaves a file written by a newer launch alone.
    static func remove(at fileURL: URL, ifTokenMatches token: String) {
        guard let existingContents = read(from: fileURL), existingContents.token == token else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
