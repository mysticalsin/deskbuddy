//
//  AgentJobsController.swift
//  leanring-buddy
//
//  Integrator API for background agent jobs. Starts a job in its own
//  workspace folder, sends it to the local harness, follows its events,
//  persists the job list, and reports when a job finishes or asks the user
//  something. The edge shelf and the note window read `jobs` from here.
//
//  Settings (UserDefaults): `agentHarnessModel` (default `claude-sonnet-5-5`).
//  Worker base URL and auth come from AppBundleConfiguration, through
//  `workerAuthHeadersProvider` so a signed-in session token can replace the
//  app token later without touching this file.
//

import AppKit
import Combine
import Foundation

@MainActor
final class AgentJobsController: ObservableObject {

    static let harnessModelDefaultsKey = "agentHarnessModel"
    static let defaultHarnessModel = "claude-sonnet-5-5"

    /// Appended to the companion's system prompt so it knows when to hand a
    /// task off and how to tag it. The integrator parses the tags with
    /// `AgentJobTagParser`.
    static let modelJobInstructions: String = """
    background jobs:
    you can hand work off to a background agent that runs on this mac while the user carries on. it can browse the web, read and write files, run shell commands and write documents, and it saves its results in a folder the user can open.
    hand a task off when it needs several steps or more than about a minute: research and comparisons, drafting a document or a long email, collecting information from several sites, building or editing files, anything the user says to "go do" or "work on in the background". answer directly instead when the question is quick, is about what's on the screen right now, or needs you to point at something.
    to start a job, put a tag at the end of your reply in exactly this form:
    [JOB:<the full task, written as clear instructions for the agent, with every detail the user gave and anything useful you can see on screen>]
    the tag is removed before your reply is spoken, so also say one short sentence that you're on it, for example "on it, i'll put that together in the background." use one tag per separate task. never use the tag for small talk, and never invent a task the user didn't ask for.
    """

    /// Sent to the harness with every turn: where deliverables go.
    static let harnessJobInstructions: String = """
    You are running as a background job for the user of Deskbuddy, a Mac companion app. Work on your own until the task is done; ask the user only when you truly need a decision or information you cannot find.
    Save every deliverable in the output/ folder of your workspace, with clear file names. Use tmp/ for scratch files.
    When you finish, write report.md in the workspace root: a short summary of what you did, what you found, and which files are in output/.
    Confirm with the user before deleting or overwriting their files, sending anything, or spending money.
    """

    /// The harness instructions plus what Deskbuddy remembers about the user
    /// (empty when memory is off), so a job can personalise its work.
    private static func harnessInstructionsIncludingMemory() -> String {
        let memoryPromptSection = UserMemoryStore.shared.promptSection()
        return memoryPromptSection.isEmpty ? harnessJobInstructions : harnessJobInstructions + "\n\n" + memoryPromptSection
    }

    @Published private(set) var jobs: [AgentJob] = []
    /// Set when the harness can't start (not installed, crashed on launch).
    @Published private(set) var harnessErrorMessage: String?

    var onJobFinished: ((AgentJob) -> Void)?
    var onQuestionAsked: ((AgentJob, String) -> Void)?
    /// Fires when one of a job's turns ends (turn_end or cancel), so the
    /// browser bridge can close that turn's browser access.
    var onTurnEnded: ((String) -> Void)?

    /// MCP servers the harness may call during a job's turn (the app's own
    /// local server, Composio, the user's custom connectors).
    var mcpServersProvider: (String) async -> [AgentHarnessMCPServer] = { _ in [] }
    /// Skills listed in the agent's system prompt for every turn.
    var skillsProvider: () -> [AgentHarnessSkillReference] = { [] }

    /// Headers the harness attaches to its worker calls. Defaults to the
    /// app token; swap in the signed-in session token once auth lands.
    var workerAuthHeadersProvider: () -> [String: String] = {
        var workerAuthHeaders: [String: String] = [:]
        if let workerAppToken = AppBundleConfiguration.workerAppToken {
            workerAuthHeaders["X-App-Token"] = workerAppToken
        }
        return workerAuthHeaders
    }

    let harnessProcess: AgentHarnessProcess
    private let harnessClient: AgentHarnessClient
    private let jobStore: AgentJobStore
    private var eventFollowingTasks: [String: Task<Void, Never>] = [:]
    private var pendingSaveTask: Task<Void, Never>?

    /// Where new jobs are created: the folder chosen in Settings → Agents
    /// (falls back to the default projects folder when it is unset or gone).
    static var projectsDirectoryURL: URL {
        HomeSettingsStore.shared.resolvedAgentWorkingDirectoryURL
    }

    /// `harnessProcess` is optional rather than defaulted because default
    /// arguments are evaluated outside the main actor.
    init(harnessProcess: AgentHarnessProcess? = nil, jobStore: AgentJobStore = AgentJobStore()) {
        let harnessProcess = harnessProcess ?? AgentHarnessProcess()
        self.harnessProcess = harnessProcess
        self.harnessClient = AgentHarnessClient(harnessProcess: harnessProcess)
        self.jobStore = jobStore
        self.jobs = jobStore.loadJobs()

        harnessProcess.onStateChange = { [weak self] harnessState in
            guard let self else { return }
            switch harnessState {
            case .failed(let message):
                self.harnessErrorMessage = message
            case .running:
                self.harnessErrorMessage = nil
            case .stopped, .starting, .waitingToRestart:
                break
            }
        }

        resumeFollowingUnfinishedJobs()
    }

    // MARK: - Starting jobs

    /// Creates a job, its workspace and its first turn. Returns nil only when
    /// the prompt is empty or the workspace can't be created; a harness
    /// failure returns the job marked failed so the shelf can show why.
    @discardableResult
    func startJob(prompt: String, images: [Data] = [], screenshotJPEG: Data? = nil) async -> AgentJob? {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return nil }

        let createdAt = Date()
        let randomSuffix = AgentJobNaming.makeRandomSuffix()
        let jobID = AgentJobNaming.makeJobID(createdAt: createdAt, randomSuffix: randomSuffix)
        let jobTitle = AgentJobNaming.title(fromPrompt: trimmedPrompt)
        let workspaceURL = Self.projectsDirectoryURL
            .appendingPathComponent(AgentJobNaming.workspaceFolderName(title: jobTitle, randomSuffix: randomSuffix), isDirectory: true)

        do {
            try createWorkspaceFolders(at: workspaceURL)
        } catch {
            print("🧰 Couldn't create the job workspace at \(workspaceURL.path): \(error.localizedDescription)")
            harnessErrorMessage = "Couldn't create the job folder: \(error.localizedDescription)"
            return nil
        }

        let newJob = AgentJob(
            id: jobID,
            title: jobTitle,
            prompt: trimmedPrompt,
            workspaceURL: workspaceURL,
            createdAt: createdAt
        )
        jobs.insert(newJob, at: 0)
        scheduleSave()

        var imageDataURLs: [String] = []
        if let screenshotJPEG {
            imageDataURLs.append(AgentHarnessImageEncoding.dataURL(forImageData: screenshotJPEG))
        }
        imageDataURLs.append(contentsOf: images.map(AgentHarnessImageEncoding.dataURL(forImageData:)))

        await sendTurn(jobID: jobID, text: trimmedPrompt, imageDataURLs: imageDataURLs)
        return job(withID: jobID)
    }

    // MARK: - Talking to a job

    /// Running job: extra guidance for the current turn. Finished job: a
    /// follow-up turn in the same workspace.
    func steer(jobID: String, text: String) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, let existingJob = job(withID: jobID) else { return }

        updateJob(jobID: jobID) { $0.appendUserMessageToTimeline(trimmedText, date: Date()) }

        if existingJob.status.isFinished {
            Task { await sendTurn(jobID: jobID, text: trimmedText, imageDataURLs: []) }
            return
        }

        Task {
            do {
                try await harnessClient.steer(AgentHarnessSteerRequest(job: jobID, text: trimmedText, images: nil))
            } catch {
                print("🧰 Steering \(jobID) failed: \(error.localizedDescription)")
                harnessErrorMessage = error.localizedDescription
            }
        }
    }

    /// Marks the job cancelled right away so the shelf reacts instantly; the
    /// harness's own turn_end is no longer needed after that.
    func cancel(jobID: String) {
        guard let existingJob = job(withID: jobID), !existingJob.status.isFinished else { return }
        stopFollowingEvents(jobID: jobID)
        onTurnEnded?(jobID)
        updateJob(jobID: jobID) { job in
            job.status = .cancelled
            job.pendingQuestion = nil
            job.currentToolSummary = nil
            job.finishedAt = Date()
        }
        Task {
            do {
                try await harnessClient.cancel(jobID: jobID)
            } catch {
                print("🧰 Cancelling \(jobID) failed: \(error.localizedDescription)")
            }
        }
    }

    func answer(jobID: String, questionID: String, text: String) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }

        // Optimistic: the question card closes as soon as the user answers.
        // The harness's `answer` event is then a no-op for this question.
        updateJob(jobID: jobID) { job in
            if job.pendingQuestion?.questionID == questionID {
                job.pendingQuestion = nil
                if job.status == .waitingForAnswer {
                    job.status = .running
                }
            }
        }

        Task {
            do {
                try await harnessClient.answer(AgentHarnessAnswerRequest(job: jobID, questionId: questionID, text: trimmedText))
            } catch {
                print("🧰 Answering \(jobID) failed: \(error.localizedDescription)")
                harnessErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Output

    /// Opens the job's output folder in Finder (the workspace if the job
    /// wrote nothing there).
    func revealOutput(jobID: String) {
        guard let existingJob = job(withID: jobID) else { return }
        let fileManager = FileManager.default
        let folderToOpen = fileManager.fileExists(atPath: existingJob.outputFolderURL.path)
            ? existingJob.outputFolderURL
            : existingJob.workspaceURL
        NSWorkspace.shared.open(folderToOpen)
    }

    func openOutputFile(jobID: String, fileName: String) {
        guard let existingJob = job(withID: jobID) else { return }
        NSWorkspace.shared.open(existingJob.outputFolderURL.appendingPathComponent(fileName))
    }

    /// The job's `report.md`, or nil until the agent writes one.
    func reportMarkdown(jobID: String) -> String? {
        guard let existingJob = job(withID: jobID) else { return nil }
        return try? String(contentsOf: existingJob.reportFileURL, encoding: .utf8)
    }

    /// Forgets the job (its folder stays on disk with the user's files).
    func removeJob(jobID: String) {
        if let existingJob = job(withID: jobID), !existingJob.status.isFinished {
            let jobIDToCancel = jobID
            Task { try? await harnessClient.cancel(jobID: jobIDToCancel) }
        }
        stopFollowingEvents(jobID: jobID)
        jobs.removeAll { $0.id == jobID }
        scheduleSave()
    }

    func job(withID jobID: String) -> AgentJob? {
        jobs.first { $0.id == jobID }
    }

    // MARK: - Turns and events

    private func sendTurn(jobID: String, text: String, imageDataURLs: [String]) async {
        guard job(withID: jobID) != nil else { return }

        updateJob(jobID: jobID) { job in
            job.status = .queued
            job.errorMessage = nil
            job.finishedAt = nil
        }

        let mcpServersForTurn = await mcpServersProvider(jobID)
        let skillsForTurn = skillsProvider()
        // The job may have been removed while the MCP servers were gathered.
        guard let existingJob = job(withID: jobID) else { return }

        let configuredModel = UserDefaults.standard.string(forKey: Self.harnessModelDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let turnRequest = AgentHarnessTurnRequest(
            job: jobID,
            text: text,
            images: imageDataURLs,
            workspace: existingJob.workspaceURL.path,
            model: (configuredModel?.isEmpty == false ? configuredModel : nil) ?? Self.defaultHarnessModel,
            instructions: Self.harnessInstructionsIncludingMemory(),
            mcp: mcpServersForTurn.isEmpty ? nil : mcpServersForTurn,
            worker: AgentHarnessWorkerConfiguration(
                base: AppBundleConfiguration.workerBaseURL,
                authHeaders: workerAuthHeadersProvider()
            ),
            planTool: true,
            skills: skillsForTurn.isEmpty ? nil : skillsForTurn
        )

        do {
            let turnResponse = try await harnessClient.startTurn(turnRequest)
            guard job(withID: jobID) != nil else { return }
            // `after` is where this turn's events begin; anything at or below
            // it belongs to earlier turns that are already folded in.
            let eventCursor = max(job(withID: jobID)?.lastEventSeq ?? 0, turnResponse.after ?? 0)
            updateJob(jobID: jobID) { $0.lastEventSeq = eventCursor }
            followEvents(jobID: jobID)
        } catch {
            print("🧰 Starting a turn for \(jobID) failed: \(error.localizedDescription)")
            harnessErrorMessage = error.localizedDescription
            updateJob(jobID: jobID) { job in
                job.status = .failed
                job.errorMessage = error.localizedDescription
                job.finishedAt = Date()
            }
            if let failedJob = job(withID: jobID) {
                onJobFinished?(failedJob)
            }
        }
    }

    /// Jobs that were running when Deskbuddy last quit carry on in the
    /// harness (it keeps their state on disk), so pick their events up again.
    /// If the harness can't start at all, those jobs are marked failed rather
    /// than spinning forever.
    private func resumeFollowingUnfinishedJobs() {
        let unfinishedJobIDs = jobs.filter { !$0.status.isFinished }.map(\.id)
        guard !unfinishedJobIDs.isEmpty else { return }

        Task {
            do {
                _ = try await harnessProcess.ensureRunning()
                for unfinishedJobID in unfinishedJobIDs {
                    followEvents(jobID: unfinishedJobID)
                }
            } catch {
                for unfinishedJobID in unfinishedJobIDs {
                    updateJob(jobID: unfinishedJobID) { job in
                        job.status = .failed
                        job.errorMessage = "Interrupted: \(error.localizedDescription)"
                        job.pendingQuestion = nil
                        job.finishedAt = Date()
                    }
                }
            }
        }
    }

    private func followEvents(jobID: String) {
        stopFollowingEvents(jobID: jobID)
        guard let existingJob = job(withID: jobID) else { return }
        let jobEventStream = harnessClient.eventStream(jobID: jobID, startingAfter: existingJob.lastEventSeq)

        eventFollowingTasks[jobID] = Task { [weak self] in
            for await harnessEvent in jobEventStream {
                guard let self else { return }
                let shouldKeepFollowing = self.handle(harnessEvent: harnessEvent, forJobID: jobID)
                if !shouldKeepFollowing { break }
            }
        }
    }

    private func stopFollowingEvents(jobID: String) {
        eventFollowingTasks[jobID]?.cancel()
        eventFollowingTasks[jobID] = nil
    }

    /// Folds one event in and fires callbacks. Returns false once the job is
    /// finished (or gone), which ends the long poll.
    private func handle(harnessEvent: AgentHarnessEvent, forJobID jobID: String) -> Bool {
        guard let jobBeforeEvent = job(withID: jobID) else { return false }
        var jobAfterEvent = jobBeforeEvent.apply(event: harnessEvent)
        guard jobAfterEvent != jobBeforeEvent else { return true }

        // New files usually appear when a tool call ends or the turn ends.
        switch harnessEvent.kind {
        case .tool(.end, _, _), .turnEnd:
            jobAfterEvent.outputFileNames = Self.listOutputFileNames(in: jobAfterEvent.outputFolderURL)
        default:
            break
        }

        replaceJob(jobAfterEvent)
        scheduleSave()

        if case .turnEnd = harnessEvent.kind {
            onTurnEnded?(jobID)
        }

        if let newQuestion = jobAfterEvent.pendingQuestion,
           newQuestion.questionID != jobBeforeEvent.pendingQuestion?.questionID {
            onQuestionAsked?(jobAfterEvent, newQuestion.text)
        }

        if jobAfterEvent.status.isFinished && !jobBeforeEvent.status.isFinished {
            eventFollowingTasks[jobID] = nil
            onJobFinished?(jobAfterEvent)
            return false
        }
        return true
    }

    // MARK: - Job list helpers

    private func updateJob(jobID: String, _ applyChange: (inout AgentJob) -> Void) {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        var updatedJob = jobs[jobIndex]
        applyChange(&updatedJob)
        guard updatedJob != jobs[jobIndex] else { return }
        jobs[jobIndex] = updatedJob
        scheduleSave()
    }

    private func replaceJob(_ updatedJob: AgentJob) {
        guard let jobIndex = jobs.firstIndex(where: { $0.id == updatedJob.id }) else { return }
        jobs[jobIndex] = updatedJob
    }

    /// Coalesces bursts of events (a streaming commentary) into one write.
    private func scheduleSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.jobStore.saveJobs(self.jobs)
        }
    }

    private func createWorkspaceFolders(at workspaceURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: workspaceURL.appendingPathComponent("output", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: workspaceURL.appendingPathComponent("tmp", isDirectory: true), withIntermediateDirectories: true)
    }

    private static func listOutputFileNames(in outputFolderURL: URL) -> [String] {
        let outputFileURLs = (try? FileManager.default.contentsOfDirectory(
            at: outputFolderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return outputFileURLs
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
