//
//  BridgeReadyStateTracker.swift
//  DeskbuddyBrowserHostCore
//
//  The extension learns whether it may act (`selected`) and whether the app
//  answers (`app`) from `ready` frames. The host pushes one only when that
//  pair changes, so a steady stream of long polls does not spam the
//  extension, and an unreachable app is reported once rather than on every
//  2 s retry.
//

import Foundation

public struct BridgeReadyState: Equatable, Sendable {
    public let isSelectedProfile: Bool
    public let isAppReachable: Bool

    public init(isSelectedProfile: Bool, isAppReachable: Bool) {
        self.isSelectedProfile = isSelectedProfile
        self.isAppReachable = isAppReachable
    }

    /// What the host reports while the app cannot be reached, and what it
    /// sends a caller whose origin is not allowed.
    public static let appUnreachable = BridgeReadyState(isSelectedProfile: false, isAppReachable: false)

    /// `{"type":"ready","selected":<bool>,"app":<bool>}` (EXTENSION.md §7.3).
    /// Built by hand so the key order is stable and matches the docs.
    public func readyMessageJSONData() -> Data {
        let readyMessageJSON = "{\"type\":\"ready\",\"selected\":\(isSelectedProfile),\"app\":\(isAppReachable)}"
        return Data(readyMessageJSON.utf8)
    }
}

public struct BridgeReadyStateTracker {
    /// The last state actually sent to the extension; nil until the first one.
    public private(set) var lastSentReadyState: BridgeReadyState?

    public init() {}

    /// Returns the state to send when it differs from the last one sent (the
    /// very first observation always counts as a change), and records it.
    /// Returns nil when nothing changed.
    public mutating func readyStateToSend(afterObserving observedReadyState: BridgeReadyState) -> BridgeReadyState? {
        guard observedReadyState != lastSentReadyState else { return nil }
        lastSentReadyState = observedReadyState
        return observedReadyState
    }
}
