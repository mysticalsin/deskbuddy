// Standalone logic tests for dictation: DictationShortcut (preset matching,
// press/release, push-to-talk isolation, persistence) and
// DictationPersonalDictionary (add/remove/dedupe, keyterm building).
// Compiled together with the app sources listed in sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

/// Raw modifier flags (CGEventFlags bit pattern) for a set of modifier keys.
func flags(_ heldModifierKeys: Set<DictationModifierKey>, extraRawBits: UInt64 = 0) -> UInt64 {
    heldModifierKeys.reduce(extraRawBits) { combinedFlags, modifierKey in
        combinedFlags | modifierKey.modifierFlagRawValue
    }
}

/// Replays a sequence of flagsChanged snapshots and returns every non-.none edge.
func replayTransitions(_ shortcut: DictationShortcut, _ heldModifierSnapshots: [Set<DictationModifierKey>]) -> [DictationShortcutTransition] {
    var isShortcutPressed = false
    var observedTransitions: [DictationShortcutTransition] = []
    for heldModifierKeys in heldModifierSnapshots {
        let transition = shortcut.transition(
            forModifierFlagsRawValue: flags(heldModifierKeys),
            wasShortcutPreviouslyPressed: isShortcutPressed
        )
        switch transition {
        case .none:
            break
        case .pressed:
            isShortcutPressed = true
            observedTransitions.append(.pressed)
        case .released:
            isShortcutPressed = false
            observedTransitions.append(.released)
        }
    }
    return observedTransitions
}

// MARK: - Flag bit layout

print("DictationModifierKey flag bits")
check(DictationModifierKey.shift.modifierFlagRawValue == 0x20000, "shift matches CGEventFlags.maskShift")
check(DictationModifierKey.control.modifierFlagRawValue == 0x40000, "control matches CGEventFlags.maskControl")
check(DictationModifierKey.option.modifierFlagRawValue == 0x80000, "option matches CGEventFlags.maskAlternate")
check(DictationModifierKey.command.modifierFlagRawValue == 0x100000, "command matches CGEventFlags.maskCommand")
check(DictationModifierKey.function.modifierFlagRawValue == 0x800000, "function matches CGEventFlags.maskSecondaryFn")

// MARK: - Presets

print("Presets")
check(DictationShortcut.defaultShortcut == .shiftFunction, "default preset is shift + fn")
check(DictationShortcut.shiftFunction.displayText == "shift + fn", "shift + fn display text")
check(DictationShortcut.controlOption.displayText == "ctrl + option", "ctrl + option display text")
check(DictationShortcut.shiftControl.displayText == "shift + ctrl", "shift + control display text uses stable order")
check(DictationShortcut.allPresets.allSatisfy(\.isValid), "every preset is a valid combo")
check(!DictationShortcut(modifiers: [.shift]).isValid, "single-modifier combo is invalid")
check(DictationShortcut.controlOption.conflictsWithPushToTalk, "ctrl + option preset conflicts with push-to-talk")
check(!DictationShortcut.shiftFunction.conflictsWithPushToTalk, "shift + fn preset does not conflict with push-to-talk")
check(!DictationShortcut.shiftControl.conflictsWithPushToTalk, "shift + control preset does not conflict with push-to-talk")

// MARK: - Press / release

print("Press and release")
check(
    replayTransitions(.shiftFunction, [[.shift], [.shift, .function], [.shift], []]) == [.pressed, .released],
    "shift then fn presses; releasing fn releases"
)
check(
    replayTransitions(.shiftFunction, [[.function], [.shift, .function], [.function], []]) == [.pressed, .released],
    "fn then shift presses; releasing shift releases"
)
check(
    replayTransitions(.shiftControl, [[.control], [.control, .shift], []]) == [.pressed, .released],
    "shift + control presses and releases"
)
check(
    replayTransitions(.controlOption, [[.option], [.option, .control], [.control], []]) == [.pressed, .released],
    "ctrl + option preset presses and releases"
)
check(
    replayTransitions(.shiftFunction, [[.shift, .function], [.shift, .function, .command], [.shift, .function], []]) == [.pressed, .released],
    "brushing an extra modifier mid-hold does not release"
)
check(
    replayTransitions(.shiftFunction, [[.shift, .function], [], [.shift, .function], []]) == [.pressed, .released, .pressed, .released],
    "two holds give two press/release pairs"
)
check(
    DictationShortcut.shiftFunction.transition(
        forModifierFlagsRawValue: flags([.shift, .function], extraRawBits: 0x10000 /* caps lock */ | 0x2 /* left-shift device bit */),
        wasShortcutPreviouslyPressed: false
    ) == .pressed,
    "caps lock and device-dependent bits are ignored"
)
check(
    DictationShortcut(modifiers: [.shift]).transition(forModifierFlagsRawValue: flags([.shift]), wasShortcutPreviouslyPressed: false) == .none,
    "invalid single-modifier combo never presses"
)

// MARK: - Isolation from push-to-talk (ctrl + option)

print("Push-to-talk isolation")
check(
    replayTransitions(.shiftFunction, [[.control], [.control, .option], [.control], []]).isEmpty,
    "ctrl + option never triggers shift + fn"
)
check(
    replayTransitions(.shiftControl, [[.control], [.control, .option], [.option], []]).isEmpty,
    "ctrl + option never triggers shift + control"
)
check(
    replayTransitions(.shiftControl, [[.control], [.control, .option], [.control, .option, .shift], []]).isEmpty,
    "ctrl + option + shift (push-to-talk held, then shift) does not start shift + control"
)
check(
    replayTransitions(.shiftFunction, [[.control, .option], [.control, .option, .shift, .function], [.control, .option], []]).isEmpty,
    "adding shift + fn on top of a held push-to-talk chord does not start dictation"
)
check(
    !DictationShortcut.shiftFunction.isExactlyHeld(modifierFlagsRawValue: flags([.shift, .function, .control])),
    "superset of the combo is not an exact match"
)

// MARK: - Persistence

print("Persistence")
let shortcutTestSuiteName = "deskbuddy.logic-tests.dictation.\(UUID().uuidString)"
let shortcutTestDefaults = UserDefaults(suiteName: shortcutTestSuiteName)!
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .shiftFunction, "missing key loads the default")
DictationShortcut.shiftControl.saveToUserDefaults(shortcutTestDefaults)
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .shiftControl, "saved shortcut round-trips through JSON")
shortcutTestDefaults.set(#"{"triggerKind":"holdCombo","modifiers":["control","option"]}"#, forKey: DictationShortcut.userDefaultsKey)
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .controlOption, "JSON string value (defaults write) is accepted")
shortcutTestDefaults.set(#"{"triggerKind":"doubleTapModifier","modifiers":["control"]}"#, forKey: DictationShortcut.userDefaultsKey)
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .shiftFunction, "unknown trigger kind falls back to default")
shortcutTestDefaults.set(#"{"triggerKind":"holdCombo","modifiers":["shift"]}"#, forKey: DictationShortcut.userDefaultsKey)
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .shiftFunction, "invalid single-modifier combo falls back to default")
shortcutTestDefaults.set("not json", forKey: DictationShortcut.userDefaultsKey)
check(DictationShortcut.loadFromUserDefaults(shortcutTestDefaults) == .shiftFunction, "garbage value falls back to default")
shortcutTestDefaults.removePersistentDomain(forName: shortcutTestSuiteName)

// MARK: - Personal dictionary

print("Personal dictionary")
var personalDictionary = DictationPersonalDictionary()
check(personalDictionary.addEntry("Claude") == .added, "add new entry")
check(personalDictionary.addEntry("  Claude  ") == .alreadyPresent, "same entry with whitespace is already present")
check(personalDictionary.addEntry("claude") == .updatedExistingSpelling, "different case updates the preferred spelling")
check(personalDictionary.entries == ["claude"], "case-insensitive dedupe keeps one entry with the newest spelling")
check(personalDictionary.addEntry("Claude") == .updatedExistingSpelling, "re-adding original spelling updates back")
check(personalDictionary.addEntry("Open   AI\n") == .added, "phrase with messy whitespace is added")
check(personalDictionary.entries == ["Claude", "Open AI"], "phrase whitespace is collapsed and order kept")
check(personalDictionary.addEntry("   ") == .rejectedEmpty, "blank entry rejected")
check(personalDictionary.addEntry(String(repeating: "x", count: 51)) == .rejectedTooLong, "entry over 50 characters rejected")
check(personalDictionary.containsEntry("open ai"), "containsEntry is case- and whitespace-insensitive")
check(personalDictionary.removeEntry("OPEN AI"), "remove is case-insensitive")
check(!personalDictionary.removeEntry("Open AI"), "removing a missing entry returns false")
check(personalDictionary.entries == ["Claude"], "entry list after removal")

var fullDictionary = DictationPersonalDictionary()
for entryIndex in 0..<DictationPersonalDictionary.maximumEntryCount {
    fullDictionary.addEntry("word\(entryIndex)")
}
check(fullDictionary.entries.count == 50, "dictionary holds 50 entries")
check(fullDictionary.addEntry("one too many") == .rejectedDictionaryFull, "51st entry rejected")
check(fullDictionary.addEntry("WORD3") == .updatedExistingSpelling, "respelling an entry still works when full")

let dictionaryFromSavedEntries = DictationPersonalDictionary(entries: ["Xcode", "xcode", " ", "SwiftUI"])
check(dictionaryFromSavedEntries.entries == ["xcode", "SwiftUI"], "init from saved entries normalizes and dedupes")

// MARK: - Keyterms

print("Keyterms")
var keytermDictionary = DictationPersonalDictionary(entries: ["Deskbuddy", "Kubernetes", "Anthropic"])
let keyterms = keytermDictionary.transcriptionKeyterms(baseKeyterms: ["deskbuddy", "Claude", "  "])
check(keyterms == ["deskbuddy", "Claude", "Kubernetes", "Anthropic"], "base keyterms first, then entries, deduped case-insensitively")
check(keytermDictionary.transcriptionKeyterms() == ["Deskbuddy", "Kubernetes", "Anthropic"], "no base keyterms gives just the entries")
check(
    keytermDictionary.transcriptionKeyterms(baseKeyterms: ["a", "b"], maximumKeytermCount: 3) == ["a", "b", "Deskbuddy"],
    "keyterm list is capped"
)
check(keytermDictionary.cleanupPreferredSpellings == ["Deskbuddy", "Kubernetes", "Anthropic"], "cleanup spellings are the entries")
keytermDictionary.removeEntry("kubernetes")
check(keytermDictionary.transcriptionKeyterms() == ["Deskbuddy", "Anthropic"], "removed entry leaves the keyterms")

// MARK: - Learner persistence (UserDefaults)

print("Learner persistence")
let learnerTestSuiteName = "deskbuddy.logic-tests.dictation-learner.\(UUID().uuidString)"
let learnerTestDefaults = UserDefaults(suiteName: learnerTestSuiteName)!
// The learner is @MainActor; top-level code here already runs on the main thread.
MainActor.assumeIsolated {
    let firstCorrectionLearner = DictationCorrectionLearner(userDefaults: learnerTestDefaults)
    check(firstCorrectionLearner.entries.isEmpty, "learner starts empty")
    firstCorrectionLearner.addEntry("Deskbuddy")
    firstCorrectionLearner.addEntry("PostHog")
    firstCorrectionLearner.removeEntry("deskbuddy")
    let secondCorrectionLearner = DictationCorrectionLearner(userDefaults: learnerTestDefaults)
    check(secondCorrectionLearner.entries == ["PostHog"], "learner add/remove persists across instances")
}
learnerTestDefaults.removePersistentDomain(forName: learnerTestSuiteName)

// MARK: - Summary

let totalCheckCount = passedCheckCount + failedCheckNames.count
print("\ndictation logic tests: \(passedCheckCount)/\(totalCheckCount) passed")
if !failedCheckNames.isEmpty {
    print("failed: \(failedCheckNames.joined(separator: "; "))")
    exit(1)
}
