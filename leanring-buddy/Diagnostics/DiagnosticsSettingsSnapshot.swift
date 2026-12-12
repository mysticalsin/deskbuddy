//
//  DiagnosticsSettingsSnapshot.swift
//  leanring-buddy
//
//  Which settings a diagnostics report may show, and how. Only keys on the
//  allow-list below are read; secrets (worker token, Supabase anon key,
//  PostHog key, feed key) are reported as "configured" / "not set" without
//  their values; user content (personal dictionary, jobs, routines, memory,
//  connectors, folders) is never read. Values that still look like a token
//  or an email are dropped. Pure Foundation for the logic tests.
//

import Foundation

nonisolated struct DiagnosticsSettingEntry: Equatable, Sendable {
    let key: String
    let displayValue: String
}

nonisolated enum DiagnosticsSettingsSnapshot {
    /// UserDefaults keys whose values are shown (behaviour toggles, picked
    /// models and voices, languages). Nothing here holds a secret or content.
    static let allowListedValueKeys: [String] = [
        "selectedClaudeModel",
        "companionVoiceEngine",
        "isClickyCursorEnabled",
        "isRealtimeAlwaysOnListeningEnabled",
        "realtimeVoiceName",
        "isNotchEnabled",
        "dictationShortcut",
        "dictationLanguageCode",
        "dictationCleanupEnabled",
        "agentHarnessModel",
        "takeoverModel",
        "hasCompletedOnboarding",
        "hasScreenContentPermission",
        "VoiceTranscriptionProvider",
        "OpenAITranscriptionModel",
        "AppleLanguages",
        "deskbuddy.onboarding.completedAt.v1",
        "deskbuddy.showInDock",
        "deskbuddy.showInScreenRecordings",
        "deskbuddy.cursorColorHex",
        "deskbuddy.voiceSpeed",
        "deskbuddy.agentVoiceAnnouncements",
        "deskbuddy.agentCursorTextAnnouncements",
        "deskbuddy.proactiveSuggestionsEnabled",
        "deskbuddy.alwaysApproveFileUploads",
        "deskbuddy.memoryEnabled",
        "deskbuddy.analyticsEnabled",
        "deskbuddy.developerSettingsVisible",
    ]

    /// Configuration keys that are secrets or private endpoints: the report
    /// only says whether each one is set.
    static let presenceOnlyKeys: [String] = [
        "WorkerBaseURL",
        "WorkerAppToken",
        "SupabaseURL",
        "SupabaseAnonKey",
        "PostHogAPIKey",
        "SUFeedURL",
        "SUPublicEDKey",
    ]

    /// Longest value shown; longer ones are cut so a stray blob cannot fill
    /// the report.
    static let maximumDisplayedValueLength = 80

    static let unsetDisplayValue = "(default)"
    static let configuredDisplayValue = "configured"
    static let notConfiguredDisplayValue = "not set"
    static let withheldDisplayValue = "(withheld)"

    /// Builds the snapshot. `readValue` returns the stored value for a key
    /// (UserDefaults in the app, a dictionary in tests); `isConfigured`
    /// answers presence for the presence-only keys. Keys outside the two
    /// lists are never passed to either closure.
    static func build(
        readValue: (String) -> Any?,
        isConfigured: (String) -> Bool,
        personalNames: [String] = []
    ) -> [DiagnosticsSettingEntry] {
        var settingEntries: [DiagnosticsSettingEntry] = []
        for allowListedKey in allowListedValueKeys {
            let displayValue = displayString(for: readValue(allowListedKey), personalNames: personalNames)
            settingEntries.append(DiagnosticsSettingEntry(key: allowListedKey, displayValue: displayValue))
        }
        for presenceOnlyKey in presenceOnlyKeys {
            let displayValue = isConfigured(presenceOnlyKey) ? configuredDisplayValue : notConfiguredDisplayValue
            settingEntries.append(DiagnosticsSettingEntry(key: presenceOnlyKey, displayValue: displayValue))
        }
        return settingEntries
    }

    /// Renders a stored value as short text. Strings that look like a
    /// secret or an email are withheld outright rather than partly masked.
    static func displayString(for storedValue: Any?, personalNames: [String] = []) -> String {
        guard let storedValue else { return unsetDisplayValue }

        let rawDisplayValue: String
        switch storedValue {
        case let booleanNumber as NSNumber where CFGetTypeID(booleanNumber) == CFBooleanGetTypeID():
            rawDisplayValue = booleanNumber.boolValue ? "true" : "false"
        case let boolValue as Bool:
            rawDisplayValue = boolValue ? "true" : "false"
        case let numberValue as NSNumber:
            rawDisplayValue = numberValue.stringValue
        case let stringValue as String:
            rawDisplayValue = stringValue
        case let dateValue as Date:
            rawDisplayValue = ISO8601DateFormatter().string(from: dateValue)
        case let dataValue as Data:
            // Some settings (e.g. the dictation shortcut) are stored as small
            // JSON blobs; show them when they are short readable text.
            if let decodedText = String(data: dataValue, encoding: .utf8), decodedText.count <= maximumDisplayedValueLength {
                rawDisplayValue = decodedText
            } else {
                return "<\(dataValue.count) bytes>"
            }
        case let arrayValue as [Any]:
            rawDisplayValue = arrayValue.map { displayString(for: $0, personalNames: personalNames) }.joined(separator: ", ")
        default:
            return "<\(String(describing: type(of: storedValue)))>"
        }

        if PrivacyRedaction.looksSensitive(rawDisplayValue) {
            return withheldDisplayValue
        }
        let nameScrubbedValue = PrivacyRedaction.redact(rawDisplayValue, personalNames: personalNames)
        if nameScrubbedValue.count > maximumDisplayedValueLength {
            return String(nameScrubbedValue.prefix(maximumDisplayedValueLength)) + "…"
        }
        return nameScrubbedValue
    }
}
