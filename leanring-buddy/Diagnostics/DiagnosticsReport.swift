//
//  DiagnosticsReport.swift
//  leanring-buddy
//
//  The diagnostics report behind "Report a bug": app/OS/hardware facts, the
//  allow-listed settings snapshot, permission states, audio devices and the
//  app's recent log. Renders the full text file and the short summary used
//  in a prefilled GitHub issue (the file itself is never uploaded). Every
//  free-text field passes through `PrivacyRedaction` once more when the
//  text is rendered. Pure Foundation so the logic tests compile it alone;
//  the system probes live in `DiagnosticsCollector`.
//

import Foundation

nonisolated struct DiagnosticsPermissionState: Equatable, Sendable {
    let permissionName: String
    let stateDescription: String
}

nonisolated struct DiagnosticsAudioDevice: Equatable, Sendable {
    let deviceName: String
    let inputChannelCount: Int
    let outputChannelCount: Int
    let isDefaultInput: Bool
    let isDefaultOutput: Bool
}

nonisolated struct DiagnosticsReport: Equatable, Sendable {
    let generatedAt: Date
    let appVersion: String
    let appBuild: String
    let operatingSystemVersion: String
    let hardwareModel: String
    let processorArchitecture: String
    let localeIdentifier: String
    let updatesStatus: String
    let settingEntries: [DiagnosticsSettingEntry]
    let permissionStates: [DiagnosticsPermissionState]
    let audioDevices: [DiagnosticsAudioDevice]
    let recentLogLines: [String]
    /// The user's own names (account name, full name), scrubbed from every
    /// rendered line. Never rendered themselves.
    let personalNames: [String]

    /// Upper bound on log lines kept in the report.
    static let maximumLogLineCount = 200

    static let gitHubNewIssueBaseURL = "https://github.com/mysticalsin/deskbuddy/issues/new"
    static let maximumIssueTitleLength = 120
    static let maximumIssueBodyLength = 4_000
    /// Browsers and GitHub cope with roughly 8 KB URLs; stay well under.
    static let maximumIssueURLLength = 7_000

    // MARK: - File

    /// `deskbuddy-diagnostics-2026-12-10-184501.txt`, in the user's local time.
    static func fileName(for generatedAt: Date, timeZone: TimeZone = .current) -> String {
        let fileNameDateFormatter = DateFormatter()
        fileNameDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        fileNameDateFormatter.timeZone = timeZone
        fileNameDateFormatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "deskbuddy-diagnostics-\(fileNameDateFormatter.string(from: generatedAt)).txt"
    }

    /// The full plain-text report written to the diagnostics file.
    func renderedText() -> String {
        var reportLines: [String] = []
        reportLines.append("Deskbuddy diagnostics report")
        reportLines.append("Generated: \(ISO8601DateFormatter().string(from: generatedAt))")
        reportLines.append("Review this file before sharing it. It holds no keys, tokens, emails or conversation content.")
        reportLines.append("")
        reportLines.append(contentsOf: summaryFactLines())

        reportLines.append("")
        reportLines.append("== Settings ==")
        for settingEntry in settingEntries {
            reportLines.append("\(settingEntry.key) = \(settingEntry.displayValue)")
        }

        reportLines.append("")
        reportLines.append("== Permissions ==")
        for permissionState in permissionStates {
            reportLines.append("\(permissionState.permissionName): \(permissionState.stateDescription)")
        }

        reportLines.append("")
        reportLines.append("== Audio devices ==")
        if audioDevices.isEmpty {
            reportLines.append("(none found)")
        }
        for audioDevice in audioDevices {
            reportLines.append(Self.describe(audioDevice: audioDevice))
        }

        let keptLogLines = Array(recentLogLines.suffix(Self.maximumLogLineCount))
        reportLines.append("")
        reportLines.append("== Recent app log (\(keptLogLines.count) lines) ==")
        if keptLogLines.isEmpty {
            reportLines.append("(no log entries)")
        }
        reportLines.append(contentsOf: keptLogLines)

        return redacted(reportLines.joined(separator: "\n")) + "\n"
    }

    // MARK: - GitHub issue

    func issueTitle() -> String {
        let issueTitle = "Bug report: Deskbuddy \(appVersion) (\(appBuild)) on macOS \(operatingSystemVersion)"
        return String(redacted(issueTitle).prefix(Self.maximumIssueTitleLength))
    }

    /// Issue body: a template for the user to fill in plus a short summary
    /// of the report. The full file stays on the Mac; the body names it so
    /// the user can choose to attach it.
    func issueBody(diagnosticsFileName: String) -> String {
        var bodyLines: [String] = []
        bodyLines.append("### What happened?")
        bodyLines.append("")
        bodyLines.append("### Steps to reproduce")
        bodyLines.append("1. ")
        bodyLines.append("")
        bodyLines.append("### What did you expect?")
        bodyLines.append("")
        bodyLines.append("### Diagnostics summary")
        bodyLines.append("```")
        bodyLines.append(contentsOf: summaryFactLines())
        let permissionSummary = permissionStates
            .map { "\($0.permissionName): \($0.stateDescription)" }
            .joined(separator: ", ")
        bodyLines.append("Permissions: \(permissionSummary.isEmpty ? "unknown" : permissionSummary)")
        let defaultInputName = audioDevices.first(where: { $0.isDefaultInput })?.deviceName ?? "none"
        let defaultOutputName = audioDevices.first(where: { $0.isDefaultOutput })?.deviceName ?? "none"
        bodyLines.append("Audio: \(audioDevices.count) devices, input \(defaultInputName), output \(defaultOutputName)")
        let voiceEngine = settingEntries.first(where: { $0.key == "companionVoiceEngine" })?.displayValue ?? "unknown"
        bodyLines.append("Voice engine: \(voiceEngine)")
        bodyLines.append("```")
        bodyLines.append("")
        bodyLines.append("The full report was saved on my Mac as `\(diagnosticsFileName)` (not attached; I can add it after reviewing it).")
        let issueBody = redacted(bodyLines.joined(separator: "\n"))
        return Self.truncate(issueBody, toMaximumLength: Self.maximumIssueBodyLength)
    }

    /// Prefilled "new issue" URL. The body is shortened until the whole URL
    /// fits `maximumIssueURLLength`.
    func gitHubNewIssueURL(diagnosticsFileName: String) -> URL? {
        Self.gitHubNewIssueURL(title: issueTitle(), body: issueBody(diagnosticsFileName: diagnosticsFileName))
    }

    static func gitHubNewIssueURL(title: String, body: String) -> URL? {
        let cappedTitle = String(title.prefix(maximumIssueTitleLength))
        var currentBody = truncate(body, toMaximumLength: maximumIssueBodyLength)
        while true {
            let issueURLString = gitHubNewIssueBaseURL
                + "?title=" + percentEncodeQueryValue(cappedTitle)
                + "&body=" + percentEncodeQueryValue(currentBody)
            if issueURLString.count <= maximumIssueURLLength || currentBody.isEmpty {
                return URL(string: issueURLString)
            }
            // Percent-encoding can triple a character, so shrink the raw body
            // and re-encode instead of cutting the encoded string (which could
            // split an escape sequence).
            let shorterBodyLength = max(0, currentBody.count * 8 / 10)
            currentBody = truncate(currentBody, toMaximumLength: shorterBodyLength)
        }
    }

    // MARK: - Helpers

    static let truncationMarker = "\n…(truncated)"

    static func truncate(_ text: String, toMaximumLength maximumLength: Int) -> String {
        guard text.count > maximumLength else { return text }
        let keptCharacterCount = max(0, maximumLength - truncationMarker.count)
        return String(text.prefix(keptCharacterCount)) + truncationMarker
    }

    /// Encodes everything except unreserved characters, so `+`, `&`, `#`
    /// and newlines survive the trip into GitHub's form fields.
    static func percentEncodeQueryValue(_ queryValue: String) -> String {
        var unreservedCharacters = CharacterSet.alphanumerics
        unreservedCharacters.insert(charactersIn: "-._~")
        // `alphanumerics` includes non-ASCII letters; restrict to ASCII so
        // every other character is UTF-8 percent-encoded.
        let asciiUnreservedCharacters = unreservedCharacters.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        return queryValue.addingPercentEncoding(withAllowedCharacters: asciiUnreservedCharacters) ?? ""
    }

    private func summaryFactLines() -> [String] {
        [
            "App: Deskbuddy \(appVersion) (\(appBuild))",
            "macOS: \(operatingSystemVersion)",
            "Hardware: \(hardwareModel) (\(processorArchitecture))",
            "Locale: \(localeIdentifier)",
            "Updates: \(updatesStatus)",
        ]
    }

    private static func describe(audioDevice: DiagnosticsAudioDevice) -> String {
        var deviceRoles: [String] = []
        if audioDevice.inputChannelCount > 0 { deviceRoles.append("in \(audioDevice.inputChannelCount)ch") }
        if audioDevice.outputChannelCount > 0 { deviceRoles.append("out \(audioDevice.outputChannelCount)ch") }
        if audioDevice.isDefaultInput { deviceRoles.append("default input") }
        if audioDevice.isDefaultOutput { deviceRoles.append("default output") }
        return "\(audioDevice.deviceName): \(deviceRoles.joined(separator: ", "))"
    }

    private func redacted(_ text: String) -> String {
        PrivacyRedaction.redact(text, personalNames: personalNames)
    }
}
