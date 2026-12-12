//
//  RealtimeSessionClient.swift
//  leanring-buddy
//
//  WebSocket transport for one OpenAI Realtime session. It knows how to mint
//  an ephemeral key through the worker, open the socket, send client events
//  in order and deliver decoded server events. Turn-taking decisions live in
//  RealtimeTurnCoordinator, not here.
//

import Foundation

/// Response of the worker's `POST /realtime/session`.
struct RealtimeEphemeralSession: Decodable {
    let clientSecret: String
    let expiresAt: Int?
    let model: String

    private enum CodingKeys: String, CodingKey {
        case clientSecret = "client_secret"
        case expiresAt = "expires_at"
        case model
    }
}

@MainActor
final class RealtimeSessionClient {

    enum SessionClientError: LocalizedError {
        case workerRequestFailed(statusCode: Int, responseBody: String)
        case invalidWorkerResponse
        case invalidRealtimeURL
        case planLimitReached

        var errorDescription: String? {
            switch self {
            case .workerRequestFailed(let statusCode, let responseBody):
                return "Couldn't start a voice session (worker returned \(statusCode)): \(responseBody.prefix(200))"
            case .invalidWorkerResponse:
                return "The worker returned an unexpected voice session response."
            case .invalidRealtimeURL:
                return "Couldn't build the realtime connection URL."
            case .planLimitReached:
                return "Plan limit reached. Upgrade to keep talking."
            }
        }
    }

    /// One long-lived URLSession shared by every realtime socket. Creating and
    /// invalidating a session per connection corrupts the OS connection pool
    /// (the same lesson as the AssemblyAI provider; see AGENTS.md).
    private static let sharedWebSocketURLSession = URLSession(configuration: .default)

    /// Delivered on the main actor, in socket order.
    var onServerEvent: ((RealtimeServerEvent) -> Void)?
    /// Called once when the socket closes for any reason other than `disconnect()`.
    var onConnectionClosed: ((Error?) -> Void)?

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveLoopTask: Task<Void, Never>?

    // MARK: - Minting

    /// Asks the worker for a short-lived client secret; the real OpenAI key
    /// never leaves the worker.
    static func mintEphemeralSession(voice: String) async throws -> RealtimeEphemeralSession {
        guard let mintURL = URL(string: "\(AppBundleConfiguration.workerBaseURL)/realtime/session") else {
            throw SessionClientError.invalidRealtimeURL
        }
        var mintRequest = URLRequest(url: mintURL)
        mintRequest.httpMethod = "POST"
        mintRequest.timeoutInterval = 15
        mintRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AppBundleConfiguration.applyWorkerAuthentication(to: &mintRequest)
        mintRequest.httpBody = try JSONSerialization.data(withJSONObject: ["voice": voice])

        let (responseData, urlResponse) = try await URLSession.shared.data(for: mintRequest)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw SessionClientError.invalidWorkerResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            // 402 = the plan's allowance is used up: open the paywall and
            // fail with a short message instead of the raw worker body.
            if PlanController.shared.handleWorkerResponse(statusCode: httpResponse.statusCode, responseBody: responseData) {
                throw SessionClientError.planLimitReached
            }
            throw SessionClientError.workerRequestFailed(
                statusCode: httpResponse.statusCode,
                responseBody: String(decoding: responseData, as: UTF8.self)
            )
        }
        do {
            return try JSONDecoder().decode(RealtimeEphemeralSession.self, from: responseData)
        } catch {
            throw SessionClientError.invalidWorkerResponse
        }
    }

    // MARK: - Connection

    /// Opens the socket and starts the receive loop. The server's first
    /// message is `session.created`; callers treat that as "connected".
    func connect(ephemeralClientSecret: String, model: String) throws {
        disconnect()

        var urlComponents = URLComponents(string: "wss://api.openai.com/v1/realtime")
        urlComponents?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let realtimeURL = urlComponents?.url else {
            throw SessionClientError.invalidRealtimeURL
        }

        var webSocketRequest = URLRequest(url: realtimeURL)
        webSocketRequest.setValue("Bearer \(ephemeralClientSecret)", forHTTPHeaderField: "Authorization")

        let webSocketTask = Self.sharedWebSocketURLSession.webSocketTask(with: webSocketRequest)
        // Server frames (e.g. long transcripts) can exceed the 1 MB default.
        webSocketTask.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = webSocketTask
        webSocketTask.resume()

        receiveLoopTask = Task { [weak self] in
            await self?.runReceiveLoop(for: webSocketTask)
        }
    }

    /// Closes the socket without firing `onConnectionClosed`.
    func disconnect() {
        let closingWebSocketTask = webSocketTask
        webSocketTask = nil
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        closingWebSocketTask?.cancel(with: .normalClosure, reason: nil)
    }

    var isConnected: Bool {
        return webSocketTask != nil
    }

    // MARK: - Sending

    /// Encodes and sends one client event. Uses the completion-handler send
    /// because it enqueues synchronously, which keeps events in call order
    /// (commit must reach the server before its response.create).
    func send(_ clientEvent: RealtimeClientEvent) {
        guard let webSocketTask else { return }
        let encodedEventJSON: String
        do {
            encodedEventJSON = try clientEvent.encodedJSONString()
        } catch {
            print("❌ RealtimeSessionClient: failed to encode \(clientEvent.eventType): \(error)")
            return
        }

        let sentEventType = clientEvent.eventType
        webSocketTask.send(.string(encodedEventJSON)) { @Sendable sendError in
            if let sendError {
                print("❌ RealtimeSessionClient: send \(sentEventType) failed: \(sendError.localizedDescription)")
            }
        }
    }

    // MARK: - Receiving

    private func runReceiveLoop(for listeningWebSocketTask: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            let receivedMessage: URLSessionWebSocketTask.Message
            do {
                receivedMessage = try await listeningWebSocketTask.receive()
            } catch {
                // Only report closures of the socket we still own; a
                // deliberate disconnect() has already cleared webSocketTask.
                if webSocketTask === listeningWebSocketTask {
                    webSocketTask = nil
                    receiveLoopTask = nil
                    onConnectionClosed?(error)
                }
                return
            }

            guard webSocketTask === listeningWebSocketTask else { return }

            let messageData: Data
            switch receivedMessage {
            case .string(let messageText):
                messageData = Data(messageText.utf8)
            case .data(let binaryMessageData):
                messageData = binaryMessageData
            @unknown default:
                continue
            }

            do {
                let serverEvent = try RealtimeServerEvent.decode(fromJSONData: messageData)
                onServerEvent?(serverEvent)
            } catch {
                // A malformed event shouldn't take the whole session down.
                print("⚠️ RealtimeSessionClient: ignoring undecodable event: \(error)")
            }
        }
    }
}
