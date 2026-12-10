//
//  AgentJobState.swift
//  leanring-buddy
//
//  Pure (Foundation-only) model of a background agent job: its status, plan,
//  latest commentary, pending question and a short timeline, plus the reducer
//  that folds harness events into it, title/slug/id naming, and persistence
//  of the most recent 50 jobs in UserDefaults (`deskbuddy.jobs.v1`).
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated enum AgentJobStatus: String, Codable, Equatable, Sendable {
    case queued
    case running
    case waitingForAnswer
    case done
    case failed
    case cancelled

    /// No more events are expected until the user starts a follow-up turn.
    var isFinished: Bool {
        switch self {
        case .done, .failed, .cancelled: return true
        case .queued, .running, .waitingForAnswer: return false
        }
    }

    var displayName: String {
        switch self {
        case .queued: return "Starting"
        case .running: return "Working"
        case .waitingForAnswer: return "Needs you"
        case .done: return "Done"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }
}

nonisolated struct AgentJobPendingQuestion: Codable, Equatable, Sendable {
    let questionID: String
    let text: String
    let options: [String]
}

/// One line of the job's history, shown in the note window.
nonisolated struct AgentJobTimelineEntry: Codable, Equatable, Sendable {
    nonisolated enum Kind: String, Codable, Equatable, Sendable {
        case commentary
        case thinking
        case toolStarted
        case toolFinished
        case planUpdated
        case compacted
        case question
        case answer
        case turnEnded
        case userMessage
    }

    let sequenceNumber: Int
    let date: Date
    let kind: Kind
    let text: String
}

nonisolated struct AgentJob: Codable, Equatable, Identifiable, Sendable {
    /// Keeps the persisted JSON small: the harness holds the full history.
    static let maximumTimelineEntryCount = 200
    static let maximumTimelineEntryTextLength = 2000

    let id: String
    var title: String
    var prompt: String
    var workspaceURL: URL
    var createdAt: Date
    var status: AgentJobStatus
    var plan: [AgentHarnessPlanStep]
    var latestCommentary: String?
    var pendingQuestion: AgentJobPendingQuestion?
    var outputFileNames: [String]
    /// Highest harness sequence number already folded in; older or repeated
    /// events are ignored, which makes reconnecting and replaying safe.
    var lastEventSeq: Int

    /// Summary of the tool call in flight, cleared when it ends.
    var currentToolSummary: String?
    var errorMessage: String?
    var finishedAt: Date?
    var inputTokenCount: Int?
    var outputTokenCount: Int?
    var timeline: [AgentJobTimelineEntry]

    init(
        id: String,
        title: String,
        prompt: String,
        workspaceURL: URL,
        createdAt: Date,
        status: AgentJobStatus = .queued,
        plan: [AgentHarnessPlanStep] = [],
        latestCommentary: String? = nil,
        pendingQuestion: AgentJobPendingQuestion? = nil,
        outputFileNames: [String] = [],
        lastEventSeq: Int = 0,
        currentToolSummary: String? = nil,
        errorMessage: String? = nil,
        finishedAt: Date? = nil,
        inputTokenCount: Int? = nil,
        outputTokenCount: Int? = nil,
        timeline: [AgentJobTimelineEntry] = []
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.workspaceURL = workspaceURL
        self.createdAt = createdAt
        self.status = status
        self.plan = plan
        self.latestCommentary = latestCommentary
        self.pendingQuestion = pendingQuestion
        self.outputFileNames = outputFileNames
        self.lastEventSeq = lastEventSeq
        self.currentToolSummary = currentToolSummary
        self.errorMessage = errorMessage
        self.finishedAt = finishedAt
        self.inputTokenCount = inputTokenCount
        self.outputTokenCount = outputTokenCount
        self.timeline = timeline
    }

    var outputFolderURL: URL {
        workspaceURL.appendingPathComponent("output", isDirectory: true)
    }

    var reportFileURL: URL {
        workspaceURL.appendingPathComponent("report.md", isDirectory: false)
    }

    /// The plan step being worked on now, else the first one not done yet.
    var currentPlanStepTitle: String? {
        if let inProgressStep = plan.first(where: { $0.isInProgress }) {
            return inProgressStep.title
        }
        return plan.first(where: { !$0.isCompleted })?.title
    }

    /// One line describing what the job is doing, for the shelf card.
    var currentActivityDescription: String? {
        switch status {
        case .failed:
            return errorMessage ?? latestCommentary
        case .waitingForAnswer:
            return pendingQuestion?.text
        case .done, .cancelled:
            return latestCommentary
        case .queued, .running:
            return currentPlanStepTitle ?? currentToolSummary ?? latestCommentary
        }
    }

    // MARK: - Reducer

    /// Folds one harness event into the job. Events for another job, and
    /// events at or below `lastEventSeq`, leave the job unchanged.
    func apply(event: AgentHarnessEvent) -> AgentJob {
        if let eventJobID = event.jobID, eventJobID != id { return self }
        guard event.sequenceNumber > lastEventSeq else { return self }

        var updatedJob = self
        updatedJob.lastEventSeq = event.sequenceNumber
        let eventDate = event.timestampDate ?? Date()

        switch event.kind {
        case .commentary(let text):
            updatedJob.markRunningIfStillQueued()
            let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedText.isEmpty {
                updatedJob.latestCommentary = trimmedText
                updatedJob.appendTimelineEntry(kind: .commentary, text: trimmedText, sequenceNumber: event.sequenceNumber, date: eventDate)
            }

        case .thinking(let text):
            updatedJob.markRunningIfStillQueued()
            let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedText.isEmpty {
                updatedJob.appendTimelineEntry(kind: .thinking, text: trimmedText, sequenceNumber: event.sequenceNumber, date: eventDate)
            }

        case .tool(let phase, let name, let summary):
            updatedJob.markRunningIfStillQueued()
            let toolDescription = summary?.isEmpty == false ? summary! : name
            switch phase {
            case .start:
                updatedJob.currentToolSummary = toolDescription
                updatedJob.appendTimelineEntry(kind: .toolStarted, text: toolDescription, sequenceNumber: event.sequenceNumber, date: eventDate)
            case .end:
                updatedJob.currentToolSummary = nil
                updatedJob.appendTimelineEntry(kind: .toolFinished, text: toolDescription, sequenceNumber: event.sequenceNumber, date: eventDate)
            }

        case .plan(let steps):
            updatedJob.markRunningIfStillQueued()
            updatedJob.plan = steps
            let completedStepCount = steps.filter(\.isCompleted).count
            updatedJob.appendTimelineEntry(
                kind: .planUpdated,
                text: "Plan: \(completedStepCount) of \(steps.count) steps done",
                sequenceNumber: event.sequenceNumber,
                date: eventDate
            )

        case .compacted:
            updatedJob.appendTimelineEntry(kind: .compacted, text: "Condensed its working memory", sequenceNumber: event.sequenceNumber, date: eventDate)

        case .question(let questionID, let text, let options):
            updatedJob.pendingQuestion = AgentJobPendingQuestion(questionID: questionID, text: text, options: options)
            if !updatedJob.status.isFinished {
                updatedJob.status = .waitingForAnswer
            }
            updatedJob.appendTimelineEntry(kind: .question, text: text, sequenceNumber: event.sequenceNumber, date: eventDate)

        case .answer(let questionID, let text):
            let answersPendingQuestion = questionID == nil || questionID == updatedJob.pendingQuestion?.questionID
            if answersPendingQuestion {
                updatedJob.pendingQuestion = nil
                if updatedJob.status == .waitingForAnswer {
                    updatedJob.status = .running
                }
            }
            if let text, !text.isEmpty {
                updatedJob.appendTimelineEntry(kind: .answer, text: text, sequenceNumber: event.sequenceNumber, date: eventDate)
            }

        case .stats(let inputTokens, let outputTokens):
            // One stats event per model call, so the job's totals add up.
            // Safe against replays because repeated sequence numbers are
            // dropped above.
            if let inputTokens { updatedJob.inputTokenCount = (updatedJob.inputTokenCount ?? 0) + inputTokens }
            if let outputTokens { updatedJob.outputTokenCount = (updatedJob.outputTokenCount ?? 0) + outputTokens }

        case .turnEnd(let turnEndStatus, let errorMessage):
            switch turnEndStatus {
            case .done: updatedJob.status = .done
            case .failed: updatedJob.status = .failed
            case .cancelled: updatedJob.status = .cancelled
            }
            updatedJob.errorMessage = turnEndStatus == .failed ? (errorMessage ?? "The job stopped with an error.") : nil
            updatedJob.pendingQuestion = nil
            updatedJob.currentToolSummary = nil
            updatedJob.finishedAt = eventDate
            updatedJob.appendTimelineEntry(
                kind: .turnEnded,
                text: updatedJob.errorMessage ?? updatedJob.status.displayName,
                sequenceNumber: event.sequenceNumber,
                date: eventDate
            )

        case .log, .unknown:
            break
        }

        return updatedJob
    }

    /// Folds events in order.
    func apply(events: [AgentHarnessEvent]) -> AgentJob {
        events.reduce(self) { partiallyUpdatedJob, event in
            partiallyUpdatedJob.apply(event: event)
        }
    }

    /// Records something the app did (a steer message) in the timeline,
    /// without touching the event cursor.
    mutating func appendUserMessageToTimeline(_ text: String, date: Date) {
        appendTimelineEntry(kind: .userMessage, text: text, sequenceNumber: lastEventSeq, date: date)
    }

    private mutating func markRunningIfStillQueued() {
        if status == .queued {
            status = .running
        }
    }

    private mutating func appendTimelineEntry(kind: AgentJobTimelineEntry.Kind, text: String, sequenceNumber: Int, date: Date) {
        let truncatedText = text.count > Self.maximumTimelineEntryTextLength
            ? String(text.prefix(Self.maximumTimelineEntryTextLength)) + "…"
            : text
        timeline.append(AgentJobTimelineEntry(sequenceNumber: sequenceNumber, date: date, kind: kind, text: truncatedText))
        if timeline.count > Self.maximumTimelineEntryCount {
            timeline.removeFirst(timeline.count - Self.maximumTimelineEntryCount)
        }
    }
}

// MARK: - Naming

nonisolated enum AgentJobNaming {
    static let titleWordLimit = 6
    static let slugCharacterLimit = 40

    /// The first six words of the prompt, first letter capitalised, with an
    /// ellipsis when the prompt is longer.
    static func title(fromPrompt prompt: String) -> String {
        let promptWords = prompt
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !promptWords.isEmpty else { return "Untitled job" }

        var titleText = promptWords.prefix(titleWordLimit).joined(separator: " ")
        // Trailing punctuation from a cut sentence ("research the market,")
        // reads badly in a title.
        while let lastCharacter = titleText.last, ",;:.-–—".contains(lastCharacter) {
            titleText.removeLast()
        }
        if promptWords.count > titleWordLimit {
            titleText += "…"
        }
        return titleText.prefix(1).uppercased() + titleText.dropFirst()
    }

    /// Lowercase ASCII letters, digits and single hyphens, at most 40
    /// characters, never empty. Accents are folded ("Café" → "cafe").
    static func slug(fromTitle title: String) -> String {
        let foldedTitle = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var slugText = ""
        var previousCharacterWasHyphen = true
        for unicodeScalar in foldedTitle.unicodeScalars {
            let isASCIILetterOrDigit = unicodeScalar.isASCII
                && (CharacterSet.lowercaseLetters.contains(unicodeScalar) || CharacterSet.decimalDigits.contains(unicodeScalar))
            if isASCIILetterOrDigit {
                slugText.unicodeScalars.append(unicodeScalar)
                previousCharacterWasHyphen = false
            } else if !previousCharacterWasHyphen {
                slugText.append("-")
                previousCharacterWasHyphen = true
            }
        }
        if slugText.count > slugCharacterLimit {
            slugText = String(slugText.prefix(slugCharacterLimit))
        }
        while slugText.hasSuffix("-") {
            slugText.removeLast()
        }
        return slugText.isEmpty ? "job" : slugText
    }

    /// `job-<unix milliseconds>-<random hex>`.
    static func makeJobID(createdAt: Date, randomSuffix: String) -> String {
        let unixMilliseconds = Int64((createdAt.timeIntervalSince1970 * 1000).rounded())
        return "job-\(unixMilliseconds)-\(randomSuffix)"
    }

    static func makeRandomSuffix() -> String {
        String(format: "%06x", UInt32.random(in: 0...0xFFFFFF))
    }

    /// Workspace folder name: `<slug>-<short id>`, where the short id is the
    /// random part of the job id so two jobs with one title never collide.
    static func workspaceFolderName(title: String, randomSuffix: String) -> String {
        "\(slug(fromTitle: title))-\(randomSuffix)"
    }
}

// MARK: - Persistence

/// Keeps the newest 50 jobs as JSON in UserDefaults.
nonisolated struct AgentJobStore: @unchecked Sendable {
    static let userDefaultsKey = "deskbuddy.jobs.v1"
    static let maximumStoredJobCount = 50

    let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    /// Newest first; unreadable data yields an empty list rather than a crash.
    func loadJobs() -> [AgentJob] {
        guard let storedJobsData = userDefaults.data(forKey: Self.userDefaultsKey) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .millisecondsSince1970
        guard let storedJobs = try? jsonDecoder.decode([AgentJob].self, from: storedJobsData) else { return [] }
        return Self.newestJobsWithinCap(storedJobs)
    }

    func saveJobs(_ jobs: [AgentJob]) {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .millisecondsSince1970
        guard let encodedJobsData = try? jsonEncoder.encode(Self.newestJobsWithinCap(jobs)) else { return }
        userDefaults.set(encodedJobsData, forKey: Self.userDefaultsKey)
    }

    static func newestJobsWithinCap(_ jobs: [AgentJob]) -> [AgentJob] {
        let newestFirstJobs = jobs.sorted { $0.createdAt > $1.createdAt }
        return Array(newestFirstJobs.prefix(maximumStoredJobCount))
    }
}
