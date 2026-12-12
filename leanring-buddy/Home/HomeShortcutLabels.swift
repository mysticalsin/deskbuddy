//
//  HomeShortcutLabels.swift
//  leanring-buddy
//
//  Pure labels for the Shortcuts and Dictation pages: key-cap glyphs for a
//  modifier combo, the fixed companion shortcuts, and the dictation preset
//  names (including the "replaces push-to-talk" warning). Foundation-only so
//  the logic suite can check them next to `DictationShortcut`.
//

import Foundation

nonisolated enum HomeShortcutLabels {
    /// The glyph printed on the key cap, in the order macOS menus use.
    static func keyCapGlyph(for modifierKey: DictationModifierKey) -> String {
        switch modifierKey {
        case .function: return "fn"
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    /// macOS menu order: fn, ⌃, ⌥, ⇧, ⌘.
    private static func menuOrderIndex(of modifierKey: DictationModifierKey) -> Int {
        switch modifierKey {
        case .function: return 0
        case .control: return 1
        case .option: return 2
        case .shift: return 3
        case .command: return 4
        }
    }

    static func keyCapGlyphs(forModifiers modifiers: Set<DictationModifierKey>) -> [String] {
        modifiers
            .sorted { menuOrderIndex(of: $0) < menuOrderIndex(of: $1) }
            .map(keyCapGlyph(for:))
    }

    /// Push-to-talk is fixed at Control + Option (`GlobalPushToTalkShortcutMonitor`).
    static var pushToTalkKeyCapGlyphs: [String] {
        keyCapGlyphs(forModifiers: DictationShortcut.pushToTalkModifiers)
    }

    /// The notch composer opens on a double tap of Control.
    static let typeToDeskbuddyKeyCapGlyphs: [String] = ["⌃", "⌃"]

    static let stopAndDismissKeyCapGlyphs: [String] = ["esc"]

    /// The menu title for a dictation preset. A preset on the push-to-talk
    /// keys takes them over, so the menu says so.
    static func dictationPresetMenuTitle(for dictationShortcut: DictationShortcut) -> String {
        let keyCapText = keyCapGlyphs(forModifiers: dictationShortcut.modifiers).joined(separator: " ")
        guard dictationShortcut.conflictsWithPushToTalk else { return keyCapText }
        return String(localized: "\(keyCapText) (replaces push-to-talk)")
    }

    /// When dictation owns Control + Option, push-to-talk is turned off.
    static func isPushToTalkReplacedByDictation(selectedDictationShortcut: DictationShortcut) -> Bool {
        selectedDictationShortcut.conflictsWithPushToTalk
    }
}
