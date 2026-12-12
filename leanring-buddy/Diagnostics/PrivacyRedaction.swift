//
//  PrivacyRedaction.swift
//  leanring-buddy
//
//  The "nothing personal leaves the Mac" rules shared by the diagnostics
//  report and analytics: scrubs emails, tokens/keys, home-folder paths and
//  the user's own names out of free text, and reduces analytics property
//  values to short identifiers. Pure Foundation so the logic tests compile
//  it on its own; nonisolated because the app target defaults to MainActor
//  isolation and the report is built off the main thread.
//

import Foundation

nonisolated enum PrivacyRedaction {
    static let emailPlaceholder = "[email]"
    static let tokenPlaceholder = "[redacted]"
    static let namePlaceholder = "[name]"
    static let homeFolderUserPlaceholder = "/Users/[user]"

    /// Anything shaped like an email address.
    private static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#

    /// Credential shapes: JWTs (three base64url segments starting `eyJ`),
    /// well-known key prefixes (`sk-`, `pk_`, `ghp_`, `xoxb-`…) and any long
    /// unbroken run of base64/hex characters that mixes letters and digits,
    /// which is what API keys, bearer tokens and secrets look like. Hyphens
    /// are left out of that last class so dated file names and model ids
    /// ("deskbuddy-diagnostics-2026-12-10-184501") are not mistaken for keys.
    private static let tokenPatterns = [
        #"eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*"#,
        #"\b(?:sk|pk|rk|ghp|gho|ghs|xox[abposr]|phc|phx)[-_][A-Za-z0-9_\-]{8,}"#,
        #"(?=[A-Za-z0-9+/=_]*[0-9])(?=[A-Za-z0-9+/=_]*[A-Za-z])[A-Za-z0-9+/=_]{32,}"#,
    ]

    /// `/Users/<account>` in paths (log lines, crash messages).
    private static let homeFolderPattern = #"/Users/[^/\s:'"]+"#

    /// Returns `text` with emails, credential-shaped strings, home-folder
    /// account names and the given personal names replaced by placeholders.
    /// Names shorter than three characters are ignored so a name like "Al"
    /// does not blank out unrelated words.
    static func redact(_ text: String, personalNames: [String] = []) -> String {
        var redactedText = text
        redactedText = replaceMatches(of: emailPattern, in: redactedText, with: emailPlaceholder, caseInsensitive: false)
        for tokenPattern in tokenPatterns {
            redactedText = replaceMatches(of: tokenPattern, in: redactedText, with: tokenPlaceholder, caseInsensitive: false)
        }
        redactedText = replaceMatches(of: homeFolderPattern, in: redactedText, with: homeFolderUserPlaceholder, caseInsensitive: false)

        // Longest names first so "Ada Lovelace" is replaced before "Ada".
        let usablePersonalNames = personalNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }
        for personalName in usablePersonalNames {
            let escapedPersonalName = NSRegularExpression.escapedPattern(for: personalName)
            redactedText = replaceMatches(of: #"\b"# + escapedPersonalName + #"\b"#, in: redactedText, with: namePlaceholder, caseInsensitive: true)
        }
        return redactedText
    }

    /// The names worth scrubbing for a user: account short name, full name
    /// and each part of the full name ("Ada Lovelace" → both words).
    static func personalNames(accountShortName: String, fullName: String) -> [String] {
        var personalNames = [accountShortName, fullName]
        personalNames.append(contentsOf: fullName.split(separator: " ").map(String.init))
        return Array(Set(personalNames.filter { !$0.isEmpty }))
    }

    /// True when the value looks like it carries a secret or an address, so
    /// a settings snapshot can drop it even under an allow-listed key.
    static func looksSensitive(_ value: String) -> Bool {
        redact(value) != value
    }

    /// Reduces an analytics property to a short lowercase identifier
    /// (`[a-z0-9_-]`, at most 40 characters) so free text, names or content
    /// can never ride along with an event. Empty input becomes "unknown".
    static func analyticsSafeIdentifier(_ value: String) -> String {
        let allowedCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789_-")
        let lowercasedValue = value.lowercased().replacingOccurrences(of: " ", with: "_")
        let identifier = String(lowercasedValue.filter { allowedCharacters.contains($0) }.prefix(40))
        return identifier.isEmpty ? "unknown" : identifier
    }

    private static func replaceMatches(of pattern: String, in text: String, with replacement: String, caseInsensitive: Bool) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regularExpression = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let fullRange = NSRange(text.startIndex..., in: text)
        let escapedReplacement = NSRegularExpression.escapedTemplate(for: replacement)
        return regularExpression.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: escapedReplacement)
    }
}
