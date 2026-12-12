//
//  HomeDeveloperSettingsPage.swift
//  leanring-buddy
//
//  Developer (Internal): build info, worker URL, agent helper overrides and
//  resets. Only what existing APIs support; an empty override means "use the
//  default".
//

import AppKit
import SwiftUI

struct HomeDeveloperSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var agentJobsController: AgentJobsController
    @ObservedObject var settingsStore: HomeSettingsStore

    // Overrides live in UserDefaults and are read by their owners at use
    // time; local copies drive the text fields.
    @State private var harnessModelOverride = Self.storedString(DeskbuddySettingsKeys.agentHarnessModel)
    @State private var takeoverModelOverride = Self.storedString(DeskbuddySettingsKeys.takeoverModel)
    @State private var harnessExecutablePath = Self.storedString(DeskbuddySettingsKeys.harnessExecutablePath)
    @State private var bunExecutablePath = Self.storedString(DeskbuddySettingsKeys.bunExecutablePath)

    @State private var isConfirmingResetOnboarding = false
    @State private var isConfirmingResetAllSettings = false
    @State private var resetAllSettingsDidRun = false

    private static func storedString(_ settingsKey: String) -> String {
        UserDefaults.standard.string(forKey: settingsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func saveString(_ newValue: String, forKey settingsKey: String) {
        if newValue.isEmpty {
            UserDefaults.standard.removeObject(forKey: settingsKey)
        } else {
            UserDefaults.standard.set(newValue, forKey: settingsKey)
        }
    }

    private var buildInfoText: String {
        let versionNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(versionNumber) (\(buildNumber))"
    }

    private var activeJobCount: Int {
        agentJobsController.jobs.filter { !$0.status.isFinished }.count
    }

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Developer"),
            subtitle: String(localized: "Internal tools. Most people never need these.")
        ) {
            SettingsGroup(String(localized: "About this build")) {
                infoRow(String(localized: "Version"), value: buildInfoText)
                SettingsRowDivider()
                infoRow(String(localized: "Bundle ID"), value: Bundle.main.bundleIdentifier ?? "?")
                SettingsRowDivider()
                infoRow(String(localized: "Worker URL"), value: AppBundleConfiguration.workerBaseURL)
                SettingsRowDivider()
                infoRow(
                    String(localized: "Agent jobs"),
                    value: String(localized: "\(agentJobsController.jobs.count) total, \(activeJobCount) running")
                )
                if let harnessErrorMessage = agentJobsController.harnessErrorMessage {
                    SettingsRowDivider()
                    HomeSettingsInlineNotice(message: harnessErrorMessage, tone: .warning)
                }
            }

            SettingsGroup(
                String(localized: "Overrides"),
                caption: String(localized: "Leave a field empty to use the default. Model and path changes apply to the next job or helper start.")
            ) {
                HomeSettingsTextFieldRow(
                    HomeSettingsRowTitle.harnessModelOverride,
                    placeholder: DeskbuddyAgentModels.defaultBackgroundJobModel,
                    savedValue: harnessModelOverride
                ) { newValue in
                    harnessModelOverride = newValue
                    Self.saveString(newValue, forKey: DeskbuddySettingsKeys.agentHarnessModel)
                }
                SettingsRowDivider()
                HomeSettingsTextFieldRow(
                    HomeSettingsRowTitle.takeoverModelOverride,
                    placeholder: DeskbuddyAgentModels.defaultScreenTakeoverModel,
                    savedValue: takeoverModelOverride
                ) { newValue in
                    takeoverModelOverride = newValue
                    Self.saveString(newValue, forKey: DeskbuddySettingsKeys.takeoverModel)
                }
                SettingsRowDivider()
                HomeSettingsTextFieldRow(
                    HomeSettingsRowTitle.harnessExecutablePath,
                    placeholder: AgentHarnessProcess.configuredHarnessExecutablePath,
                    savedValue: harnessExecutablePath
                ) { newValue in
                    harnessExecutablePath = newValue
                    Self.saveString(newValue, forKey: DeskbuddySettingsKeys.harnessExecutablePath)
                }
                SettingsRowDivider()
                HomeSettingsTextFieldRow(
                    HomeSettingsRowTitle.bunExecutablePath,
                    placeholder: "~/.bun/bin/bun",
                    savedValue: bunExecutablePath
                ) { newValue in
                    bunExecutablePath = newValue
                    Self.saveString(newValue, forKey: DeskbuddySettingsKeys.bunExecutablePath)
                }
            }

            SettingsGroup(String(localized: "Actions")) {
                SettingsActionRow(
                    HomeSettingsRowTitle.restartAgentHelper,
                    caption: String(localized: "Stops the helper process and starts it again."),
                    buttonTitle: String(localized: "Restart")
                ) {
                    agentJobsController.harnessProcess.stop()
                    agentJobsController.harnessProcess.start()
                }
                SettingsRowDivider()
                SettingsActionRow(
                    HomeSettingsRowTitle.resetOnboarding,
                    caption: String(localized: "Shows the welcome flow again the next time Deskbuddy starts."),
                    buttonTitle: String(localized: "Reset"),
                    isDestructive: true
                ) {
                    isConfirmingResetOnboarding = true
                }
                SettingsRowDivider()
                SettingsActionRow(
                    HomeSettingsRowTitle.resetAllSettings,
                    caption: resetAllSettingsDidRun
                        ? String(localized: "Done. Relaunch Deskbuddy to finish the reset.")
                        : String(localized: "Puts every preference back to its default. Your jobs, routines and memory stay."),
                    buttonTitle: String(localized: "Reset all"),
                    isDestructive: true
                ) {
                    isConfirmingResetAllSettings = true
                }
                SettingsRowDivider()
                SettingsActionRow(
                    HomeSettingsRowTitle.hideDeveloperSettings,
                    caption: String(localized: "Removes this page from the sidebar in release builds."),
                    buttonTitle: String(localized: "Hide")
                ) {
                    settingsStore.setDeveloperSettingsFlagEnabled(false)
                }
            }
        }
        .confirmationDialog(
            String(localized: "Reset onboarding?"),
            isPresented: $isConfirmingResetOnboarding
        ) {
            Button(String(localized: "Reset onboarding"), role: .destructive) {
                UserDefaults.standard.removeObject(forKey: DeskbuddySettingsKeys.onboardingCompletedAt)
                companionManager.hasCompletedOnboarding = false
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            String(localized: "Reset all settings?"),
            isPresented: $isConfirmingResetAllSettings
        ) {
            Button(String(localized: "Reset all settings"), role: .destructive) {
                settingsStore.resetAllSettingsToDefaults()
                harnessModelOverride = ""
                takeoverModelOverride = ""
                harnessExecutablePath = ""
                bunExecutablePath = ""
                resetAllSettingsDidRun = true
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        SettingsRow(title) {
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(DS.Colors.textSecondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }
}
