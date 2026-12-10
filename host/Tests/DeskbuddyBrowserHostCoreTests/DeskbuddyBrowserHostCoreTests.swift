//
//  DeskbuddyBrowserHostCoreTests.swift
//  DeskbuddyBrowserHostCoreTests
//
//  Unit tests for the native host's pure logic: framing (including frames
//  split across reads and the size limits), the origin allow-list, ready
//  change tracking, connection.json, and MCP request/response handling.
//

import DeskbuddyBrowserHostCore
import Foundation
import XCTest

final class NativeMessagingFrameCodecTests: XCTestCase {
    func testEncoderWritesLittleEndianLengthPrefix() throws {
        let jsonPayload = Data("{\"type\":\"stop\"}".utf8)
        let encodedFrame = try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: jsonPayload)
        XCTAssertEqual(Array(encodedFrame.prefix(4)), [UInt8(jsonPayload.count), 0, 0, 0])
        XCTAssertEqual(encodedFrame.dropFirst(4), jsonPayload)

        let threeHundredBytePayload = Data(repeating: 0x20, count: 300)
        let largerFrame = try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: threeHundredBytePayload)
        XCTAssertEqual(Array(largerFrame.prefix(4)), [0x2C, 0x01, 0, 0], "300 = 0x012C, least significant byte first")
    }

    func testEncoderRejectsPayloadsAtOrAboveOneMegabyte() throws {
        let largestAllowedPayload = Data(repeating: 0x20, count: NativeMessagingFrameLimits.outgoingFrameByteCountLimit - 1)
        XCTAssertNoThrow(try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: largestAllowedPayload))

        let oneMegabytePayload = Data(repeating: 0x20, count: NativeMessagingFrameLimits.outgoingFrameByteCountLimit)
        XCTAssertThrowsError(try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: oneMegabytePayload)) { thrownError in
            XCTAssertEqual(thrownError as? NativeMessagingFrameError, .outgoingFrameTooLarge(payloadByteCount: oneMegabytePayload.count))
        }
    }

    func testDecoderReassemblesFramesFedOneByteAtATime() throws {
        let firstPayload = Data("{\"type\":\"hello\",\"protocol\":1,\"profileId\":\"p1\"}".utf8)
        let secondPayload = Data("{\"type\":\"stop\"}".utf8)
        var concatenatedStream = try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: firstPayload)
        concatenatedStream.append(try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: secondPayload))

        var frameDecoder = NativeMessagingFrameDecoder()
        var decodedPayloads: [Data] = []
        for streamByte in concatenatedStream {
            frameDecoder.appendReceivedBytes(Data([streamByte]))
            while let decodedPayload = try frameDecoder.nextCompleteFrame() {
                decodedPayloads.append(decodedPayload)
            }
        }
        XCTAssertEqual(decodedPayloads, [firstPayload, secondPayload])
        XCTAssertEqual(frameDecoder.bufferedByteCount, 0)
    }

    func testDecoderReturnsSeveralFramesFromOneRead() throws {
        let payloads = (0..<3).map { frameIndex in Data("{\"index\":\(frameIndex)}".utf8) }
        var concatenatedStream = Data()
        for payload in payloads {
            concatenatedStream.append(try NativeMessagingFrameEncoder.encodeFrame(jsonPayload: payload))
        }
        // Add half of a fourth frame's prefix: it must stay buffered.
        concatenatedStream.append(contentsOf: [10, 0])

        var frameDecoder = NativeMessagingFrameDecoder()
        frameDecoder.appendReceivedBytes(concatenatedStream)
        var decodedPayloads: [Data] = []
        while let decodedPayload = try frameDecoder.nextCompleteFrame() {
            decodedPayloads.append(decodedPayload)
        }
        XCTAssertEqual(decodedPayloads, payloads)
        XCTAssertEqual(frameDecoder.bufferedByteCount, 2)
    }

    func testDecoderHandlesEmptyPayloadFrame() throws {
        var frameDecoder = NativeMessagingFrameDecoder()
        frameDecoder.appendReceivedBytes(Data([0, 0, 0, 0]))
        XCTAssertEqual(try frameDecoder.nextCompleteFrame(), Data())
        XCTAssertNil(try frameDecoder.nextCompleteFrame())
    }

    func testDecoderRejectsFramesOverSixtyFourMebibytesFromThePrefixAlone() {
        let oversizeByteCount = NativeMessagingFrameLimits.maximumIncomingFrameByteCount + 1
        var frameDecoder = NativeMessagingFrameDecoder()
        frameDecoder.appendReceivedBytes(Data([
            UInt8(truncatingIfNeeded: oversizeByteCount),
            UInt8(truncatingIfNeeded: oversizeByteCount >> 8),
            UInt8(truncatingIfNeeded: oversizeByteCount >> 16),
            UInt8(truncatingIfNeeded: oversizeByteCount >> 24),
        ]))
        XCTAssertThrowsError(try frameDecoder.nextCompleteFrame()) { thrownError in
            XCTAssertEqual(thrownError as? NativeMessagingFrameError, .incomingFrameTooLarge(announcedByteCount: oversizeByteCount))
        }
    }

    func testDecoderAcceptsAnnouncedLengthOfExactlySixtyFourMebibytes() throws {
        let exactLimitByteCount = NativeMessagingFrameLimits.maximumIncomingFrameByteCount
        var frameDecoder = NativeMessagingFrameDecoder()
        frameDecoder.appendReceivedBytes(Data([
            UInt8(truncatingIfNeeded: exactLimitByteCount),
            UInt8(truncatingIfNeeded: exactLimitByteCount >> 8),
            UInt8(truncatingIfNeeded: exactLimitByteCount >> 16),
            UInt8(truncatingIfNeeded: exactLimitByteCount >> 24),
        ]))
        // Not an error, just waiting for the body.
        XCTAssertNil(try frameDecoder.nextCompleteFrame())
    }
}

final class ExtensionOriginAllowListTests: XCTestCase {
    let allowedExtensionID = "abcdefghijklmnopabcdefghijklmnop"
    let otherExtensionID = "ponmlkjihgfedcbaponmlkjihgfedcba"

    func testExtractsIDFromChromeOrigin() {
        XCTAssertEqual(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "chrome-extension://\(allowedExtensionID)/"), allowedExtensionID)
        XCTAssertEqual(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "chrome-extension://\(allowedExtensionID)"), allowedExtensionID)
    }

    func testRejectsMalformedOrigins() {
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: nil))
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: ""))
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "https://\(allowedExtensionID)/"))
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "chrome-extension://short/"))
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "chrome-extension://abcdefghijklmnopabcdefghijklmnoz/"), "z is outside a–p")
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "chrome-extension://\(allowedExtensionID)/extra"))
        XCTAssertNil(ExtensionOriginAllowList.extensionID(fromCallerOrigin: "--parent-window=0"))
    }

    func testParsesAllowListFileWithBlankLinesCommentsAndWhitespace() {
        let fileContents = "# dev build\n  \(allowedExtensionID)  \r\n\n\(otherExtensionID)\n"
        XCTAssertEqual(
            ExtensionOriginAllowList.allowedExtensionIDs(fromExtensionIDsFileContents: fileContents),
            [allowedExtensionID, otherExtensionID]
        )
    }

    func testCallerOriginCheck() {
        let fileContents = "\(allowedExtensionID)\n"
        XCTAssertTrue(ExtensionOriginAllowList.isCallerOriginAllowed(
            callerOrigin: "chrome-extension://\(allowedExtensionID)/", extensionIDsFileContents: fileContents))
        XCTAssertFalse(ExtensionOriginAllowList.isCallerOriginAllowed(
            callerOrigin: "chrome-extension://\(otherExtensionID)/", extensionIDsFileContents: fileContents))
        XCTAssertFalse(ExtensionOriginAllowList.isCallerOriginAllowed(
            callerOrigin: "chrome-extension://\(allowedExtensionID)/", extensionIDsFileContents: nil), "missing file allows nothing")
        XCTAssertFalse(ExtensionOriginAllowList.isCallerOriginAllowed(
            callerOrigin: nil, extensionIDsFileContents: fileContents))
        XCTAssertFalse(ExtensionOriginAllowList.isCallerOriginAllowed(
            callerOrigin: "chrome-extension://\(allowedExtensionID)/", extensionIDsFileContents: ""))
    }
}

final class BridgeReadyStateTrackerTests: XCTestCase {
    func testSendsFirstStateThenOnlyChanges() {
        var readyStateTracker = BridgeReadyStateTracker()
        let selectedAndReachable = BridgeReadyState(isSelectedProfile: true, isAppReachable: true)
        let notSelectedButReachable = BridgeReadyState(isSelectedProfile: false, isAppReachable: true)

        XCTAssertEqual(readyStateTracker.readyStateToSend(afterObserving: notSelectedButReachable), notSelectedButReachable, "first observation is sent")
        XCTAssertNil(readyStateTracker.readyStateToSend(afterObserving: notSelectedButReachable))
        XCTAssertEqual(readyStateTracker.readyStateToSend(afterObserving: selectedAndReachable), selectedAndReachable)
        XCTAssertNil(readyStateTracker.readyStateToSend(afterObserving: selectedAndReachable))
    }

    func testUnreachableIsReportedOncePerOutage() {
        var readyStateTracker = BridgeReadyStateTracker()
        let selectedAndReachable = BridgeReadyState(isSelectedProfile: true, isAppReachable: true)
        _ = readyStateTracker.readyStateToSend(afterObserving: selectedAndReachable)

        XCTAssertEqual(readyStateTracker.readyStateToSend(afterObserving: .appUnreachable), .appUnreachable)
        XCTAssertNil(readyStateTracker.readyStateToSend(afterObserving: .appUnreachable), "retries do not resend")
        XCTAssertNil(readyStateTracker.readyStateToSend(afterObserving: .appUnreachable))
        XCTAssertEqual(readyStateTracker.readyStateToSend(afterObserving: selectedAndReachable), selectedAndReachable, "recovery is sent")
    }

    func testUnreachableBeforeAnyPollIsSent() {
        var readyStateTracker = BridgeReadyStateTracker()
        XCTAssertEqual(readyStateTracker.readyStateToSend(afterObserving: .appUnreachable), .appUnreachable)
    }

    func testReadyMessageJSON() throws {
        let readyJSON = String(decoding: BridgeReadyState(isSelectedProfile: true, isAppReachable: false).readyMessageJSONData(), as: UTF8.self)
        XCTAssertEqual(readyJSON, "{\"type\":\"ready\",\"selected\":true,\"app\":false}")
        XCTAssertEqual(
            String(decoding: BridgeReadyState.appUnreachable.readyMessageJSONData(), as: UTF8.self),
            "{\"type\":\"ready\",\"selected\":false,\"app\":false}"
        )
    }
}

final class BridgeConnectionInfoTests: XCTestCase {
    func testParsesConnectionFile() throws {
        let token = String(repeating: "ab", count: 32)
        let connectionInfo = try BridgeConnectionInfoParser.parse(
            connectionFileData: Data("{\"port\": 51234, \"token\": \"\(token)\", \"pid\": 4321}".utf8))
        XCTAssertEqual(connectionInfo, BridgeConnectionInfo(port: 51234, bearerToken: token, appProcessIdentifier: 4321))
        XCTAssertEqual(connectionInfo.hostEndpointURL.absoluteString, "http://127.0.0.1:51234/mcp/host")
    }

    func testPidIsOptional() throws {
        let connectionInfo = try BridgeConnectionInfoParser.parse(connectionFileData: Data("{\"port\":80,\"token\":\"t\"}".utf8))
        XCTAssertNil(connectionInfo.appProcessIdentifier)
    }

    func testRejectsBadConnectionFiles() {
        let invalidFilesAndExpectedErrors: [(String, BridgeConnectionInfoError)] = [
            ("not json", .notAJSONObject),
            ("[1,2]", .notAJSONObject),
            ("{\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":\"80\",\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":true,\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":0,\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":70000,\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":80.5,\"token\":\"t\"}", .missingOrInvalidPort),
            ("{\"port\":80}", .missingOrEmptyToken),
            ("{\"port\":80,\"token\":\"  \"}", .missingOrEmptyToken),
        ]
        for (fileContents, expectedError) in invalidFilesAndExpectedErrors {
            XCTAssertThrowsError(try BridgeConnectionInfoParser.parse(connectionFileData: Data(fileContents.utf8)), fileContents) { thrownError in
                XCTAssertEqual(thrownError as? BridgeConnectionInfoError, expectedError, fileContents)
            }
        }
    }

    func testSupportPathsAndEnvironmentOverride() {
        let homeDirectoryURL = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let defaultSupportURL = DeskbuddySupportPaths.supportDirectoryURL(environment: [:], homeDirectoryURL: homeDirectoryURL)
        XCTAssertEqual(defaultSupportURL.path, "/Users/someone/Library/Application Support/Deskbuddy")
        XCTAssertEqual(DeskbuddySupportPaths.connectionFileURL(supportDirectoryURL: defaultSupportURL).path,
                       "/Users/someone/Library/Application Support/Deskbuddy/BrowserBridge/connection.json")
        XCTAssertEqual(DeskbuddySupportPaths.extensionIDsFileURL(supportDirectoryURL: defaultSupportURL).path,
                       "/Users/someone/Library/Application Support/Deskbuddy/BrowserBridge/extension-ids.txt")

        let overriddenSupportURL = DeskbuddySupportPaths.supportDirectoryURL(
            environment: ["DESKBUDDY_SUPPORT_DIR": "/tmp/fake-support"], homeDirectoryURL: homeDirectoryURL)
        XCTAssertEqual(overriddenSupportURL.path, "/tmp/fake-support")
        XCTAssertEqual(
            DeskbuddySupportPaths.supportDirectoryURL(environment: ["DESKBUDDY_SUPPORT_DIR": ""], homeDirectoryURL: homeDirectoryURL),
            defaultSupportURL, "an empty override is ignored")
    }
}

final class HostMCPProtocolTests: XCTestCase {
    func parseJSONObject(_ jsonData: Data) throws -> [String: Any] {
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
    }

    func testBrowserPollRequest() throws {
        let requestObject = try parseJSONObject(HostMCPProtocol.browserPollRequestBody(requestID: 7, profileID: "profile-1"))
        XCTAssertEqual(requestObject["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(requestObject["id"] as? Int, 7)
        XCTAssertEqual(requestObject["method"] as? String, "tools/call")
        let requestParams = try XCTUnwrap(requestObject["params"] as? [String: Any])
        XCTAssertEqual(requestParams["name"] as? String, "browser_poll")
        let pollArguments = try XCTUnwrap(requestParams["arguments"] as? [String: Any])
        XCTAssertEqual(pollArguments["profileId"] as? String, "profile-1")
        XCTAssertEqual(pollArguments["protocol"] as? Int, 1)
        XCTAssertEqual(pollArguments["waitMs"] as? Int, 25_000)
    }

    func testBrowserReplyRequestCarriesMessageUnchanged() throws {
        let extensionMessage: [String: Any] = ["type": "result", "id": "c1", "result": ["tabId": 812, "url": "https://shop.example/"]]
        let requestObject = try parseJSONObject(HostMCPProtocol.browserReplyRequestBody(
            requestID: 8, profileID: "profile-1", extensionMessage: extensionMessage))
        let requestParams = try XCTUnwrap(requestObject["params"] as? [String: Any])
        XCTAssertEqual(requestParams["name"] as? String, "browser_reply")
        let replyArguments = try XCTUnwrap(requestParams["arguments"] as? [String: Any])
        XCTAssertEqual(replyArguments["profileId"] as? String, "profile-1")
        XCTAssertEqual(replyArguments["message"] as? NSDictionary, extensionMessage as NSDictionary)

        let requestText = String(decoding: try HostMCPProtocol.browserReplyRequestBody(
            requestID: 8, profileID: "p", extensionMessage: extensionMessage), as: UTF8.self)
        XCTAssertTrue(requestText.contains("https://shop.example/"), "slashes are not escaped")
    }

    func testRequestHeaders() {
        let requestHeaders = HostMCPProtocol.requestHeaders(bearerToken: "secret")
        XCTAssertEqual(requestHeaders["Authorization"], "Bearer secret")
        XCTAssertEqual(requestHeaders["Content-Type"], "application/json")
        XCTAssertEqual(requestHeaders["MCP-Protocol-Version"], "2025-06-18")
    }

    func testUnwrapPrefersStructuredContent() throws {
        let responseBody = Data("""
        {"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"{\\"from\\":\\"text\\"}"}],"structuredContent":{"from":"structured"}}}
        """.utf8)
        let toolResult = try HostToolCallResultUnwrapper.unwrapToolResultObject(fromResponseBody: responseBody)
        XCTAssertEqual(toolResult["from"] as? String, "structured")
    }

    func testUnwrapFallsBackToTextContent() throws {
        let responseBody = Data("""
        {"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"image","data":"AAAA","mimeType":"image/jpeg"},{"type":"text","text":"{\\"ok\\":true}"}]}}
        """.utf8)
        let toolResult = try HostToolCallResultUnwrapper.unwrapToolResultObject(fromResponseBody: responseBody)
        XCTAssertEqual(toolResult["ok"] as? Bool, true)
    }

    func testUnwrapErrors() {
        let responsesAndExpectedErrors: [(String, HostToolCallError)] = [
            ("<html>", .responseIsNotJSONObject),
            ("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}",
             .jsonRPCError(code: -32601, message: "Method not found")),
            ("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":\"Unknown tool\"}]}}",
             .toolReportedError(message: "Unknown tool")),
            ("{\"jsonrpc\":\"2.0\",\"id\":1}", .resultMissing),
            ("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"plain words\"}]}}",
             .resultHasNoStructuredOrTextContent),
        ]
        for (responseText, expectedError) in responsesAndExpectedErrors {
            XCTAssertThrowsError(try HostToolCallResultUnwrapper.unwrapToolResultObject(fromResponseBody: Data(responseText.utf8)), responseText) { thrownError in
                XCTAssertEqual(thrownError as? HostToolCallError, expectedError, responseText)
            }
        }
    }

    func testPollResultParsing() throws {
        let toolResultObject: [String: Any] = [
            "ready": ["selected": true, "app": true],
            "messages": [
                ["type": "command", "id": "c1", "task": "job/1", "operation": "open", "url": "https://shop.example/"],
                "not an object",
                ["type": "stop"],
            ],
        ]
        let pollResult = BrowserPollResultParser.parse(toolResultObject: toolResultObject)
        XCTAssertEqual(pollResult.readyState, BridgeReadyState(isSelectedProfile: true, isAppReachable: true))
        XCTAssertEqual(pollResult.extensionMessageJSONPayloads.count, 2)
        XCTAssertEqual(pollResult.droppedNonObjectMessageCount, 1)
        let firstForwardedMessage = try parseJSONObject(pollResult.extensionMessageJSONPayloads[0])
        XCTAssertEqual(firstForwardedMessage["operation"] as? String, "open")
        XCTAssertEqual(firstForwardedMessage["url"] as? String, "https://shop.example/")
    }

    func testPollResultDefaultsNeverGrantSelection() {
        let pollResult = BrowserPollResultParser.parse(toolResultObject: [:])
        XCTAssertEqual(pollResult.readyState, BridgeReadyState(isSelectedProfile: false, isAppReachable: true))
        XCTAssertTrue(pollResult.extensionMessageJSONPayloads.isEmpty)
    }
}

final class ExtensionFrameClassifierTests: XCTestCase {
    func testHello() {
        guard case .hello(let profileID, let protocolVersion) = ExtensionFrameClassifier.classify(
            framePayload: Data("{\"type\":\"hello\",\"protocol\":1,\"profileId\":\"abc\"}".utf8)) else {
            return XCTFail("expected hello")
        }
        XCTAssertEqual(profileID, "abc")
        XCTAssertEqual(protocolVersion, 1)
    }

    func testHelloWithoutProfileIsNotAHello() {
        guard case .relayedMessage(_, let messageType) = ExtensionFrameClassifier.classify(
            framePayload: Data("{\"type\":\"hello\",\"protocol\":1}".utf8)) else {
            return XCTFail("expected a relayed message")
        }
        XCTAssertEqual(messageType, "hello")
    }

    func testRelayedMessages() {
        for messageType in ["result", "stop", "openApp"] {
            guard case .relayedMessage(let messageObject, let classifiedType) = ExtensionFrameClassifier.classify(
                framePayload: Data("{\"type\":\"\(messageType)\",\"id\":3}".utf8)) else {
                return XCTFail("expected \(messageType) to be relayed")
            }
            XCTAssertEqual(classifiedType, messageType)
            XCTAssertEqual(messageObject["id"] as? Int, 3)
        }
    }

    func testNonObjectFrames() {
        for framePayloadText in ["[1]", "\"text\"", "{broken"] {
            guard case .notAJSONObject = ExtensionFrameClassifier.classify(framePayload: Data(framePayloadText.utf8)) else {
                return XCTFail("expected \(framePayloadText) to be rejected")
            }
        }
    }
}
