// Standalone logic tests for Live Lessons L2 (any topic, built live): the op
// validator, the NDJSON stream parser, the [LESSON:] tag, the Anthropic SSE
// decoder, the author (with a fake model provider) and the bundled bicycle
// fixture. No network, no API key. Compiled with sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

func waitOnMainRunLoop(timeoutSeconds: TimeInterval = 5, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

func validate(_ json: String, validator: inout LessonBeatValidator) -> LessonBeatValidationResult {
    validator.validate(beatObject: object(json))
}

// MARK: - Validator

print("== validator")
do {
    var validator = LessonBeatValidator()
    let result = validate("""
    {"say":"A bicycle chain links two gears.","ops":[
      {"op":"part","id":"frame","shape":"box","size":[4,0.2,0.2],"position":[0,1,0],"color":"#88ccff"},
      {"op":"part","id":"gear","shape":"cylinder","size":[1,0.2],"position":[-1,0,0],"rotation":[1.5708,0,0],"color":"#fff","parent":"frame"},
      {"op":"label","partId":"gear","text":"Chainring"},
      {"op":"flow","from":"frame","to":"gear"},
      {"op":"highlight","partId":"gear"},
      {"op":"camera","position":[0,2,6],"target":[0,1,0]},
      {"op":"photo","query":"bicycle chain"}
    ]}
    """, validator: &validator)
    check(result.skippedReasons.isEmpty, "a fully valid beat has no skipped ops")
    check(result.beat?.say == "A bicycle chain links two gears.", "the say text is kept")
    check(result.beat?.ops.count == 7, "all seven op kinds are accepted")
    if case .part(let frame)? = result.beat?.ops.first {
        check(frame.id == "frame" && frame.shape == .box && frame.size == [4, 0.2, 0.2] && frame.position == [0, 1, 0] && frame.rotation == [0, 0, 0], "part defaults rotation to zero")
        check(frame.color == "#88ccff" && frame.parentID == nil, "part keeps its colour and has no parent")
    } else { check(false, "first op is a part") }
}
do {
    var validator = LessonBeatValidator()
    let result = validate("""
    {"say":"x","ops":[
      {"op":"part","id":"a","shape":"pyramid","size":[1],"color":"#fff"},
      {"op":"part","id":"b","shape":"sphere"},
      {"op":"part","id":"c","shape":"box","size":[1,1],"color":"#fff"},
      {"op":"part","id":"d","shape":"box","size":[1,1,"x"],"color":"#fff"},
      {"op":"part","id":"e","shape":"box","size":[1,1,1],"position":[0,1e9,0]},
      {"op":"part","id":"f","shape":"box","size":[1,1,1],"color":"red"},
      {"op":"part","id":"bad id!","shape":"sphere","size":[1]},
      {"op":"part","id":"g","shape":"sphere","size":[-1]},
      {"op":"part","id":"h","shape":"sphere","size":[1],"parent":"nope"},
      {"op":"label","partId":"ghost","text":"Nothing"},
      {"op":"flow","from":"a","to":"b"},
      {"op":"explode"},
      {"nothing":true},
      {"op":"photo","query":"   "},
      {"op":"camera","position":[0,0],"target":[0,0,0]},
      {"op":"part","id":"ok","shape":"torus","size":[1,0.2],"color":"#abc"}
    ]}
    """, validator: &validator)
    check(result.beat?.ops.count == 1, "only the one valid op survives a beat full of bad ones")
    check(result.skippedReasons.count == 15, "every invalid op is skipped with a reason (\(result.skippedReasons.count))")
    let reasons = result.skippedReasons.joined(separator: "\n")
    check(reasons.contains("unknown shape"), "reason names an unknown shape")
    check(reasons.contains("size"), "reason names a wrong size")
    check(reasons.contains("not finite") || reasons.contains("finite"), "reason names a non-finite number")
    check(reasons.contains("colour") || reasons.contains("color"), "reason names a bad colour")
    check(reasons.contains("unknown part"), "reason names an unknown part reference")
    check(reasons.contains("unknown op"), "reason names an unknown op")
    check(reasons.contains("id"), "reason names a bad id")
}
do {
    var validator = LessonBeatValidator()
    let first = validate(#"{"say":"s","ops":[{"op":"part","id":"a","shape":"sphere","size":[1]}]}"#, validator: &validator)
    check(first.beat?.ops.count == 1, "part defaults its colour")
    let duplicate = validate(#"{"say":"s","ops":[{"op":"part","id":"a","shape":"sphere","size":[1]}]}"#, validator: &validator)
    check(duplicate.beat?.ops.isEmpty == true && duplicate.skippedReasons.first?.contains("duplicate") == true, "a duplicate part id is skipped")
    let laterRef = validate(#"{"say":"s","ops":[{"op":"label","partId":"a","text":"Ball"},{"op":"part","id":"b","shape":"cone","size":[1,2],"parent":"a"}]}"#, validator: &validator)
    check(laterRef.beat?.ops.count == 2, "later beats may refer to parts from earlier beats")
}
do {
    var validator = LessonBeatValidator()
    var acceptedPartCount = 0
    var skippedForLimit = 0
    for partNumber in 0..<64 {
        let result = validate(#"{"say":"s","ops":[{"op":"part","id":"p\#(partNumber)","shape":"box","size":[1,1,1]}]}"#, validator: &validator)
        acceptedPartCount += result.beat?.ops.count ?? 0
        if result.skippedReasons.contains(where: { $0.contains("part limit") }) { skippedForLimit += 1 }
    }
    check(acceptedPartCount == 60 && skippedForLimit == 4, "at most 60 parts per lesson (\(acceptedPartCount) accepted)")
}
do {
    var validator = LessonBeatValidator()
    let longSay = String(repeating: "word ", count: 400)
    let longLabel = String(repeating: "L", count: 120)
    let longQuery = String(repeating: "q", count: 300)
    let result = validate("""
    {"say":"\(longSay)","ops":[{"op":"part","id":"a","shape":"sphere","size":[1]},{"op":"label","partId":"a","text":"\(longLabel)"},{"op":"photo","query":"\(longQuery)"}]}
    """, validator: &validator)
    check((result.beat?.say.count ?? 0) <= LessonBeatValidator.maximumSayLength, "say is capped")
    if case .label(_, let text)? = result.beat?.ops[1] { check(text.count <= LessonBeatValidator.maximumLabelLength, "label text is capped") } else { check(false, "label op present") }
    if case .photo(let query)? = result.beat?.ops[2] { check(query.count <= LessonBeatValidator.maximumPhotoQueryLength, "photo query is capped") } else { check(false, "photo op present") }
}
do {
    var validator = LessonBeatValidator()
    check(validate(#"{"say":"  ","ops":[]}"#, validator: &validator).beat == nil, "a beat with no say text is dropped")
    check(validate(#"{"ops":[]}"#, validator: &validator).skippedReasons.first?.contains("say") == true, "its reason names the missing say")
    check(validate(#"{"say":"Just talking."}"#, validator: &validator).beat?.ops.isEmpty == true, "a beat without ops is fine")
    check(validate(#"{"say":"s","ops":"nope"}"#, validator: &validator).beat?.ops.isEmpty == true, "ops that is not an array is treated as empty")
    let tooMany = (0..<80).map { _ in #"{"op":"highlight","partId":"zz"}"# }.joined(separator: ",")
    check(validate(#"{"say":"s","ops":[\#(tooMany)]}"#, validator: &validator).skippedReasons.count <= LessonBeatValidator.maximumOpsPerBeat + 1, "ops per beat are capped")
}
do {
    var validator = LessonBeatValidator()
    let result = validate(##"{"say":"s","ops":[{"op":"part","id":"a","shape":"tube","size":[1,3],"color":"#112233"},{"op":"label","partId":"a","text":"Chain"},{"op":"camera","position":[1,2,3],"target":[0,0,0]}]}"##, validator: &validator)
    let json = result.beat?.pageJSONObject ?? [:]
    let ops = json["ops"] as? [[String: Any]] ?? []
    check(json["say"] as? String == "s" && ops.count == 3, "page JSON carries say and ops")
    check(ops[0]["op"] as? String == "part" && ops[0]["shape"] as? String == "tube" && (ops[0]["size"] as? [Double]) == [1, 3], "part page JSON uses op, shape and size")
    check(ops[1]["op"] as? String == "label" && ops[1]["partId"] as? String == "a" && ops[1]["text"] as? String == "Chain", "label page JSON")
    check(ops[2]["op"] as? String == "camera" && (ops[2]["target"] as? [Double]) == [0, 0, 0], "camera page JSON")
    check(result.beat?.callouts == [LessonCallout(target: "a", label: "Chain")], "a beat's label ops become callouts for label timing")
    check(result.beat?.photoQuery == nil, "no photo op, no photo query")
}

// MARK: - Stream parser

print("== stream parser")
do {
    var parser = LessonStreamParser()
    let line1 = #"{"say":"One.","ops":[{"op":"part","id":"a","shape":"sphere","size":[1]}]}"#
    let line2 = #"{"say":"Two.","ops":[]}"#
    var output = parser.consume(String(line1.prefix(20)))
    check(output.beats.isEmpty, "a partial line yields no beat")
    output = parser.consume(String(line1.dropFirst(20)))
    check(output.beats.isEmpty, "a line without its newline is not complete yet")
    output = parser.consume("\n" + String(line2.prefix(5)))
    check(output.beats.map(\.say) == ["One."], "the beat is emitted when its newline arrives")
    output = parser.consume(String(line2.dropFirst(5)) + "\n")
    check(output.beats.map(\.say) == ["Two."], "the next beat follows")
}
do {
    var parser = LessonStreamParser()
    let output = parser.consume(#"{"say":"A","ops":[]}"# + "\n" + #"{"say":"B","ops":[]}"# + "\r\n\n" + #"{"say":"C","ops":[]}"#)
    check(output.beats.map(\.say) == ["A", "B"], "several beats in one chunk, CRLF and blank lines tolerated")
    check(parser.finish().beats.map(\.say) == ["C"], "finish() parses a last line that has no newline")
}
do {
    var parser = LessonStreamParser()
    let output = parser.consume("""
    Here is the lesson:
    ```json
    {"say":"A","ops":[]}
    {this is not json}
    ```
    {"say":"B","ops":[]}

    """)
    check(output.beats.map(\.say) == ["A", "B"], "prose, code fences and broken JSON lines are skipped, good beats kept")
    check(output.skippedReasons.count == 2, "each skipped line is logged (\(output.skippedReasons.count))")
    check(output.skippedReasons.contains(where: { $0.contains("not valid JSON") }), "a reason says it was not valid JSON")
    check(output.skippedReasons.contains(where: { $0.contains("not a JSON object") || $0.contains("not JSON") }), "a reason says the prose line was not JSON")
}
do {
    var parser = LessonStreamParser()
    let output = parser.consume(#"{"say":"A","ops":[{"op":"part","id":"a","shape":"cube","size":[1]}]}"# + "\n")
    check(output.beats.count == 1 && output.beats[0].ops.isEmpty, "a bad op does not fail the beat")
    check(output.skippedReasons.count == 1 && output.skippedReasons[0].contains("unknown shape"), "the bad op's reason is reported")
    check(parser.beatCount == 1, "the parser counts emitted beats")
    var capped = LessonStreamParser()
    var emitted = 0
    for beatNumber in 0..<40 { emitted += capped.consume(#"{"say":"b\#(beatNumber)","ops":[]}"# + "\n").beats.count }
    check(emitted == LessonStreamParser.maximumBeatCount, "a lesson is capped at \(LessonStreamParser.maximumBeatCount) beats")
}

// MARK: - [LESSON:] tag

print("== lesson tag")
do {
    let result = LiveLessonTagParser.parse("Sure, let me show you. [LESSON:how a bicycle drivetrain works] Watch the panel.")
    check(result.lessonTopics == ["how a bicycle drivetrain works"], "extracts the topic")
    check(result.spokenText == "Sure, let me show you. Watch the panel.", "removes the tag and tidies spacing")
    check(LiveLessonTagParser.parse("[lesson: a fridge ] ok").lessonTopics == ["a fridge"], "case-insensitive and trimmed")
    check(LiveLessonTagParser.parse("Hi [LESSON:] there").lessonTopics.isEmpty, "an empty topic is dropped")
    check(LiveLessonTagParser.parse("Hi [LESSON:never closes").spokenText == "Hi [LESSON:never closes", "an unclosed tag is left alone")
    check(LiveLessonTagParser.parse("[LESSON:a][LESSON:b]").lessonTopics == ["a", "b"], "several tags in reply order")
    check(LiveLessonTagParser.liveSpokenText(fromStreamingResponse: "Let me show you [LESS") == "Let me show you", "a half-arrived opening is hidden while streaming")
    check(LiveLessonTagParser.liveSpokenText(fromStreamingResponse: "Let me show you [LESSON:how a fri") == "Let me show you", "a half-arrived tag body is hidden while streaming")
    check(LiveLessonTagParser.liveSpokenText(fromStreamingResponse: "Point [POINT:1,2] and go") == "Point [POINT:1,2] and go", "other tags are untouched")
    check(LiveLessonTagParser.modelLessonInstructions.contains("[LESSON:"), "the companion prompt teaches the tag")
}

// MARK: - SSE decoder

print("== sse decoder")
func sseEvent(_ type: String, _ dataJSON: String) -> String { "event: \(type)\ndata: \(dataJSON)\n\n" }
func sseTextDelta(_ text: String) -> String {
    let payload = ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]] as [String: Any]
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return "event: content_block_delta\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
}
do {
    var decoder = LiveLessonSSEDecoder()
    let start = sseEvent("message_start", #"{"type":"message_start","message":{"id":"m"}}"#)
    let blockStart = sseEvent("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
    let delta1 = sseTextDelta(#"{"say":"#)
    let delta2 = sseTextDelta("\"Hi \\\"there\\\"\n\"}")
    let stop = sseEvent("message_stop", #"{"type":"message_stop"}"#)
    let whole = start + blockStart + delta1 + delta2 + stop
    var events: [LiveLessonSSEEvent] = []
    var cursor = whole.startIndex
    while cursor < whole.endIndex {
        let end = whole.index(cursor, offsetBy: 7, limitedBy: whole.endIndex) ?? whole.endIndex
        events += decoder.consume(String(whole[cursor..<end]))
        cursor = end
    }
    check(events == [.textDelta(#"{"say":"#), .textDelta("\"Hi \\\"there\\\"\n\"}"), .messageStop], "text deltas and stop, even when the stream is cut into 7-character pieces")
}
do {
    var decoder = LiveLessonSSEDecoder()
    let events = decoder.consume(sseEvent("ping", #"{"type":"ping"}"#) + ": comment\r\n\r\n" + "event: content_block_delta\r\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{}\"}}\r\n\r\n" + "data: not json\n\n")
    check(events.isEmpty, "pings, comments, non-text deltas and garbage are ignored")
    let errorEvents = decoder.consume(sseEvent("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
    check(errorEvents == [.streamError("overloaded_error: Overloaded")], "an error event is surfaced with its type and message")
    var lastLine = LiveLessonSSEDecoder()
    let trailing = lastLine.consume(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"x"}}"#)
    check(trailing.isEmpty && lastLine.finish() == [.textDelta("x")], "finish() decodes a final event with no blank line after it")
}

// MARK: - Author with a fake provider

print("== author")
final class FakeLessonModelProvider: LiveLessonModelProvider, @unchecked Sendable {
    var chunks: [String]
    var delayNanoseconds: UInt64 = 0
    var failureAfterChunks: Int?
    private(set) var receivedRequestBodies: [Data] = []
    init(chunks: [String]) { self.chunks = chunks }
    func streamResponseChunks(requestBody: Data) -> AsyncThrowingStream<String, Error> {
        receivedRequestBodies.append(requestBody)
        let chunksToSend = chunks
        let delay = delayNanoseconds
        let failureAfterChunks = failureAfterChunks
        return AsyncThrowingStream { continuation in
            Task {
                for (chunkIndex, chunk) in chunksToSend.enumerated() {
                    if let failureAfterChunks, chunkIndex == failureAfterChunks {
                        continuation.finish(throwing: NSError(domain: "fake", code: 7, userInfo: [NSLocalizedDescriptionKey: "connection lost"]))
                        return
                    }
                    if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
        }
    }
}
final class AuthorEventCollector: @unchecked Sendable {
    var events: [LiveLessonAuthorEvent] = []
    var failure: Error?
    var isDone = false
    var beats: [LiveLessonBeat] { events.compactMap { if case .beat(let beat) = $0 { return beat } else { return nil } } }
    var skipped: [String] { events.compactMap { if case .skippedOp(let reason) = $0 { return reason } else { return nil } } }
}
func runAuthor(_ author: LiveLessonAuthor, topic: String) -> AuthorEventCollector {
    let collector = AuthorEventCollector()
    Task {
        do { for try await event in author.author(topic: topic) { collector.events.append(event) } } catch { collector.failure = error }
        collector.isDone = true
    }
    waitOnMainRunLoop { collector.isDone }
    return collector
}
do {
    let requestBodyObject: [String: Any] = {
        let author = LiveLessonAuthor(provider: FakeLessonModelProvider(chunks: []), model: "claude-haiku-4-5")
        return (try? JSONSerialization.jsonObject(with: author.requestBody(forTopic: "how a fridge works"))) as? [String: Any] ?? [:]
    }()
    check(requestBodyObject["model"] as? String == "claude-haiku-4-5", "request carries the model")
    check(requestBodyObject["stream"] as? Bool == true, "request asks for a stream")
    check((requestBodyObject["max_tokens"] as? Int ?? 0) >= 1024, "request sets max_tokens")
    check((requestBodyObject["system"] as? String)?.contains("\"op\"") == true, "system prompt describes the op set")
    let messages = requestBodyObject["messages"] as? [[String: Any]] ?? []
    check(messages.count == 1 && messages[0]["role"] as? String == "user" && (messages[0]["content"] as? String)?.contains("how a fridge works") == true, "one user message with the topic")
    for operationName in ["part", "label", "flow", "highlight", "camera", "photo"] {
        check(LiveLessonAuthor.systemPrompt.contains("\"\(operationName)\""), "system prompt documents the \(operationName) op")
    }
    check(LiveLessonAuthor.systemPrompt.contains("NDJSON") || LiveLessonAuthor.systemPrompt.contains("one JSON object per line"), "system prompt demands one JSON object per line")
    check(LiveLessonAuthor.defaultModel == "claude-haiku-4-5", "default model is claude-haiku-4-5")
}
do {
    let beat1 = #"{"say":"Beat one.","ops":[{"op":"part","id":"a","shape":"sphere","size":[1]}]}"#
    let beat2 = #"{"say":"Beat two.","ops":[{"op":"label","partId":"a","text":"Ball"},{"op":"part","id":"z","shape":"nope","size":[1]}]}"#
    let provider = FakeLessonModelProvider(chunks: [
        sseTextDelta(String(beat1.prefix(30))), sseTextDelta(String(beat1.dropFirst(30)) + "\n" + String(beat2.prefix(10))),
        sseTextDelta(String(beat2.dropFirst(10)) + "\n"),
        "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
    ])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "claude-haiku-4-5"), topic: "t")
    check(collector.failure == nil && collector.isDone, "the author finishes without error")
    check(collector.beats.map(\.say) == ["Beat one.", "Beat two."], "beats come out in order")
    check(collector.skipped.count == 1 && collector.skipped[0].contains("unknown shape"), "the bad op is reported, not fatal")
    if case .finished? = collector.events.last { check(true, "the last event is finished") } else { check(false, "the last event is finished") }
    check(provider.receivedRequestBodies.count == 1, "one request per lesson")
}
do {
    // The first beat is delivered while later ones are still streaming.
    let provider = FakeLessonModelProvider(chunks: [
        sseTextDelta(#"{"say":"First.","ops":[]}"# + "\n"),
        sseTextDelta(#"{"say":"Second.","ops":[]}"# + "\n"),
    ])
    provider.delayNanoseconds = 150_000_000
    let collector = AuthorEventCollector()
    let startTime = Date()
    var firstBeatSeconds: TimeInterval?
    Task {
        do {
            for try await event in LiveLessonAuthor(provider: provider, model: "m").author(topic: "t") {
                collector.events.append(event)
                if case .beat = event, firstBeatSeconds == nil { firstBeatSeconds = Date().timeIntervalSince(startTime) }
            }
        } catch { collector.failure = error }
        collector.isDone = true
    }
    waitOnMainRunLoop { collector.isDone }
    check((firstBeatSeconds ?? 9) < 0.28 && collector.beats.count == 2, "beat 1 arrives after the first chunk, before the stream ends (\(String(format: "%.2f", firstBeatSeconds ?? -1)) s)")
}
do {
    let provider = FakeLessonModelProvider(chunks: [sseTextDelta(#"{"say":"Only.","ops":[]}"# + "\n"), sseTextDelta("x")])
    provider.failureAfterChunks = 1
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.beats.map(\.say) == ["Only."], "beats already received survive a dropped connection")
    check(collector.failure != nil, "the failure is reported to the caller")
}
do {
    let provider = FakeLessonModelProvider(chunks: ["event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.failure != nil && collector.beats.isEmpty, "an SSE error event fails the lesson")
}
do {
    // A final line with no newline is parsed when the stream ends.
    let provider = FakeLessonModelProvider(chunks: [sseTextDelta(#"{"say":"No newline.","ops":[]}"#)])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.beats.map(\.say) == ["No newline."], "a last line without a newline is still a beat")
}

// MARK: - Bicycle fixture through the same path

print("== fixture")
do {
    // main.swift lives in <repo>/tools/logic-tests/lessons-live/, whatever the working directory.
    let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixtureURL = repositoryRootURL.appendingPathComponent("leanring-buddy/Lessons/Samples/bicycle.live.ndjson")
    let fixtureText = (try? String(contentsOf: fixtureURL, encoding: .utf8)) ?? ""
    check(!fixtureText.isEmpty, "the bicycle fixture exists")
    let chunks = LiveLessonFixtureStream.sseChunks(fromNDJSON: fixtureText, characterCountPerChunk: 37)
    check(chunks.count > 5 && chunks.allSatisfy { $0.hasPrefix("event: ") }, "the fixture is cut into SSE events")
    let provider = FakeLessonModelProvider(chunks: chunks)
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "fixture"), topic: "bicycle")
    check(collector.failure == nil, "the fixture streams without error")
    check(collector.beats.count == 5, "the bicycle lesson has 5 beats (\(collector.beats.count))")
    check(collector.skipped.isEmpty, "the fixture has no invalid ops: \(collector.skipped)")
    let allOps = collector.beats.flatMap(\.ops)
    let partCount = allOps.filter { if case .part = $0 { return true } else { return false } }.count
    check(partCount >= 8 && partCount <= 60, "the bicycle has a real set of parts (\(partCount))")
    check(collector.beats.allSatisfy { !$0.callouts.isEmpty }, "every beat labels at least one part")
    check(allOps.contains { if case .flow = $0 { return true } else { return false } }, "the fixture uses flow arrows")
    check(allOps.contains { if case .camera = $0 { return true } else { return false } }, "the fixture moves the camera")
    check(collector.beats.contains { $0.photoQuery != nil }, "the fixture asks for a photo")
    for beat in collector.beats {
        let offsets = LessonLabelTiming.labelRevealOffsets(narration: beat.say, callouts: beat.callouts, speechDurationSeconds: nil)
        check(offsets.contains { $0 > 0 }, "a label in beat '\(beat.say.prefix(24))...' is revealed after the start (named in the narration)")
    }
}

print("")
print("lessons-live: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
