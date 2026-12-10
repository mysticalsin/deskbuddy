//
//  ExtensionOriginAllowList.swift
//  DeskbuddyBrowserHostCore
//
//  Chrome starts a native host with the calling extension's origin
//  (`chrome-extension://<id>/`) as the first argument. The manifest's
//  `allowed_origins` already limits who can launch us, but the host checks
//  again against `BrowserBridge/extension-ids.txt`, which the app keeps up to
//  date, so a stale manifest left in some browser cannot let an unknown
//  extension drive the user's browser through the app.
//

import Foundation

public enum ExtensionOriginAllowList {
    public static let chromeExtensionOriginScheme = "chrome-extension://"

    /// The extension ID inside `chrome-extension://<id>/`, or nil when the
    /// argument is missing or is not an extension origin. Chrome IDs are 32
    /// characters from `a`–`p`; anything else is rejected.
    public static func extensionID(fromCallerOrigin callerOrigin: String?) -> String? {
        guard let callerOrigin, callerOrigin.hasPrefix(chromeExtensionOriginScheme) else { return nil }
        var originRemainder = callerOrigin.dropFirst(chromeExtensionOriginScheme.count)
        if originRemainder.hasSuffix("/") {
            originRemainder = originRemainder.dropLast()
        }
        let candidateExtensionID = String(originRemainder)
        return isWellFormedExtensionID(candidateExtensionID) ? candidateExtensionID : nil
    }

    public static func isWellFormedExtensionID(_ candidateExtensionID: String) -> Bool {
        guard candidateExtensionID.count == 32 else { return false }
        return candidateExtensionID.unicodeScalars.allSatisfy { scalar in
            scalar.value >= UnicodeScalar("a").value && scalar.value <= UnicodeScalar("p").value
        }
    }

    /// Extension IDs listed in `extension-ids.txt`: one per line, surrounding
    /// whitespace ignored, blank lines and `#` comments skipped.
    public static func allowedExtensionIDs(fromExtensionIDsFileContents fileContents: String) -> Set<String> {
        var allowedIDs = Set<String>()
        for line in fileContents.split(whereSeparator: \.isNewline) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty || trimmedLine.hasPrefix("#") { continue }
            allowedIDs.insert(trimmedLine)
        }
        return allowedIDs
    }

    /// True only when the caller origin names a well-formed extension ID that
    /// the allow-list contains. A missing or unreadable file means nothing is
    /// allowed (the caller passes nil contents).
    public static func isCallerOriginAllowed(callerOrigin: String?, extensionIDsFileContents: String?) -> Bool {
        guard let callerExtensionID = extensionID(fromCallerOrigin: callerOrigin),
              let extensionIDsFileContents else {
            return false
        }
        return allowedExtensionIDs(fromExtensionIDsFileContents: extensionIDsFileContents).contains(callerExtensionID)
    }
}
