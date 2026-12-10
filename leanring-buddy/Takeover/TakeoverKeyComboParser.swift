//
//  TakeoverKeyComboParser.swift
//  leanring-buddy
//
//  Pure parser for the xdotool-style key names the computer-use model sends
//  ("Return", "cmd+shift+t", "super+Tab", "ctrl+s Return"), plus the
//  modifier lists it puts on clicks and scrolls ("shift", "ctrl+shift").
//  Produces macOS virtual key codes (the Carbon kVK_* values, written out so
//  this file needs no Carbon import; the logic tests check them against
//  Carbon) and the CGEventFlags to post with them.
//

import CoreGraphics
import Foundation

nonisolated enum TakeoverModifierKey: String, CaseIterable, Equatable, Hashable, Sendable {
    case command
    case shift
    case option
    case control
    case function

    var eventFlag: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .function: return .maskSecondaryFn
        }
    }

    /// The key code of the left-hand physical key, used when the model
    /// presses or holds a modifier on its own ("shift", "super").
    var virtualKeyCode: UInt16 {
        switch self {
        case .command: return 0x37
        case .shift: return 0x38
        case .option: return 0x3A
        case .control: return 0x3B
        case .function: return 0x3F
        }
    }

    /// Display glyph for the status pill.
    var symbol: String {
        switch self {
        case .command: return "⌘"
        case .shift: return "⇧"
        case .option: return "⌥"
        case .control: return "⌃"
        case .function: return "fn"
        }
    }
}

/// One chord: an optional main key plus the modifiers held with it. A chord
/// with no main key is a modifier pressed on its own.
nonisolated struct TakeoverKeyCombo: Equatable, Sendable {
    var virtualKeyCode: UInt16
    var modifiers: Set<TakeoverModifierKey>
    /// Human-readable form for the status pill, e.g. "⌘⇧T".
    var displayName: String

    var eventFlags: CGEventFlags {
        modifiers.reduce(CGEventFlags()) { combinedFlags, modifier in
            combinedFlags.union(modifier.eventFlag)
        }
    }
}

nonisolated enum TakeoverKeyComboParseError: Error, Equatable {
    case emptyInput
    case unknownKey(String)
    case moreThanOneMainKey(String)
    case emptyComponent(String)
}

nonisolated enum TakeoverKeyComboParser {

    /// Parses a whitespace-separated sequence of chords ("ctrl+a Delete").
    static func parseKeySequence(_ keySequenceText: String) throws -> [TakeoverKeyCombo] {
        // A lone space is a request to press the space bar, not empty input.
        if keySequenceText == " " {
            return [try parseKeyCombo("space")]
        }
        let chordTexts = keySequenceText
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .map(String.init)
        guard !chordTexts.isEmpty else { throw TakeoverKeyComboParseError.emptyInput }
        return try chordTexts.map(parseKeyCombo)
    }

    /// Parses one chord such as "cmd+shift+t", "Return", "super", "ctrl++".
    static func parseKeyCombo(_ keyComboText: String) throws -> TakeoverKeyCombo {
        let trimmedComboText = keyComboText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedComboText.isEmpty else { throw TakeoverKeyComboParseError.emptyInput }

        // "+" alone or a trailing "++" means the plus key itself.
        var componentTexts: [String]
        if trimmedComboText == "+" {
            componentTexts = ["+"]
        } else if trimmedComboText.hasSuffix("++") {
            componentTexts = String(trimmedComboText.dropLast(2)).split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            componentTexts.append("+")
        } else {
            componentTexts = trimmedComboText.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        }

        var heldModifiers = Set<TakeoverModifierKey>()
        var lastModifierInCombo: TakeoverModifierKey?
        var mainKey: (virtualKeyCode: UInt16, impliedModifiers: Set<TakeoverModifierKey>, displayName: String)?

        for componentText in componentTexts {
            let trimmedComponentText = componentText.trimmingCharacters(in: .whitespaces)
            guard !trimmedComponentText.isEmpty else {
                throw TakeoverKeyComboParseError.emptyComponent(trimmedComboText)
            }
            if let modifier = modifierKey(named: trimmedComponentText) {
                heldModifiers.insert(modifier)
                lastModifierInCombo = modifier
                continue
            }
            guard let resolvedMainKey = mainKeyDescription(named: trimmedComponentText) else {
                throw TakeoverKeyComboParseError.unknownKey(trimmedComponentText)
            }
            guard mainKey == nil else {
                throw TakeoverKeyComboParseError.moreThanOneMainKey(trimmedComboText)
            }
            mainKey = resolvedMainKey
        }

        if let mainKey {
            let allModifiers = heldModifiers.union(mainKey.impliedModifiers)
            return TakeoverKeyCombo(
                virtualKeyCode: mainKey.virtualKeyCode,
                modifiers: allModifiers,
                displayName: displayName(modifiers: allModifiers, mainKeyName: mainKey.displayName)
            )
        }

        // Only modifiers: press the last one, with every listed modifier held.
        guard let lastModifierInCombo else { throw TakeoverKeyComboParseError.emptyInput }
        return TakeoverKeyCombo(
            virtualKeyCode: lastModifierInCombo.virtualKeyCode,
            modifiers: heldModifiers,
            displayName: displayName(modifiers: heldModifiers, mainKeyName: "")
        )
    }

    /// Parses the modifier list the model attaches to clicks and scrolls.
    /// Nil or empty text means no modifiers.
    static func parseClickModifiers(_ modifierText: String?) throws -> Set<TakeoverModifierKey> {
        guard let modifierText else { return [] }
        let trimmedModifierText = modifierText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModifierText.isEmpty else { return [] }
        var clickModifiers = Set<TakeoverModifierKey>()
        for componentText in trimmedModifierText.split(separator: "+", omittingEmptySubsequences: false) {
            let trimmedComponentText = componentText.trimmingCharacters(in: .whitespaces)
            guard let modifier = modifierKey(named: trimmedComponentText) else {
                throw TakeoverKeyComboParseError.unknownKey(trimmedComponentText)
            }
            clickModifiers.insert(modifier)
        }
        return clickModifiers
    }

    // MARK: - Name tables

    static func modifierKey(named keyName: String) -> TakeoverModifierKey? {
        switch keyName.lowercased() {
        case "cmd", "command", "super", "super_l", "super_r", "meta", "meta_l", "meta_r", "win", "windows":
            return .command
        case "shift", "shift_l", "shift_r":
            return .shift
        case "alt", "alt_l", "alt_r", "option", "opt":
            return .option
        case "ctrl", "control", "control_l", "control_r":
            return .control
        case "fn", "function":
            return .function
        default:
            return nil
        }
    }

    /// Resolves a main key name to its key code, any modifier the name
    /// implies (an uppercase letter or "!" needs shift), and a display name.
    private static func mainKeyDescription(named keyName: String) -> (virtualKeyCode: UInt16, impliedModifiers: Set<TakeoverModifierKey>, displayName: String)? {
        // Single characters are matched case-sensitively so "T" means shift+t,
        // like an X keysym.
        if keyName.count == 1, let singleCharacter = keyName.first {
            if let unshiftedKeyCode = unshiftedCharacterKeyCodes[singleCharacter] {
                return (unshiftedKeyCode, [], keyName.uppercased())
            }
            let lowercasedCharacter = Character(keyName.lowercased())
            if singleCharacter.isUppercase, let letterKeyCode = unshiftedCharacterKeyCodes[lowercasedCharacter] {
                return (letterKeyCode, [.shift], keyName)
            }
            if let shiftedKeyCode = shiftedCharacterKeyCodes[singleCharacter] {
                return (shiftedKeyCode, [.shift], keyName)
            }
            return nil
        }

        if let namedKey = namedKeys[keyName.lowercased()] {
            return (namedKey.virtualKeyCode, namedKey.impliedModifiers, namedKey.displayName)
        }

        if keyName.lowercased().hasPrefix("f"), let functionKeyNumber = Int(keyName.dropFirst()),
           let functionKeyCode = functionKeyCodes[functionKeyNumber] {
            return (functionKeyCode, [], "F\(functionKeyNumber)")
        }
        return nil
    }

    private static func displayName(modifiers: Set<TakeoverModifierKey>, mainKeyName: String) -> String {
        let orderedModifiers: [TakeoverModifierKey] = [.function, .control, .option, .shift, .command]
        let modifierGlyphs = orderedModifiers.filter(modifiers.contains).map(\.symbol).joined()
        return modifierGlyphs + mainKeyName
    }

    private static let unshiftedCharacterKeyCodes: [Character: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
        "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20,
        "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29,
        "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32
    ]

    /// Characters typed with shift on a US layout, mapped to the base key.
    private static let shiftedCharacterKeyCodes: [Character: UInt16] = [
        "!": 0x12, "@": 0x13, "#": 0x14, "$": 0x15, "%": 0x17, "^": 0x16, "&": 0x1A, "*": 0x1C,
        "(": 0x19, ")": 0x1D, "_": 0x1B, "+": 0x18, "{": 0x21, "}": 0x1E, "|": 0x2A, ":": 0x29,
        "\"": 0x27, "<": 0x2B, ">": 0x2F, "?": 0x2C, "~": 0x32
    ]

    private static let namedKeys: [String: (virtualKeyCode: UInt16, impliedModifiers: Set<TakeoverModifierKey>, displayName: String)] = [
        "return": (0x24, [], "Return"),
        "enter": (0x24, [], "Return"),
        "kp_enter": (0x4C, [], "Enter"),
        "tab": (0x30, [], "Tab"),
        "space": (0x31, [], "Space"),
        "backspace": (0x33, [], "Delete"),
        "delete": (0x75, [], "Forward Delete"),
        "escape": (0x35, [], "Esc"),
        "esc": (0x35, [], "Esc"),
        "up": (0x7E, [], "↑"),
        "down": (0x7D, [], "↓"),
        "left": (0x7B, [], "←"),
        "right": (0x7C, [], "→"),
        "home": (0x73, [], "Home"),
        "end": (0x77, [], "End"),
        "page_up": (0x74, [], "Page Up"),
        "prior": (0x74, [], "Page Up"),
        "page_down": (0x79, [], "Page Down"),
        "next": (0x79, [], "Page Down"),
        "caps_lock": (0x39, [], "Caps Lock"),
        "minus": (0x1B, [], "-"),
        "equal": (0x18, [], "="),
        "plus": (0x18, [.shift], "+"),
        "comma": (0x2B, [], ","),
        "period": (0x2F, [], "."),
        "slash": (0x2C, [], "/"),
        "backslash": (0x2A, [], "\\"),
        "semicolon": (0x29, [], ";"),
        "apostrophe": (0x27, [], "'"),
        "quoteright": (0x27, [], "'"),
        "grave": (0x32, [], "`"),
        "quoteleft": (0x32, [], "`"),
        "bracketleft": (0x21, [], "["),
        "bracketright": (0x1E, [], "]")
    ]

    private static let functionKeyCodes: [Int: UInt16] = [
        1: 0x7A, 2: 0x78, 3: 0x63, 4: 0x76, 5: 0x60, 6: 0x61, 7: 0x62, 8: 0x64, 9: 0x65, 10: 0x6D,
        11: 0x67, 12: 0x6F, 13: 0x69, 14: 0x6B, 15: 0x71, 16: 0x6A, 17: 0x40, 18: 0x4F, 19: 0x50, 20: 0x5A
    ]

    // MARK: - Typing

    /// A piece of text to type: literal text posted as a unicode string, or a
    /// key press for characters that must be real keys (newline, tab).
    enum TypingSegment: Equatable {
        case text(String)
        case keyPress(String)
    }

    /// Splits text into unicode-string chunks of at most
    /// `maximumUTF16UnitsPerChunk` (CGEventKeyboardSetUnicodeString drops
    /// anything past about 20), never splitting a grapheme cluster, and turns
    /// newlines and tabs into Return and Tab presses so apps that ignore
    /// unicode control characters still get them.
    static func typingSegments(for textToType: String, maximumUTF16UnitsPerChunk: Int = 16) -> [TypingSegment] {
        var typingSegments: [TypingSegment] = []
        var currentChunk = ""

        func flushCurrentChunk() {
            if !currentChunk.isEmpty {
                typingSegments.append(.text(currentChunk))
                currentChunk = ""
            }
        }

        for character in textToType {
            if character == "\n" || character == "\r\n" || character == "\r" {
                flushCurrentChunk()
                typingSegments.append(.keyPress("Return"))
                continue
            }
            if character == "\t" {
                flushCurrentChunk()
                typingSegments.append(.keyPress("Tab"))
                continue
            }
            if currentChunk.utf16.count + character.utf16.count > maximumUTF16UnitsPerChunk {
                flushCurrentChunk()
            }
            currentChunk.append(character)
        }
        flushCurrentChunk()
        return typingSegments
    }
}
