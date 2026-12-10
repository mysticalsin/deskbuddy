//
//  AgentHarnessClient.swift
//  leanring-buddy
//
//  HTTP client for the local agent harness: /turn, /steer, /cancel, /answer,
//  /prewarm and the /events long poll. Every request asks
//  `AgentHarnessProcess.ensureRunning()` for the current connection, so a
//  harness that crashed and came back on a new port is picked up without
//  the caller noticing. `eventStream(jobID:startingAfter:)` wraps the long
//  poll in an AsyncStream that reconnects with backoff until cancelled.
//

import Foundation

@MainActor
final class AgentHarnessClient {

    enum HarnessClientError: LocalizedError {
        case httpStatus(statusCode: Int, responseBody: String)
        case harnessRejectedTurn
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .httpStatus(let statusCode, let responseBody):
                return "The agent helper returned \(statusCode): \(responseBody.prefix(200))"
            case .harnessRejectedTurn:
                return "The agent helper didn't accept the job."
            case .invalidResponse:
                return "The agent helper sent an unexpected response."
            }
        }
    }

    /// Long-poll wait the harness honours, in milliseconds.
    static let eventsLongPollWaitMilliseconds = 25_000
    static let maximumReconnectDelaySeconds: Double = 10

    private let harnessProcess: AgentHarnessProcess

    /// One session for every harness request. The request timeout sits well
    /// above the 25 s long poll so a quiet job is not mistaken for a dead one.
    private let harnessURLSession: URLSession = {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 45
        sessionConfiguration.timeoutIntervalForResource = 120
        sessionConfiguration.waitsForConnectivity = false
        return URLSession(configuration: sessionConfiguration)
    }()

    init(harnessProcess: AgentHarnessProcess) {
        self.harnessProcess = harnessProcess
    }

    // MARK: - Endpoints

    func startTurn(_ turnRequest: AgentHarnessTurnRequest) async throws -> AgentHarnessTurnResponse {
        let responseData = try await sendRequest(method: "POST", path: "/turn", jsonBody: turnRequest)
        guard let turnResponse = try? JSONDecoder().decode(AgentHarnessTurnResponse.self, from: responseData) else {
            throw HarnessClientError.invalidResponse
        }
        guard turnResponse.ok else {
            throw HarnessClientError.harnessRejectedTurn
        }
        return turnResponse
    }

    func steer(_ steerRequest: AgentHarnessSteerRequest) async throws {
        _ = try await sendRequest(method: "POST", path: "/steer", jsonBody: steerRequest)
    }

    func cancel(jobID: String) async throws {
        _ = try await sendRequest(method: "POST", path: "/cancel", jsonBody: AgentHarnessCancelRequest(job: jobID))
    }

    func answer(_ answerRequest: AgentHarnessAnswerRequest) async throws {
        _ = try await sendRequest(method: "POST", path: "/answer", jsonBody: answerRequest)
    }

    /// Lets the harness warm its model connection before the first job.
    func prewarm() async throws {
        _ = try await sendRequest(method: "POST", path: "/prewarm", jsonBody: [String: String]())
    }

    func fetchEvents(jobID: String, after afterSequenceNumber: Int, waitMilliseconds: Int) async throws -> AgentHarnessEventsResponse {
        let responseData = try await sendRequest(
            method: "GET",
            path: "/events",
            queryItems: [
                URLQueryItem(name: "job", value: jobID),
                URLQueryItem(name: "after", value: String(afterSequenceNumber)),
                URLQueryItem(name: "wait", value: String(waitMilliseconds)),
            ],
            jsonBody: Optional<[String: String]>.none
        )
        guard let eventsResponse = try? JSONDecoder().decode(AgentHarnessEventsResponse.self, from: responseData) else {
            throw HarnessClientError.invalidResponse
        }
        return eventsResponse
    }

    // MARK: - Event stream

    /// Events for one job, in sequence order, starting after
    /// `startingAfter`. Network or harness errors are retried with backoff
    /// (1, 2, 4 … 10 s); the stream only ends when its consumer stops
    /// iterating (which cancels the poll).
    func eventStream(jobID: String, startingAfter initialSequenceNumber: Int) -> AsyncStream<AgentHarnessEvent> {
        AsyncStream { continuation in
            let longPollTask = Task { [weak self] in
                var eventCursor = initialSequenceNumber
                var consecutiveFailureCount = 0

                while !Task.isCancelled {
                    guard let self else { break }
                    do {
                        let eventsResponse = try await self.fetchEvents(
                            jobID: jobID,
                            after: eventCursor,
                            waitMilliseconds: Self.eventsLongPollWaitMilliseconds
                        )
                        consecutiveFailureCount = 0
                        let newEvents = eventsResponse.events
                            .filter { $0.sequenceNumber > eventCursor }
                            .sorted { $0.sequenceNumber < $1.sequenceNumber }
                        for newEvent in newEvents {
                            continuation.yield(newEvent)
                            eventCursor = newEvent.sequenceNumber
                        }
                        if newEvents.isEmpty {
                            // Guards against a harness that answers an empty
                            // poll immediately instead of waiting.
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                    } catch {
                        if Task.isCancelled { break }
                        consecutiveFailureCount += 1
                        let reconnectDelaySeconds = min(
                            pow(2.0, Double(min(consecutiveFailureCount - 1, 6))),
                            Self.maximumReconnectDelaySeconds
                        )
                        print("🧰 Agent events for \(jobID) failed (\(error.localizedDescription)); retrying in \(Int(reconnectDelaySeconds)) s")
                        try? await Task.sleep(for: .seconds(reconnectDelaySeconds))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                longPollTask.cancel()
            }
        }
    }

    // MARK: - Transport

    private func sendRequest<RequestBody: Encodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        jsonBody: RequestBody?
    ) async throws -> Data {
        let harnessConnection = try await harnessProcess.ensureRunning()

        var urlComponents = URLComponents(url: harnessConnection.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !queryItems.isEmpty {
            urlComponents?.queryItems = queryItems
        }
        guard let requestURL = urlComponents?.url else {
            throw HarnessClientError.invalidResponse
        }

        var urlRequest = URLRequest(url: requestURL)
        urlRequest.httpMethod = method
        urlRequest.setValue("Bearer \(harnessConnection.bearerToken)", forHTTPHeaderField: "Authorization")
        if let jsonBody {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(jsonBody)
        }

        let (responseData, urlResponse) = try await harnessURLSession.data(for: urlRequest)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw HarnessClientError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw HarnessClientError.httpStatus(
                statusCode: httpResponse.statusCode,
                responseBody: String(data: responseData, encoding: .utf8) ?? ""
            )
        }
        return responseData
    }
}
