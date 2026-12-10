//
//  DrawingProgramExtractor+Streaming.swift
//  leanring-buddy
//
//  The speakable part of a reply while it is still streaming, for live
//  display in the notch. Drawing programs and tags are removed, and a tag or
//  code fence that has only partly arrived is held back so raw markup never
//  flashes on screen.
//

import Foundation

extension DrawingProgramExtractor {
    nonisolated static func liveSpokenText(fromStreamingResponse responseText: String) -> String {
        var stableResponseText = responseText

        // "[CIRC" with no closing bracket yet: hide it until the tag completes.
        if let lastOpeningBracketIndex = stableResponseText.lastIndex(of: "["),
           !stableResponseText[lastOpeningBracketIndex...].contains("]") {
            stableResponseText = String(stableResponseText[..<lastOpeningBracketIndex])
        }

        // A run of backticks with no newline after it is either a fence that is
        // still arriving ("``" or "```dr") or the closing fence of a program.
        // Cutting at the start of the run is right for both: an unterminated
        // ```draw block is removed by `extract` up to the end of the text.
        if let lastBacktickIndex = stableResponseText.lastIndex(of: "`"),
           !stableResponseText[lastBacktickIndex...].contains("\n") {
            let backtickRunStartIndex = stableResponseText[..<lastBacktickIndex]
                .lastIndex(where: { $0 != "`" })
                .map { stableResponseText.index(after: $0) } ?? stableResponseText.startIndex
            stableResponseText = String(stableResponseText[..<backtickRunStartIndex])
        }

        return extract(from: stableResponseText).spokenText
    }
}
