//
//  HostMCPProtocol.swift
//  DeskbuddyBrowserHostCore
//
//  The host talks to the app's `POST /mcp/host` endpoint with plain MCP
//  `tools/call` JSON-RPC requests (contract §2.2): `browser_poll` long-polls
//  for host → extension messages, `browser_reply` posts extension messages
//  back. The app answers with JSON only (never SSE). Its tool results carry
//  the result object in `structuredContent` and the same object as JSON text
//  in the first text content item, so either is accepted.
//

import Foundation

public enum HostMCPProtocol {
    public static let protocolVersion = "2025-06-18"
    public static let bridgeProtocolVersion = 1
    public static let browserPollToolName = "browser_poll"
    public static let browserReplyToolName = "browser_reply"

    /// How long the app may hold a poll open (contract: `waitMs` ≤ 25000).
    public static let browserPollWaitMilliseconds = 25_000

    /// A `tools/call` request body for `browser_poll`.
    public static func browserPollRequestBody(requestID: Int, profileID: String) throws -> Data {
        let pollArguments: [String: Any] = [
            "profileId": profileID,
            "protocol": bridgeProtocolVersion,
            "waitMs": browserPollWaitMilliseconds,
        ]
        return try toolCallRequestBody(requestID: requestID, toolName: browserPollToolName, toolArguments: pollArguments)
    }

    /// A `tools/call` request body for `browser_reply`, carrying one
    /// extension → host message unchanged.
    public static func browserReplyRequestBody(requestID: Int, profileID: String, extensionMessage: [String: Any]) throws -> Data {
        let replyArguments: [String: Any] = [
            "profileId": profileID,
            "message": extensionMessage,
        ]
        return try toolCallRequestBody(requestID: requestID, toolName: browserReplyToolName, toolArguments: replyArguments)
    }

    public static func toolCallRequestBody(requestID: Int, toolName: String, toolArguments: [String: Any]) throws -> Data {
        let requestObject: [String: Any] = [
            "jsonrpc": "2.0",
            "id": requestID,
            "method": "tools/call",
            "params": [
                "name": toolName,
                "arguments": toolArguments,
            ] as [String: Any],
        ]
        return try JSONSerialization.data(withJSONObject: requestObject, options: [.withoutEscapingSlashes])
    }

    /// Headers every request to the app carries.
    public static func requestHeaders(bearerToken: String) -> [String: String] {
        return [
            "Authorization": "Bearer \(bearerToken)",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "MCP-Protocol-Version": protocolVersion,
        ]
    }
}

public enum HostToolCallError: Error, Equatable {
    case responseIsNotJSONObject
    case jsonRPCError(code: Int, message: String)
    /// The tool ran but reported failure (`isError: true`); the message is
    /// the text content the app put in the result.
    case toolReportedError(message: String)
    case resultMissing
    case resultHasNoStructuredOrTextContent
}

public enum HostToolCallResultUnwrapper {
    /// The tool's result object from a JSON-RPC `tools/call` response: the
    /// `structuredContent` object when present, else the first text content
    /// item parsed as a JSON object.
    public static func unwrapToolResultObject(fromResponseBody responseBody: Data) throws -> [String: Any] {
        guard let responseObject = (try? JSONSerialization.jsonObject(with: responseBody)) as? [String: Any] else {
            throw HostToolCallError.responseIsNotJSONObject
        }
        if let errorObject = responseObject["error"] as? [String: Any] {
            let errorCode = (errorObject["code"] as? NSNumber)?.intValue ?? 0
            let errorMessage = errorObject["message"] as? String ?? "unknown JSON-RPC error"
            throw HostToolCallError.jsonRPCError(code: errorCode, message: errorMessage)
        }
        guard let toolResult = responseObject["result"] as? [String: Any] else {
            throw HostToolCallError.resultMissing
        }

        let textContentItems = (toolResult["content"] as? [[String: Any]] ?? [])
            .filter { contentItem in (contentItem["type"] as? String) == "text" }
            .compactMap { contentItem in contentItem["text"] as? String }

        if (toolResult["isError"] as? Bool) == true {
            let errorMessage = textContentItems.first ?? "the app reported a tool error without a message"
            throw HostToolCallError.toolReportedError(message: errorMessage)
        }

        if let structuredContent = toolResult["structuredContent"] as? [String: Any] {
            return structuredContent
        }
        for textContent in textContentItems {
            if let parsedTextObject = (try? JSONSerialization.jsonObject(with: Data(textContent.utf8))) as? [String: Any] {
                return parsedTextObject
            }
        }
        throw HostToolCallError.resultHasNoStructuredOrTextContent
    }
}

/// A decoded `browser_poll` result: `{ready: {selected, app}, messages: [...]}`.
public struct BrowserPollResult {
    public let readyState: BridgeReadyState
    /// Host → extension messages, each already serialised to JSON so the
    /// I/O loop can size-check and frame it as is.
    public let extensionMessageJSONPayloads: [Data]
    /// Entries of `messages` that were not JSON objects and were dropped.
    public let droppedNonObjectMessageCount: Int

    public init(readyState: BridgeReadyState, extensionMessageJSONPayloads: [Data], droppedNonObjectMessageCount: Int) {
        self.readyState = readyState
        self.extensionMessageJSONPayloads = extensionMessageJSONPayloads
        self.droppedNonObjectMessageCount = droppedNonObjectMessageCount
    }
}

public enum BrowserPollResultParser {
    public static func parse(toolResultObject: [String: Any]) -> BrowserPollResult {
        let readyObject = toolResultObject["ready"] as? [String: Any] ?? [:]
        // A poll that succeeded means the app answered, so `app` defaults to
        // true when the field is missing; `selected` defaults to false so a
        // malformed answer never grants access.
        let readyState = BridgeReadyState(
            isSelectedProfile: (readyObject["selected"] as? Bool) ?? false,
            isAppReachable: (readyObject["app"] as? Bool) ?? true
        )

        var extensionMessageJSONPayloads: [Data] = []
        var droppedNonObjectMessageCount = 0
        for queuedMessage in toolResultObject["messages"] as? [Any] ?? [] {
            guard let queuedMessageObject = queuedMessage as? [String: Any],
                  let queuedMessageJSON = try? JSONSerialization.data(withJSONObject: queuedMessageObject, options: [.withoutEscapingSlashes]) else {
                droppedNonObjectMessageCount += 1
                continue
            }
            extensionMessageJSONPayloads.append(queuedMessageJSON)
        }
        return BrowserPollResult(
            readyState: readyState,
            extensionMessageJSONPayloads: extensionMessageJSONPayloads,
            droppedNonObjectMessageCount: droppedNonObjectMessageCount
        )
    }
}

/// What a frame from the extension is, as far as the host cares.
public enum ExtensionFrameKind {
    case hello(profileID: String, protocolVersion: Int?)
    /// `result`, `stop`, `openApp` or anything else that is a JSON object;
    /// all of them go to `browser_reply`.
    case relayedMessage(messageObject: [String: Any], messageType: String?)
    case notAJSONObject
}

public enum ExtensionFrameClassifier {
    public static let openAppMessageType = "openApp"

    public static func classify(framePayload: Data) -> ExtensionFrameKind {
        guard let messageObject = (try? JSONSerialization.jsonObject(with: framePayload)) as? [String: Any] else {
            return .notAJSONObject
        }
        let messageType = messageObject["type"] as? String
        if messageType == "hello",
           let profileID = messageObject["profileId"] as? String,
           !profileID.isEmpty {
            let protocolVersion = (messageObject["protocol"] as? NSNumber)?.intValue
            return .hello(profileID: profileID, protocolVersion: protocolVersion)
        }
        return .relayedMessage(messageObject: messageObject, messageType: messageType)
    }
}
