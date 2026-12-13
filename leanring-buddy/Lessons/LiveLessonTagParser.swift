//
//  LiveLessonTagParser.swift
//  leanring-buddy
//
//  Pure. The voice companion starts a live lesson by putting
//  `[LESSON:<topic>]` in its reply (see `modelLessonInstructions`). This
//  pulls those tags out, returns the topics and the reply text without them,
//  and offers a streaming variant that also hides a tag that has only partly
//  arrived. Same shape as `AgentJobTagParser`.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct LiveLessonTagParseResult: Equatable, Sendable {
    /// Topics in reply order; empty topics are dropped.
    let lessonTopics: [String]
    /// The reply with every complete tag removed and whitespace tidied.
    let spokenText: String
}

nonisolated enum LiveLessonTagParser {
    private static let tagOpening = "[LESSON:"

    /// Added to the classic companion prompt.
    static let modelLessonInstructions = """
    live lessons: when the user asks you to teach or explain how something works in depth (a machine, a system, an algorithm, a process) and a 3D animated explanation would help far more than a spoken answer, start a live lesson by putting [LESSON:<topic>] in your reply, for example [LESSON:how a bicycle drivetrain works]. Deskbuddy then builds a floating 3D lesson and narrates it, so say at most one short sentence yourself, such as "let me show you", and do not explain the topic in your reply. Use it only when the user wants to learn how something works, never for quick questions.
    """

    static func parse(_ responseText: String) -> LiveLessonTagParseResult {
        var lessonTopics: [String] = []
        var textWithoutTags = ""
        var remainingText = Substring(responseText)

        while let tagOpeningRange = remainingText.range(of: tagOpening, options: .caseInsensitive) {
            // A tag that never closes is left in the text; `liveSpokenText`
            // hides it while the reply is still streaming.
            guard let tagClosingIndex = remainingText[tagOpeningRange.upperBound...].firstIndex(of: "]") else {
                break
            }
            textWithoutTags += remainingText[..<tagOpeningRange.lowerBound]
            let topic = remainingText[tagOpeningRange.upperBound..<tagClosingIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !topic.isEmpty {
                lessonTopics.append(topic)
            }
            remainingText = remainingText[remainingText.index(after: tagClosingIndex)...]
        }
        textWithoutTags += remainingText

        return LiveLessonTagParseResult(lessonTopics: lessonTopics, spokenText: tidyWhitespace(textWithoutTags))
    }

    /// The reply as it streams in, with complete tags removed and a trailing
    /// partial tag ("[LES", "[LESSON:how a fri") held back.
    static func liveSpokenText(fromStreamingResponse responseText: String) -> String {
        var stableResponseText = responseText
        if let lastOpeningBracketIndex = stableResponseText.lastIndex(of: "[") {
            let trailingText = stableResponseText[lastOpeningBracketIndex...]
            let couldBeLessonTag = !trailingText.contains("]")
                && (tagOpening.lowercased().hasPrefix(trailingText.lowercased())
                    || trailingText.lowercased().hasPrefix(tagOpening.lowercased()))
            if couldBeLessonTag {
                stableResponseText = String(stableResponseText[..<lastOpeningBracketIndex])
            }
        }
        return parse(stableResponseText).spokenText
    }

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
