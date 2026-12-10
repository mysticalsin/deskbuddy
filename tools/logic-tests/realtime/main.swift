//
//  main.swift
//  tools/logic-tests/realtime
//
//  Standalone tests for RealtimeProtocol.swift and RealtimeTurnCoordinator.swift.
//  No XCTest and no Xcode build: run tools/logic-tests/run.sh, which compiles
//  this file together with the two app sources via `xcrun swiftc`.
//

import Foundation

// MARK: - Tiny test harness

nonisolated(unsafe) var passedCheckCount = 0
nonisolated(unsafe) var failedCheckDescriptions: [String] = []
nonisolated(unsafe) var currentTestName = ""

func check(_ condition: Bool, _ description: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        passedCheckCount += 1
    } else {
        failedCheckDescriptions.append("[\(currentTestName)] \(description) (line \(line))")
    }
}

func runTest(_ testName: String, _ testBody: () throws -> Void) {
    currentTestName = testName
    do {
        try testBody()
    } catch {
        failedCheckDescriptions.append("[\(testName)] threw \(error)")
    }
}

// MARK: - Fixtures and helpers

func decodeServerEvent(_ jsonString: String) throws -> RealtimeServerEvent {
    return try RealtimeServerEvent.decode(fromJSONString: jsonString)
}

/// 40 ms of 24 kHz PCM16 mono silence (1,920 bytes).
let fortyMillisecondMicrophoneChunk = Data(count: 40 * RealtimeAudioFormat.bytesPerMillisecond)
/// 100 ms of assistant audio (4,800 bytes).
let oneHundredMillisecondAssistantAudio = Data(count: 100 * RealtimeAudioFormat.bytesPerMillisecond)

func makeSessionConfiguration(turnDetection: RealtimeTurnDetection) -> RealtimeSessionConfiguration {
    return RealtimeSessionConfiguration(
        instructions: "Be brief.",
        voice: "marin",
        turnDetection: turnDetection,
        inputTranscriptionModel: "gpt-4o-mini-transcribe",
        tools: [RealtimeFunctionTool(
            name: "point_at_screen",
            description: "Point.",
            parametersSchema: .object(["type": .string("object")])
        )]
    )
}

func makeConnectedCoordinator(listeningMode: RealtimeListeningMode) -> RealtimeTurnCoordinator {
    let turnDetection: RealtimeTurnDetection = listeningMode == .alwaysOn
        ? .serverVoiceActivityDetection(threshold: 0.5, prefixPaddingMilliseconds: 300, silenceDurationMilliseconds: 500)
        : .disabledForPushToTalk
    var turnCoordinator = RealtimeTurnCoordinator(configuration: RealtimeTurnCoordinatorConfiguration(
        listeningMode: listeningMode,
        sessionConfiguration: makeSessionConfiguration(turnDetection: turnDetection)
    ))
    _ = turnCoordinator.handle(.connectRequested, nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.sessionCreated(sessionId: "sess_1")), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.sessionUpdated), nowMilliseconds: 0)
    return turnCoordinator
}

func sentEvents(in commands: [RealtimeTurnCommand]) -> [RealtimeClientEvent] {
    return commands.compactMap { command in
        if case .send(let clientEvent) = command { return clientEvent }
        return nil
    }
}

func responseCreateCount(in commands: [RealtimeTurnCommand]) -> Int {
    return sentEvents(in: commands).filter { $0 == .responseCreate }.count
}

/// Puts an always-on coordinator into "assistant speaking": a response is in
/// flight and 500 ms of audio for item `item_assistant` has been received.
func driveToAssistantSpeaking(_ turnCoordinator: inout RealtimeTurnCoordinator) {
    _ = turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStarted(audioStartMilliseconds: 0, itemId: "item_user")), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStopped(audioEndMilliseconds: 900, itemId: "item_user")), nowMilliseconds: 1_000)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 1_000)
    _ = turnCoordinator.handle(.serverEvent(.inputAudioBufferCommitted(itemId: "item_user")), nowMilliseconds: 1_000)
    _ = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 1_100)
    for _ in 0..<5 {
        _ = turnCoordinator.handle(.serverEvent(.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_assistant", pcm16Audio: oneHundredMillisecondAssistantAudio)), nowMilliseconds: 1_200)
    }
}

// MARK: - Protocol: server event decoding

runTest("decode session.created / session.updated") {
    check(try decodeServerEvent(#"{"type":"session.created","event_id":"e1","session":{"id":"sess_123","type":"realtime","model":"gpt-realtime"}}"#) == .sessionCreated(sessionId: "sess_123"), "session.created")
    check(try decodeServerEvent(#"{"type":"session.updated","session":{"id":"sess_123"}}"#) == .sessionUpdated, "session.updated")
}

runTest("decode input_audio_buffer events") {
    check(try decodeServerEvent(#"{"type":"input_audio_buffer.speech_started","audio_start_ms":1200,"item_id":"item_9"}"#) == .inputAudioBufferSpeechStarted(audioStartMilliseconds: 1200, itemId: "item_9"), "speech_started")
    check(try decodeServerEvent(#"{"type":"input_audio_buffer.speech_stopped","audio_end_ms":2400,"item_id":"item_9"}"#) == .inputAudioBufferSpeechStopped(audioEndMilliseconds: 2400, itemId: "item_9"), "speech_stopped")
    check(try decodeServerEvent(#"{"type":"input_audio_buffer.committed","previous_item_id":null,"item_id":"item_9"}"#) == .inputAudioBufferCommitted(itemId: "item_9"), "committed")
}

runTest("decode input transcription completed") {
    let decodedEvent = try decodeServerEvent(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_9","content_index":0,"transcript":"what is this button?"}"#)
    check(decodedEvent == .inputAudioTranscriptionCompleted(itemId: "item_9", transcript: "what is this button?"), "transcription.completed")
}

runTest("decode response lifecycle events") {
    check(try decodeServerEvent(#"{"type":"response.created","response":{"id":"resp_1","object":"realtime.response","status":"in_progress","output":[]}}"#) == .responseCreated(responseId: "resp_1"), "response.created")
    check(try decodeServerEvent(#"{"type":"response.done","response":{"id":"resp_1","status":"completed","output":[{"type":"message"}],"usage":{"total_tokens":10}}}"#) == .responseDone(responseId: "resp_1", status: "completed"), "response.done")
    check(try decodeServerEvent(#"{"type":"response.done","response":{"id":"resp_2","status":"cancelled","status_details":{"type":"cancelled","reason":"client_cancelled"}}}"#) == .responseDone(responseId: "resp_2", status: "cancelled"), "response.done cancelled")
    check(try decodeServerEvent(#"{"type":"response.output_item.added","response_id":"resp_1","output_index":0,"item":{"id":"item_fc","type":"function_call","name":"point_at_screen","call_id":"call_1","arguments":""}}"#) == .responseOutputItemAdded(responseId: "resp_1", itemId: "item_fc", itemType: "function_call", functionName: "point_at_screen", callId: "call_1"), "output_item.added")
}

runTest("decode output audio delta (GA and beta names)") {
    let audioBytes = Data([0x01, 0x00, 0xFF, 0x7F])
    let base64Audio = audioBytes.base64EncodedString()
    let expectedEvent = RealtimeServerEvent.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_a", pcm16Audio: audioBytes)
    check(try decodeServerEvent(#"{"type":"response.output_audio.delta","response_id":"resp_1","item_id":"item_a","output_index":0,"content_index":0,"delta":"\#(base64Audio)"}"#) == expectedEvent, "GA output_audio.delta")
    check(try decodeServerEvent(#"{"type":"response.audio.delta","response_id":"resp_1","item_id":"item_a","delta":"\#(base64Audio)"}"#) == expectedEvent, "beta audio.delta alias")
}

runTest("decode output audio transcript delta/done") {
    check(try decodeServerEvent(#"{"type":"response.output_audio_transcript.delta","response_id":"resp_1","item_id":"item_a","output_index":0,"content_index":0,"delta":"Hel"}"#) == .responseOutputAudioTranscriptDelta(responseId: "resp_1", itemId: "item_a", delta: "Hel"), "transcript.delta")
    check(try decodeServerEvent(#"{"type":"response.output_audio_transcript.done","response_id":"resp_1","item_id":"item_a","output_index":0,"content_index":0,"transcript":"Hello there."}"#) == .responseOutputAudioTranscriptDone(responseId: "resp_1", itemId: "item_a", transcript: "Hello there."), "transcript.done")
}

runTest("decode function call arguments done") {
    let decodedEvent = try decodeServerEvent(#"{"type":"response.function_call_arguments.done","response_id":"resp_1","item_id":"item_fc","output_index":1,"call_id":"call_1","name":"point_at_screen","arguments":"{\"x\":10,\"y\":20,\"label\":\"Save\",\"screen\":1}"}"#)
    check(decodedEvent == .responseFunctionCallArgumentsDone(responseId: "resp_1", itemId: "item_fc", callId: "call_1", functionName: "point_at_screen", argumentsJSON: #"{"x":10,"y":20,"label":"Save","screen":1}"#), "function_call_arguments.done")
}

runTest("decode error event") {
    let decodedEvent = try decodeServerEvent(#"{"type":"error","event_id":"e5","error":{"type":"invalid_request_error","code":"invalid_value","message":"Bad value","param":null,"event_id":null}}"#)
    check(decodedEvent == .error(RealtimeServerError(type: "invalid_request_error", code: "invalid_value", message: "Bad value")), "error")
}

runTest("unknown events are tolerated, malformed known events throw") {
    check(try decodeServerEvent(#"{"type":"rate_limits.updated","rate_limits":[]}"#) == .unknown(type: "rate_limits.updated"), "rate_limits.updated is unknown")
    check(try decodeServerEvent(#"{"type":"some.future.event","whatever":{"nested":[1,2,3]}}"#) == .unknown(type: "some.future.event"), "future event is unknown")

    var didThrowForMissingType = false
    do { _ = try decodeServerEvent(#"{"no_type":true}"#) } catch { didThrowForMissingType = true }
    check(didThrowForMissingType, "missing type throws")

    var didThrowForMalformedPayload = false
    do { _ = try decodeServerEvent(#"{"type":"response.function_call_arguments.done","call_id":"c"}"#) } catch { didThrowForMalformedPayload = true }
    check(didThrowForMalformedPayload, "malformed known payload throws")
}

// MARK: - Protocol: client event encoding

func jsonObject(of clientEvent: RealtimeClientEvent) throws -> [String: Any] {
    let encodedString = try clientEvent.encodedJSONString()
    return try JSONSerialization.jsonObject(with: Data(encodedString.utf8)) as? [String: Any] ?? [:]
}

runTest("encode session.update for push-to-talk") {
    let encodedObject = try jsonObject(of: .sessionUpdate(makeSessionConfiguration(turnDetection: .disabledForPushToTalk)))
    check(encodedObject["type"] as? String == "session.update", "type")
    let session = encodedObject["session"] as? [String: Any] ?? [:]
    check(session["type"] as? String == "realtime", "session.type realtime")
    check(session["instructions"] as? String == "Be brief.", "instructions")
    let audio = session["audio"] as? [String: Any] ?? [:]
    let audioInput = audio["input"] as? [String: Any] ?? [:]
    let inputFormat = audioInput["format"] as? [String: Any] ?? [:]
    check(inputFormat["type"] as? String == "audio/pcm" && inputFormat["rate"] as? Int == 24_000, "input pcm 24k")
    check(audioInput.keys.contains("turn_detection") && audioInput["turn_detection"] is NSNull, "turn_detection is explicit null")
    check((audioInput["transcription"] as? [String: Any])?["model"] as? String == "gpt-4o-mini-transcribe", "transcription model")
    let audioOutput = audio["output"] as? [String: Any] ?? [:]
    check(audioOutput["voice"] as? String == "marin", "output voice")
    let tools = session["tools"] as? [[String: Any]] ?? []
    check(tools.count == 1 && tools.first?["type"] as? String == "function" && tools.first?["name"] as? String == "point_at_screen", "tools")
}

runTest("encode session.update for always-on server VAD") {
    let encodedObject = try jsonObject(of: .sessionUpdate(makeSessionConfiguration(turnDetection: .serverVoiceActivityDetection(threshold: 0.5, prefixPaddingMilliseconds: 300, silenceDurationMilliseconds: 500))))
    let turnDetection = (((encodedObject["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any])?["turn_detection"] as? [String: Any] ?? [:]
    check(turnDetection["type"] as? String == "server_vad", "server_vad")
    check(turnDetection["silence_duration_ms"] as? Int == 500, "silence_duration_ms")
    check(turnDetection["create_response"] as? Bool == false && turnDetection["interrupt_response"] as? Bool == false, "client owns response creation and interruption")
}

runTest("encode audio, item and response events") {
    let appendObject = try jsonObject(of: .inputAudioBufferAppend(pcm16Audio: Data([1, 2, 3])))
    check(appendObject["type"] as? String == "input_audio_buffer.append" && appendObject["audio"] as? String == Data([1, 2, 3]).base64EncodedString(), "append base64")
    check(try jsonObject(of: .inputAudioBufferCommit)["type"] as? String == "input_audio_buffer.commit", "commit")
    check(try jsonObject(of: .inputAudioBufferClear)["type"] as? String == "input_audio_buffer.clear", "clear")
    check(try jsonObject(of: .responseCreate)["type"] as? String == "response.create", "response.create")
    check(try jsonObject(of: .responseCancel)["type"] as? String == "response.cancel", "response.cancel")

    let truncateObject = try jsonObject(of: .conversationItemTruncate(itemId: "item_a", contentIndex: 0, audioEndMilliseconds: 320))
    check(truncateObject["item_id"] as? String == "item_a" && truncateObject["content_index"] as? Int == 0 && truncateObject["audio_end_ms"] as? Int == 320, "truncate fields")

    let imageMessageObject = try jsonObject(of: .conversationItemCreate(.userMessage(contentParts: [.inputText("Screen 1"), .inputImage(dataURL: "data:image/jpeg;base64,AAAA")])))
    let imageItem = imageMessageObject["item"] as? [String: Any] ?? [:]
    let imageContent = imageItem["content"] as? [[String: Any]] ?? []
    check(imageItem["type"] as? String == "message" && imageItem["role"] as? String == "user", "user message item")
    check(imageContent.count == 2 && imageContent[0]["type"] as? String == "input_text" && imageContent[1]["type"] as? String == "input_image" && imageContent[1]["image_url"] as? String == "data:image/jpeg;base64,AAAA", "input_text + input_image content")

    let functionOutputItem = try jsonObject(of: .conversationItemCreate(.functionCallOutput(callId: "call_1", output: "ok")))["item"] as? [String: Any] ?? [:]
    check(functionOutputItem["type"] as? String == "function_call_output" && functionOutputItem["call_id"] as? String == "call_1" && functionOutputItem["output"] as? String == "ok", "function_call_output item")
}

// MARK: - Coordinator: lifecycle and queueing

runTest("session.created triggers session.update and listening state") {
    var turnCoordinator = RealtimeTurnCoordinator(configuration: RealtimeTurnCoordinatorConfiguration(listeningMode: .pushToTalk, sessionConfiguration: makeSessionConfiguration(turnDetection: .disabledForPushToTalk)))
    check(turnCoordinator.state == .disconnected, "starts disconnected")
    _ = turnCoordinator.handle(.connectRequested, nowMilliseconds: 0)
    check(turnCoordinator.state == .connecting, "connecting")
    let commands = turnCoordinator.handle(.serverEvent(.sessionCreated(sessionId: "s")), nowMilliseconds: 0)
    check(sentEvents(in: commands).first?.eventType == "session.update", "sends session.update")
    check(turnCoordinator.state == .listening, "listening")
}

runTest("always-on mic audio is held back until session.update is applied") {
    var turnCoordinator = RealtimeTurnCoordinator(configuration: RealtimeTurnCoordinatorConfiguration(listeningMode: .alwaysOn, sessionConfiguration: makeSessionConfiguration(turnDetection: .serverVoiceActivityDetection(threshold: 0.5, prefixPaddingMilliseconds: 300, silenceDurationMilliseconds: 500))))
    _ = turnCoordinator.handle(.connectRequested, nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.sessionCreated(sessionId: "s")), nowMilliseconds: 0)
    let earlyChunkCommands = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.5), nowMilliseconds: 10)
    check(earlyChunkCommands.isEmpty, "no append before session.updated")
    _ = turnCoordinator.handle(.serverEvent(.sessionUpdated), nowMilliseconds: 20)
    let laterChunkCommands = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.5), nowMilliseconds: 30)
    check(sentEvents(in: laterChunkCommands) == [.inputAudioBufferAppend(pcm16Audio: fortyMillisecondMicrophoneChunk)], "streams once configured")
}

runTest("push-to-talk turn: clear, screenshots, commit, then response.create after screenshots") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    let beginCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 10_000)
    check(sentEvents(in: beginCommands) == [.inputAudioBufferClear], "clears buffer on begin")
    check(beginCommands.contains(.captureScreenshotsForUserTurn), "requests screenshots on begin")
    check(turnCoordinator.state == .userSpeaking, "userSpeaking while held")

    for _ in 0..<10 {
        let chunkCommands = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.5), nowMilliseconds: 10_100)
        check(sentEvents(in: chunkCommands).first?.eventType == "input_audio_buffer.append", "streams audio while held")
    }

    let endCommands = turnCoordinator.handle(.pushToTalkEnded, nowMilliseconds: 10_500)
    check(sentEvents(in: endCommands) == [.inputAudioBufferCommit], "commits but waits for screenshots before response.create")
    check(turnCoordinator.state == .thinking, "thinking after release")

    let screenshotCommands = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: [.inputImage(dataURL: "data:image/jpeg;base64,AA")]), nowMilliseconds: 10_600)
    let screenshotSentEvents = sentEvents(in: screenshotCommands)
    check(screenshotSentEvents.count == 2 && screenshotSentEvents[0].eventType == "conversation.item.create" && screenshotSentEvents[1] == .responseCreate, "image item then response.create")

    let idleChunkCommands = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.5), nowMilliseconds: 10_700)
    check(idleChunkCommands.isEmpty, "no audio streamed after release in push-to-talk")
}

runTest("push-to-talk tap shorter than 100 ms is discarded") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 0)
    _ = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.5), nowMilliseconds: 40)
    let endCommands = turnCoordinator.handle(.pushToTalkEnded, nowMilliseconds: 50)
    check(sentEvents(in: endCommands) == [.inputAudioBufferClear], "clears instead of committing")
    check(responseCreateCount(in: endCommands) == 0, "no response.create")
}

runTest("queue never double-sends response.create while a response is in flight") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    let firstTextCommands = turnCoordinator.handle(.textTurnSubmitted("first question"), nowMilliseconds: 0)
    check(responseCreateCount(in: firstTextCommands) == 0, "waits for the first turn's screenshots")
    let firstScreenshotCommands = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 100)
    check(responseCreateCount(in: firstScreenshotCommands) == 1, "first response.create once screenshots are done")

    // Second and third turns arrive before the server even acknowledges the
    // first create; they are within the 3 s screenshot throttle.
    let secondTextCommands = turnCoordinator.handle(.textTurnSubmitted("second question"), nowMilliseconds: 500)
    let thirdTextCommands = turnCoordinator.handle(.textTurnSubmitted("third question"), nowMilliseconds: 600)
    check(responseCreateCount(in: secondTextCommands) == 0 && responseCreateCount(in: thirdTextCommands) == 0, "queued, not sent")
    check(sentEvents(in: secondTextCommands).isEmpty && sentEvents(in: thirdTextCommands).isEmpty, "queued items are held too")

    let createdCommands = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 700)
    check(responseCreateCount(in: createdCommands) == 0, "response.created does not drain")

    let doneCommands = turnCoordinator.handle(.serverEvent(.responseDone(responseId: "resp_1", status: "completed")), nowMilliseconds: 2_000)
    let doneSentEvents = sentEvents(in: doneCommands)
    check(responseCreateCount(in: doneCommands) == 1, "exactly one response.create after response.done")
    check(doneSentEvents.count == 3
          && doneSentEvents[0] == .conversationItemCreate(.userMessage(contentParts: [.inputText("second question")]))
          && doneSentEvents[1] == .conversationItemCreate(.userMessage(contentParts: [.inputText("third question")]))
          && doneSentEvents[2] == .responseCreate, "both queued turns flushed in order before a single create")

    let lateDoneCommands = turnCoordinator.handle(.serverEvent(.responseDone(responseId: "resp_1", status: "completed")), nowMilliseconds: 2_100)
    check(responseCreateCount(in: lateDoneCommands) == 0, "duplicate response.done with an empty queue sends nothing")
}

runTest("rejected response.create releases the queue") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.textTurnSubmitted("hello"), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 10)
    _ = turnCoordinator.handle(.textTurnSubmitted("again"), nowMilliseconds: 20)
    let errorCommands = turnCoordinator.handle(.serverEvent(.error(RealtimeServerError(type: "invalid_request_error", code: "something_bad", message: "nope"))), nowMilliseconds: 30)
    check(errorCommands.contains(.reportError("nope")), "error reported")
    check(responseCreateCount(in: errorCommands) == 1, "queued turn sent after the create was rejected")
}

runTest("screenshots are throttled to one capture every 3 s") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    let firstCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 1_000)
    _ = turnCoordinator.handle(.pushToTalkEnded, nowMilliseconds: 1_050)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 1_100)
    let secondCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 3_000)
    _ = turnCoordinator.handle(.pushToTalkEnded, nowMilliseconds: 3_050)
    let thirdCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 4_000)
    check(firstCommands.contains(.captureScreenshotsForUserTurn), "first turn captures")
    check(!secondCommands.contains(.captureScreenshotsForUserTurn), "second turn 2 s later does not")
    check(thirdCommands.contains(.captureScreenshotsForUserTurn), "turn 3 s after the last capture does")
}

// MARK: - Coordinator: barge-in gate

runTest("barge-in under 250 ms of speech does not interrupt") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .alwaysOn)
    driveToAssistantSpeaking(&turnCoordinator)
    check(turnCoordinator.state == .assistantSpeaking, "assistant speaking")

    let speechStartedCommands = turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStarted(audioStartMilliseconds: 5_000, itemId: "item_cough")), nowMilliseconds: 5_000)
    check(speechStartedCommands.isEmpty, "speech start alone does nothing")

    var allCommands: [RealtimeTurnCommand] = []
    // 6 speech-like chunks = 240 ms, plus quiet chunks that must not count.
    for _ in 0..<6 {
        allCommands += turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.8), nowMilliseconds: 5_100)
    }
    for _ in 0..<10 {
        allCommands += turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.05), nowMilliseconds: 5_500)
    }
    allCommands += turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStopped(audioEndMilliseconds: 5_300, itemId: "item_cough")), nowMilliseconds: 5_900)
    allCommands += turnCoordinator.handle(.serverEvent(.inputAudioBufferCommitted(itemId: "item_cough")), nowMilliseconds: 5_900)

    check(!sentEvents(in: allCommands).contains(.responseCancel), "no response.cancel")
    check(!allCommands.contains(.stopAssistantPlayback), "playback keeps going")
    check(!sentEvents(in: allCommands).contains { $0.eventType == "conversation.item.truncate" }, "no truncate")
    check(responseCreateCount(in: allCommands) == 0, "the rejected burst does not trigger a reply")
    check(turnCoordinator.state == .assistantSpeaking, "still assistant speaking")
}

runTest("barge-in over 250 ms cancels, truncates at played ms and stops playback") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .alwaysOn)
    driveToAssistantSpeaking(&turnCoordinator)
    _ = turnCoordinator.handle(.assistantPlaybackProgressed(playedMilliseconds: 320), nowMilliseconds: 5_000)
    _ = turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStarted(audioStartMilliseconds: 5_000, itemId: "item_user_2")), nowMilliseconds: 5_000)

    var commandsBeforeGate: [RealtimeTurnCommand] = []
    for _ in 0..<6 {
        commandsBeforeGate += turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.8), nowMilliseconds: 5_200)
    }
    check(!commandsBeforeGate.contains(.stopAssistantPlayback), "240 ms is not enough")

    let gateCommands = turnCoordinator.handle(.microphoneAudioCaptured(pcm16Audio: fortyMillisecondMicrophoneChunk, inputLevel: 0.8), nowMilliseconds: 5_300)
    let gateSentEvents = sentEvents(in: gateCommands)
    check(gateSentEvents.contains(.responseCancel), "response.cancel at 280 ms")
    check(gateSentEvents.contains(.conversationItemTruncate(itemId: "item_assistant", contentIndex: 0, audioEndMilliseconds: 320)), "truncate audio_end_ms = 320 played ms")
    check(gateCommands.contains(.stopAssistantPlayback), "local playback stopped")
    check(gateCommands.contains(.captureScreenshotsForUserTurn), "fresh screenshots for the new user turn")
    check(turnCoordinator.state == .userSpeaking, "now the user's turn")

    let lateDeltaCommands = turnCoordinator.handle(.serverEvent(.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_assistant", pcm16Audio: oneHundredMillisecondAssistantAudio)), nowMilliseconds: 5_310)
    check(lateDeltaCommands.isEmpty, "audio from the cancelled response is dropped")

    let cancelledDoneCommands = turnCoordinator.handle(.serverEvent(.responseDone(responseId: "resp_1", status: "cancelled")), nowMilliseconds: 5_400)
    check(!cancelledDoneCommands.contains { if case .assistantTurnFinished = $0 { return true }; return false }, "cancelled turn does not report finished")

    _ = turnCoordinator.handle(.serverEvent(.inputAudioBufferSpeechStopped(audioEndMilliseconds: 6_500, itemId: "item_user_2")), nowMilliseconds: 7_000)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 7_000)
    let commitCommands = turnCoordinator.handle(.serverEvent(.inputAudioBufferCommitted(itemId: "item_user_2")), nowMilliseconds: 7_000)
    check(responseCreateCount(in: commitCommands) == 1, "interrupting turn gets its own reply")
}

runTest("truncate audio_end_ms is clamped to audio actually received") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.textTurnSubmitted("hi"), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_a", pcm16Audio: oneHundredMillisecondAssistantAudio)), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.assistantPlaybackProgressed(playedMilliseconds: 999), nowMilliseconds: 0)
    let interruptCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 5_000)
    check(sentEvents(in: interruptCommands).contains(.conversationItemTruncate(itemId: "item_a", contentIndex: 0, audioEndMilliseconds: 100)), "clamped to 100 ms received")
    check(sentEvents(in: interruptCommands).contains(.responseCancel), "push-to-talk interrupts immediately")
}

runTest("truncate offset accounts for a previous item still in the playback timeline") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.textTurnSubmitted("hi"), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 0)
    for _ in 0..<3 {
        _ = turnCoordinator.handle(.serverEvent(.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_first", pcm16Audio: oneHundredMillisecondAssistantAudio)), nowMilliseconds: 0)
    }
    for _ in 0..<4 {
        _ = turnCoordinator.handle(.serverEvent(.responseOutputAudioDelta(responseId: "resp_1", itemId: "item_second", pcm16Audio: oneHundredMillisecondAssistantAudio)), nowMilliseconds: 0)
    }
    _ = turnCoordinator.handle(.assistantPlaybackProgressed(playedMilliseconds: 450), nowMilliseconds: 0)
    let interruptCommands = turnCoordinator.handle(.pushToTalkBegan, nowMilliseconds: 5_000)
    check(sentEvents(in: interruptCommands).contains(.conversationItemTruncate(itemId: "item_second", contentIndex: 0, audioEndMilliseconds: 150)), "450 played - 300 from the first item = 150")
}

// MARK: - Coordinator: tool calls

runTest("tool call produces function_call_output then response.create after response.done") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.textTurnSubmitted("where is the save button?"), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseOutputItemAdded(responseId: "resp_1", itemId: "item_fc", itemType: "function_call", functionName: "point_at_screen", callId: "call_1")), nowMilliseconds: 0)

    // Name omitted on purpose: it must be recovered from output_item.added.
    let argumentsDoneCommands = turnCoordinator.handle(.serverEvent(.responseFunctionCallArgumentsDone(responseId: "resp_1", itemId: "item_fc", callId: "call_1", functionName: nil, argumentsJSON: #"{"x":1,"y":2,"label":"Save","screen":1}"#)), nowMilliseconds: 0)
    check(argumentsDoneCommands == [.executeToolCall(RealtimeToolCall(callId: "call_1", functionName: "point_at_screen", argumentsJSON: #"{"x":1,"y":2,"label":"Save","screen":1}"#))], "asks the caller to run the tool")

    let toolCompletedCommands = turnCoordinator.handle(.toolCallCompleted(callId: "call_1", output: "ok"), nowMilliseconds: 0)
    check(sentEvents(in: toolCompletedCommands).isEmpty, "output held while the calling response is still in flight")

    let doneCommands = turnCoordinator.handle(.serverEvent(.responseDone(responseId: "resp_1", status: "completed")), nowMilliseconds: 0)
    check(sentEvents(in: doneCommands) == [.conversationItemCreate(.functionCallOutput(callId: "call_1", output: "ok")), .responseCreate], "function_call_output then response.create")
    check(turnCoordinator.state == .thinking, "thinking while the follow-up runs")
}

runTest("tool completed when idle is sent immediately") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    let toolCompletedCommands = turnCoordinator.handle(.toolCallCompleted(callId: "call_9", output: "copied"), nowMilliseconds: 0)
    check(sentEvents(in: toolCompletedCommands) == [.conversationItemCreate(.functionCallOutput(callId: "call_9", output: "copied")), .responseCreate], "output + create when nothing in flight")
}

runTest("assistant transcript streams and finishes") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .pushToTalk)
    _ = turnCoordinator.handle(.textTurnSubmitted("hi"), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.screenshotAttachmentFinished(contentParts: []), nowMilliseconds: 0)
    _ = turnCoordinator.handle(.serverEvent(.responseCreated(responseId: "resp_1")), nowMilliseconds: 0)
    let firstDelta = turnCoordinator.handle(.serverEvent(.responseOutputAudioTranscriptDelta(responseId: "resp_1", itemId: "item_a", delta: "Hi ")), nowMilliseconds: 0)
    let secondDelta = turnCoordinator.handle(.serverEvent(.responseOutputAudioTranscriptDelta(responseId: "resp_1", itemId: "item_a", delta: "there")), nowMilliseconds: 0)
    check(firstDelta == [.updateAssistantTranscript("Hi ")] && secondDelta == [.updateAssistantTranscript("Hi there")], "accumulates deltas")
    let doneCommands = turnCoordinator.handle(.serverEvent(.responseDone(responseId: "resp_1", status: "completed")), nowMilliseconds: 0)
    check(doneCommands.contains(.assistantTurnFinished(transcript: "Hi there")), "reports the final transcript")
}

runTest("connection closed resets to disconnected and reports error") {
    var turnCoordinator = makeConnectedCoordinator(listeningMode: .alwaysOn)
    driveToAssistantSpeaking(&turnCoordinator)
    let closedCommands = turnCoordinator.handle(.connectionClosed(errorMessage: "socket closed"), nowMilliseconds: 0)
    check(closedCommands == [.stopAssistantPlayback, .reportError("socket closed")], "stops playback and reports")
    check(turnCoordinator.state == .disconnected, "disconnected")
    check(!turnCoordinator.isMicrophoneStreamingActive, "mic streaming off")
}

// MARK: - Summary

let totalCheckCount = passedCheckCount + failedCheckDescriptions.count
for failedCheckDescription in failedCheckDescriptions {
    print("FAIL \(failedCheckDescription)")
}
print("realtime logic tests: \(passedCheckCount)/\(totalCheckCount) checks passed")
exit(failedCheckDescriptions.isEmpty ? 0 : 1)
