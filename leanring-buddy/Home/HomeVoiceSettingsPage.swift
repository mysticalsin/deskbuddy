//
//  HomeVoiceSettingsPage.swift
//  leanring-buddy
//
//  Voice: which pipeline answers (Classic or Realtime), the reply model for
//  Classic, the speaker voice and always-listening for Realtime, and speech
//  speed for both. Changes apply from the next spoken reply.
//

import SwiftUI

struct HomeVoiceSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var settingsStore: HomeSettingsStore

    /// The two Classic reply models the panel already offers.
    private static let classicReplyModelOptions: [(value: String, label: String)] = [
        (value: "claude-sonnet-4-6", label: String(localized: "Sonnet")),
        (value: "claude-opus-4-6", label: String(localized: "Opus")),
    ]

    private let voiceTileColumns = [GridItem(.adaptive(minimum: 120), spacing: DS.Spacing.sm)]

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Voice"),
            subtitle: String(localized: "How Deskbuddy listens and speaks. Changes apply from the next reply.")
        ) {
            SettingsGroup(String(localized: "Engine")) {
                SettingsRow(
                    HomeSettingsRowTitle.voiceEngine,
                    caption: companionManager.voiceEngine == .classic
                        ? String(localized: "Classic sees your screen on every question and can point and draw.")
                        : String(localized: "Realtime answers faster and you can interrupt it.")
                ) {
                    SettingsChipPicker(
                        options: [
                            (value: CompanionVoiceEngine.classic, label: String(localized: "Classic")),
                            (value: CompanionVoiceEngine.realtime, label: String(localized: "Realtime")),
                        ],
                        selection: Binding(
                            get: { companionManager.voiceEngine },
                            set: { companionManager.setVoiceEngine($0) }
                        )
                    )
                }
                if companionManager.voiceEngine == .classic {
                    SettingsRowDivider()
                    SettingsRow(
                        HomeSettingsRowTitle.replyModel,
                        caption: String(localized: "Opus thinks harder; Sonnet answers sooner.")
                    ) {
                        SettingsChipPicker(
                            options: Self.classicReplyModelOptions,
                            selection: Binding(
                                get: { companionManager.selectedModel },
                                set: { companionManager.setSelectedModel($0) }
                            )
                        )
                    }
                } else {
                    SettingsRowDivider()
                    SettingsToggleRow(
                        HomeSettingsRowTitle.alwaysListening,
                        caption: String(localized: "Talk without holding the keys. Works best with headphones."),
                        isOn: Binding(
                            get: { companionManager.isRealtimeAlwaysOnListeningEnabled },
                            set: { companionManager.setRealtimeAlwaysOnListeningEnabled($0) }
                        )
                    )
                }
            }

            if companionManager.voiceEngine == .realtime {
                SettingsGroup(
                    HomeSettingsRowTitle.speakerVoice,
                    caption: String(localized: "The voice Realtime answers with.")
                ) {
                    LazyVGrid(columns: voiceTileColumns, alignment: .leading, spacing: DS.Spacing.sm) {
                        ForEach(RealtimeVoiceController.availableVoices, id: \.self) { realtimeVoiceName in
                            HomeVoiceTile(
                                voiceName: realtimeVoiceName.capitalized,
                                isSelected: companionManager.realtimeVoiceName == realtimeVoiceName
                            ) {
                                companionManager.setRealtimeVoiceName(realtimeVoiceName)
                            }
                        }
                    }
                    .padding(DS.Spacing.md)
                }
            }

            SettingsGroup {
                SettingsRow(
                    HomeSettingsRowTitle.speechSpeed,
                    caption: String(localized: "How fast Deskbuddy talks.")
                ) {
                    SettingsChipPicker(
                        options: DeskbuddyVoiceSpeed.speedStops.map { speedStop in
                            (value: speedStop, label: DeskbuddyVoiceSpeed.label(forSpeed: speedStop))
                        },
                        selection: Binding(
                            get: { closestSpeedStop(to: settingsStore.voiceSpeed) },
                            set: { settingsStore.setVoiceSpeed($0) }
                        )
                    )
                }
            }
        }
    }

    /// A speed set outside the stops (e.g. with `defaults write`) still
    /// highlights the nearest chip.
    private func closestSpeedStop(to voiceSpeed: Double) -> Double {
        DeskbuddyVoiceSpeed.speedStops.min { abs($0 - voiceSpeed) < abs($1 - voiceSpeed) } ?? DeskbuddyVoiceSpeed.defaultSpeed
    }
}
