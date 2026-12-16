// Standalone logic tests for Live Lessons L2 (any topic, built live): the
// [LESSON:] tag, the Anthropic SSE decoder, the author (with a fake model
// provider, text deltas passed through) and the bundled bicycle fixture. The
// scene-code scanner, sandbox and helpers are tested in ../lessons-scene.
// No network, no API key. Compiled with sources.txt (see ../run.sh).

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

// MARK: - Validator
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
    var programText: String { events.compactMap { if case .textDelta(let text) = $0 { return text } else { return nil } }.joined() }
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
        let author = LiveLessonAuthor(provider: FakeLessonModelProvider(chunks: []), model: "claude-sonnet-4-6")
        return (try? JSONSerialization.jsonObject(with: author.requestBody(forTopic: "how a fridge works"))) as? [String: Any] ?? [:]
    }()
    check(requestBodyObject["model"] as? String == "claude-sonnet-4-6", "request carries the model")
    check(requestBodyObject["stream"] as? Bool == true, "request asks for a stream")
    check((requestBodyObject["max_tokens"] as? Int ?? 0) >= 4096, "request sets max_tokens")
    let messages = requestBodyObject["messages"] as? [[String: Any]] ?? []
    check(messages.count == 1 && messages[0]["role"] as? String == "user" && (messages[0]["content"] as? String)?.contains("how a fridge works") == true, "one user message with the topic")
    check(LiveLessonAuthor.defaultModel == "claude-sonnet-4-6", "default model is claude-sonnet-4-6")
    check(LiveLessonAuthor.modelDefaultsKey == "liveLessonModel", "the model is chosen by the liveLessonModel default")
}
do {
    let prompt = LiveLessonAuthor.systemPrompt
    check(prompt.contains("say(\"") && prompt.contains("ONE JavaScript program"), "system prompt asks for one JavaScript program with say() beats")
    check(prompt.count <= 13_000, "system prompt is at most 13,000 characters (\(prompt.count))")
    check(prompt.contains("reveal(") && prompt.contains("turbofan("), "system prompt documents recipes and reveal()")
    check(!prompt.contains("how a jet engine works"), "the jet-engine example is gone from the system prompt (the recipe card replaces it)")
    let jetCard = LiveLessonAuthor.recipeCard(forTopic: "How does a Jet Engine work?")
    check(jetCard != nil && jetCard!.count < 500 && jetCard!.contains("turbofan("), "a jet engine topic gets the turbofan card, under 500 characters (\(jetCard?.count ?? 0))")
    check(LiveLessonAuthor.recipeCard(forTopic: "turbofan") != nil, "turbofan is matched by keyword")
    check(LiveLessonAuthor.recipeCard(forTopic: "How does a refrigerator work?")?.contains("fridge(") == true, "a refrigerator topic gets the fridge card")
    check(LiveLessonAuthor.recipeCard(forTopic: "how do lungs work")?.contains("lungs(") == true, "a lungs topic gets the lungs card")
    check(LiveLessonAuthor.recipeCards.allSatisfy { $0.card.count < 500 }, "every recipe card is under 500 characters")
    check(LiveLessonAuthor.recipeCard(forTopic: "how a car engine works") == nil, "a car engine gets no jet card")
    check(LiveLessonAuthor.userPrompt(forTopic: "jet engine").contains("Recipe card:"), "the jet engine request carries its card")
    check(!LiveLessonAuthor.userPrompt(forTopic: "how a kidney filters blood").contains("Recipe card:"), "a topic without a recipe carries no card")
    let helperNames = [
        "gear", "bladeRing", "turbineDisc", "shaft", "bearing", "spring", "pistonCylinder", "crank", "valve", "pipe", "coil",
        "compressor", "motor", "pump", "chainDrive", "beltDrive", "wheel", "battery", "capacitor", "wire", "chip", "led",
        "magnet", "tank", "chamber", "nozzle", "duct", "cabinet", "cell", "planet", "wave", "heart",
        "box", "sphere", "cyl", "cone", "torus", "lathe", "extrude", "tube", "sweep", "surface", "group", "subtract",
        "cutaway", "housing", "ghost", "animate", "flow", "label", "highlight", "view", "photo", "say", "pos", "attach", "remove", "sculpt", "inside",
    ]
    for helperName in helperNames {
        check(prompt.contains(helperName + "("), "system prompt documents \(helperName)()")
    }
    for roleName in ["shell", "body", "metal", "dark", "hot", "cold", "fluid", "accent", "organic", "glass"] {
        check(prompt.contains(roleName), "system prompt names the \(roleName) role")
    }
    check(prompt.contains("regex"), "system prompt forbids regex literals (the scanner does not parse them)")
    check(!prompt.contains("\"op\""), "system prompt no longer describes the old op set")
    check(prompt.contains("sculpt(shapes"), "system prompt documents sculpt")
    check(prompt.contains("Never wrap parts in a glass box"), "system prompt tells the model not to wrap things in glass")
    check(prompt.contains("touch another part"), "system prompt says every part must touch another")
    check(prompt.contains("center anchor") && prompt.contains("INSIDE a housing"), "system prompt explains the center anchor and keeping parts inside housings")
    check(prompt.contains("extends away from that anchor"), "system prompt says which way attach extends the part")
    check(prompt.contains("attach(rearWheel"), "system prompt shows attach() in the machine example")
}
do {
    let programPart1 = "say(\"Beat one.\");\nconst a = sphere(1"
    let programPart2 = ");\nsay(\"Beat two.\");\nlabel(a, \"Ball\");\n"
    let provider = FakeLessonModelProvider(chunks: [
        sseTextDelta(programPart1), sseTextDelta(programPart2),
        "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
    ])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "claude-sonnet-4-6"), topic: "t")
    check(collector.failure == nil && collector.isDone, "the author finishes without error")
    check(collector.events.first == .textDelta(programPart1), "text deltas are passed through untouched, in order")
    check(collector.programText == programPart1 + programPart2, "the program text is complete and unchanged")
    if case .finished? = collector.events.last { check(true, "the last event is finished") } else { check(false, "the last event is finished") }
    check(provider.receivedRequestBodies.count == 1, "one request per lesson")
}
do {
    // The first text is delivered while later text is still streaming.
    let provider = FakeLessonModelProvider(chunks: [sseTextDelta("say(\"First.\");\n"), sseTextDelta("say(\"Second.\");\n")])
    provider.delayNanoseconds = 150_000_000
    let collector = AuthorEventCollector()
    let startTime = Date()
    var firstTextSeconds: TimeInterval?
    Task {
        do {
            for try await event in LiveLessonAuthor(provider: provider, model: "m").author(topic: "t") {
                collector.events.append(event)
                if case .textDelta = event, firstTextSeconds == nil { firstTextSeconds = Date().timeIntervalSince(startTime) }
            }
        } catch { collector.failure = error }
        collector.isDone = true
    }
    waitOnMainRunLoop { collector.isDone }
    check((firstTextSeconds ?? 9) < 0.28 && collector.programText.contains("Second."), "text arrives after the first chunk, before the stream ends (\(String(format: "%.2f", firstTextSeconds ?? -1)) s)")
}
do {
    let provider = FakeLessonModelProvider(chunks: [sseTextDelta("say(\"Only.\");\n"), sseTextDelta("x")])
    provider.failureAfterChunks = 1
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.programText == "say(\"Only.\");\n", "text already received survives a dropped connection")
    check(collector.failure != nil, "the failure is reported to the caller")
}
do {
    let provider = FakeLessonModelProvider(chunks: ["event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.failure != nil && collector.programText.isEmpty, "an SSE error event fails the lesson")
}
do {
    // A final event with no blank line after it is decoded when the stream ends.
    let provider = FakeLessonModelProvider(chunks: [String(sseTextDelta("say(\"No newline.\");").dropLast(2))])
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "m"), topic: "t")
    check(collector.programText == "say(\"No newline.\");", "a last event without a trailing blank line is still delivered")
}

// MARK: - Bicycle fixture through the same path

print("== fixture")
do {
    // main.swift lives in <repo>/tools/logic-tests/lessons-live/, whatever the working directory.
    let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixtureURL = repositoryRootURL.appendingPathComponent("leanring-buddy/Lessons/Samples/bicycle.live.js")
    let fixtureText = (try? String(contentsOf: fixtureURL, encoding: .utf8)) ?? ""
    check(!fixtureText.isEmpty, "the bicycle fixture exists")
    let chunks = LiveLessonFixtureStream.sseChunks(fromProgramText: fixtureText, characterCountPerChunk: 37)
    check(chunks.count > 5 && chunks.allSatisfy { $0.hasPrefix("event: ") }, "the fixture is cut into SSE events")
    let provider = FakeLessonModelProvider(chunks: chunks)
    let collector = runAuthor(LiveLessonAuthor(provider: provider, model: "fixture"), topic: "bicycle")
    check(collector.failure == nil, "the fixture streams without error")
    check(collector.programText == fixtureText, "the fixture comes out of the author byte for byte")
    let sayCount = collector.programText.components(separatedBy: "say(\"").count - 1
    check(sayCount == 5, "the bicycle lesson has 5 say() beats (\(sayCount))")
    check(collector.programText.contains("label(") && collector.programText.contains("flow("), "the fixture labels parts and shows flow")
}

print("")
print("lessons-live: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
