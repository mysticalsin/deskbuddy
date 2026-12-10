//
//  AgentHarnessProtocol.swift
//  leanring-buddy
//
//  Pure (Foundation-only) Codable models for the local agent harness: the
//  Bun process that runs background jobs. Request bodies for /turn, /steer,
//  /cancel and /answer, the /events long-poll response, the `{"ready":true,
//  "port":N}` line the process prints on launch, how to launch it and the
//  restart backoff.
//
//  Event decoding is tolerant on purpose: the harness may add event kinds or
//  fields before the app learns about them, so an unknown kind becomes
//  `.unknown`, missing payload fields become nil, and one malformed event is
//  dropped instead of failing the whole batch.
//
//  Every type is `nonisolated` because the app target defaults to MainActor
//  isolation, and these values are decoded off the main actor and compiled
//  into the logic tests on their own.
//

import Foundation

// MARK: - Launch

/// Where the harness listens and the bearer token every request must carry.
nonisolated struct AgentHarnessConnection: Equatable, Sendable {
    let baseURL: URL
    let bearerToken: String
}

/// The first stdout line of the harness: `{"ready":true,"port":N}`.
nonisolated enum AgentHarnessReadyLineParser {
    private struct ReadyLine: Decodable {
        let ready: Bool?
        let port: Int?
    }

    /// The port from a ready line, or nil when the line is anything else
    /// (a log line, `ready:false`, an out-of-range port, not JSON).
    static func port(fromReadyLine line: String) -> Int? {
        let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedLine.hasPrefix("{"),
              let lineData = trimmedLine.data(using: .utf8),
              let readyLine = try? JSONDecoder().decode(ReadyLine.self, from: lineData),
              readyLine.ready == true,
              let port = readyLine.port,
              port > 0, port <= 65535 else {
            return nil
        }
        return port
    }
}

/// How to start the harness: a compiled binary runs directly, a `.ts` entry
/// point runs through `bun run`.
nonisolated struct AgentHarnessLaunchCommand: Equatable, Sendable {
    let executablePath: String
    let arguments: [String]

    static func resolve(harnessExecutablePath: String, bunExecutablePath: String) -> AgentHarnessLaunchCommand {
        if harnessExecutablePath.lowercased().hasSuffix(".ts") {
            return AgentHarnessLaunchCommand(
                executablePath: bunExecutablePath,
                arguments: ["run", harnessExecutablePath]
            )
        }
        return AgentHarnessLaunchCommand(executablePath: harnessExecutablePath, arguments: [])
    }
}

/// Delay before restarting a crashed harness: 1, 2, 4, 8, 16, then 30 s.
nonisolated enum AgentHarnessRestartBackoff {
    static let maximumDelaySeconds: Double = 30

    /// `restartAttemptNumber` starts at 1 for the first restart.
    static func delaySeconds(forRestartAttemptNumber restartAttemptNumber: Int) -> Double {
        let clampedExponent = min(max(restartAttemptNumber - 1, 0), 10)
        let exponentialDelaySeconds = pow(2.0, Double(clampedExponent))
        return min(exponentialDelaySeconds, maximumDelaySeconds)
    }
}

// MARK: - Requests

/// An MCP server for a turn: exactly one of `url` (Streamable HTTP) or
/// `command` (stdio, started by the harness) is set. `nil` fields are left
/// out of the JSON.
nonisolated struct AgentHarnessMCPServer: Codable, Equatable, Sendable {
    let name: String
    let url: String?
    let headers: [String: String]?
    /// stdio: argv of the server process.
    let command: [String]?
    /// stdio only: merged over the harness's stripped environment.
    let env: [String: String]?
}

extension AgentHarnessMCPServer {
    /// A Streamable HTTP server.
    init(name: String, url: String, headers: [String: String]?) {
        self.init(name: name, url: url, headers: headers, command: nil, env: nil)
    }

    /// A stdio server the harness starts with `command`.
    init(name: String, command: [String], env: [String: String]?) {
        self.init(name: name, url: nil, headers: nil, command: command, env: env)
    }
}

/// A skill the agent may use. The system prompt lists `name — description
/// (path)`; the agent reads the SKILL.md (an absolute path) when it is relevant.
nonisolated struct AgentHarnessSkillReference: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let path: String
}

/// The worker the harness sends model calls through, with the headers it
/// must attach (today `X-App-Token`; later a signed-in session token).
nonisolated struct AgentHarnessWorkerConfiguration: Codable, Equatable, Sendable {
    let base: String
    let authHeaders: [String: String]
}

/// `POST /turn`: starts a job, or a follow-up turn on an existing job.
nonisolated struct AgentHarnessTurnRequest: Codable, Equatable, Sendable {
    let job: String
    let text: String
    /// Data URLs (`data:image/jpeg;base64,…`).
    let images: [String]
    /// Absolute path of the job's workspace folder.
    let workspace: String
    let model: String
    let instructions: String?
    let mcp: [AgentHarnessMCPServer]?
    let worker: AgentHarnessWorkerConfiguration
    let planTool: Bool?
    /// Defaults to `nil` so existing call sites need no change.
    var skills: [AgentHarnessSkillReference]? = nil
}

nonisolated struct AgentHarnessTurnResponse: Codable, Equatable, Sendable {
    let ok: Bool
    /// Poll `/events` after this sequence number to follow the new turn.
    let after: Int?
    let turnRef: String?
}

/// `POST /steer`: extra guidance for a running turn.
nonisolated struct AgentHarnessSteerRequest: Codable, Equatable, Sendable {
    let job: String
    let text: String
    let images: [String]?
}

nonisolated struct AgentHarnessCancelRequest: Codable, Equatable, Sendable {
    let job: String
}

/// `POST /answer`: the user's reply to a `question` event.
nonisolated struct AgentHarnessAnswerRequest: Codable, Equatable, Sendable {
    let job: String
    let questionId: String
    let text: String
}

// MARK: - Events

nonisolated struct AgentHarnessPlanStep: Codable, Equatable, Sendable {
    let title: String
    /// Usually `pending`, `in_progress` or `completed`; kept as text so a new
    /// status never breaks decoding.
    let status: String

    init(title: String, status: String) {
        self.title = title
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case text
        case status
    }

    /// The harness sends each step as `{text, status}`; `title` is still
    /// accepted so older event logs keep decoding.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let stepText = try container.decodeIfPresent(String.self, forKey: .text) {
            title = stepText
        } else {
            title = try container.decode(String.self, forKey: .title)
        }
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "pending"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .text)
        try container.encode(status, forKey: .status)
    }

    var isCompleted: Bool {
        let normalizedStatus = status.lowercased()
        return normalizedStatus == "completed" || normalizedStatus == "done"
    }

    var isInProgress: Bool {
        let normalizedStatus = status.lowercased()
        return normalizedStatus == "in_progress" || normalizedStatus == "inprogress"
            || normalizedStatus == "active" || normalizedStatus == "running"
    }
}

nonisolated enum AgentHarnessToolPhase: String, Codable, Equatable, Sendable {
    case start
    case end
}

nonisolated enum AgentHarnessTurnEndStatus: Equatable, Sendable {
    case done
    case failed
    case cancelled

    /// Anything other than done/cancelled counts as a failure, so a job never
    /// stays "running" after its turn ended.
    init(rawStatus: String?) {
        switch rawStatus?.lowercased() {
        case "done", "completed", "ok": self = .done
        case "cancelled", "canceled": self = .cancelled
        default: self = .failed
        }
    }
}

nonisolated enum AgentHarnessEventKind: Equatable, Sendable {
    case commentary(text: String)
    case thinking(text: String)
    case tool(phase: AgentHarnessToolPhase, name: String, summary: String?)
    case plan(steps: [AgentHarnessPlanStep])
    case compacted
    case question(questionID: String, text: String, options: [String])
    case answer(questionID: String?, text: String?)
    case stats(inputTokens: Int?, outputTokens: Int?)
    case turnEnd(status: AgentHarnessTurnEndStatus, errorMessage: String?)
    case log(message: String?)
    /// A kind this app does not know yet, or a known kind missing a field it
    /// cannot do without (a question without an id, say).
    case unknown(kindName: String)
}

/// One `/events` entry: `seq`, `ts`, `job`, `kind` plus kind-specific fields
/// at the top level.
nonisolated struct AgentHarnessEvent: Decodable, Equatable, Sendable {
    let sequenceNumber: Int
    /// Milliseconds since 1970, as the harness stamps it.
    let timestampMilliseconds: Double?
    let jobID: String?
    let kind: AgentHarnessEventKind

    var timestampDate: Date? {
        timestampMilliseconds.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    init(sequenceNumber: Int, timestampMilliseconds: Double?, jobID: String?, kind: AgentHarnessEventKind) {
        self.sequenceNumber = sequenceNumber
        self.timestampMilliseconds = timestampMilliseconds
        self.jobID = jobID
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case seq, ts, job, kind
        case text, phase, name, summary, steps, questionId, options, choices
        case inputTokens, outputTokens, status, error, message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sequenceNumber = try container.decode(Int.self, forKey: .seq)
        timestampMilliseconds = Self.decodeTimestampMilliseconds(from: container)
        jobID = try? container.decodeIfPresent(String.self, forKey: .job)

        let kindName = (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        let text = try? container.decodeIfPresent(String.self, forKey: .text)

        switch kindName {
        case "commentary":
            kind = .commentary(text: text ?? "")
        case "thinking":
            kind = .thinking(text: text ?? "")
        case "tool":
            let phaseName = (try? container.decodeIfPresent(String.self, forKey: .phase)) ?? ""
            let toolName = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? "tool"
            let summary = try? container.decodeIfPresent(String.self, forKey: .summary)
            if let phase = AgentHarnessToolPhase(rawValue: phaseName) {
                kind = .tool(phase: phase, name: toolName, summary: summary)
            } else {
                kind = .unknown(kindName: kindName)
            }
        case "plan":
            let steps = (try? container.decodeIfPresent([AgentHarnessPlanStep].self, forKey: .steps)) ?? []
            kind = .plan(steps: steps)
        case "compacted":
            kind = .compacted
        case "question":
            let questionID = try? container.decodeIfPresent(String.self, forKey: .questionId)
            // The contract says `options`; the harness build sends `choices`.
            let options = (try? container.decodeIfPresent([String].self, forKey: .options))
                ?? (try? container.decodeIfPresent([String].self, forKey: .choices))
            if let questionID, let questionText = text {
                kind = .question(questionID: questionID, text: questionText, options: options ?? [])
            } else {
                kind = .unknown(kindName: kindName)
            }
        case "answer":
            let questionID = try? container.decodeIfPresent(String.self, forKey: .questionId)
            kind = .answer(questionID: questionID, text: text)
        case "stats":
            let inputTokens = try? container.decodeIfPresent(Int.self, forKey: .inputTokens)
            let outputTokens = try? container.decodeIfPresent(Int.self, forKey: .outputTokens)
            kind = .stats(inputTokens: inputTokens, outputTokens: outputTokens)
        case "turn_end":
            let rawStatus = try? container.decodeIfPresent(String.self, forKey: .status)
            kind = .turnEnd(
                status: AgentHarnessTurnEndStatus(rawStatus: rawStatus),
                errorMessage: Self.decodeErrorMessage(from: container)
            )
        case "log":
            let message = try? container.decodeIfPresent(String.self, forKey: .message)
            kind = .log(message: message ?? text)
        default:
            kind = .unknown(kindName: kindName)
        }
    }

    /// `ts` is normally epoch milliseconds; an ISO-8601 string is accepted too.
    private static func decodeTimestampMilliseconds(from container: KeyedDecodingContainer<CodingKeys>) -> Double? {
        if let numericTimestamp = try? container.decodeIfPresent(Double.self, forKey: .ts) {
            return numericTimestamp
        }
        if let textTimestamp = try? container.decodeIfPresent(String.self, forKey: .ts) {
            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsedDate = isoFormatter.date(from: textTimestamp) ?? ISO8601DateFormatter().date(from: textTimestamp) {
                return parsedDate.timeIntervalSince1970 * 1000
            }
        }
        return nil
    }

    /// `error` may be a string or an object with a `message`.
    private static func decodeErrorMessage(from container: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let errorText = try? container.decodeIfPresent(String.self, forKey: .error) {
            return errorText
        }
        struct ErrorObject: Decodable { let message: String? }
        if let errorObject = try? container.decodeIfPresent(ErrorObject.self, forKey: .error) {
            return errorObject.message
        }
        return nil
    }
}

/// `GET /events` response. Events that fail to decode are skipped.
nonisolated struct AgentHarnessEventsResponse: Decodable, Equatable, Sendable {
    let events: [AgentHarnessEvent]
    /// Highest sequence number the harness holds for this job.
    let latest: Int?

    init(events: [AgentHarnessEvent], latest: Int?) {
        self.events = events
        self.latest = latest
    }

    private enum CodingKeys: String, CodingKey {
        case events, latest
    }

    /// Decodes one array element without failing the whole array.
    private struct LossyEvent: Decodable {
        let event: AgentHarnessEvent?
        init(from decoder: Decoder) throws {
            event = try? AgentHarnessEvent(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lossyEvents = (try? container.decodeIfPresent([LossyEvent].self, forKey: .events)) ?? []
        events = lossyEvents.compactMap(\.event)
        latest = try? container.decodeIfPresent(Int.self, forKey: .latest)
    }
}

// MARK: - Images

nonisolated enum AgentHarnessImageEncoding {
    /// A `data:` URL for image bytes, with the MIME type sniffed from the
    /// file signature (PNG, GIF, WebP, else JPEG).
    static func dataURL(forImageData imageData: Data) -> String {
        "data:\(mimeType(forImageData: imageData));base64,\(imageData.base64EncodedString())"
    }

    static func mimeType(forImageData imageData: Data) -> String {
        let leadingBytes = [UInt8](imageData.prefix(12))
        if leadingBytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if leadingBytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if leadingBytes.count >= 12,
           leadingBytes.starts(with: [0x52, 0x49, 0x46, 0x46]),
           Array(leadingBytes[8..<12]) == [0x57, 0x45, 0x42, 0x50] {
            return "image/webp"
        }
        return "image/jpeg"
    }
}
