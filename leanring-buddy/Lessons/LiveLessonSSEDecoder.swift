//
//  LiveLessonSSEDecoder.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Decodes the Anthropic Messages stream the worker
//  passes through (standard server-sent events: `event: <type>` and
//  `data: <event JSON>` separated by a blank line) into the pieces a live
//  lesson needs: text deltas, the end of the message, or an error. Text
//  arrives in arbitrary chunks, so a partial line waits in a buffer.
//  Pings, comments, non-text deltas and undecodable data are ignored.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated enum LiveLessonSSEEvent: Equatable, Sendable {
    case textDelta(String)
    case messageStop
    /// "<error type>: <message>" from an `error` event.
    case streamError(String)
}

nonisolated struct LiveLessonSSEDecoder {
    private var bufferedText = ""
    private var pendingDataLines: [String] = []

    mutating func consume(_ chunk: String) -> [LiveLessonSSEEvent] {
        bufferedText += chunk
        var events: [LiveLessonSSEEvent] = []
        while let newlineIndex = bufferedText.firstIndex(of: "\n") {
            var line = String(bufferedText[..<newlineIndex])
            bufferedText = String(bufferedText[bufferedText.index(after: newlineIndex)...])
            if line.hasSuffix("\r") { line.removeLast() }
            process(line: line, into: &events)
        }
        return events
    }

    /// The stream ended: decodes a final event that had no blank line after it.
    mutating func finish() -> [LiveLessonSSEEvent] {
        var events: [LiveLessonSSEEvent] = []
        if !bufferedText.isEmpty {
            var lastLine = bufferedText
            bufferedText = ""
            if lastLine.hasSuffix("\r") { lastLine.removeLast() }
            process(line: lastLine, into: &events)
        }
        dispatchPendingEvent(into: &events)
        return events
    }

    private mutating func process(line: String, into events: inout [LiveLessonSSEEvent]) {
        if line.isEmpty {
            dispatchPendingEvent(into: &events)
        } else if line.hasPrefix("data:") {
            var dataValue = line.dropFirst("data:".count)
            if dataValue.hasPrefix(" ") { dataValue = dataValue.dropFirst() }
            pendingDataLines.append(String(dataValue))
        }
        // `event:` lines and ": comment" lines carry nothing we need: the data's own "type" says it all.
    }

    private mutating func dispatchPendingEvent(into events: inout [LiveLessonSSEEvent]) {
        guard !pendingDataLines.isEmpty else { return }
        let dataText = pendingDataLines.joined(separator: "\n")
        pendingDataLines = []
        guard let eventFields = (try? JSONSerialization.jsonObject(with: Data(dataText.utf8))) as? [String: Any],
              let eventType = eventFields["type"] as? String else { return }

        switch eventType {
        case "content_block_delta":
            if let delta = eventFields["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                events.append(.textDelta(text))
            }
        case "message_stop":
            events.append(.messageStop)
        case "error":
            let errorFields = eventFields["error"] as? [String: Any]
            let errorType = (errorFields?["type"] as? String) ?? "error"
            let errorMessage = (errorFields?["message"] as? String) ?? "The model stream failed."
            events.append(.streamError("\(errorType): \(errorMessage)"))
        default:
            break
        }
    }
}
