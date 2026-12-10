//
//  DrawingProgramExtractor.swift
//  leanring-buddy
//
//  Pulls drawing instructions out of a model reply. Two forms are supported:
//
//  1. Fenced ```draw blocks holding a deskbuddy-draw.js program. These are
//     returned as source text; DrawingProgramRunner turns them into beats.
//  2. Inline tags, converted straight into beats here:
//       [HIGHLIGHT:x,y,w,h:label]   [CIRCLE:x,y,r:label]
//       [ARROW:x1,y1,x2,y2:label]   [POINT:x,y:label]   [POINT:none]
//     Every tag takes an optional trailing :screenN (1-based, as in the
//     screenshot labels) and the label is optional. POINT keeps the upstream
//     grammar used by CompanionManager.parsePointingCoordinates.
//
//  The spoken text is the reply with all programs and tags removed.
//  Pure: no AppKit, no state.
//

import Foundation

nonisolated struct DrawingExtractionResult: Equatable, Sendable {
    /// The reply with every ```draw block and drawing tag removed, ready for TTS.
    let spokenText: String
    /// Source text of each ```draw block, in order. When a program is present,
    /// its say() lines carry the speech for its marks.
    let drawingProgramSources: [String]
    /// Beats built from inline tags. Text between tags forms a beat and each
    /// tag joins the text just before it; tags before any text join the text
    /// after them.
    let tagBeats: [DrawingBeat]

    var hasDrawingContent: Bool {
        !drawingProgramSources.isEmpty || tagBeats.contains { !$0.marks.isEmpty }
    }
}

nonisolated enum DrawingProgramExtractor {

    static func extract(from responseText: String) -> DrawingExtractionResult {
        let (textWithoutPrograms, drawingProgramSources) = removeFencedDrawPrograms(from: responseText)
        let (textSegments, marksAfterEachSegment) = splitTextAtTags(textWithoutPrograms)
        let tagBeats = makeTagBeats(textSegments: textSegments, marksAfterEachSegment: marksAfterEachSegment)
        let spokenText = tidySpokenText(textSegments.joined())
        return DrawingExtractionResult(
            spokenText: spokenText,
            drawingProgramSources: drawingProgramSources,
            tagBeats: tagBeats
        )
    }

    // MARK: - Fenced Programs

    /// Matches ```draw … ``` (the closing fence may be missing if the reply was cut off).
    private static let fencedDrawProgramPattern = #"```[ \t]*draw[ \t]*\r?\n([\s\S]*?)(?:```|\z)"#

    private static func removeFencedDrawPrograms(from text: String) -> (remainingText: String, programSources: [String]) {
        guard let regex = try? NSRegularExpression(pattern: fencedDrawProgramPattern, options: [.caseInsensitive]) else {
            return (text, [])
        }
        let nsText = text as NSString
        var programSources: [String] = []
        var remainingText = ""
        var copiedUpToLocation = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            remainingText += nsText.substring(with: NSRange(location: copiedUpToLocation, length: match.range.location - copiedUpToLocation))
            // Keep a sentence break where the block was so surrounding text does not run together.
            remainingText += "\n"
            let programSource = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !programSource.isEmpty {
                programSources.append(programSource)
            }
            copiedUpToLocation = match.range.location + match.range.length
        }
        remainingText += nsText.substring(from: copiedUpToLocation)
        return (remainingText, programSources)
    }

    // MARK: - Inline Tags

    /// Any drawing tag; the inside is parsed separately so a malformed tag is
    /// still removed from the speech instead of being read aloud.
    private static let drawingTagPattern = #"\[(HIGHLIGHT|CIRCLE|ARROW|POINT)\s*:([^\]\n]*)\]"#

    /// Splits text around tags. Segment i is followed by marksAfterEachSegment[i].
    private static func splitTextAtTags(_ text: String) -> (segments: [String], marksAfterEachSegment: [[DrawingMark]]) {
        guard let regex = try? NSRegularExpression(pattern: drawingTagPattern, options: [.caseInsensitive]) else {
            return ([text], [[]])
        }
        let nsText = text as NSString
        var segments: [String] = []
        var marksAfterEachSegment: [[DrawingMark]] = []
        var copiedUpToLocation = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            segments.append(nsText.substring(with: NSRange(location: copiedUpToLocation, length: match.range.location - copiedUpToLocation)))
            let tagName = nsText.substring(with: match.range(at: 1)).uppercased()
            let tagBody = nsText.substring(with: match.range(at: 2))
            if let mark = parseTag(named: tagName, body: tagBody) {
                marksAfterEachSegment.append([mark])
            } else {
                marksAfterEachSegment.append([])
            }
            copiedUpToLocation = match.range.location + match.range.length
        }
        segments.append(nsText.substring(from: copiedUpToLocation))
        marksAfterEachSegment.append([])
        return (segments, marksAfterEachSegment)
    }

    /// Parses the part after "TAG:", e.g. "100,200,40:save button:screen2".
    static func parseTag(named tagName: String, body tagBody: String) -> DrawingMark? {
        var parts = tagBody.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let numberPart = parts.first else { return nil }
        parts.removeFirst()

        if tagName == "POINT" && numberPart.lowercased() == "none" {
            return nil
        }

        var screenIndex: Int?
        if let lastPart = parts.last, let screenNumber = screenNumber(fromTagPart: lastPart) {
            screenIndex = screenNumber - 1
            parts.removeLast()
        }
        let labelText = parts.joined(separator: ":").trimmingCharacters(in: .whitespaces)
        let label: String? = labelText.isEmpty ? nil : labelText

        let numbers = numberPart.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.compactMap(Double.init)
        let numberCountByTagName = ["HIGHLIGHT": 4, "CIRCLE": 3, "ARROW": 4, "POINT": 2]
        guard let expectedNumberCount = numberCountByTagName[tagName],
              numbers.count == expectedNumberCount,
              numberPart.components(separatedBy: ",").count == expectedNumberCount,
              numbers.allSatisfy({ $0.isFinite }) else {
            return nil
        }

        var mark: DrawingMark
        switch tagName {
        case "HIGHLIGHT":
            guard numbers[2] > 0, numbers[3] > 0 else { return nil }
            let frame = DrawingRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            let placement = DrawingMarkGeometry.labelPlacement(forFrame: frame)
            mark = DrawingMark(
                kind: .highlight,
                strokes: [DrawingMarkGeometry.highlightBandStroke(frame)],
                anchor: DrawingPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2),
                frame: frame,
                label: label,
                labelPosition: label == nil ? nil : placement.position,
                labelAlignment: label == nil ? nil : placement.alignment,
                style: DrawingMarkStyle(tone: "marker", opacity: 0.38, lineWidth: 3.5, bandHeight: frame.height, tiltDegrees: nil),
                screenIndex: nil
            )
        case "CIRCLE":
            let radius = numbers[2]
            guard radius > 0 else { return nil }
            mark = DrawingMark(
                kind: .circle,
                strokes: [DrawingMarkGeometry.circleStroke(centerX: numbers[0], centerY: numbers[1], radius: radius)],
                anchor: DrawingPoint(x: numbers[0], y: numbers[1]),
                frame: DrawingRect(x: numbers[0] - radius, y: numbers[1] - radius, width: radius * 2, height: radius * 2),
                label: label,
                labelPosition: label == nil ? nil : DrawingPoint(x: numbers[0] + radius * 0.75 + 8, y: numbers[1] - radius * 0.75 - 6),
                labelAlignment: label == nil ? nil : .left,
                style: .defaultInk,
                screenIndex: nil
            )
        case "ARROW":
            let deltaX = numbers[2] - numbers[0]
            let deltaY = numbers[3] - numbers[1]
            let alignmentAwayFromDirection: DrawingLabelAlignment
            if abs(deltaX) >= abs(deltaY) {
                alignmentAwayFromDirection = deltaX >= 0 ? .right : .left
            } else {
                alignmentAwayFromDirection = deltaY >= 0 ? .above : .below
            }
            mark = DrawingMark(
                kind: .arrow,
                strokes: DrawingMarkGeometry.arrowStrokes(fromX: numbers[0], fromY: numbers[1], toX: numbers[2], toY: numbers[3]),
                anchor: DrawingPoint(x: numbers[2], y: numbers[3]),
                frame: nil,
                label: label,
                labelPosition: label == nil ? nil : DrawingPoint(x: numbers[0], y: numbers[1]),
                labelAlignment: label == nil ? nil : alignmentAwayFromDirection,
                style: .defaultInk,
                screenIndex: nil
            )
        default: // POINT
            mark = DrawingMark(
                kind: .point,
                strokes: [],
                anchor: DrawingPoint(x: numbers[0], y: numbers[1]),
                frame: nil,
                label: label,
                labelPosition: nil,
                labelAlignment: nil,
                style: .defaultInk,
                screenIndex: nil
            )
        }
        mark.screenIndex = screenIndex
        return mark
    }

    /// "screen2", "screen 2" or "Screen2" -> 2.
    private static func screenNumber(fromTagPart tagPart: String) -> Int? {
        let lowercasedPart = tagPart.lowercased()
        guard lowercasedPart.hasPrefix("screen") else { return nil }
        let digits = lowercasedPart.dropFirst("screen".count).trimmingCharacters(in: .whitespaces)
        guard let screenNumber = Int(digits), screenNumber >= 1 else { return nil }
        return screenNumber
    }

    // MARK: - Beats From Tags

    private static func makeTagBeats(textSegments: [String], marksAfterEachSegment: [[DrawingMark]]) -> [DrawingBeat] {
        var beats: [DrawingBeat] = []
        var marksWaitingForText: [DrawingMark] = []

        for (segmentIndex, segment) in textSegments.enumerated() {
            let segmentText = tidySpokenText(segment)
            let marksAfterSegment = marksAfterEachSegment[segmentIndex]
            if segmentText.isEmpty {
                // Back-to-back tags stay with the text before them. Tags at
                // the very start (no text yet) wait for the text after them.
                if beats.isEmpty {
                    marksWaitingForText += marksAfterSegment
                } else {
                    beats[beats.count - 1].marks += marksAfterSegment
                }
                continue
            }
            beats.append(DrawingBeat(text: segmentText, marks: marksWaitingForText + marksAfterSegment))
            marksWaitingForText = []
        }

        if !marksWaitingForText.isEmpty {
            // Only tags, no text at all: one silent beat.
            beats.append(DrawingBeat(text: "", marks: marksWaitingForText))
        }
        return beats
    }

    // MARK: - Text Tidying

    /// Collapses the gaps left behind by removed tags and blocks.
    static func tidySpokenText(_ text: String) -> String {
        var tidiedText = text
        let replacements: [(pattern: String, template: String)] = [
            (#"[ \t]+"#, " "),
            (#" +([.,!?;:])"#, "$1"),
            (#" *\n *"#, "\n"),
            (#"\n{3,}"#, "\n\n")
        ]
        for replacement in replacements {
            tidiedText = tidiedText.replacingOccurrences(of: replacement.pattern, with: replacement.template, options: .regularExpression)
        }
        return tidiedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
