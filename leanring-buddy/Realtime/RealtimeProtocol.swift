//
//  RealtimeProtocol.swift
//  leanring-buddy
//
//  Pure Codable models for the subset of the OpenAI Realtime (GA) WebSocket
//  protocol Deskbuddy uses. No AppKit / AVFoundation here so the standalone
//  logic tests in tools/logic-tests/realtime can compile this file directly.
//
//  Every type is explicitly `nonisolated` because the app target defaults to
//  MainActor isolation, while these values are created and decoded on
//  background threads (audio taps, WebSocket receive loops) as well.
//

import Foundation

// MARK: - Generic JSON value (tool parameter schemas)

/// A minimal JSON value so tool parameter schemas can be described in Swift
/// and encoded verbatim into `session.update`.
nonisolated enum RealtimeJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: RealtimeJSONValue])
    case array([RealtimeJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let singleValueContainer = try decoder.singleValueContainer()
        if singleValueContainer.decodeNil() {
            self = .null
        } else if let boolValue = try? singleValueContainer.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let numberValue = try? singleValueContainer.decode(Double.self) {
            self = .number(numberValue)
        } else if let stringValue = try? singleValueContainer.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? singleValueContainer.decode([RealtimeJSONValue].self) {
            self = .array(arrayValue)
        } else {
            self = .object(try singleValueContainer.decode([String: RealtimeJSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var singleValueContainer = encoder.singleValueContainer()
        switch self {
        case .string(let stringValue): try singleValueContainer.encode(stringValue)
        case .number(let numberValue): try singleValueContainer.encode(numberValue)
        case .bool(let boolValue): try singleValueContainer.encode(boolValue)
        case .object(let objectValue): try singleValueContainer.encode(objectValue)
        case .array(let arrayValue): try singleValueContainer.encode(arrayValue)
        case .null: try singleValueContainer.encodeNil()
        }
    }
}

// MARK: - Session configuration

/// The Realtime API's input/output PCM format: 16-bit little-endian mono at 24 kHz.
nonisolated enum RealtimeAudioFormat {
    static let sampleRate = 24_000
    /// 24,000 samples/s × 2 bytes per sample = 48 bytes per millisecond.
    static let bytesPerMillisecond = 48

    static func durationInMilliseconds(ofPCM16ByteCount pcm16ByteCount: Int) -> Int {
        return pcm16ByteCount / bytesPerMillisecond
    }
}

nonisolated enum RealtimeTurnDetection: Equatable, Sendable {
    /// Energy-based server VAD. `createResponse` and `interruptResponse` are
    /// always sent as false: the turn coordinator decides when to answer and
    /// when user speech is long enough to interrupt (client barge-in gate).
    case serverVoiceActivityDetection(threshold: Double, prefixPaddingMilliseconds: Int, silenceDurationMilliseconds: Int)
    /// Model-based end-of-turn detection ("low" / "medium" / "high" / "auto").
    case semanticVoiceActivityDetection(eagerness: String)
    /// Push-to-talk: no server turn detection; the client commits the buffer itself.
    case disabledForPushToTalk
}

nonisolated struct RealtimeFunctionTool: Equatable, Sendable {
    let name: String
    let description: String
    /// JSON Schema for the function arguments.
    let parametersSchema: RealtimeJSONValue
}

nonisolated struct RealtimeSessionConfiguration: Equatable, Sendable {
    var instructions: String
    var voice: String
    var turnDetection: RealtimeTurnDetection
    /// Model used to transcribe the user's audio (nil disables input transcription).
    var inputTranscriptionModel: String?
    var tools: [RealtimeFunctionTool]
    /// Playback speed of the assistant's voice (the "Speech speed" setting).
    /// Nil or 1.0 leaves the server default.
    var voiceSpeed: Double? = nil
}

// MARK: - Conversation items

nonisolated enum RealtimeUserContentPart: Equatable, Sendable {
    case inputText(String)
    /// A `data:image/jpeg;base64,...` URL.
    case inputImage(dataURL: String)

    static func jpegDataURL(fromJPEGData jpegData: Data) -> String {
        return "data:image/jpeg;base64," + jpegData.base64EncodedString()
    }
}

nonisolated enum RealtimeConversationItem: Equatable, Sendable {
    case userMessage(contentParts: [RealtimeUserContentPart])
    case functionCallOutput(callId: String, output: String)
}

// MARK: - Client events

nonisolated enum RealtimeClientEvent: Equatable, Sendable {
    case sessionUpdate(RealtimeSessionConfiguration)
    case inputAudioBufferAppend(pcm16Audio: Data)
    case inputAudioBufferCommit
    case inputAudioBufferClear
    case conversationItemCreate(RealtimeConversationItem)
    case conversationItemTruncate(itemId: String, contentIndex: Int, audioEndMilliseconds: Int)
    case responseCreate
    case responseCancel

    var eventType: String {
        switch self {
        case .sessionUpdate: return "session.update"
        case .inputAudioBufferAppend: return "input_audio_buffer.append"
        case .inputAudioBufferCommit: return "input_audio_buffer.commit"
        case .inputAudioBufferClear: return "input_audio_buffer.clear"
        case .conversationItemCreate: return "conversation.item.create"
        case .conversationItemTruncate: return "conversation.item.truncate"
        case .responseCreate: return "response.create"
        case .responseCancel: return "response.cancel"
        }
    }

    /// Builds the JSON object for this event. Built as a RealtimeJSONValue
    /// tree (rather than nested Encodable structs) so the wire shape is
    /// readable in one place and `turn_detection: null` is emitted explicitly.
    var jsonValue: RealtimeJSONValue {
        var eventObject: [String: RealtimeJSONValue] = ["type": .string(eventType)]

        switch self {
        case .sessionUpdate(let sessionConfiguration):
            eventObject["session"] = Self.sessionJSONValue(for: sessionConfiguration)
        case .inputAudioBufferAppend(let pcm16Audio):
            eventObject["audio"] = .string(pcm16Audio.base64EncodedString())
        case .inputAudioBufferCommit, .inputAudioBufferClear, .responseCreate, .responseCancel:
            break
        case .conversationItemCreate(let conversationItem):
            eventObject["item"] = Self.itemJSONValue(for: conversationItem)
        case .conversationItemTruncate(let itemId, let contentIndex, let audioEndMilliseconds):
            eventObject["item_id"] = .string(itemId)
            eventObject["content_index"] = .number(Double(contentIndex))
            eventObject["audio_end_ms"] = .number(Double(audioEndMilliseconds))
        }

        return .object(eventObject)
    }

    func encodedJSONString() throws -> String {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encodedData = try jsonEncoder.encode(jsonValue)
        return String(decoding: encodedData, as: UTF8.self)
    }

    private static func sessionJSONValue(for sessionConfiguration: RealtimeSessionConfiguration) -> RealtimeJSONValue {
        let pcmFormat: RealtimeJSONValue = .object([
            "type": .string("audio/pcm"),
            "rate": .number(Double(RealtimeAudioFormat.sampleRate))
        ])

        var audioInputObject: [String: RealtimeJSONValue] = [
            "format": pcmFormat,
            "turn_detection": turnDetectionJSONValue(for: sessionConfiguration.turnDetection)
        ]
        if let inputTranscriptionModel = sessionConfiguration.inputTranscriptionModel {
            audioInputObject["transcription"] = .object(["model": .string(inputTranscriptionModel)])
        }

        var audioOutputObject: [String: RealtimeJSONValue] = [
            "format": pcmFormat,
            "voice": .string(sessionConfiguration.voice)
        ]
        if let voiceSpeed = sessionConfiguration.voiceSpeed, voiceSpeed != 1.0 {
            audioOutputObject["speed"] = .number(voiceSpeed)
        }

        let toolValues: [RealtimeJSONValue] = sessionConfiguration.tools.map { functionTool in
            .object([
                "type": .string("function"),
                "name": .string(functionTool.name),
                "description": .string(functionTool.description),
                "parameters": functionTool.parametersSchema
            ])
        }

        return .object([
            "type": .string("realtime"),
            "instructions": .string(sessionConfiguration.instructions),
            "output_modalities": .array([.string("audio")]),
            "audio": .object([
                "input": .object(audioInputObject),
                "output": .object(audioOutputObject)
            ]),
            "tools": .array(toolValues),
            "tool_choice": .string("auto")
        ])
    }

    private static func turnDetectionJSONValue(for turnDetection: RealtimeTurnDetection) -> RealtimeJSONValue {
        switch turnDetection {
        case .serverVoiceActivityDetection(let threshold, let prefixPaddingMilliseconds, let silenceDurationMilliseconds):
            return .object([
                "type": .string("server_vad"),
                "threshold": .number(threshold),
                "prefix_padding_ms": .number(Double(prefixPaddingMilliseconds)),
                "silence_duration_ms": .number(Double(silenceDurationMilliseconds)),
                "create_response": .bool(false),
                "interrupt_response": .bool(false)
            ])
        case .semanticVoiceActivityDetection(let eagerness):
            return .object([
                "type": .string("semantic_vad"),
                "eagerness": .string(eagerness),
                "create_response": .bool(false),
                "interrupt_response": .bool(false)
            ])
        case .disabledForPushToTalk:
            return .null
        }
    }

    private static func itemJSONValue(for conversationItem: RealtimeConversationItem) -> RealtimeJSONValue {
        switch conversationItem {
        case .userMessage(let contentParts):
            let contentValues: [RealtimeJSONValue] = contentParts.map { contentPart in
                switch contentPart {
                case .inputText(let text):
                    return .object(["type": .string("input_text"), "text": .string(text)])
                case .inputImage(let dataURL):
                    return .object(["type": .string("input_image"), "image_url": .string(dataURL)])
                }
            }
            return .object([
                "type": .string("message"),
                "role": .string("user"),
                "content": .array(contentValues)
            ])
        case .functionCallOutput(let callId, let output):
            return .object([
                "type": .string("function_call_output"),
                "call_id": .string(callId),
                "output": .string(output)
            ])
        }
    }
}

// MARK: - Server events

nonisolated struct RealtimeServerError: Equatable, Sendable {
    let type: String?
    let code: String?
    let message: String
}

nonisolated enum RealtimeServerEvent: Equatable, Sendable {
    case sessionCreated(sessionId: String?)
    case sessionUpdated
    case inputAudioBufferSpeechStarted(audioStartMilliseconds: Int?, itemId: String?)
    case inputAudioBufferSpeechStopped(audioEndMilliseconds: Int?, itemId: String?)
    case inputAudioBufferCommitted(itemId: String?)
    case inputAudioTranscriptionCompleted(itemId: String?, transcript: String)
    case responseCreated(responseId: String)
    case responseOutputItemAdded(responseId: String?, itemId: String?, itemType: String?, functionName: String?, callId: String?)
    case responseOutputAudioDelta(responseId: String?, itemId: String, pcm16Audio: Data)
    case responseOutputAudioTranscriptDelta(responseId: String?, itemId: String?, delta: String)
    case responseOutputAudioTranscriptDone(responseId: String?, itemId: String?, transcript: String)
    case responseFunctionCallArgumentsDone(responseId: String?, itemId: String?, callId: String, functionName: String?, argumentsJSON: String)
    case responseDone(responseId: String?, status: String?)
    case error(RealtimeServerError)
    /// Any event type Deskbuddy does not act on (rate_limits.updated,
    /// conversation.item.added, future events, …). Tolerated, never fatal.
    case unknown(type: String)

    enum DecodingFailure: Error, Equatable {
        case missingEventType
        case malformedPayload(eventType: String)
    }

    /// Decodes one WebSocket text frame. Unknown event types return
    /// `.unknown`; a known type whose payload is malformed throws so the
    /// caller can log it and carry on.
    static func decode(fromJSONData jsonData: Data) throws -> RealtimeServerEvent {
        let jsonDecoder = JSONDecoder()
        guard let envelope = try? jsonDecoder.decode(EventTypeEnvelope.self, from: jsonData) else {
            throw DecodingFailure.missingEventType
        }

        do {
            return try decodeKnownEvent(eventType: envelope.type, jsonData: jsonData, jsonDecoder: jsonDecoder)
        } catch let decodingFailure as DecodingFailure {
            throw decodingFailure
        } catch {
            throw DecodingFailure.malformedPayload(eventType: envelope.type)
        }
    }

    static func decode(fromJSONString jsonString: String) throws -> RealtimeServerEvent {
        return try decode(fromJSONData: Data(jsonString.utf8))
    }

    private static func decodeKnownEvent(eventType: String, jsonData: Data, jsonDecoder: JSONDecoder) throws -> RealtimeServerEvent {
        switch eventType {
        case "session.created":
            let payload = try jsonDecoder.decode(SessionPayload.self, from: jsonData)
            return .sessionCreated(sessionId: payload.session?.id)
        case "session.updated":
            return .sessionUpdated
        case "input_audio_buffer.speech_started":
            let payload = try jsonDecoder.decode(SpeechBoundaryPayload.self, from: jsonData)
            return .inputAudioBufferSpeechStarted(audioStartMilliseconds: payload.audio_start_ms, itemId: payload.item_id)
        case "input_audio_buffer.speech_stopped":
            let payload = try jsonDecoder.decode(SpeechBoundaryPayload.self, from: jsonData)
            return .inputAudioBufferSpeechStopped(audioEndMilliseconds: payload.audio_end_ms, itemId: payload.item_id)
        case "input_audio_buffer.committed":
            let payload = try jsonDecoder.decode(SpeechBoundaryPayload.self, from: jsonData)
            return .inputAudioBufferCommitted(itemId: payload.item_id)
        case "conversation.item.input_audio_transcription.completed":
            let payload = try jsonDecoder.decode(InputTranscriptionPayload.self, from: jsonData)
            return .inputAudioTranscriptionCompleted(itemId: payload.item_id, transcript: payload.transcript)
        case "response.created":
            let payload = try jsonDecoder.decode(ResponseEnvelopePayload.self, from: jsonData)
            return .responseCreated(responseId: payload.response.id ?? "")
        case "response.output_item.added":
            let payload = try jsonDecoder.decode(OutputItemPayload.self, from: jsonData)
            return .responseOutputItemAdded(
                responseId: payload.response_id,
                itemId: payload.item.id,
                itemType: payload.item.type,
                functionName: payload.item.name,
                callId: payload.item.call_id
            )
        // The beta protocol named the audio events without "output_"; accepting
        // both costs nothing and keeps a model/endpoint change from going silent.
        case "response.output_audio.delta", "response.audio.delta":
            let payload = try jsonDecoder.decode(DeltaPayload.self, from: jsonData)
            guard let itemId = payload.item_id,
                  let decodedAudio = Data(base64Encoded: payload.delta) else {
                throw DecodingFailure.malformedPayload(eventType: eventType)
            }
            return .responseOutputAudioDelta(responseId: payload.response_id, itemId: itemId, pcm16Audio: decodedAudio)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            let payload = try jsonDecoder.decode(DeltaPayload.self, from: jsonData)
            return .responseOutputAudioTranscriptDelta(responseId: payload.response_id, itemId: payload.item_id, delta: payload.delta)
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            let payload = try jsonDecoder.decode(TranscriptDonePayload.self, from: jsonData)
            return .responseOutputAudioTranscriptDone(responseId: payload.response_id, itemId: payload.item_id, transcript: payload.transcript)
        case "response.function_call_arguments.done":
            let payload = try jsonDecoder.decode(FunctionCallArgumentsDonePayload.self, from: jsonData)
            return .responseFunctionCallArgumentsDone(
                responseId: payload.response_id,
                itemId: payload.item_id,
                callId: payload.call_id,
                functionName: payload.name,
                argumentsJSON: payload.arguments
            )
        case "response.done":
            let payload = try jsonDecoder.decode(ResponseEnvelopePayload.self, from: jsonData)
            return .responseDone(responseId: payload.response.id, status: payload.response.status)
        case "error":
            let payload = try jsonDecoder.decode(ErrorPayload.self, from: jsonData)
            return .error(RealtimeServerError(
                type: payload.error.type,
                code: payload.error.code,
                message: payload.error.message ?? "Unknown realtime error"
            ))
        default:
            return .unknown(type: eventType)
        }
    }

    // Wire payloads keep the API's snake_case names so they map 1:1 to the docs.
    private struct EventTypeEnvelope: Decodable { let type: String }
    private struct SessionPayload: Decodable {
        struct Session: Decodable { let id: String? }
        let session: Session?
    }
    private struct SpeechBoundaryPayload: Decodable {
        let audio_start_ms: Int?
        let audio_end_ms: Int?
        let item_id: String?
    }
    private struct InputTranscriptionPayload: Decodable {
        let item_id: String?
        let transcript: String
    }
    private struct ResponseEnvelopePayload: Decodable {
        struct Response: Decodable {
            let id: String?
            let status: String?
        }
        let response: Response
    }
    private struct OutputItemPayload: Decodable {
        struct Item: Decodable {
            let id: String?
            let type: String?
            let name: String?
            let call_id: String?
        }
        let response_id: String?
        let item: Item
    }
    private struct DeltaPayload: Decodable {
        let response_id: String?
        let item_id: String?
        let delta: String
    }
    private struct TranscriptDonePayload: Decodable {
        let response_id: String?
        let item_id: String?
        let transcript: String
    }
    private struct FunctionCallArgumentsDonePayload: Decodable {
        let response_id: String?
        let item_id: String?
        let call_id: String
        let name: String?
        let arguments: String
    }
    private struct ErrorPayload: Decodable {
        struct ErrorBody: Decodable {
            let type: String?
            let code: String?
            let message: String?
        }
        let error: ErrorBody
    }
}
