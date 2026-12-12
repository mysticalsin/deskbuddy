//
//  HomeGeneralSettingsPage.swift
//  leanring-buddy
//
//  General: Dock icon, visibility in screen recordings, the notch, updates,
//  support (bug report, diagnostics, anonymous analytics) and the welcome tour.
//

import AppKit
import SwiftUI

struct HomeGeneralSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var settingsStore: HomeSettingsStore
    @ObservedObject var navigationModel: HomeWindowNavigationModel

    var body: some View {
        SettingsPageScaffold(
            String(localized: "General"),
            subtitle: String(localized: "How Deskbuddy shows up on your Mac.")
        ) {
            SettingsGroup(String(localized: "Behavior")) {
                SettingsToggleRow(
                    HomeSettingsRowTitle.showInDock,
                    caption: String(localized: "Turn off to keep Deskbuddy in the menu bar and the notch only."),
                    isOn: Binding(
                        get: { settingsStore.isShownInDock },
                        set: { settingsStore.setShownInDock($0) }
                    )
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    HomeSettingsRowTitle.showInScreenRecordings,
                    caption: String(localized: "Let screen sharing and recordings capture Deskbuddy's windows, cursor and notch. Off keeps them private."),
                    isOn: Binding(
                        get: { settingsStore.isShownInScreenRecordings },
                        set: { settingsStore.setShownInScreenRecordings($0) }
                    )
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    HomeSettingsRowTitle.showNotch,
                    caption: String(localized: "Status and typed chat at the top of the screen. Double-tap Control to type."),
                    isOn: Binding(
                        get: { companionManager.isNotchEnabled },
                        set: { companionManager.setNotchEnabled($0) }
                    )
                )
            }

            // Updates (Sparkle) and Support (bug report, diagnostics, the
            // anonymous usage data switch) come from their own features.
            UpdatesSettingsGroup(updateController: UpdateController.shared)

            SupportSettingsGroup(reportBugAction: ReportBugAction.shared)

            SettingsGroup(String(localized: "Help")) {
                SettingsActionRow(
                    HomeSettingsRowTitle.replayWelcomeTour,
                    caption: String(localized: "Walk through the introduction again."),
                    buttonTitle: String(localized: "Replay"),
                    action: replayWelcomeTour
                )
            }
        }
    }

    private func replayWelcomeTour() {
        if let replayWelcomeTourAction = navigationModel.actions.replayWelcomeTour {
            replayWelcomeTourAction()
        } else {
            companionManager.replayOnboarding()
        }
    }
}
