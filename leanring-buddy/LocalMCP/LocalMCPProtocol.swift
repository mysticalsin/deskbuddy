//
//  LocalMCPProtocol.swift
//  leanring-buddy
//
//  Pure (Foundation-only) MCP over JSON-RPC 2.0, the way the local server
//  speaks it (contract §2): Streamable HTTP with JSON replies only, protocol
//  `2025-06-18`. Methods: `initialize`, `notifications/initialized` (202),
//  `ping`, `tools/list`, `tools/call`. Each endpoint (`/mcp/agent/<jobId>`,
//  `/mcp/host`) passes its own tool registry, so the two expose different
//  tools over the same dispatcher.
//
//  A tool that fails returns a normal result with `isError: true`; JSON-RPC
//  errors are kept for protocol problems (bad JSON, unknown method, unknown
//  tool, missing arguments).
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

// MARK: - Tool results

nonisolated enum LocalMCPToolContent: Equatable, Sendable {
    case text(String)
    /// Base64 image bytes, for example a browser screenshot.
    case image(base64Data: String, mimeType: String)

    var jsonValue: LocalMCPJSONValue {
        switch self {
        case .text(let text):
            return .object(["type": .string("text"), "text": .string(text)])
        case .image(let base64Data, let mimeType):
            return .object(["type": .string("image"), "data": .string(base64Data), "mimeType": .string(mimeType)])
        }
    }
}

nonisolated struct LocalMCPToolResult: Equatable, Sendable {
    let content: [LocalMCPToolContent]
    let structuredContent: LocalMCPJSONValue?
    let isError: Bool

    /// Contract §2: `content` holds the result as a JSON string and
    /// `structuredContent` the same object; extra items (an image) follow.
    static func success(_ resultObject: LocalMCPJSONValue, extraContent: [LocalMCPToolContent] = []) -> LocalMCPToolResult {
        LocalMCPToolResult(
            content: [.text(resultObject.serializedString())] + extraContent,
            structuredContent: resultObject,
            isError: false
        )
    }

    /// A tool failure the model should read and react to.
    static func failure(_ message: String, code: String? = nil) -> LocalMCPToolResult {
        var structuredError: [String: LocalMCPJSONValue] = ["error": .string(message)]
        var errorText = message
        if let code {
            structuredError["code"] = .string(code)
            errorText += " [code: \(code)]"
        }
        return LocalMCPToolResult(content: [.text(errorText)], structuredContent: .object(structuredError), isError: true)
    }

    var jsonValue: LocalMCPJSONValue {
        var resultObject: [String: LocalMCPJSONValue] = [
            "content": .array(content.map(\.jsonValue)),
            "isError": .bool(isError),
        ]
        if let structuredContent {
            resultObject["structuredContent"] = structuredContent
        }
        return .object(resultObject)
    }

    /// The text of the first text content item, for tests and logging.
    var firstText: String? {
        for contentItem in content {
            if case .text(let text) = contentItem { return text }
        }
        return nil
    }
}

// MARK: - Tool registry

nonisolated struct LocalMCPToolDefinition: Sendable {
    let name: String
    let description: String
    /// JSON Schema of the `arguments` object.
    let inputSchema: LocalMCPJSONValue
    /// Runs the tool. Long-running tools (a browser long poll) must suspend,
    /// not block a thread, so other connections keep being served.
    let handler: @Sendable (_ arguments: LocalMCPJSONValue) async -> LocalMCPToolResult

    var listingJSONValue: LocalMCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ])
    }
}

nonisolated struct LocalMCPToolRegistry: Sendable {
    let tools: [LocalMCPToolDefinition]

    func tool(named toolName: String) -> LocalMCPToolDefinition? {
        tools.first { $0.name == toolName }
    }
}

// MARK: - Dispatcher

nonisolated enum LocalMCPDispatchOutcome: Equatable, Sendable {
    /// A JSON-RPC response body, sent with 200.
    case response(LocalMCPJSONValue)
    /// A notification or a client response: 202 with an empty body.
    case accepted

    var httpResponse: LocalMCPHTTPResponse {
        switch self {
        case .response(let responseBody):
            return .json(responseBody.serializedData())
        case .accepted:
            return LocalMCPHTTPResponse(statusCode: 202)
        }
    }
}

nonisolated enum LocalMCPJSONRPCErrorCode {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603
}

nonisolated enum LocalMCPDispatcher {
    static let protocolVersion = "2025-06-18"
    static let serverName = "deskbuddy"

    /// Handles one POST body against `toolRegistry`.
    static func handle(
        requestBody: Data,
        toolRegistry: LocalMCPToolRegistry,
        serverVersion: String,
        serverInstructions: String? = nil
    ) async -> LocalMCPDispatchOutcome {
        guard let parsedMessage = try? LocalMCPJSONValue.parse(requestBody) else {
            return .response(errorResponse(id: .null, code: LocalMCPJSONRPCErrorCode.parseError, message: "Parse error: the body is not JSON."))
        }
        guard let messageObject = parsedMessage.objectValue else {
            // MCP 2025-06-18 dropped JSON-RPC batches, so arrays are invalid.
            return .response(errorResponse(id: .null, code: LocalMCPJSONRPCErrorCode.invalidRequest, message: "Invalid request: send one JSON-RPC object."))
        }

        let requestID = messageObject["id"]
        guard let methodName = messageObject["method"]?.stringValue else {
            // A response from the client (it has result/error but no method)
            // needs no reply; anything else without a method is invalid.
            if requestID != nil && (messageObject["result"] != nil || messageObject["error"] != nil) {
                return .accepted
            }
            return .response(errorResponse(id: requestID ?? .null, code: LocalMCPJSONRPCErrorCode.invalidRequest, message: "Invalid request: missing method."))
        }

        // No id means a notification: act on it, never answer it.
        guard let requestID, requestID != .null else {
            return .accepted
        }

        let requestParameters = messageObject["params"] ?? .object([:])

        switch methodName {
        case "initialize":
            var initializeResult: [String: LocalMCPJSONValue] = [
                "protocolVersion": .string(protocolVersion),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string(serverName), "version": .string(serverVersion)]),
            ]
            if let serverInstructions {
                initializeResult["instructions"] = .string(serverInstructions)
            }
            return .response(successResponse(id: requestID, result: .object(initializeResult)))

        case "ping":
            return .response(successResponse(id: requestID, result: .object([:])))

        case "tools/list":
            let toolListings = toolRegistry.tools.map(\.listingJSONValue)
            return .response(successResponse(id: requestID, result: .object(["tools": .array(toolListings)])))

        case "tools/call":
            guard let toolName = requestParameters["name"]?.stringValue else {
                return .response(errorResponse(id: requestID, code: LocalMCPJSONRPCErrorCode.invalidParams, message: "Invalid params: tools/call needs a tool name."))
            }
            guard let toolDefinition = toolRegistry.tool(named: toolName) else {
                return .response(errorResponse(id: requestID, code: LocalMCPJSONRPCErrorCode.invalidParams, message: "Unknown tool: \(toolName)"))
            }
            let toolArguments = requestParameters["arguments"] ?? .object([:])
            guard toolArguments.objectValue != nil else {
                return .response(errorResponse(id: requestID, code: LocalMCPJSONRPCErrorCode.invalidParams, message: "Invalid params: arguments must be an object."))
            }
            let toolResult = await toolDefinition.handler(toolArguments)
            return .response(successResponse(id: requestID, result: toolResult.jsonValue))

        default:
            return .response(errorResponse(id: requestID, code: LocalMCPJSONRPCErrorCode.methodNotFound, message: "Method not found: \(methodName)"))
        }
    }

    static func successResponse(id: LocalMCPJSONValue, result: LocalMCPJSONValue) -> LocalMCPJSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }

    static func errorResponse(id: LocalMCPJSONValue, code: Int, message: String) -> LocalMCPJSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object(["code": .integer(code), "message": .string(message)]),
        ])
    }
}

// MARK: - Routing

/// Which tool set a request path selects.
nonisolated enum LocalMCPEndpoint: Equatable, Sendable {
    case agent(jobID: String)
    case host

    static let agentPathPrefix = "/mcp/agent/"
    static let hostPath = "/mcp/host"

    /// nil for any other path. Job ids are the app's own
    /// (`job-<ms>-<hex>`), so anything with a slash or a dot segment is
    /// refused rather than percent-decoded.
    init?(path: String) {
        if path == Self.hostPath {
            self = .host
            return
        }
        guard path.hasPrefix(Self.agentPathPrefix) else { return nil }
        let jobID = String(path.dropFirst(Self.agentPathPrefix.count))
        let allowedJobIDCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !jobID.isEmpty,
              jobID.count <= 128,
              jobID.unicodeScalars.allSatisfy({ allowedJobIDCharacters.contains($0) }) else {
            return nil
        }
        self = .agent(jobID: jobID)
    }
}

/// The whole HTTP-level request flow minus the socket: method and path
/// checks, the bearer token, then MCP dispatch. `LocalMCPServer` calls this
/// for every request, and the logic tests call it directly.
nonisolated enum LocalMCPRequestRouter {
    static func response(
        for request: LocalMCPHTTPRequest,
        expectedBearerToken: String,
        serverVersion: String,
        toolRegistryForEndpoint: @Sendable (LocalMCPEndpoint) async -> LocalMCPToolRegistry?
    ) async -> LocalMCPHTTPResponse {
        // Auth first, so an unauthenticated caller learns nothing about paths.
        guard LocalMCPBearerAuthorization.isAuthorized(
            authorizationHeaderValue: request.headerValue("authorization"),
            expectedToken: expectedBearerToken
        ) else {
            return .error(statusCode: 401, message: "Unauthorized.")
        }
        guard let endpoint = LocalMCPEndpoint(path: request.path) else {
            return .error(statusCode: 404, message: "Not found.")
        }
        guard request.method == "POST" else {
            // Streamable HTTP lets servers refuse GET (no server-sent stream)
            // with 405; DELETE of a session is meaningless without sessions.
            return LocalMCPHTTPResponse(statusCode: 405, headers: [("Allow", "POST")])
        }
        guard let toolRegistry = await toolRegistryForEndpoint(endpoint) else {
            return .error(statusCode: 404, message: "Not found.")
        }
        let dispatchOutcome = await LocalMCPDispatcher.handle(
            requestBody: request.body,
            toolRegistry: toolRegistry,
            serverVersion: serverVersion
        )
        return dispatchOutcome.httpResponse
    }
}
