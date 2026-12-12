//
//  UpdateFeedConfiguration.swift
//  leanring-buddy
//
//  Decides whether the Sparkle updater may start: it needs an https appcast
//  feed URL (`SUFeedURL`) and the EdDSA public key that signs updates
//  (`SUPublicEDKey`, base64 of 32 bytes). Both are empty in the repo's
//  Info.plist, so a developer build reports "updates not configured"
//  instead of failing. Pure Foundation so the logic tests compile it alone.
//

import Foundation

nonisolated enum UpdateUnavailableReason: Equatable, Sendable {
    case missingFeedURL
    case invalidFeedURL
    case missingPublicEDKey
    case invalidPublicEDKey
    case sparkleNotLinked
    case updaterFailedToStart(errorDescription: String)

    /// Plain-English explanation shown under the Updates settings row.
    var userFacingMessage: String {
        switch self {
        case .missingFeedURL:
            return String(localized: "Automatic updates are off in this build: no update feed is configured.")
        case .invalidFeedURL:
            return String(localized: "Automatic updates are off in this build: the update feed address must be an https URL.")
        case .missingPublicEDKey:
            return String(localized: "Automatic updates are off in this build: no update signing key is configured.")
        case .invalidPublicEDKey:
            return String(localized: "Automatic updates are off in this build: the update signing key is not valid.")
        case .sparkleNotLinked:
            return String(localized: "Automatic updates are off in this build: the updater is not included.")
        case .updaterFailedToStart(let errorDescription):
            return String(localized: "The updater could not start: \(errorDescription)")
        }
    }
}

nonisolated enum UpdateFeedConfigurationStatus: Equatable, Sendable {
    case ready(feedURL: URL, publicEDKey: String)
    case unavailable(UpdateUnavailableReason)
}

nonisolated enum UpdateFeedConfiguration {
    /// Length in bytes of an Ed25519 public key.
    static let ed25519PublicKeyByteCount = 32

    static func evaluate(feedURLString: String?, publicEDKey: String?) -> UpdateFeedConfigurationStatus {
        let trimmedFeedURLString = feedURLString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedFeedURLString.isEmpty else {
            return .unavailable(.missingFeedURL)
        }
        // Sparkle verifies the EdDSA signature of every download, but the
        // feed itself should still come over TLS.
        guard let feedURL = URL(string: trimmedFeedURLString),
              feedURL.scheme?.lowercased() == "https",
              let feedHost = feedURL.host, !feedHost.isEmpty else {
            return .unavailable(.invalidFeedURL)
        }

        let trimmedPublicEDKey = publicEDKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedPublicEDKey.isEmpty else {
            return .unavailable(.missingPublicEDKey)
        }
        guard let publicKeyBytes = Data(base64Encoded: trimmedPublicEDKey),
              publicKeyBytes.count == ed25519PublicKeyByteCount else {
            return .unavailable(.invalidPublicEDKey)
        }

        return .ready(feedURL: feedURL, publicEDKey: trimmedPublicEDKey)
    }
}
