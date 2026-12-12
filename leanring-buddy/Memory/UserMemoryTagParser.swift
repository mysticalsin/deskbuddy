//
//  UserMemoryTagParser.swift
//  leanring-buddy
//
//  Pure. The companion saves a lasting fact about the user by putting
//  `[REMEMBER:<fact>]` in its reply (see `modelMemoryInstructions`). This
//  pulls those tags out, returns the facts and the reply text without them,
//  and offers a streaming variant that also hides a tag that has only
//  partly arrived. Same shape as `AgentJobTagParser`, so the two can run one
//  after the other on the same reply, in either order.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct UserMemoryTagParseResult: Equatable, Sendable {
    /// Facts in reply order; empty ones are dropped.
    let factsToRemember: [String]
    /// The reply with every complete tag removed and whitespace tidied.
    let spokenText: String
}

nonisolated enum UserMemoryTagParser {
    private static let tagOpening = "[REMEMBER:"

    /// Appended to the companion's system prompt when memory is on (with
    /// `UserMemoryStore.promptSection()` after it).
    static let modelMemoryInstructions: String = """
    memory:
    you can remember lasting facts about the user across conversations. when the user tells you something worth keeping (their name, role, preferences, ongoing projects, people they work with, how they like answers), or asks you to remember something, add a tag at the end of your reply in exactly this form:
    [REMEMBER:<one short fact about the user, in the third person, e.g. "prefers metric units">]
    the tag is removed before your reply is spoken. use one tag per fact, only for things the user shared about themselves or asked you to keep, and never for passwords, codes, card or account numbers, health details, or anything they asked you to forget. don't mention that you're saving it unless they asked you to remember.
    """

    static func parse(_ responseText: String) -> UserMemoryTagParseResult {
        var factsToRemember: [String] = []
        var textWithoutTags = ""
        var remainingText = Substring(responseText)

        while let tagOpeningRange = remainingText.range(of: tagOpening, options: .caseInsensitive) {
            // The fact runs to the first "]" after the opening. A tag that
            // never closes is left in the text; `liveSpokenText` hides it
            // while the reply is still streaming.
            guard let tagClosingIndex = remainingText[tagOpeningRange.upperBound...].firstIndex(of: "]") else {
                break
            }
            textWithoutTags += remainingText[..<tagOpeningRange.lowerBound]
            let factText = remainingText[tagOpeningRange.upperBound..<tagClosingIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !factText.isEmpty {
                factsToRemember.append(factText)
            }
            remainingText = remainingText[remainingText.index(after: tagClosingIndex)...]
        }
        textWithoutTags += remainingText

        return UserMemoryTagParseResult(
            factsToRemember: factsToRemember,
            spokenText: tidyWhitespace(textWithoutTags)
        )
    }

    /// The reply as it streams in, with complete tags removed and a trailing
    /// partial tag ("[REM", "[REMEMBER:prefers met") held back.
    static func liveSpokenText(fromStreamingResponse responseText: String) -> String {
        var stableResponseText = responseText
        if let lastOpeningBracketIndex = stableResponseText.lastIndex(of: "[") {
            let trailingText = stableResponseText[lastOpeningBracketIndex...]
            let couldBeMemoryTag = !trailingText.contains("]")
                && (tagOpening.lowercased().hasPrefix(trailingText.lowercased())
                    || trailingText.lowercased().hasPrefix(tagOpening.lowercased()))
            if couldBeMemoryTag {
                stableResponseText = String(stableResponseText[..<lastOpeningBracketIndex])
            }
        }
        return parse(stableResponseText).spokenText
    }

    /// Collapses the double spaces a removed tag leaves behind and trims the
    /// ends, keeping line breaks.
    private static func tidyWhitespace(_ text: String) -> String {
        let tidiedLines = text
            .components(separatedBy: "\n")
            .map { line in
                line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            }
        return tidiedLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
