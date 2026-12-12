//
//  UpdatesSettingsGroup.swift
//  leanring-buddy
//
//  "Updates" card for the General settings page: current version, a
//  "Check for updates" button and the automatic-checks toggle. When the
//  updater is off in this build, the card says why and disables both.
//

import SwiftUI

struct UpdatesSettingsGroup: View {
    @ObservedObject var updateController: UpdateController

    init(updateController: UpdateController) {
        self.updateController = updateController
    }

    var body: some View {
        SettingsGroup("Updates", caption: updateController.updatesUnavailableReason) {
            SettingsRow("Deskbuddy \(Self.installedVersionDescription)", caption: checkStatusCaption) {
                SettingsPillButton("Check for updates") {
                    updateController.checkForUpdates()
                }
                .disabled(!updateController.canCheckForUpdates)
            }
            SettingsRowDivider()
            SettingsToggleRow(
                "Check for updates automatically",
                caption: "Deskbuddy checks once a day and asks before installing.",
                isOn: updateController.automaticallyChecksForUpdatesBinding
            )
            .disabled(updateController.updatesUnavailableReason != nil)
        }
    }

    private var checkStatusCaption: String? {
        if let availableUpdateVersion = updateController.availableUpdateVersion {
            return String(localized: "Version \(availableUpdateVersion) is available.")
        }
        guard let lastUpdateCheckDate = updateController.lastUpdateCheckDate else { return nil }
        let relativeCheckDate = lastUpdateCheckDate.formatted(.relative(presentation: .named))
        return String(localized: "Last checked \(relativeCheckDate).")
    }

    private static var installedVersionDescription: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(shortVersion) (\(buildNumber))"
    }
}
