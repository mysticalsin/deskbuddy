//
//  HomeAgentsSettingsPage.swift
//  leanring-buddy
//
//  Agents: where background jobs save their work, how they announce
//  themselves, task suggestions, file-upload approval, the two agent models,
//  and (when the app provides it) what agents can reach on this Mac.
//

import AppKit
import SwiftUI

struct HomeAgentsSettingsPage: View {
    @ObservedObject var settingsStore: HomeSettingsStore
    let agentPermissionsProvider: (() -> AnyView)?

    // Read from UserDefaults by the job and takeover code at start time, so
    // the page keeps a local copy and writes through.
    @State private var backgroundJobModel: String = Self.storedModel(
        forKey: DeskbuddySettingsKeys.agentHarnessModel,
        defaultModel: DeskbuddyAgentModels.defaultBackgroundJobModel
    )
    @State private var screenTakeoverModel: String = Self.storedModel(
        forKey: DeskbuddySettingsKeys.takeoverModel,
        defaultModel: DeskbuddyAgentModels.defaultScreenTakeoverModel
    )

    private static func storedModel(forKey settingsKey: String, defaultModel: String) -> String {
        DeskbuddyAgentModels.effectiveModel(
            storedValue: UserDefaults.standard.string(forKey: settingsKey),
            defaultModel: defaultModel
        )
    }

    private var agentFolderCaption: String {
        if let customDirectoryURL = DeskbuddyAgentWorkingDirectory.validCustomDirectoryURL(customPath: settingsStore.agentWorkingDirectoryPath) {
            return DeskbuddyAgentWorkingDirectory.abbreviatedDisplayPath(customDirectoryURL.path)
        }
        let defaultPath = DeskbuddyAgentWorkingDirectory.abbreviatedDisplayPath(HomeSettingsStore.defaultAgentWorkingDirectoryURL.path)
        if settingsStore.agentWorkingDirectoryPath != nil {
            return String(localized: "Your folder isn't available, so Deskbuddy uses \(defaultPath).")
        }
        return String(localized: "New jobs are saved in \(defaultPath).")
    }

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Agents"),
            subtitle: String(localized: "Background helpers that work on tasks while you do something else.")
        ) {
            SettingsGroup(String(localized: "Work")) {
                SettingsRow(HomeSettingsRowTitle.agentFolder, caption: agentFolderCaption) {
                    HStack(spacing: DS.Spacing.sm) {
                        if settingsStore.agentWorkingDirectoryPath != nil {
                            SettingsPillButton(String(localized: "Use default")) {
                                settingsStore.setAgentWorkingDirectoryPath(nil)
                            }
                        }
                        SettingsPillButton(String(localized: "Choose…"), action: chooseAgentFolder)
                    }
                }
                // No "Always approve file uploads" row yet: agents have no per-upload
                // consent prompt to skip, so the toggle would do nothing.
                SettingsRowDivider()
                SettingsToggleRow(
                    HomeSettingsRowTitle.suggestAgentTasks,
                    caption: String(localized: "Once a day, Deskbuddy may suggest a few tasks an agent could take on."),
                    isOn: Binding(
                        get: { settingsStore.isProactiveSuggestionsEnabled },
                        set: { settingsStore.setProactiveSuggestionsEnabled($0) }
                    )
                )
            }

            SettingsGroup(String(localized: "Updates")) {
                SettingsToggleRow(
                    HomeSettingsRowTitle.speakJobUpdates,
                    caption: String(localized: "Deskbuddy says a short line aloud."),
                    isOn: Binding(
                        get: { settingsStore.isAgentVoiceAnnouncementsEnabled },
                        set: { settingsStore.setAgentVoiceAnnouncementsEnabled($0) }
                    )
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    HomeSettingsRowTitle.showUpdatesBesideCursor,
                    caption: String(localized: "A short note appears next to the cursor buddy."),
                    isOn: Binding(
                        get: { settingsStore.isAgentCursorTextAnnouncementsEnabled },
                        set: { settingsStore.setAgentCursorTextAnnouncementsEnabled($0) }
                    )
                )
            }

            SettingsGroup(String(localized: "Models")) {
                SettingsRow(
                    HomeSettingsRowTitle.backgroundJobModel,
                    caption: String(localized: "Used for jobs that run in the background. Applies to the next job.")
                ) {
                    SettingsChipPicker(
                        options: DeskbuddyAgentModels.backgroundJobModelChoices.map { (value: $0.modelIdentifier, label: $0.label) },
                        selection: Binding(
                            get: { backgroundJobModel },
                            set: { newModel in
                                backgroundJobModel = newModel
                                UserDefaults.standard.set(newModel, forKey: DeskbuddySettingsKeys.agentHarnessModel)
                            }
                        )
                    )
                }
                SettingsRowDivider()
                SettingsRow(
                    HomeSettingsRowTitle.screenTakeoverModel,
                    caption: String(localized: "Used when Deskbuddy drives your screen. Applies to the next takeover.")
                ) {
                    SettingsChipPicker(
                        options: DeskbuddyAgentModels.screenTakeoverModelChoices.map { (value: $0.modelIdentifier, label: $0.label) },
                        selection: Binding(
                            get: { screenTakeoverModel },
                            set: { newModel in
                                screenTakeoverModel = newModel
                                UserDefaults.standard.set(newModel, forKey: DeskbuddySettingsKeys.takeoverModel)
                            }
                        )
                    )
                }
            }

            if let agentPermissionsProvider {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Text(HomeSettingsRowTitle.whatAgentsCanReach.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundColor(DS.Colors.textTertiary)
                    agentPermissionsProvider()
                }
            }
        }
    }

    private func chooseAgentFolder() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.canCreateDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = String(localized: "Choose")
        openPanel.message = String(localized: "Pick the folder where agents save their work.")
        if let currentDirectoryURL = DeskbuddyAgentWorkingDirectory.validCustomDirectoryURL(customPath: settingsStore.agentWorkingDirectoryPath) {
            openPanel.directoryURL = currentDirectoryURL
        }
        guard openPanel.runModal() == .OK, let chosenDirectoryURL = openPanel.url else { return }
        settingsStore.setAgentWorkingDirectoryPath(chosenDirectoryURL.path)
    }
}
