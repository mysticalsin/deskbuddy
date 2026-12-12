//
//  HomeDictationSettingsPage.swift
//  leanring-buddy
//
//  Dictation: the hold-to-dictate shortcut, the language hint for cleanup,
//  the cleanup toggle and the personal dictionary (words Deskbuddy should
//  spell your way). Values are stored by `DictationController` and
//  `DictationCorrectionLearner`, which the dictation pipeline already reads.
//

import SwiftUI

struct HomeDictationSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var correctionLearner: DictationCorrectionLearner

    // `DictationController` stores these in UserDefaults without publishing,
    // so the page keeps a local copy and writes through.
    @State private var isCleanupEnabled: Bool
    @State private var dictationLanguageCode: String
    @State private var languageFilterText = ""
    @State private var newDictionaryEntryText = ""
    @State private var dictionaryMessage: String?

    init(companionManager: CompanionManager, correctionLearner: DictationCorrectionLearner) {
        self.companionManager = companionManager
        self.correctionLearner = correctionLearner
        _isCleanupEnabled = State(initialValue: companionManager.dictationController.isCleanupEnabled)
        _dictationLanguageCode = State(initialValue: companionManager.dictationController.languageCode)
    }

    private var filteredLanguageCodes: [String] {
        DeskbuddyDictationLanguages.filteredLanguageCodes(matchingFilterText: languageFilterText)
    }

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Dictation"),
            subtitle: String(localized: "Hold the shortcut, talk, and Deskbuddy types for you in any app.")
        ) {
            SettingsGroup(HomeSettingsRowTitle.dictationShortcut, caption: String(localized: "Hold these keys to dictate.")) {
                ForEach(Array(DictationShortcut.allPresets.enumerated()), id: \.offset) { presetIndex, dictationShortcutPreset in
                    if presetIndex > 0 {
                        SettingsRowDivider()
                    }
                    HomeSettingsSelectableRow(
                        HomeShortcutLabels.dictationPresetMenuTitle(for: dictationShortcutPreset),
                        isSelected: companionManager.selectedDictationShortcut == dictationShortcutPreset
                    ) {
                        companionManager.setDictationShortcut(dictationShortcutPreset)
                    }
                }
                if HomeShortcutLabels.isPushToTalkReplacedByDictation(selectedDictationShortcut: companionManager.selectedDictationShortcut) {
                    SettingsRowDivider()
                    HomeSettingsInlineNotice(
                        message: String(localized: "These keys are also push-to-talk, so push-to-talk is off while they are chosen."),
                        tone: .warning
                    )
                }
            }

            SettingsGroup {
                SettingsToggleRow(
                    HomeSettingsRowTitle.cleanUpDictatedText,
                    caption: String(localized: "Fix punctuation, casing and filler words before the text is typed."),
                    isOn: Binding(
                        get: { isCleanupEnabled },
                        set: { newValue in
                            isCleanupEnabled = newValue
                            companionManager.dictationController.isCleanupEnabled = newValue
                        }
                    )
                )
            }

            SettingsGroup(
                HomeSettingsRowTitle.dictationLanguage,
                caption: String(localized: "A hint for cleanup. Automatic keeps whatever language you speak.")
            ) {
                HomeSettingsSearchField(placeholder: String(localized: "Search languages"), text: $languageFilterText)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                SettingsRowDivider()
                if HomeSettingsSearch.queryTokens(from: languageFilterText).isEmpty {
                    HomeSettingsSelectableRow(
                        String(localized: "Automatic"),
                        isSelected: dictationLanguageCode == DeskbuddyDictationLanguages.automaticCode
                    ) {
                        chooseDictationLanguage(DeskbuddyDictationLanguages.automaticCode)
                    }
                }
                ForEach(filteredLanguageCodes, id: \.self) { languageCode in
                    SettingsRowDivider()
                    HomeSettingsSelectableRow(
                        DeskbuddyAppLanguages.nativeDisplayName(forLanguageCode: languageCode),
                        caption: DeskbuddyAppLanguages.displayName(forLanguageCode: languageCode),
                        isSelected: dictationLanguageCode == languageCode
                    ) {
                        chooseDictationLanguage(languageCode)
                    }
                }
                if filteredLanguageCodes.isEmpty {
                    HomeSettingsInlineNotice(message: String(localized: "No languages match."), tone: .info)
                }
            }

            SettingsGroup(
                HomeSettingsRowTitle.personalDictionary,
                caption: String(localized: "Names and terms Deskbuddy should spell exactly your way.")
            ) {
                HStack(spacing: DS.Spacing.sm) {
                    TextField(String(localized: "Add a word"), text: $newDictionaryEntryText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textPrimary)
                        .onSubmit(addDictionaryEntry)
                        .padding(.horizontal, DS.Spacing.sm)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                        )
                    SettingsPillButton(String(localized: "Add"), action: addDictionaryEntry)
                        .disabled(newDictionaryEntryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.vertical, DS.Spacing.md)

                if let dictionaryMessage {
                    HomeSettingsInlineNotice(message: dictionaryMessage, tone: .warning)
                }

                if correctionLearner.entries.isEmpty {
                    SettingsRowDivider()
                    HomeSettingsInlineNotice(message: String(localized: "No words yet."), tone: .info)
                } else {
                    SettingsRowDivider()
                    AgentShelfFlowLayout(spacing: 6) {
                        ForEach(correctionLearner.entries, id: \.self) { dictionaryEntry in
                            HomeRemovableChip(label: dictionaryEntry) {
                                correctionLearner.removeEntry(dictionaryEntry)
                            }
                        }
                    }
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func chooseDictationLanguage(_ languageCode: String) {
        dictationLanguageCode = languageCode
        companionManager.dictationController.languageCode = languageCode
    }

    private func addDictionaryEntry() {
        switch correctionLearner.addEntry(newDictionaryEntryText) {
        case .added, .updatedExistingSpelling:
            newDictionaryEntryText = ""
            dictionaryMessage = nil
        case .alreadyPresent:
            newDictionaryEntryText = ""
            dictionaryMessage = String(localized: "That word is already in your dictionary.")
        case .rejectedEmpty:
            dictionaryMessage = nil
        case .rejectedTooLong:
            dictionaryMessage = String(localized: "That entry is too long. Keep it to a word or short phrase.")
        case .rejectedDictionaryFull:
            dictionaryMessage = String(localized: "Your dictionary is full. Remove a word to add another.")
        }
    }
}
