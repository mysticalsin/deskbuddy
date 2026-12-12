//
//  HomeLanguageSettingsPage.swift
//  leanring-buddy
//
//  Language: the app's display language (a per-app `AppleLanguages`
//  override, applied after a relaunch). The language you dictate in lives on
//  the Dictation page; a row links there.
//

import AppKit
import SwiftUI

struct HomeLanguageSettingsPage: View {
    @ObservedObject var settingsStore: HomeSettingsStore
    @ObservedObject var navigationModel: HomeWindowNavigationModel

    @State private var languageFilterText = ""
    /// The language chosen this session that still needs a relaunch to show.
    @State private var languageAwaitingRelaunch: String?

    private var filteredLanguageCodes: [String] {
        let filterTokens = HomeSettingsSearch.queryTokens(from: languageFilterText)
        guard !filterTokens.isEmpty else { return DeskbuddyAppLanguages.supportedLanguageCodes }
        return DeskbuddyAppLanguages.supportedLanguageCodes.filter { languageCode in
            let searchableName = [
                DeskbuddyAppLanguages.displayName(forLanguageCode: languageCode),
                DeskbuddyAppLanguages.nativeDisplayName(forLanguageCode: languageCode),
            ].joined(separator: " ")
            return HomeSettingsSearch.title(searchableName, matchesQueryTokens: filterTokens)
        }
    }

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Language"),
            subtitle: String(localized: "The language Deskbuddy's menus and settings use.")
        ) {
            if languageAwaitingRelaunch != nil {
                SettingsGroup {
                    SettingsActionRow(
                        String(localized: "Relaunch to switch languages"),
                        caption: String(localized: "Deskbuddy shows the new language after it restarts."),
                        buttonTitle: String(localized: "Relaunch now")
                    ) {
                        settingsStore.relaunchApplication()
                    }
                }
            }

            SettingsGroup(HomeSettingsRowTitle.appLanguage) {
                HomeSettingsSearchField(placeholder: String(localized: "Search languages"), text: $languageFilterText)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                SettingsRowDivider()
                if HomeSettingsSearch.queryTokens(from: languageFilterText).isEmpty {
                    HomeSettingsSelectableRow(
                        String(localized: "Same as macOS"),
                        caption: String(localized: "Follows the language in System Settings."),
                        isSelected: settingsStore.appLanguageCode == DeskbuddyAppLanguages.automaticCode
                    ) {
                        chooseAppLanguage(DeskbuddyAppLanguages.automaticCode)
                    }
                }
                ForEach(filteredLanguageCodes, id: \.self) { languageCode in
                    SettingsRowDivider()
                    HomeSettingsSelectableRow(
                        DeskbuddyAppLanguages.nativeDisplayName(forLanguageCode: languageCode),
                        caption: DeskbuddyAppLanguages.displayName(forLanguageCode: languageCode),
                        isSelected: settingsStore.appLanguageCode == languageCode
                    ) {
                        chooseAppLanguage(languageCode)
                    }
                }
                if filteredLanguageCodes.isEmpty {
                    HomeSettingsInlineNotice(message: String(localized: "No languages match."), tone: .info)
                }
            }

            SettingsGroup {
                SettingsActionRow(
                    HomeSettingsRowTitle.dictationLanguage,
                    caption: String(localized: "The language you dictate in is set on the Dictation page."),
                    buttonTitle: String(localized: "Open Dictation")
                ) {
                    navigationModel.selectedPage = .dictation
                }
            }
        }
    }

    private func chooseAppLanguage(_ chosenLanguageCode: String) {
        guard chosenLanguageCode != settingsStore.appLanguageCode else { return }
        settingsStore.setAppLanguageCode(chosenLanguageCode)
        languageAwaitingRelaunch = chosenLanguageCode
    }
}
