//
//  BridgeConnectionInfo.swift
//  DeskbuddyBrowserHostCore
//
//  Where the host finds the app: `BrowserBridge/connection.json`, which the
//  app rewrites at every launch with its random port and a fresh token
//  (docs/P4-CONTRACTS.md §1). The host re-reads it before every poll attempt
//  so an app restart is picked up without restarting the host.
//

import Foundation

public struct BridgeConnectionInfo: Equatable, Sendable {
    public let port: Int
    public let bearerToken: String
    public let appProcessIdentifier: Int?

    public init(port: Int, bearerToken: String, appProcessIdentifier: Int?) {
        self.port = port
        self.bearerToken = bearerToken
        self.appProcessIdentifier = appProcessIdentifier
    }

    /// `http://127.0.0.1:<port>/mcp/host` (contract §2.2).
    public var hostEndpointURL: URL {
        return URL(string: "http://127.0.0.1:\(port)/mcp/host")!
    }
}

public enum BridgeConnectionInfoError: Error, Equatable {
    case notAJSONObject
    case missingOrInvalidPort
    case missingOrEmptyToken
}

public enum BridgeConnectionInfoParser {
    /// Parses `{"port": <int>, "token": "<hex>", "pid": <int>}`. `pid` is
    /// optional for the host; port and token are required.
    public static func parse(connectionFileData: Data) throws -> BridgeConnectionInfo {
        guard let connectionObject = (try? JSONSerialization.jsonObject(with: connectionFileData)) as? [String: Any] else {
            throw BridgeConnectionInfoError.notAJSONObject
        }
        guard let portNumber = connectionObject["port"] as? NSNumber,
              !isJSONBoolean(portNumber),
              let port = Int(exactly: portNumber.doubleValue),
              (1...65535).contains(port) else {
            throw BridgeConnectionInfoError.missingOrInvalidPort
        }
        guard let bearerToken = connectionObject["token"] as? String,
              !bearerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeConnectionInfoError.missingOrEmptyToken
        }
        var appProcessIdentifier: Int?
        if let processIdentifierNumber = connectionObject["pid"] as? NSNumber, !isJSONBoolean(processIdentifierNumber) {
            appProcessIdentifier = Int(exactly: processIdentifierNumber.doubleValue)
        }
        return BridgeConnectionInfo(port: port, bearerToken: bearerToken, appProcessIdentifier: appProcessIdentifier)
    }

    /// JSONSerialization turns `true` into an NSNumber too; a boolean must
    /// not pass as port 1.
    private static func isJSONBoolean(_ number: NSNumber) -> Bool {
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

/// Paths under the Deskbuddy support folder (contract §1).
public enum DeskbuddySupportPaths {
    /// Testing-only override for the support folder, so a smoke test can
    /// point the host at a temporary `connection.json` and allow-list.
    public static let supportDirectoryEnvironmentVariableName = "DESKBUDDY_SUPPORT_DIR"

    public static func supportDirectoryURL(environment: [String: String], homeDirectoryURL: URL) -> URL {
        if let overriddenSupportDirectory = environment[supportDirectoryEnvironmentVariableName],
           !overriddenSupportDirectory.isEmpty {
            return URL(fileURLWithPath: overriddenSupportDirectory, isDirectory: true)
        }
        return homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Deskbuddy", isDirectory: true)
    }

    public static func browserBridgeDirectoryURL(supportDirectoryURL: URL) -> URL {
        return supportDirectoryURL.appendingPathComponent("BrowserBridge", isDirectory: true)
    }

    public static func connectionFileURL(supportDirectoryURL: URL) -> URL {
        return browserBridgeDirectoryURL(supportDirectoryURL: supportDirectoryURL)
            .appendingPathComponent("connection.json", isDirectory: false)
    }

    public static func extensionIDsFileURL(supportDirectoryURL: URL) -> URL {
        return browserBridgeDirectoryURL(supportDirectoryURL: supportDirectoryURL)
            .appendingPathComponent("extension-ids.txt", isDirectory: false)
    }

    /// The URL the host opens when the extension asks to open the app.
    public static let openAppSettingsURLString = "deskbuddy://settings/browser"
}
