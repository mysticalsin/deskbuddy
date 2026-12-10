//
//  BrowserHostTools.swift
//  leanring-buddy
//
//  The native browser host's tools on `/mcp/host` (contract §2.2):
//  `browser_poll` (long poll for host→extension messages plus the `ready`
//  state) and `browser_reply` (an extension→host message).
//

import Foundation

nonisolated enum BrowserHostTools {
    static let supportedProtocolVersion = 1

    static func toolDefinitions(bridge: BrowserBridge) -> [LocalMCPToolDefinition] {
        [
            LocalMCPToolDefinition(
                name: "browser_poll",
                description: "Native host only. Waits up to waitMs for messages for this Chrome profile; returns ready {selected, app} and messages.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "profileId": .object(["type": .string("string")]),
                        "protocol": .object(["type": .string("integer")]),
                        "waitMs": .object(["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(BrowserBridge.maximumPollWaitMilliseconds)]),
                    ]),
                    "required": .array([.string("profileId")]),
                ]),
                handler: { toolArguments in
                    guard let profileID = validProfileID(toolArguments["profileId"]) else {
                        return .failure("browser_poll needs profileId.")
                    }
                    if let protocolVersion = toolArguments["protocol"], protocolVersion.integerValue != supportedProtocolVersion {
                        return .failure("Unsupported protocol; this app speaks protocol \(supportedProtocolVersion).")
                    }
                    let waitMilliseconds = toolArguments["waitMs"]?.integerValue ?? BrowserBridge.maximumPollWaitMilliseconds
                    let pollResult = await bridge.poll(profileID: profileID, waitMilliseconds: waitMilliseconds)
                    return .success(pollResult)
                }
            ),
            LocalMCPToolDefinition(
                name: "browser_reply",
                description: "Native host only. Delivers one extension message (result, stop or openApp).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "profileId": .object(["type": .string("string")]),
                        "message": .object(["type": .string("object")]),
                    ]),
                    "required": .array([.string("profileId"), .string("message")]),
                ]),
                handler: { toolArguments in
                    guard let profileID = validProfileID(toolArguments["profileId"]) else {
                        return .failure("browser_reply needs profileId.")
                    }
                    guard let message = toolArguments["message"], message.objectValue != nil else {
                        return .failure("browser_reply needs message: an object.")
                    }
                    await bridge.reply(profileID: profileID, message: message)
                    return .success(.object(["ok": .bool(true)]))
                }
            ),
        ]
    }

    /// Profile ids are the extension's UUIDs; anything empty or absurdly
    /// long is refused rather than stored.
    private static func validProfileID(_ profileIDValue: LocalMCPJSONValue?) -> String? {
        guard let profileID = profileIDValue?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !profileID.isEmpty, profileID.count <= 128 else { return nil }
        return profileID
    }
}
