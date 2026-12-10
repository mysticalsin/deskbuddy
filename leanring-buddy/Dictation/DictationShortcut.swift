//
//  DictationShortcut.swift
//  leanring-buddy
//
//  Pure model + matcher for the system-wide dictation hold shortcut.
//  No AppKit on purpose: modifier flags are passed in as the raw
//  CGEventFlags / NSEvent.ModifierFlags bit pattern so this file can be
//  compiled into the standalone logic tests (tools/logic-tests/dictation).
//

import Foundation

/// A single modifier key that can be part of a dictation hold combo.
/// The raw flag values are the device-independent bits shared by
/// `CGEventFlags` and `NSEvent.ModifierFlags`.
nonisolated enum DictationModifierKey: String, Codable, CaseIterable, Hashable {
    case control
    case option
    case shift
    case function
    case command

    var modifierFlagRawValue: UInt64 {
        switch self {
        case .shift:
            return 0x0002_0000 // maskShift / .shift
        case .control:
            return 0x0004_0000 // maskControl / .control
        case .option:
            return 0x0008_0000 // maskAlternate / .option
        case .command:
            return 0x0010_0000 // maskCommand / .command
        case .function:
            return 0x0080_0000 // maskSecondaryFn / .function
        }
    }

    /// Stable display order matching the existing push-to-talk copy
    /// ("shift + fn", "shift + ctrl", "ctrl + option").
    var displayOrderIndex: Int {
        switch self {
        case .shift: return 0
        case .control: return 1
        case .option: return 2
        case .command: return 3
        case .function: return 4
        }
    }

    var displayLabel: String {
        switch self {
        case .control: return "ctrl"
        case .option: return "option"
        case .shift: return "shift"
        case .command: return "cmd"
        case .function: return "fn"
        }
    }

    /// Union of every flag bit this model understands. Anything outside this
    /// mask (caps lock, numeric pad, left/right device bits) is ignored.
    static var allModifierFlagsMaskRawValue: UInt64 {
        allCases.reduce(UInt64(0)) { combinedMask, modifierKey in
            combinedMask | modifierKey.modifierFlagRawValue
        }
    }
}

nonisolated enum DictationShortcutTriggerKind: String, Codable, Equatable {
    /// Hold every modifier in the combo to record; release any of them to stop.
    case holdCombo
}

nonisolated enum DictationShortcutTransition: Equatable {
    case none
    case pressed
    case released
}

nonisolated struct DictationShortcut: Codable, Equatable {
    static let userDefaultsKey = "dictationShortcut"

    var triggerKind: DictationShortcutTriggerKind
    var modifiers: Set<DictationModifierKey>

    init(triggerKind: DictationShortcutTriggerKind = .holdCombo, modifiers: Set<DictationModifierKey>) {
        self.triggerKind = triggerKind
        self.modifiers = modifiers
    }

    // MARK: - Presets

    static let shiftFunction = DictationShortcut(modifiers: [.shift, .function])
    static let controlOption = DictationShortcut(modifiers: [.control, .option])
    static let shiftControl = DictationShortcut(modifiers: [.shift, .control])

    static let defaultShortcut = shiftFunction
    static let allPresets: [DictationShortcut] = [shiftFunction, controlOption, shiftControl]

    /// The companion push-to-talk combo (`BuddyPushToTalkShortcut.currentShortcutOption`).
    /// Kept here as plain data so the pure matcher can reason about conflicts
    /// without importing AppKit.
    static let pushToTalkModifiers: Set<DictationModifierKey> = [.control, .option]

    // MARK: - Derived values

    var requiredModifierFlagsRawValue: UInt64 {
        modifiers.reduce(UInt64(0)) { combinedFlags, modifierKey in
            combinedFlags | modifierKey.modifierFlagRawValue
        }
    }

    var keyCapsuleLabels: [String] {
        modifiers
            .sorted { $0.displayOrderIndex < $1.displayOrderIndex }
            .map(\.displayLabel)
    }

    var displayText: String {
        keyCapsuleLabels.joined(separator: " + ")
    }

    /// A combo needs at least two modifiers: a single modifier (e.g. holding
    /// shift) would fire every time the user types a capital letter.
    var isValid: Bool {
        triggerKind == .holdCombo && modifiers.count >= 2
    }

    /// True when this dictation combo is the same chord as the companion
    /// push-to-talk combo, so both features would start on one press.
    /// Settings UI should refuse (or warn about) such a choice.
    func conflicts(withModifiers otherModifiers: Set<DictationModifierKey>) -> Bool {
        modifiers == otherModifiers
    }

    var conflictsWithPushToTalk: Bool {
        conflicts(withModifiers: Self.pushToTalkModifiers)
    }

    // MARK: - Matcher

    /// Pressed only when the held modifiers are *exactly* this combo. Exact
    /// matching is what keeps the presets apart: holding ctrl + option (the
    /// push-to-talk chord) never satisfies shift + fn or shift + control, and
    /// holding ctrl + option + shift never starts shift + control dictation
    /// alongside push-to-talk.
    func isExactlyHeld(modifierFlagsRawValue: UInt64) -> Bool {
        let relevantHeldFlags = modifierFlagsRawValue & DictationModifierKey.allModifierFlagsMaskRawValue
        return relevantHeldFlags == requiredModifierFlagsRawValue
    }

    /// While recording, the session stays alive as long as every combo key is
    /// still down, even if the user brushes an extra modifier. Releasing any
    /// combo key ends it.
    func areAllComboModifiersHeld(modifierFlagsRawValue: UInt64) -> Bool {
        let requiredFlags = requiredModifierFlagsRawValue
        return modifierFlagsRawValue & requiredFlags == requiredFlags
    }

    /// Feed every flagsChanged snapshot through this; it reports the edge.
    func transition(
        forModifierFlagsRawValue modifierFlagsRawValue: UInt64,
        wasShortcutPreviouslyPressed: Bool
    ) -> DictationShortcutTransition {
        guard isValid else {
            return wasShortcutPreviouslyPressed ? .released : .none
        }

        if wasShortcutPreviouslyPressed {
            return areAllComboModifiersHeld(modifierFlagsRawValue: modifierFlagsRawValue) ? .none : .released
        }

        return isExactlyHeld(modifierFlagsRawValue: modifierFlagsRawValue) ? .pressed : .none
    }

    // MARK: - Persistence (JSON in UserDefaults)

    /// Reads the saved shortcut. Accepts JSON stored as Data or as a String
    /// (handy for `defaults write`). Falls back to the default preset when
    /// nothing is saved or the saved value is unreadable or invalid.
    static func loadFromUserDefaults(_ userDefaults: UserDefaults = .standard) -> DictationShortcut {
        let savedJSONData: Data?
        if let savedData = userDefaults.data(forKey: userDefaultsKey) {
            savedJSONData = savedData
        } else if let savedString = userDefaults.string(forKey: userDefaultsKey) {
            savedJSONData = savedString.data(using: .utf8)
        } else {
            savedJSONData = nil
        }

        guard let savedJSONData,
              let decodedShortcut = try? JSONDecoder().decode(DictationShortcut.self, from: savedJSONData),
              decodedShortcut.isValid else {
            return defaultShortcut
        }

        return decodedShortcut
    }

    func saveToUserDefaults(_ userDefaults: UserDefaults = .standard) {
        guard let encodedJSONData = try? JSONEncoder().encode(self) else { return }
        userDefaults.set(encodedJSONData, forKey: Self.userDefaultsKey)
    }
}
