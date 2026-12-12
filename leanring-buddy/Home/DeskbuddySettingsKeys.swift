//
//  DeskbuddySettingsKeys.swift
//  leanring-buddy
//
//  Every UserDefaults key behind a Deskbuddy setting, in one registry, plus
//  the pure value rules the settings pages and their consumers share (voice
//  speed stops, cursor colour palette, languages, agent models, the agent
//  folder fallback). Foundation-only so tools/logic-tests/home compiles it.
//
//  New keys use the `deskbuddy.` prefix. Older keys keep their names because
//  existing installs already have values under them.
//

import Foundation

nonisolated enum DeskbuddySettingsKeys {

    // MARK: New keys owned by the Home settings

    /// Bool, default false. Dock icon on (regular app) or off (menu bar only).
    static let showInDock = "deskbuddy.showInDock"
    /// Bool, default false. When false every Deskbuddy window is hidden from
    /// screen recordings and screen sharing (`NSWindow.sharingType = .none`).
    static let showInScreenRecordings = "deskbuddy.showInScreenRecordings"
    /// String: a CoreAudio device UID. Missing or empty = the system default input.
    static let microphoneDeviceUID = "deskbuddy.microphoneDeviceUID"
    /// String "#RRGGBB", default `DeskbuddyCursorColorPalette.defaultHex`.
    static let cursorColorHex = "deskbuddy.cursorColorHex"
    /// Double, default 1.0, clamped to `DeskbuddyVoiceSpeed.allowedRange`.
    static let voiceSpeed = "deskbuddy.voiceSpeed"
    /// String, default `DeskbuddyAppLanguages.automaticCode`. The UI choice;
    /// the effective override is `AppleLanguages`.
    static let appLanguageCode = "deskbuddy.appLanguageCode"
    /// String path. Missing = `AgentJobsController`'s default projects folder.
    static let agentWorkingDirectoryPath = "deskbuddy.agentWorkingDirectoryPath"
    /// Bool, default true. Announce job start / finish by voice.
    static let agentVoiceAnnouncements = "deskbuddy.agentVoiceAnnouncements"
    /// Bool, default true. Show job updates in a bubble beside the cursor.
    static let agentCursorTextAnnouncements = "deskbuddy.agentCursorTextAnnouncements"
    /// Bool, default false (a daily background job costs credits, so it is opt-in).
    static let proactiveSuggestionsEnabled = "deskbuddy.proactiveSuggestionsEnabled"
    /// Bool, default false. Skip the per-turn consent before the browser `upload` tool.
    static let alwaysApproveFileUploads = "deskbuddy.alwaysApproveFileUploads"
    /// Bool, default true. Anonymous analytics (read by the updates lane).
    static let analyticsEnabled = "deskbuddy.analyticsEnabled"
    /// Bool, default false. Shows the Developer page outside DEBUG builds.
    static let developerSettingsVisible = "deskbuddy.developerSettingsVisible"

    // MARK: Keys owned by other P5 features (listed so the registry is complete)

    static let memoryEnabled = "deskbuddy.memoryEnabled"
    static let onboardingCompletedAt = "deskbuddy.onboarding.completedAt.v1"
    static let routines = "deskbuddy.routines.v1"
    static let proactiveLastRunDay = "deskbuddy.proactive.lastRunDay.v1"
    static let agentJobs = "deskbuddy.jobs.v1"

    // MARK: Existing keys (names predate P5)

    static let selectedClaudeModel = "selectedClaudeModel"
    static let isClickyCursorEnabled = "isClickyCursorEnabled"
    static let companionVoiceEngine = "companionVoiceEngine"
    static let isRealtimeAlwaysOnListeningEnabled = "isRealtimeAlwaysOnListeningEnabled"
    static let realtimeVoiceName = "realtimeVoiceName"
    static let isNotchEnabled = "isNotchEnabled"
    static let dictationShortcut = "dictationShortcut"
    static let dictationLanguageCode = "dictationLanguageCode"
    static let dictationCleanupEnabled = "dictationCleanupEnabled"
    static let dictationPersonalDictionary = "dictationPersonalDictionary"
    static let agentHarnessModel = "agentHarnessModel"
    static let takeoverModel = "takeoverModel"
    static let harnessExecutablePath = "HarnessExecutablePath"
    static let bunExecutablePath = "BunExecutablePath"
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
    /// Apple's per-app language override (read by Foundation at launch).
    static let appleLanguages = "AppleLanguages"

    // MARK: Registry

    static let homeOwnedKeys: [String] = [
        showInDock, showInScreenRecordings, microphoneDeviceUID, cursorColorHex, voiceSpeed,
        appLanguageCode, agentWorkingDirectoryPath, agentVoiceAnnouncements,
        agentCursorTextAnnouncements, proactiveSuggestionsEnabled, alwaysApproveFileUploads,
        analyticsEnabled, developerSettingsVisible,
    ]

    static let otherFeatureKeys: [String] = [
        memoryEnabled, onboardingCompletedAt, routines, proactiveLastRunDay, agentJobs,
    ]

    static let existingKeys: [String] = [
        selectedClaudeModel, isClickyCursorEnabled, companionVoiceEngine,
        isRealtimeAlwaysOnListeningEnabled, realtimeVoiceName, isNotchEnabled, dictationShortcut,
        dictationLanguageCode, dictationCleanupEnabled, dictationPersonalDictionary,
        agentHarnessModel, takeoverModel, harnessExecutablePath, bunExecutablePath,
        hasCompletedOnboarding, appleLanguages,
    ]

    static var allKeys: [String] {
        homeOwnedKeys + otherFeatureKeys + existingKeys
    }

    /// Preferences that "Reset all settings" clears. State that is the user's
    /// data rather than a preference (jobs, routines, the personal dictionary,
    /// onboarding progress, memory) is left alone, and so is the developer
    /// flag, so the page doesn't vanish under the button that was pressed.
    static let keysClearedByResetAllSettings: [String] = [
        showInDock, showInScreenRecordings, microphoneDeviceUID, cursorColorHex, voiceSpeed,
        appLanguageCode, appleLanguages, agentWorkingDirectoryPath, agentVoiceAnnouncements,
        agentCursorTextAnnouncements, proactiveSuggestionsEnabled, alwaysApproveFileUploads,
        analyticsEnabled, selectedClaudeModel, isClickyCursorEnabled, companionVoiceEngine,
        isRealtimeAlwaysOnListeningEnabled, realtimeVoiceName, isNotchEnabled, dictationShortcut,
        dictationLanguageCode, dictationCleanupEnabled, agentHarnessModel, takeoverModel,
        harnessExecutablePath, bunExecutablePath,
    ]

    /// Defaults for the new keys, so plain `bool(forKey:)` / `double(forKey:)`
    /// reads anywhere in the app agree with what the settings pages show.
    /// A function rather than a stored dictionary because `[String: Any]`
    /// isn't Sendable.
    static func registeredDefaultValues() -> [String: Any] {
        [
            showInDock: false,
            showInScreenRecordings: false,
            cursorColorHex: DeskbuddyCursorColorPalette.defaultHex,
            voiceSpeed: DeskbuddyVoiceSpeed.defaultSpeed,
            appLanguageCode: DeskbuddyAppLanguages.automaticCode,
            agentVoiceAnnouncements: true,
            agentCursorTextAnnouncements: true,
            proactiveSuggestionsEnabled: false,
            alwaysApproveFileUploads: false,
            analyticsEnabled: true,
            developerSettingsVisible: false,
        ]
    }

    static func registerDefaults(in userDefaults: UserDefaults = .standard) {
        userDefaults.register(defaults: registeredDefaultValues())
    }
}

// MARK: - Voice speed

nonisolated enum DeskbuddyVoiceSpeed {
    static let defaultSpeed: Double = 1.0
    /// The OpenAI Realtime `speed` accepts 0.25…1.5 and AVAudioPlayer's rate
    /// 0.5…2.0; the overlap both engines honour is 0.5…1.5.
    static let allowedRange: ClosedRange<Double> = 0.5...1.5
    static let speedStops: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5]

    static func clampedSpeed(_ requestedSpeed: Double) -> Double {
        guard requestedSpeed.isFinite else { return defaultSpeed }
        return min(max(requestedSpeed, allowedRange.lowerBound), allowedRange.upperBound)
    }

    /// The stored value, or the default when nothing (or 0, which is what
    /// `double(forKey:)` returns for a missing key) is stored.
    static func storedSpeed(in userDefaults: UserDefaults = .standard) -> Double {
        guard let storedNumber = userDefaults.object(forKey: DeskbuddySettingsKeys.voiceSpeed) as? NSNumber else {
            return defaultSpeed
        }
        let storedValue = storedNumber.doubleValue
        return storedValue > 0 ? clampedSpeed(storedValue) : defaultSpeed
    }

    /// "0.75×", "1×", "1.5×".
    static func label(forSpeed speed: Double) -> String {
        let numberFormatter = NumberFormatter()
        numberFormatter.minimumFractionDigits = 0
        numberFormatter.maximumFractionDigits = 2
        numberFormatter.locale = Locale(identifier: "en_US_POSIX")
        let formattedSpeed = numberFormatter.string(from: NSNumber(value: speed)) ?? "\(speed)"
        return "\(formattedSpeed)×"
    }
}

// MARK: - Cursor colour

nonisolated struct DeskbuddyCursorColorChoice: Equatable {
    let hex: String
    let name: String
}

nonisolated enum DeskbuddyCursorColorPalette {
    /// Same blue as `DS.Colors.overlayCursorBlue`, so nothing changes until the user picks.
    static let defaultHex = "#3380FF"

    static var choices: [DeskbuddyCursorColorChoice] {
        [
            DeskbuddyCursorColorChoice(hex: defaultHex, name: String(localized: "Blue")),
            DeskbuddyCursorColorChoice(hex: "#8F46EB", name: String(localized: "Purple")),
            DeskbuddyCursorColorChoice(hex: "#E84D9E", name: String(localized: "Pink")),
            DeskbuddyCursorColorChoice(hex: "#FF6369", name: String(localized: "Red")),
            DeskbuddyCursorColorChoice(hex: "#FF8C33", name: String(localized: "Orange")),
            DeskbuddyCursorColorChoice(hex: "#FFB224", name: String(localized: "Yellow")),
            DeskbuddyCursorColorChoice(hex: "#34D399", name: String(localized: "Green")),
            DeskbuddyCursorColorChoice(hex: "#2DD4BF", name: String(localized: "Teal")),
            DeskbuddyCursorColorChoice(hex: "#ADB5B2", name: String(localized: "Graphite")),
        ]
    }

    /// "#RRGGBB" in upper case, from "#rrggbb", "rrggbb" or "#rgb". Nil for anything else.
    static func normalizedHex(_ rawHex: String) -> String? {
        var hexDigits = rawHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hexDigits.hasPrefix("#") {
            hexDigits.removeFirst()
        }
        let allowedHexCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard !hexDigits.isEmpty,
              hexDigits.unicodeScalars.allSatisfy({ allowedHexCharacters.contains($0) }) else {
            return nil
        }
        if hexDigits.count == 3 {
            hexDigits = hexDigits.map { "\($0)\($0)" }.joined()
        }
        guard hexDigits.count == 6 else { return nil }
        return "#" + hexDigits.uppercased()
    }

    /// 0…1 components for a valid hex, so SwiftUI/AppKit colours can be built from it.
    static func rgbComponents(ofHex rawHex: String) -> (red: Double, green: Double, blue: Double)? {
        guard let normalizedHexValue = normalizedHex(rawHex),
              let packedValue = UInt32(normalizedHexValue.dropFirst(), radix: 16) else {
            return nil
        }
        return (
            red: Double((packedValue >> 16) & 0xFF) / 255,
            green: Double((packedValue >> 8) & 0xFF) / 255,
            blue: Double(packedValue & 0xFF) / 255
        )
    }

    /// The stored colour, or the default when it's missing or malformed.
    static func storedHex(in userDefaults: UserDefaults = .standard) -> String {
        guard let storedValue = userDefaults.string(forKey: DeskbuddySettingsKeys.cursorColorHex),
              let normalizedStoredHex = normalizedHex(storedValue) else {
            return defaultHex
        }
        return normalizedStoredHex
    }

    static func choiceName(forHex rawHex: String) -> String? {
        guard let normalizedHexValue = normalizedHex(rawHex) else { return nil }
        return choices.first { $0.hex == normalizedHexValue }?.name
    }
}

// MARK: - App language

nonisolated enum DeskbuddyAppLanguages {
    static let automaticCode = "automatic"

    /// English (the source language) plus the 18 shipped translations.
    static let supportedLanguageCodes: [String] = [
        "en", "ar", "de", "es", "fr", "hi", "id", "it", "ja", "ko",
        "nl", "pl", "pt-BR", "ru", "sv", "th", "tr", "uk", "zh-Hans",
    ]

    /// The value to write to `AppleLanguages`, or nil to remove the override
    /// and follow the system language.
    static func appleLanguagesOverride(forChosenCode chosenCode: String) -> [String]? {
        guard chosenCode != automaticCode, supportedLanguageCodes.contains(chosenCode) else { return nil }
        return [chosenCode]
    }

    /// The language's name in that language ("Français"), so people can find
    /// their language even when the app is in one they can't read.
    static func nativeDisplayName(forLanguageCode languageCode: String) -> String {
        let nativeLocale = Locale(identifier: languageCode)
        let nativeName = nativeLocale.localizedString(forIdentifier: languageCode) ?? languageCode
        return nativeName.prefix(1).uppercased() + nativeName.dropFirst()
    }

    /// The language's name in the current UI language ("French").
    static func displayName(forLanguageCode languageCode: String, inLocale displayLocale: Locale = .current) -> String {
        displayLocale.localizedString(forIdentifier: languageCode) ?? languageCode
    }
}

// MARK: - Dictation language

nonisolated enum DeskbuddyDictationLanguages {
    /// Same sentinel as `DictationController.automaticLanguageCode`.
    static let automaticCode = "auto"

    /// Languages offered as a hint for dictation cleanup. "auto" first.
    static let languageCodes: [String] = [
        "en", "fr", "es", "de", "it", "pt", "nl", "sv", "da", "nb", "fi", "pl", "cs",
        "ro", "hu", "el", "tr", "ru", "uk", "ar", "he", "hi", "ja", "ko", "zh", "id",
        "ms", "th", "vi",
    ]

    /// Codes whose display name (in the current UI language or natively)
    /// contains every word of the filter text. An empty filter returns all.
    static func filteredLanguageCodes(matchingFilterText filterText: String, displayLocale: Locale = .current) -> [String] {
        let filterTokens = HomeSettingsSearch.queryTokens(from: filterText)
        guard !filterTokens.isEmpty else { return languageCodes }
        return languageCodes.filter { languageCode in
            let searchableName = [
                DeskbuddyAppLanguages.displayName(forLanguageCode: languageCode, inLocale: displayLocale),
                DeskbuddyAppLanguages.nativeDisplayName(forLanguageCode: languageCode),
                languageCode,
            ].joined(separator: " ")
            return HomeSettingsSearch.title(searchableName, matchesQueryTokens: filterTokens)
        }
    }
}

// MARK: - Agent models

nonisolated struct DeskbuddyModelChoice: Equatable {
    let modelIdentifier: String
    let label: String
}

nonisolated enum DeskbuddyAgentModels {
    /// Same default as `AgentJobsController.defaultHarnessModel`.
    static let defaultBackgroundJobModel = "claude-sonnet-5-5"
    /// Same default as `TakeoverMessagesRequestConfiguration.defaultModel`.
    static let defaultScreenTakeoverModel = "claude-opus-5-5"

    static var backgroundJobModelChoices: [DeskbuddyModelChoice] {
        [
            DeskbuddyModelChoice(modelIdentifier: "claude-sonnet-5-5", label: String(localized: "Sonnet 5.5")),
            DeskbuddyModelChoice(modelIdentifier: "claude-opus-5-5", label: String(localized: "Opus 5.5")),
        ]
    }

    static var screenTakeoverModelChoices: [DeskbuddyModelChoice] {
        [
            DeskbuddyModelChoice(modelIdentifier: "claude-opus-5-5", label: String(localized: "Opus 5.5")),
            DeskbuddyModelChoice(modelIdentifier: "claude-sonnet-5-5", label: String(localized: "Sonnet 5.5")),
        ]
    }

    /// The model actually in effect for a stored value: blank means the default.
    static func effectiveModel(storedValue: String?, defaultModel: String) -> String {
        let trimmedStoredValue = storedValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedStoredValue.isEmpty ? defaultModel : trimmedStoredValue
    }
}

// MARK: - Agent folder

nonisolated enum DeskbuddyAgentWorkingDirectory {
    /// The folder new jobs are created in: the user's folder when it is set,
    /// absolute and still an existing directory, otherwise the default. A
    /// folder that was deleted or is on an unplugged disk falls back instead
    /// of failing every job.
    static func resolvedDirectoryURL(
        customPath: String?,
        defaultDirectoryURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        guard let customDirectoryURL = validCustomDirectoryURL(customPath: customPath, fileManager: fileManager) else {
            return defaultDirectoryURL
        }
        return customDirectoryURL
    }

    static func validCustomDirectoryURL(customPath: String?, fileManager: FileManager = .default) -> URL? {
        let trimmedCustomPath = customPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedCustomPath.isEmpty else { return nil }
        let expandedCustomPath = (trimmedCustomPath as NSString).expandingTildeInPath
        guard expandedCustomPath.hasPrefix("/") else { return nil }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: expandedCustomPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: expandedCustomPath, isDirectory: true).standardizedFileURL
    }

    /// "~/Documents/Jobs" for display; paths outside the home folder stay absolute.
    static func abbreviatedDisplayPath(_ absolutePath: String, homeDirectoryPath: String = NSHomeDirectory()) -> String {
        guard !homeDirectoryPath.isEmpty else { return absolutePath }
        if absolutePath == homeDirectoryPath {
            return "~"
        }
        let homePrefix = homeDirectoryPath.hasSuffix("/") ? homeDirectoryPath : homeDirectoryPath + "/"
        guard absolutePath.hasPrefix(homePrefix) else { return absolutePath }
        return "~/" + absolutePath.dropFirst(homePrefix.count)
    }
}
