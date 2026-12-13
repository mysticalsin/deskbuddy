//
//  LessonStreamParser.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Turns the model's streamed text into beats. The
//  model writes one JSON object per line (NDJSON); text arrives in arbitrary
//  pieces, so a partial line waits in a buffer until its newline arrives.
//  Prose, code fences, blank lines and broken JSON are skipped with a logged
//  reason and never fail the lesson. Each complete beat goes through
//  `LessonBeatValidator`.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct LessonStreamParseOutput: Sendable {
    var beats: [LiveLessonBeat] = []
    var skippedReasons: [String] = []
}

nonisolated struct LessonStreamParser {
    /// A lesson longer than this is cut off: the model was asked for a handful.
    static let maximumBeatCount = 30

    private var bufferedText = ""
    private var validator = LessonBeatValidator()
    private(set) var beatCount = 0

    /// Feeds the next piece of the model's text; returns the beats that completed.
    mutating func consume(_ textDelta: String) -> LessonStreamParseOutput {
        bufferedText += textDelta
        var output = LessonStreamParseOutput()
        // A line is complete once its "\n" has arrived; whatever follows waits.
        while let newlineIndex = bufferedText.firstIndex(of: "\n") {
            let completeLine = String(bufferedText[..<newlineIndex])
            bufferedText = String(bufferedText[bufferedText.index(after: newlineIndex)...])
            parse(line: completeLine, into: &output)
        }
        return output
    }

    /// The stream ended: a last line with no newline is still a line.
    mutating func finish() -> LessonStreamParseOutput {
        var output = LessonStreamParseOutput()
        let lastLine = bufferedText
        bufferedText = ""
        parse(line: lastLine, into: &output)
        return output
    }

    private mutating func parse(line rawLine: String, into output: inout LessonStreamParseOutput) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("```") { return }
        guard line.hasPrefix("{") else {
            output.skippedReasons.append("line skipped: not JSON (\"\(line.prefix(40))\")")
            return
        }
        guard let beatObject = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            output.skippedReasons.append("line skipped: not valid JSON (\"\(line.prefix(40))\")")
            return
        }
        guard beatCount < Self.maximumBeatCount else {
            output.skippedReasons.append("beat skipped: more than \(Self.maximumBeatCount) beats")
            return
        }
        let validation = validator.validate(beatObject: beatObject)
        output.skippedReasons.append(contentsOf: validation.skippedReasons)
        if let beat = validation.beat {
            beatCount += 1
            output.beats.append(beat)
        }
    }
}
