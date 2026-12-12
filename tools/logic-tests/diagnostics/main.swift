// Standalone logic tests for the updates lane's pure pieces:
// PrivacyRedaction (emails, tokens, home paths, names, analytics ids),
// DiagnosticsSettingsSnapshot (allow-list, presence-only secrets, withheld
// values), DiagnosticsReport (rendered text never leaks a secret, file
// name, GitHub issue URL caps and encoding) and UpdateFeedConfiguration
// (feed URL + EdDSA key validation). Compiled with sources.txt (../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

// Secrets planted throughout the fixtures. None may appear in any output.
let plantedEmail = "ada.lovelace@example.com"
let plantedJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dBjftJeZ4CVPmB92K27uhbUJU1p1r_wW1gFWFOEjXk"
let plantedAPIKey = "sk-ant-api03-AbCdEf1234567890GhIjKl"
let plantedWorkerToken = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
let plantedSupabaseAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoiYW5vbiJ9.c2lnbmF0dXJlc2lnbmF0dXJl"
let plantedPostHogKey = "phc_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
let plantedDictionaryWord = "Zorblaxian"
let plantedAccountName = "adalovelace"
let plantedFullName = "Ada Lovelace"
let allPlantedSecrets = [plantedEmail, plantedJWT, plantedAPIKey, plantedWorkerToken, plantedSupabaseAnonKey, plantedPostHogKey, plantedDictionaryWord, plantedAccountName, "Lovelace"]

func containsAnyPlantedSecret(_ text: String) -> [String] {
    allPlantedSecrets.filter { text.localizedCaseInsensitiveContains($0) }
}

let personalNames = PrivacyRedaction.personalNames(accountShortName: plantedAccountName, fullName: plantedFullName)

// MARK: - PrivacyRedaction

print("== PrivacyRedaction")
check(PrivacyRedaction.redact("mail me at \(plantedEmail) please") == "mail me at [email] please", "email replaced")
check(!PrivacyRedaction.redact("Authorization: Bearer \(plantedJWT)").contains("eyJ"), "JWT replaced")
check(!PrivacyRedaction.redact("key=\(plantedAPIKey)").contains("AbCdEf"), "sk- key replaced")
check(!PrivacyRedaction.redact("token \(plantedWorkerToken) end").contains("9f86d0"), "long hex token replaced")
check(!PrivacyRedaction.redact(plantedPostHogKey).contains("AbCdEf"), "phc_ key replaced")
check(PrivacyRedaction.redact("open /Users/adalovelace/Library/x.txt") == "open /Users/[user]/Library/x.txt", "home folder account replaced")
check(PrivacyRedaction.redact("Ada Lovelace's AirPods", personalNames: personalNames) == "[name]'s AirPods", "full name replaced")
check(PrivacyRedaction.redact("ADA's MacBook mic", personalNames: personalNames) == "[name]'s MacBook mic", "given name replaced case-insensitively")
check(PrivacyRedaction.redact("Adapter input", personalNames: personalNames) == "Adapter input", "name only replaced on word boundaries")
check(PrivacyRedaction.redact("MacBook Pro Microphone") == "MacBook Pro Microphone", "ordinary device name untouched")
check(PrivacyRedaction.redact("claude-sonnet-4-6 deskbuddy-diagnostics-2026-12-10-184501.txt") == "claude-sonnet-4-6 deskbuddy-diagnostics-2026-12-10-184501.txt", "model ids and dated file names untouched")
check(PrivacyRedaction.redact("isRealtimeAlwaysOnListeningEnabledForTheWholeSession") == "isRealtimeAlwaysOnListeningEnabledForTheWholeSession", "long identifier without digits untouched")
check(PrivacyRedaction.redact("Al went home", personalNames: ["Al"]) == "Al went home", "names under 3 characters ignored")
check(PrivacyRedaction.looksSensitive(plantedEmail) && !PrivacyRedaction.looksSensitive("realtime"), "looksSensitive")
check(PrivacyRedaction.analyticsSafeIdentifier("Microphone Step") == "microphone_step", "analytics id lowercased, spaces to _")
check(PrivacyRedaction.analyticsSafeIdentifier("hi <script> \(plantedEmail)").allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789_-".contains($0) }, "analytics id strips punctuation")
check(PrivacyRedaction.analyticsSafeIdentifier(String(repeating: "a", count: 100)).count == 40, "analytics id capped at 40")
check(PrivacyRedaction.analyticsSafeIdentifier("!!!") == "unknown", "empty analytics id becomes unknown")

// MARK: - DiagnosticsSettingsSnapshot

print("== DiagnosticsSettingsSnapshot")
let storedSettings: [String: Any] = [
    "companionVoiceEngine": "realtime",
    "isNotchEnabled": true,
    "deskbuddy.voiceSpeed": 1.25,
    "dictationShortcut": Data(#"{"preset":"shiftFunction"}"#.utf8),
    "AppleLanguages": ["fr-CA", "en"],
    // Allow-listed keys holding something they never should:
    "realtimeVoiceName": plantedEmail,
    "agentHarnessModel": plantedAPIKey,
    "takeoverModel": "Ada Lovelace custom",
    // Keys that are not allow-listed and must never be read:
    "dictationPersonalDictionary": [plantedDictionaryWord],
    "OpenAIAPIKey": plantedAPIKey,
    "userEmail": plantedEmail,
    // Presence-only keys: their values must never be printed.
    "WorkerAppToken": plantedWorkerToken,
    "SupabaseAnonKey": plantedSupabaseAnonKey,
    "PostHogAPIKey": plantedPostHogKey,
]
var keysReadBySnapshot: [String] = []
let settingEntries = DiagnosticsSettingsSnapshot.build(
    readValue: { allowListedKey in
        keysReadBySnapshot.append(allowListedKey)
        return storedSettings[allowListedKey]
    },
    isConfigured: { presenceOnlyKey in storedSettings[presenceOnlyKey] != nil },
    personalNames: personalNames
)
func settingValue(_ key: String) -> String? {
    settingEntries.first(where: { $0.key == key })?.displayValue
}
check(Set(keysReadBySnapshot) == Set(DiagnosticsSettingsSnapshot.allowListedValueKeys), "only allow-listed keys are read")
check(!keysReadBySnapshot.contains("dictationPersonalDictionary") && !keysReadBySnapshot.contains("WorkerAppToken"), "content and secret keys never read")
check(settingValue("companionVoiceEngine") == "realtime", "string setting shown")
check(settingValue("isNotchEnabled") == "true", "bool setting shown as true")
check(settingValue("deskbuddy.voiceSpeed") == "1.25", "number setting shown")
check(settingValue("dictationShortcut") == #"{"preset":"shiftFunction"}"#, "small JSON data setting shown as text")
check(settingValue("AppleLanguages") == "fr-CA, en", "array setting joined")
check(settingValue("selectedClaudeModel") == DiagnosticsSettingsSnapshot.unsetDisplayValue, "unset setting shown as default")
check(settingValue("realtimeVoiceName") == DiagnosticsSettingsSnapshot.withheldDisplayValue, "email under allow-listed key withheld")
check(settingValue("agentHarnessModel") == DiagnosticsSettingsSnapshot.withheldDisplayValue, "API key under allow-listed key withheld")
check(settingValue("takeoverModel") == "[name] custom", "user name scrubbed from a setting value")
check(settingValue("WorkerAppToken") == "configured", "worker token reported as configured only")
check(settingValue("SupabaseURL") == "not set", "missing config reported as not set")
check(settingValue("OpenAIAPIKey") == nil && settingValue("dictationPersonalDictionary") == nil, "non-listed keys absent")
check(DiagnosticsSettingsSnapshot.displayString(for: String(repeating: "x", count: 200)).count == DiagnosticsSettingsSnapshot.maximumDisplayedValueLength + 1, "long value capped")
check(DiagnosticsSettingsSnapshot.displayString(for: Data(repeating: 0xFF, count: 300)) == "<300 bytes>", "binary data summarised")

// MARK: - DiagnosticsReport

print("== DiagnosticsReport")
let fixedGeneratedAt = Date(timeIntervalSince1970: 1_797_000_000)
func makeReport(logLines: [String]) -> DiagnosticsReport {
    DiagnosticsReport(
        generatedAt: fixedGeneratedAt,
        appVersion: "1.2.0",
        appBuild: "42",
        operatingSystemVersion: "15.2 (Build 24C101)",
        hardwareModel: "Mac14,2",
        processorArchitecture: "arm64",
        localeIdentifier: "en_CA, languages en-CA fr-CA",
        updatesStatus: "Sparkle running, automatic checks on",
        settingEntries: settingEntries,
        permissionStates: [
            DiagnosticsPermissionState(permissionName: "Microphone", stateDescription: "granted"),
            DiagnosticsPermissionState(permissionName: "Screen Recording", stateDescription: "not granted"),
        ],
        audioDevices: [
            DiagnosticsAudioDevice(deviceName: "Ada Lovelace's AirPods Pro", inputChannelCount: 1, outputChannelCount: 2, isDefaultInput: true, isDefaultOutput: false),
            DiagnosticsAudioDevice(deviceName: "MacBook Pro Speakers", inputChannelCount: 0, outputChannelCount: 2, isDefaultInput: false, isDefaultOutput: true),
        ],
        recentLogLines: logLines,
        personalNames: personalNames
    )
}
let leakyLogLines = [
    "12:00:00.000 [info] com.deskbuddy.app/auth: signed in as \(plantedEmail)",
    "12:00:01.000 [error] com.deskbuddy.app/worker: request failed with Authorization Bearer \(plantedJWT)",
    "12:00:02.000 [debug] com.deskbuddy.app/jobs: wrote /Users/\(plantedAccountName)/Library/Application Support/Deskbuddy/x",
    "12:00:03.000 [info] com.deskbuddy.app/keys: apikey \(plantedSupabaseAnonKey) ph \(plantedPostHogKey)",
]
let diagnosticsReport = makeReport(logLines: leakyLogLines)
let renderedReportText = diagnosticsReport.renderedText()
check(containsAnyPlantedSecret(renderedReportText).isEmpty, "rendered report has no planted secret (found: \(containsAnyPlantedSecret(renderedReportText)))")
check(renderedReportText.contains("App: Deskbuddy 1.2.0 (42)"), "report has app version")
check(renderedReportText.contains("Screen Recording: not granted"), "report has permission states")
check(renderedReportText.contains("[name]'s AirPods Pro: in 1ch, out 2ch, default input"), "report has audio devices, names scrubbed")
check(renderedReportText.contains("MacBook Pro Speakers: out 2ch, default output"), "report marks default output")
check(renderedReportText.contains("WorkerAppToken = configured"), "report shows presence-only keys")
check(renderedReportText.contains("== Recent app log (4 lines) =="), "report counts log lines")

let manyLogLines = (1...500).map { "line \($0)" }
let longReportText = makeReport(logLines: manyLogLines).renderedText()
check(longReportText.contains("== Recent app log (200 lines) ==") && longReportText.contains("line 500") && !longReportText.contains("line 300\n") , "log capped to the newest 200 lines")

let utcTimeZone = TimeZone(identifier: "UTC")!
check(DiagnosticsReport.fileName(for: fixedGeneratedAt, timeZone: utcTimeZone) == "deskbuddy-diagnostics-2026-12-11-144000.txt", "file name format (got \(DiagnosticsReport.fileName(for: fixedGeneratedAt, timeZone: utcTimeZone)))")

let diagnosticsFileName = DiagnosticsReport.fileName(for: fixedGeneratedAt, timeZone: utcTimeZone)
let issueTitle = diagnosticsReport.issueTitle()
let issueBody = diagnosticsReport.issueBody(diagnosticsFileName: diagnosticsFileName)
check(issueTitle == "Bug report: Deskbuddy 1.2.0 (42) on macOS 15.2 (Build 24C101)", "issue title")
check(issueTitle.count <= DiagnosticsReport.maximumIssueTitleLength, "issue title capped")
check(containsAnyPlantedSecret(issueBody).isEmpty, "issue body has no planted secret")
check(!issueBody.contains("signed in as") && !issueBody.contains("== Recent app log"), "issue body is a summary, not the full report or log")
check(issueBody.contains(diagnosticsFileName) && issueBody.contains("not attached"), "issue body names the local file and says it is not attached")
check(issueBody.contains("Permissions: Microphone: granted, Screen Recording: not granted"), "issue body summarises permissions")
check(issueBody.contains("Audio: 2 devices, input [name]'s AirPods Pro, output MacBook Pro Speakers"), "issue body summarises audio")

if let gitHubNewIssueURL = diagnosticsReport.gitHubNewIssueURL(diagnosticsFileName: diagnosticsFileName),
   let issueURLComponents = URLComponents(url: gitHubNewIssueURL, resolvingAgainstBaseURL: false) {
    check(gitHubNewIssueURL.absoluteString.hasPrefix("https://github.com/mysticalsin/deskbuddy/issues/new?"), "issue URL targets the repo's new-issue page")
    let decodedTitle = issueURLComponents.queryItems?.first(where: { $0.name == "title" })?.value
    let decodedBody = issueURLComponents.queryItems?.first(where: { $0.name == "body" })?.value
    check(decodedTitle == issueTitle, "issue URL title round-trips")
    check(decodedBody == issueBody, "issue URL body round-trips (newlines, #, backticks)")
    check(gitHubNewIssueURL.absoluteString.count <= DiagnosticsReport.maximumIssueURLLength, "issue URL within length cap")
} else {
    check(false, "issue URL builds")
}

let plusAndAmpersandURL = DiagnosticsReport.gitHubNewIssueURL(title: "a+b & c", body: "x=1&y=2#z")
check(plusAndAmpersandURL?.absoluteString.contains("title=a%2Bb%20%26%20c") == true, "plus, space and ampersand percent-encoded")

let hugeBody = String(repeating: "é#\n", count: 10_000)
if let hugeIssueURL = DiagnosticsReport.gitHubNewIssueURL(title: String(repeating: "T", count: 500), body: hugeBody),
   let hugeURLComponents = URLComponents(url: hugeIssueURL, resolvingAgainstBaseURL: false) {
    check(hugeIssueURL.absoluteString.count <= DiagnosticsReport.maximumIssueURLLength, "huge body shrunk to fit the URL cap (\(hugeIssueURL.absoluteString.count))")
    check(hugeURLComponents.queryItems?.first(where: { $0.name == "title" })?.value?.count == DiagnosticsReport.maximumIssueTitleLength, "huge title capped")
    check(hugeURLComponents.queryItems?.first(where: { $0.name == "body" })?.value?.hasSuffix(DiagnosticsReport.truncationMarker) == true, "shrunk body ends with the truncation marker")
} else {
    check(false, "huge issue URL builds")
}

// MARK: - UpdateFeedConfiguration

print("== UpdateFeedConfiguration")
let validPublicEDKey = Data(repeating: 7, count: 32).base64EncodedString()
let validFeedURLString = "https://updates.example.com/deskbuddy/appcast.xml"
check(UpdateFeedConfiguration.evaluate(feedURLString: nil, publicEDKey: validPublicEDKey) == .unavailable(.missingFeedURL), "missing feed URL")
check(UpdateFeedConfiguration.evaluate(feedURLString: "   ", publicEDKey: validPublicEDKey) == .unavailable(.missingFeedURL), "blank feed URL (repo default)")
check(UpdateFeedConfiguration.evaluate(feedURLString: "http://updates.example.com/appcast.xml", publicEDKey: validPublicEDKey) == .unavailable(.invalidFeedURL), "http feed rejected")
check(UpdateFeedConfiguration.evaluate(feedURLString: "not a url", publicEDKey: validPublicEDKey) == .unavailable(.invalidFeedURL), "garbage feed rejected")
check(UpdateFeedConfiguration.evaluate(feedURLString: validFeedURLString, publicEDKey: "") == .unavailable(.missingPublicEDKey), "missing public key")
check(UpdateFeedConfiguration.evaluate(feedURLString: validFeedURLString, publicEDKey: "not-base64!") == .unavailable(.invalidPublicEDKey), "non-base64 key rejected")
check(UpdateFeedConfiguration.evaluate(feedURLString: validFeedURLString, publicEDKey: Data(repeating: 7, count: 16).base64EncodedString()) == .unavailable(.invalidPublicEDKey), "16-byte key rejected")
if case .ready(let feedURL, let publicEDKey) = UpdateFeedConfiguration.evaluate(feedURLString: " \(validFeedURLString) ", publicEDKey: " \(validPublicEDKey)\n") {
    check(feedURL.absoluteString == validFeedURLString && publicEDKey == validPublicEDKey, "valid configuration ready, trimmed")
} else {
    check(false, "valid configuration ready")
}
check(!UpdateUnavailableReason.missingFeedURL.userFacingMessage.isEmpty, "unavailable reason has a message")

print("")
print("diagnostics: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames {
        print("  failed: \(failedCheckName)")
    }
    exit(1)
}
