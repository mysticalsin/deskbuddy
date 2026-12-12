//
//  ReportBugAction.swift
//  leanring-buddy
//
//  "Report a bug": collects a diagnostics report, writes it to
//  `<temp>/Deskbuddy Diagnostics/deskbuddy-diagnostics-<date>.txt` (0600),
//  then either opens a prefilled GitHub "new issue" page (title + short
//  summary only; the file is never uploaded) or reveals the file in Finder.
//  Nothing is ever sent automatically: the user reviews and submits.
//

import AppKit
import Combine
import Foundation

@MainActor
final class ReportBugAction: ObservableObject {
    enum Destination: String {
        /// Opens the prefilled GitHub issue and reveals the saved file so the
        /// user can choose to drag it into the issue.
        case gitHubIssue = "github"
        /// Only saves the report and reveals it in Finder.
        case revealInFinder = "finder"
    }

    static let shared = ReportBugAction()

    @Published private(set) var isPreparingReport = false
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var lastReportFileURL: URL?

    private init() {}

    func run(destination: Destination) async {
        guard !isPreparingReport else { return }
        isPreparingReport = true
        lastErrorMessage = nil
        defer { isPreparingReport = false }

        let diagnosticsReport = await DiagnosticsCollector.collectReport(
            updatesStatus: UpdateController.shared.updatesStatusDescription
        )
        let diagnosticsFileName = DiagnosticsReport.fileName(for: diagnosticsReport.generatedAt)

        let reportFileURL: URL
        do {
            reportFileURL = try Self.writeReportFile(
                reportText: diagnosticsReport.renderedText(),
                fileName: diagnosticsFileName
            )
        } catch {
            lastErrorMessage = String(localized: "Couldn't save the diagnostics report: \(error.localizedDescription)")
            return
        }
        lastReportFileURL = reportFileURL
        ClickyAnalytics.trackBugReportPrepared(destination: destination.rawValue)

        switch destination {
        case .gitHubIssue:
            guard let gitHubNewIssueURL = diagnosticsReport.gitHubNewIssueURL(diagnosticsFileName: diagnosticsFileName) else {
                lastErrorMessage = String(localized: "Couldn't build the GitHub issue link. The report is saved in Finder.")
                NSWorkspace.shared.activateFileViewerSelecting([reportFileURL])
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([reportFileURL])
            NSWorkspace.shared.open(gitHubNewIssueURL)
        case .revealInFinder:
            NSWorkspace.shared.activateFileViewerSelecting([reportFileURL])
        }
    }

    /// Writes the report into a dedicated temp folder, readable only by the
    /// user, replacing a file with the same name.
    private static func writeReportFile(reportText: String, fileName: String) throws -> URL {
        let diagnosticsFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Deskbuddy Diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(
            at: diagnosticsFolderURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let reportFileURL = diagnosticsFolderURL.appendingPathComponent(fileName)
        try Data(reportText.utf8).write(to: reportFileURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: reportFileURL.path)
        return reportFileURL
    }
}
