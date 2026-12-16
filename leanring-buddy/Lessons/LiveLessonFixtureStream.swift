//
//  LiveLessonFixtureStream.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Dresses a hand-written lesson program as the
//  Anthropic SSE stream a real model would send, cut into small pieces, so a
//  bundled sample lesson (and the tests) go through exactly the same path as a
//  live one: SSE decoder, author, narrator, page scanner and sandbox.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated enum LiveLessonFixtureStream {
    /// `message_start`, one `content_block_delta` per `characterCountPerChunk`
    /// characters of `programText`, then `content_block_stop`, `message_delta`
    /// and `message_stop`. Each element is one complete SSE event.
    static func sseChunks(fromProgramText programText: String, characterCountPerChunk: Int) -> [String] {
        func sseEvent(_ eventType: String, _ payload: [String: Any]) -> String {
            let payloadData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
            return "event: \(eventType)\ndata: \(String(decoding: payloadData, as: UTF8.self))\n\n"
        }

        var chunks = [
            sseEvent("message_start", ["type": "message_start", "message": ["id": "fixture", "role": "assistant", "content": []]]),
            sseEvent("content_block_start", ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
        ]
        let characters = Array(programText)
        let pieceLength = max(1, characterCountPerChunk)
        var pieceStart = 0
        while pieceStart < characters.count {
            let pieceEnd = min(pieceStart + pieceLength, characters.count)
            let piece = String(characters[pieceStart..<pieceEnd])
            chunks.append(sseEvent("content_block_delta", ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": piece]]))
            pieceStart = pieceEnd
        }
        chunks.append(sseEvent("content_block_stop", ["type": "content_block_stop", "index": 0]))
        chunks.append(sseEvent("message_delta", ["type": "message_delta", "delta": ["stop_reason": "end_turn"]]))
        chunks.append(sseEvent("message_stop", ["type": "message_stop"]))
        return chunks
    }
}
