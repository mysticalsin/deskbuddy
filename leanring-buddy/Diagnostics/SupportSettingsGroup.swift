//
//  SupportSettingsGroup.swift
//  leanring-buddy
//
//  "Support" card for the General settings page: Report a bug (prefilled
//  GitHub issue), Save diagnostics report (Finder only), and the usage
//  analytics toggle (`deskbuddy.analyticsEnabled`, default on).
//

import SwiftUI

struct SupportSettingsGroup: View {
    @ObservedObject var reportBugAction: ReportBugAction
    @AppStorage(ClickyAnalytics.analyticsEnabledUserDefaultsKey) private var isAnalyticsEnabled = true

    init(reportBugAction: ReportBugAction) {
        self.reportBugAction = reportBugAction
    }

    var body: some View {
        SettingsGroup("Support", caption: reportBugAction.lastErrorMessage) {
            SettingsActionRow(
                "Report a bug",
                caption: "Opens a prefilled GitHub issue. A diagnostics file is saved on your Mac for you to review; nothing is sent automatically.",
                buttonTitle: reportBugAction.isPreparingReport ? "Preparing…" : "Report a bug"
            ) {
                Task { await reportBugAction.run(destination: .gitHubIssue) }
            }
            .disabled(reportBugAction.isPreparingReport)
            SettingsRowDivider()
            SettingsActionRow(
                "Diagnostics report",
                caption: "Settings, permissions, audio devices and recent app logs. No keys, tokens, emails or conversations.",
                buttonTitle: "Save and show in Finder"
            ) {
                Task { await reportBugAction.run(destination: .revealInFinder) }
            }
            .disabled(reportBugAction.isPreparingReport)
            SettingsRowDivider()
            SettingsToggleRow(
                "Share anonymous usage data",
                caption: "Feature names only (for example \"settings opened\"). Never what you say, type or see.",
                isOn: Binding(
                    get: { isAnalyticsEnabled },
                    set: { isEnabled in ClickyAnalytics.setAnalyticsEnabled(isEnabled) }
                )
            )
        }
    }
}
