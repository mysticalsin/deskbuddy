//
//  LiveLessonProviders.swift
//  leanring-buddy
//
//  The two `LiveLessonModelProvider`s (Foundation only):
//
//  - `WorkerAnthropicLessonProvider` POSTs the author request to the worker's
//    `/agent/anthropic/v1/messages` and relays the streamed response (SSE)
//    line by line, blank lines included (they separate SSE events). The
//    worker holds the API key; the app only adds its usual worker auth headers
//    through `configureRequest`. A non-2xx status throws with the worker's
//    error text and calls `onNonSuccessResponse` (the 402 paywall hook).
//
//  - `LiveLessonFixtureProvider` plays a hand-written lesson program back as an
//    SSE stream in small pieces with small delays, so a bundled sample runs
//    through exactly the same path as a model-authored lesson, with no key.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated struct WorkerAnthropicLessonProvider: LiveLessonModelProvider {
    static let messagesPath = "agent/anthropic/v1/messages"

    let workerBaseURL: URL
    /// Adds the worker auth headers (app token and/or the signed-in user's bearer).
    let configureRequest: @Sendable (inout URLRequest) -> Void
    /// Called with the HTTP status and body of a failed request.
    let onNonSuccessResponse: (@Sendable (Int, Data) -> Void)?
    var requestTimeoutSeconds: TimeInterval = 120

    func streamResponseChunks(requestBody: Data) -> AsyncThrowingStream<String, Error> {
        let provider = self
        return AsyncThrowingStream { continuation in
            let streamingTask = Task {
                do {
                    var request = URLRequest(url: provider.workerBaseURL.appendingPathComponent(Self.messagesPath))
                    request.httpMethod = "POST"
                    request.timeoutInterval = provider.requestTimeoutSeconds
                    request.setValue("application/json", forHTTPHeaderField: "content-type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "accept")
                    request.httpBody = requestBody
                    provider.configureRequest(&request)

                    let (responseBytes, response) = try await URLSession(configuration: .ephemeral).bytes(for: request)
                    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(statusCode) else {
                        // An error body is small JSON; read a little of it for the message.
                        var errorBodyBytes: [UInt8] = []
                        for try await byte in responseBytes {
                            errorBodyBytes.append(byte)
                            if errorBodyBytes.count >= 4096 { break }
                        }
                        let errorBodyText = String(decoding: errorBodyBytes, as: UTF8.self)
                        provider.onNonSuccessResponse?(statusCode, Data(errorBodyBytes))
                        throw LiveLessonAuthorError(message: "The lesson service answered \(statusCode). \(errorBodyText.prefix(200))")
                    }

                    // Whole lines, each with its "\n", so blank separator lines survive.
                    var lineBytes: [UInt8] = []
                    for try await byte in responseBytes {
                        if byte == 10 {
                            continuation.yield(String(decoding: lineBytes, as: UTF8.self) + "\n")
                            lineBytes.removeAll(keepingCapacity: true)
                        } else {
                            lineBytes.append(byte)
                        }
                    }
                    if !lineBytes.isEmpty { continuation.yield(String(decoding: lineBytes, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in streamingTask.cancel() }
        }
    }
}

nonisolated struct LiveLessonFixtureProvider: LiveLessonModelProvider {
    let programText: String
    var characterCountPerChunk = 40
    var delayBetweenChunksNanoseconds: UInt64 = 25_000_000

    func streamResponseChunks(requestBody: Data) -> AsyncThrowingStream<String, Error> {
        let sseChunks = LiveLessonFixtureStream.sseChunks(fromProgramText: programText, characterCountPerChunk: characterCountPerChunk)
        let delayNanoseconds = delayBetweenChunksNanoseconds
        return AsyncThrowingStream { continuation in
            let playbackTask = Task {
                for sseChunk in sseChunks {
                    if Task.isCancelled { break }
                    continuation.yield(sseChunk)
                    try? await Task.sleep(nanoseconds: delayNanoseconds)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in playbackTask.cancel() }
        }
    }
}
