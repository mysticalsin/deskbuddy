//
//  HomeShortcutsSettingsPage.swift
//  leanring-buddy
//
//  Shortcuts: a read-only list of the keys Deskbuddy listens for. Push to
//  talk, the notch composer and Esc are fixed; the dictation keys are chosen
//  on the Dictation page, and "Reset" returns them to the default.
//

import SwiftUI

struct HomeShortcutsSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Shortcuts"),
            subtitle: String(localized: "The keys Deskbuddy listens for, from any app.")
        ) {
            SettingsGroup {
                SettingsRow(
                    HomeSettingsRowTitle.pushToTalk,
                    caption: HomeShortcutLabels.isPushToTalkReplacedByDictation(selectedDictationShortcut: companionManager.selectedDictationShortcut)
                        ? String(localized: "Off while dictation uses these keys.")
                        : String(localized: "Hold, talk, release to get an answer.")
                ) {
                    HomeKeyCapsView(keyCapLabels: HomeShortcutLabels.pushToTalkKeyCapGlyphs)
                }
                SettingsRowDivider()
                SettingsRow(
                    HomeSettingsRowTitle.typeToDeskbuddy,
                    caption: String(localized: "Double-tap to open the notch and type instead of talking.")
                ) {
                    HomeKeyCapsView(keyCapLabels: HomeShortcutLabels.typeToDeskbuddyKeyCapGlyphs)
                }
                SettingsRowDivider()
                SettingsRow(
                    HomeSettingsRowTitle.dictationShortcut,
                    caption: String(localized: "Hold to dictate into any text field. Change it on the Dictation page.")
                ) {
                    HomeKeyCapsView(keyCapLabels: HomeShortcutLabels.keyCapGlyphs(forModifiers: companionManager.selectedDictationShortcut.modifiers))
                }
                SettingsRowDivider()
                SettingsRow(
                    HomeSettingsRowTitle.stopAndDismiss,
                    caption: String(localized: "Stops speech and clears what is on screen.")
                ) {
                    HomeKeyCapsView(keyCapLabels: HomeShortcutLabels.stopAndDismissKeyCapGlyphs)
                }
            }

            SettingsGroup {
                SettingsActionRow(
                    HomeSettingsRowTitle.resetShortcutsToDefaults,
                    caption: String(localized: "Puts the dictation keys back to their default."),
                    buttonTitle: String(localized: "Reset")
                ) {
                    companionManager.setDictationShortcut(DictationShortcut.defaultShortcut)
                }
                .disabled(companionManager.selectedDictationShortcut == DictationShortcut.defaultShortcut)
            }
        }
    }
}
