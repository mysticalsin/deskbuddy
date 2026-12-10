//
//  AgentJobTagParser.swift
//  leanring-buddy
//
//  Pure. The voice companion hands long work off as a background job by
//  putting `[JOB:<task description>]` in its reply (see
//  `AgentJobsController.modelJobInstructions`). This pulls those tags out,
//  returns the task descriptions and the reply text without them, and offers
//  a streaming variant that also hides a tag that has only partly arrived.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct AgentJobTagParseResult: Equatable, Sendable {
    /// Task descriptions in reply order; empty descriptions are dropped.
    let jobTaskDescriptions: [String]
    /// The reply with every complete tag removed and whitespace tidied.
    let spokenText: String
}

nonisolated enum AgentJobTagParser {
    private static let tagOpening = "[JOB:"

    static func parse(_ responseText: String) -> AgentJobTagParseResult {
        var jobTaskDescriptions: [String] = []
        var textWithoutTags = ""
        var remainingText = Substring(responseText)

        while let tagOpeningRange = remainingText.range(of: tagOpening, options: .caseInsensitive) {
            // The description runs to the first "]" after the opening. A tag
            // that never closes is left in the text; `liveSpokenText` hides it
            // while the reply is still streaming.
            guard let tagClosingIndex = remainingText[tagOpeningRange.upperBound...].firstIndex(of: "]") else {
                break
            }
            textWithoutTags += remainingText[..<tagOpeningRange.lowerBound]
            let taskDescription = remainingText[tagOpeningRange.upperBound..<tagClosingIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !taskDescription.isEmpty {
                jobTaskDescriptions.append(taskDescription)
            }
            remainingText = remainingText[remainingText.index(after: tagClosingIndex)...]
        }
        textWithoutTags += remainingText

        return AgentJobTagParseResult(
            jobTaskDescriptions: jobTaskDescriptions,
            spokenText: tidyWhitespace(textWithoutTags)
        )
    }

    /// The reply as it streams in, with complete tags removed and a trailing
    /// partial tag ("[JO", "[JOB:write the") held back.
    static func liveSpokenText(fromStreamingResponse responseText: String) -> String {
        var stableResponseText = responseText
        if let lastOpeningBracketIndex = stableResponseText.lastIndex(of: "[") {
            let trailingText = stableResponseText[lastOpeningBracketIndex...]
            let couldBeJobTag = !trailingText.contains("]")
                && (tagOpening.lowercased().hasPrefix(trailingText.lowercased())
                    || trailingText.lowercased().hasPrefix(tagOpening.lowercased()))
            if couldBeJobTag {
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
