//
//  TakeoverTagParser.swift
//  leanring-buddy
//
//  Pure. The voice companion offers a takeover by ending its spoken offer
//  with `[TAKEOVER:<task>]` (see TakeoverSession.modelTakeoverInstructions).
//  The integrator runs the reply through this parser: the tag is removed from
//  the text that gets spoken, and the task (if any) goes to
//  `TakeoverSession.offer(task:)`, which shows the consent card.
//

import Foundation

nonisolated struct TakeoverTagParseResult: Equatable, Sendable {
    /// The first well-formed tag's task, trimmed; nil when the reply has none.
    var offeredTask: String?
    /// The reply with every takeover tag removed, ready to speak.
    var textWithoutTakeoverTags: String
}

nonisolated enum TakeoverTagParser {
    /// Longest task accepted; anything longer is cut so the card stays small.
    static let maximumTaskCharacterCount = 160

    private static let takeoverTagRegularExpression: NSRegularExpression = {
        // Case-insensitive tag name, optional spaces around the colon, task
        // is everything up to the closing bracket (no nested brackets).
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\[\s*TAKEOVER\s*:\s*([^\]\[]*?)\s*\]"#, options: [.caseInsensitive])
    }()

    static func parse(_ replyText: String) -> TakeoverTagParseResult {
        let fullRange = NSRange(replyText.startIndex..., in: replyText)
        let tagMatches = takeoverTagRegularExpression.matches(in: replyText, range: fullRange)

        var offeredTask: String?
        for tagMatch in tagMatches {
            guard let taskRange = Range(tagMatch.range(at: 1), in: replyText) else { continue }
            let taskText = String(replyText[taskRange])
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !taskText.isEmpty {
                offeredTask = String(taskText.prefix(maximumTaskCharacterCount))
                break
            }
        }

        let textWithoutTags = takeoverTagRegularExpression
            .stringByReplacingMatches(in: replyText, range: fullRange, withTemplate: "")
        // Removing a tag can leave doubled spaces or a space before punctuation.
        let tidiedText = textWithoutTags
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +([.,!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return TakeoverTagParseResult(offeredTask: offeredTask, textWithoutTakeoverTags: tidiedText)
    }
}
