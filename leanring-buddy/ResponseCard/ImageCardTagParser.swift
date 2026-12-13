//
//  ImageCardTagParser.swift
//  leanring-buddy
//
//  Pure. When the user asks to see what something looks like, the classic
//  companion reply carries `[IMAGES:<search query>]` (see
//  `ImageGalleryCardWindowManager.modelImageInstructions`). This pulls those
//  tags out, returns the search queries and the reply text without them, and
//  offers a streaming variant that also hides a tag that has only partly
//  arrived. Same shape as `AgentJobTagParser`.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct ImageCardTagParseResult: Equatable, Sendable {
    /// Search queries in reply order; empty queries are dropped.
    let imageSearchQueries: [String]
    /// The reply with every complete tag removed and whitespace tidied.
    let spokenText: String
}

nonisolated enum ImageCardTagParser {
    private static let tagOpening = "[IMAGES:"

    static func parse(_ responseText: String) -> ImageCardTagParseResult {
        var imageSearchQueries: [String] = []
        var textWithoutTags = ""
        var remainingText = Substring(responseText)

        while let tagOpeningRange = remainingText.range(of: tagOpening, options: .caseInsensitive) {
            // The query runs to the first "]" after the opening. A tag that
            // never closes is left in the text; `liveSpokenText` hides it
            // while the reply is still streaming.
            guard let tagClosingIndex = remainingText[tagOpeningRange.upperBound...].firstIndex(of: "]") else {
                break
            }
            textWithoutTags += remainingText[..<tagOpeningRange.lowerBound]
            let imageSearchQuery = remainingText[tagOpeningRange.upperBound..<tagClosingIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !imageSearchQuery.isEmpty {
                imageSearchQueries.append(imageSearchQuery)
            }
            remainingText = remainingText[remainingText.index(after: tagClosingIndex)...]
        }
        textWithoutTags += remainingText

        return ImageCardTagParseResult(
            imageSearchQueries: imageSearchQueries,
            spokenText: tidyWhitespace(textWithoutTags)
        )
    }

    /// The reply as it streams in, with complete tags removed and a trailing
    /// partial tag ("[IMA", "[IMAGES:golden gate") held back.
    static func liveSpokenText(fromStreamingResponse responseText: String) -> String {
        var stableResponseText = responseText
        if let lastOpeningBracketIndex = stableResponseText.lastIndex(of: "[") {
            let trailingText = stableResponseText[lastOpeningBracketIndex...]
            let couldBeImageTag = !trailingText.contains("]")
                && (tagOpening.lowercased().hasPrefix(trailingText.lowercased())
                    || trailingText.lowercased().hasPrefix(tagOpening.lowercased()))
            if couldBeImageTag {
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
