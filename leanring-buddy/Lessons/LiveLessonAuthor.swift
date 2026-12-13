//
//  LiveLessonAuthor.swift
//  leanring-buddy
//
//  Pure apart from the injected provider. Asks a model to author a live
//  lesson (L2) and streams the result back as beats.
//
//  Request (built by `requestBody(forTopic:)`, sent by a `LiveLessonModelProvider`):
//    POST <worker>/agent/anthropic/v1/messages
//    {"model": "<liveLessonModel, default claude-haiku-4-5>", "max_tokens": 4096,
//     "stream": true, "system": "<LiveLessonAuthor.systemPrompt>",
//     "messages": [{"role": "user", "content": "Topic: <topic>"}]}
//
//  Response: the Anthropic Messages SSE stream (`event: content_block_delta`,
//  `data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"..."}}`,
//  ..., `message_stop`). The text deltas, joined, are NDJSON beats. The author
//  decodes the SSE, parses beats as their lines complete (`LessonStreamParser`)
//  and yields each at once, so beat 1 can be spoken while later beats stream.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

/// Sends the request and returns the raw response text in chunks (SSE).
nonisolated protocol LiveLessonModelProvider: Sendable {
    func streamResponseChunks(requestBody: Data) -> AsyncThrowingStream<String, Error>
}

nonisolated enum LiveLessonAuthorEvent: Sendable {
    case beat(LiveLessonBeat)
    /// An op, line or beat that was skipped, with why. For the log; never fatal.
    case skippedOp(String)
    case finished
}

nonisolated struct LiveLessonAuthorError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct LiveLessonAuthor: Sendable {
    /// UserDefaults key for the model id.
    static let modelDefaultsKey = "liveLessonModel"
    static let defaultModel = "claude-haiku-4-5"
    static let maximumOutputTokens = 4096

    let provider: any LiveLessonModelProvider
    let model: String

    func requestBody(forTopic topic: String) -> Data {
        let requestFields: [String: Any] = [
            "model": model,
            "max_tokens": Self.maximumOutputTokens,
            "stream": true,
            "system": Self.systemPrompt,
            "messages": [["role": "user", "content": Self.userPrompt(forTopic: topic)]],
        ]
        return (try? JSONSerialization.data(withJSONObject: requestFields, options: [.sortedKeys])) ?? Data()
    }

    /// The topic plus a short checklist: the model follows the last thing it reads most closely.
    static func userPrompt(forTopic topic: String) -> String {
        """
        Topic: \(topic.trimmingCharacters(in: .whitespacesAndNewlines))

        Checklist: NDJSON only, one beat per line. 5 to 7 beats. 12 to 25 parts in total, built up over the beats, none hidden inside another. Every label's words are spoken in that same beat's "say". A camera op in most beats.
        """
    }

    func author(topic: String) -> AsyncThrowingStream<LiveLessonAuthorEvent, Error> {
        let requestBody = requestBody(forTopic: topic)
        let provider = provider
        return AsyncThrowingStream { continuation in
            let authoringTask = Task {
                var sseDecoder = LiveLessonSSEDecoder()
                var streamParser = LessonStreamParser()

                func emit(_ output: LessonStreamParseOutput) {
                    for skippedReason in output.skippedReasons { continuation.yield(.skippedOp(skippedReason)) }
                    for beat in output.beats { continuation.yield(.beat(beat)) }
                }
                /// Feeds decoded SSE events to the parser. Returns an error to stop on.
                func handle(_ sseEvents: [LiveLessonSSEEvent]) -> Error? {
                    for sseEvent in sseEvents {
                        switch sseEvent {
                        case .textDelta(let text): emit(streamParser.consume(text))
                        case .messageStop: break
                        case .streamError(let description): return LiveLessonAuthorError(message: description)
                        }
                    }
                    return nil
                }

                do {
                    for try await responseChunk in provider.streamResponseChunks(requestBody: requestBody) {
                        if let streamFailure = handle(sseDecoder.consume(responseChunk)) {
                            continuation.finish(throwing: streamFailure)
                            return
                        }
                    }
                    if let streamFailure = handle(sseDecoder.finish()) {
                        continuation.finish(throwing: streamFailure)
                        return
                    }
                    emit(streamParser.finish())
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in authoringTask.cancel() }
        }
    }

    // MARK: - Author prompt

    /// The lesson-author system prompt. Kept in the repo (and tuned against a
    /// real model) so the schema the validator enforces is the schema the model is taught.
    static let systemPrompt = """
    You author short, spoken 3D lessons that a desktop companion narrates while a floating hologram is built next to it. The user gives you a topic. You reply with the lesson as NDJSON: one JSON object per line, nothing else. No markdown, no code fences, no commentary before or after, no blank lines inside a beat. Each line is one "beat":

    {"say": "<what is spoken>", "ops": [ <ops that run while that sentence is spoken> ]}

    Write 5 to 7 beats. Each "say" is one or two plain, friendly sentences (at most 35 words), spoken aloud, so no symbols, no lists, no markdown. Beat 1 introduces the main idea and builds the first parts. Every later beat explains one step of how it works, and adds or changes the hologram to show it. The last beat sums up. Name each labelled part in the sentence ("the chainring pulls the chain") because its label appears at the moment the voice says it.

    The hologram is a 3D scene made only from these ops. Parts persist from beat to beat (there is no way to remove one), so build the object up piece by piece. Use only ops from this list:

    {"op":"part","id":"chainring","shape":"cylinder","size":[0.75,0.1],"position":[-1.2,0,0],"rotation":[1.5708,0,0],"color":"#ffd166","parent":"frame"}
      Adds a 3D part. "id": 1 to 40 letters, digits, _ or -, unique. "shape" is one of box, cylinder, sphere, cone, torus, tube. "size" depends on the shape: box [width, height, depth]; cylinder [radius, height]; cone [radius, height]; tube [radius, length] (a hollow pipe); sphere [radius]; torus [ring radius, tube radius]. All sizes are positive. "position" [x, y, z] and "rotation" [x, y, z] in RADIANS are optional (default 0,0,0). "color" is "#rrggbb" and optional. "parent" is the id of an earlier part and optional: the part then moves with it, and position is relative to it. A cylinder, cone or tube stands along the y axis, and a torus is a ring in the x-y plane: rotate [1.5708,0,0] to lay a cylinder along z, or [0,0,1.5708] to lay it along x.
    {"op":"label","partId":"chainring","text":"Chainring"}
      Names a part with a short label (1 to 3 words). At most 2 labels per beat, and only for parts the sentence names. The label follows the part when the view moves.
    {"op":"flow","from":"chain_top","to":"rear_cog"}
      An animated arrow from one part to another, to show motion, force, heat or data moving. Both parts must exist.
    {"op":"highlight","partId":"derailleur"}
      Makes a part pulse once, to draw the eye to what the sentence is about.
    {"op":"camera","position":[3,2,8],"target":[0,0.5,0]}
      Moves the view to look at "target" from "position". Use it in most beats so the hologram turns and zooms as you explain.
    {"op":"photo","query":"bicycle chain close up"}
      Shows a real photo beside the hologram while this beat is spoken. Use it at most twice in the lesson, only where a real picture teaches something the model cannot. The query is a short web image search.

    Scene rules. Y is up. The scene is centred on the origin and about 8 units wide: keep every part within about 4 units of the origin, and make the main object about 4 to 6 units across. Use 12 to 30 parts in total (never more than 40) and 2 to 6 new parts per beat; a single box for a whole machine is not a lesson. Build recognisable shapes out of several simple parts (a wheel is a torus plus a hub plus spokes of thin boxes; a pipe is a tube; a coil is a row of small tori). Use clear, distinct colours (not black, not very dark) so the parts show on any desktop. Never use ids you have not created in an earlier op or earlier in the same beat. All numbers must be plain finite JSON numbers.

    Everything is solid and opaque, so you cannot see inside a solid part. Never place a part inside another part where it would be hidden. Show an enclosure (a cabinet, case, housing, tank) as a few thin box panels (about 0.08 thick) and leave the front or one side open, or leave the enclosure out and show only the working parts, spread out so each one is visible from the camera. Place parts so they do not overlap each other, and put the camera where the parts you are explaining face it.

    Example of two beats for the topic "how a bicycle chain drives the wheel":
    {"say":"A bicycle chain carries the force from your legs to the back wheel. Let's start with the big front gear, the chainring.","ops":[{"op":"part","id":"chainring","shape":"cylinder","size":[0.75,0.1],"position":[-1.2,0,0],"rotation":[1.5708,0,0],"color":"#ffd166"},{"op":"label","partId":"chainring","text":"Chainring"},{"op":"camera","position":[0,0.5,8],"target":[0,0,0]}]}
    {"say":"The chain wraps around the chainring and pulls a small gear, the rear cog, at the back wheel.","ops":[{"op":"part","id":"rear_cog","shape":"cylinder","size":[0.3,0.1],"position":[1.6,0,0],"rotation":[1.5708,0,0],"color":"#ff9f68"},{"op":"label","partId":"rear_cog","text":"Rear cog"},{"op":"flow","from":"chainring","to":"rear_cog"},{"op":"camera","position":[3,1.5,7],"target":[0.2,0,0]}]}
    """
}
