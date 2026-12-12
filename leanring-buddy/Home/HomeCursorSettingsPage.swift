//
//  HomeCursorSettingsPage.swift
//  leanring-buddy
//
//  Cursor: show or hide Deskbuddy's cursor buddy, and pick its colour. The
//  colour is saved under `deskbuddy.cursorColorHex` for the overlay to read.
//

import SwiftUI

struct HomeCursorSettingsPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var settingsStore: HomeSettingsStore

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Cursor"),
            subtitle: String(localized: "The little buddy that follows your cursor and points at things.")
        ) {
            SettingsGroup {
                SettingsToggleRow(
                    HomeSettingsRowTitle.keepCursorOnScreen,
                    caption: String(localized: "Turn off to hide the buddy. Push-to-talk stops while it is hidden."),
                    isOn: Binding(
                        get: { companionManager.isClickyCursorEnabled },
                        set: { companionManager.setClickyCursorEnabled($0) }
                    )
                )
            }

            SettingsGroup(HomeSettingsRowTitle.cursorColor) {
                HStack(spacing: DS.Spacing.xs) {
                    ForEach(DeskbuddyCursorColorPalette.choices, id: \.hex) { colorChoice in
                        HomeCursorColorSwatch(
                            color: HomeSettingsStore.color(fromHex: colorChoice.hex),
                            colorName: colorChoice.name,
                            isSelected: settingsStore.cursorColorHex == DeskbuddyCursorColorPalette.normalizedHex(colorChoice.hex)
                        ) {
                            settingsStore.setCursorColorHex(colorChoice.hex)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, DS.Spacing.sm)
                .disabled(!companionManager.isClickyCursorEnabled)
                .opacity(companionManager.isClickyCursorEnabled ? 1 : 0.5)
            }
        }
    }
}
