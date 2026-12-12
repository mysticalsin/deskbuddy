//
//  ProactiveSuggestionsController.swift
//  leanring-buddy
//
//  Integrator API for proactive suggestions (contract §4). Once a day (the
//  first time the Mac is awake after 07:00 local, only while
//  `deskbuddy.proactiveSuggestionsEnabled` is on) it starts a research-only
//  background job asking for up to three task suggestions in
//  `output/suggestions.json`, parses that file when the job finishes, and
//  publishes `suggestions` + `onSuggestionsReady` for the notch. Accepting
//  a suggestion starts it as a job; dismissing drops it.
//
//  UserDefaults: `deskbuddy.proactive.lastRunDay.v1` (daily slot),
//  `deskbuddy.proactive.sweepJobID.v1` (the sweep in flight, so a relaunch
//  still picks up its result), `deskbuddy.proactive.suggestions.v1` (the
//  current suggestions).
//
//  Integrator wiring:
//  - `startJobHandler = { prompt in await agentJobsController.startJob(prompt: prompt) }`
//  - `jobLookup = { jobID in agentJobsController.job(withID: jobID) }`
//  - call `jobFinished(_:)` from `agentJobsController.onJobFinished` (and
//    skip the "Job finished" notch message when `isSweepJob(jobID:)`)
//  - `onSuggestionsReady` → show them in the notch; `accept` / `dismiss`
//  - `start()` at launch, `stop()` at quit
//

import AppKit
import Combine
import Foundation

@MainActor
final class ProactiveSuggestionsController: ObservableObject {
    static let enabledDefaultsKey = "deskbuddy.proactiveSuggestionsEnabled"
    static let lastRunDayDefaultsKey = "deskbuddy.proactive.lastRunDay.v1"
    static let sweepJobIDDefaultsKey = "deskbuddy.proactive.sweepJobID.v1"
    static let suggestionsDefaultsKey = "deskbuddy.proactive.suggestions.v1"

    /// The Mac may stay awake across 07:00; a 10-minute check catches that.
    static let slotCheckIntervalSeconds: TimeInterval = 600

    @Published private(set) var suggestions: [ProactiveSuggestion] = []
    /// The sweep job in flight, if any.
    @Published private(set) var sweepJobID: String?

    var startJobHandler: ((String) async -> AgentJob?)?
    var jobLookup: ((String) -> AgentJob?)?
    /// What Deskbuddy knows about the user, put in the sweep prompt.
    var userContextProvider: () -> String = { UserMemoryStore.shared.promptSection() }
    /// Fresh suggestions arrived (never called with an empty list).
    var onSuggestionsReady: (([ProactiveSuggestion]) -> Void)?

    private let userDefaults: UserDefaults
    private let calendar: Calendar
    private var slotCheckTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var isStartingSweep = false

    init(userDefaults: UserDefaults = .standard, calendar: Calendar = .autoupdatingCurrent) {
        self.userDefaults = userDefaults
        self.calendar = calendar
        self.sweepJobID = userDefaults.string(forKey: Self.sweepJobIDDefaultsKey)
        if let storedSuggestionsData = userDefaults.data(forKey: Self.suggestionsDefaultsKey),
           let storedSuggestions = try? JSONDecoder().decode([ProactiveSuggestion].self, from: storedSuggestionsData) {
            self.suggestions = storedSuggestions
        }
    }

    /// Default on, matching the reference app; the General page owns the
    /// toggle under the same key.
    var isEnabled: Bool {
        (userDefaults.object(forKey: Self.enabledDefaultsKey) as? Bool) ?? true
    }

    // MARK: - Lifecycle

    func start() {
        guard slotCheckTimer == nil else { return }
        slotCheckTimer = Timer.scheduledTimer(withTimeInterval: Self.slotCheckIntervalSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDailySlot() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkDailySlot() }
        }
        checkDailySlot()
    }

    func stop() {
        slotCheckTimer?.invalidate()
        slotCheckTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    // MARK: - Daily sweep

    func checkDailySlot() {
        reconcileSweepJobWhoseFinishWasMissed()

        guard isEnabled, !isStartingSweep, sweepJobID == nil, let startJobHandler else { return }
        let now = Date()
        let lastSweepDayKey = userDefaults.string(forKey: Self.lastRunDayDefaultsKey)
        guard ProactiveDailySlot.shouldStartSweep(now: now, lastSweepDayKey: lastSweepDayKey, calendar: calendar) else { return }

        // Claim today's slot before awaiting, so a wake and a timer tick
        // landing together start one sweep, and a failing sweep isn't
        // retried all day.
        userDefaults.set(ProactiveDailySlot.dayKey(for: now, calendar: calendar), forKey: Self.lastRunDayDefaultsKey)
        isStartingSweep = true

        let sweepPrompt = ProactiveSweepPrompt.makePrompt(
            userContext: userContextProvider(),
            todayText: now.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        )
        Task { [weak self] in
            let sweepJob = await startJobHandler(sweepPrompt)
            guard let self else { return }
            self.isStartingSweep = false
            guard let sweepJob else { return }
            self.setSweepJobID(sweepJob.id)
            // The job can fail before `startJob` returns, in which case
            // `onJobFinished` fired before its id was known here.
            let latestSweepJobState = self.jobLookup?(sweepJob.id) ?? sweepJob
            if latestSweepJobState.status.isFinished {
                self.jobFinished(latestSweepJobState)
            }
        }
    }

    func isSweepJob(jobID: String) -> Bool {
        sweepJobID == jobID
    }

    /// Call from `AgentJobsController.onJobFinished`; other jobs are ignored.
    func jobFinished(_ job: AgentJob) {
        guard job.id == sweepJobID else { return }
        setSweepJobID(nil)
        guard job.status == .done else { return }

        let suggestionsFileCandidates = [
            job.outputFolderURL.appendingPathComponent(ProactiveSweepPrompt.suggestionsFileName),
            // Agents sometimes ignore the output/ folder.
            job.workspaceURL.appendingPathComponent(ProactiveSweepPrompt.suggestionsFileName),
        ]
        guard let suggestionsFileText = suggestionsFileCandidates.lazy
            .compactMap({ try? String(contentsOf: $0, encoding: .utf8) })
            .first else { return }

        let freshSuggestions = ProactiveSuggestionsParser.parse(suggestionsFileText)
        guard !freshSuggestions.isEmpty else { return }
        setSuggestions(freshSuggestions)
        onSuggestionsReady?(freshSuggestions)
    }

    // MARK: - User actions

    /// Starts the suggestion as a job and removes it from the list.
    @discardableResult
    func accept(_ suggestion: ProactiveSuggestion) async -> AgentJob? {
        setSuggestions(suggestions.filter { $0.id != suggestion.id })
        return await startJobHandler?(suggestion.prompt)
    }

    func dismiss(_ suggestion: ProactiveSuggestion) {
        setSuggestions(suggestions.filter { $0.id != suggestion.id })
    }

    func dismissAll() {
        setSuggestions([])
    }

    // MARK: - Helpers

    /// A sweep job that was removed, or finished while nobody listened
    /// (Deskbuddy relaunched), must not block tomorrow's sweep.
    private func reconcileSweepJobWhoseFinishWasMissed() {
        guard let sweepJobID, !isStartingSweep, let jobLookup else { return }
        guard let sweepJob = jobLookup(sweepJobID) else {
            setSweepJobID(nil)
            return
        }
        if sweepJob.status.isFinished {
            jobFinished(sweepJob)
        }
    }

    private func setSweepJobID(_ newSweepJobID: String?) {
        sweepJobID = newSweepJobID
        userDefaults.set(newSweepJobID, forKey: Self.sweepJobIDDefaultsKey)
    }

    private func setSuggestions(_ newSuggestions: [ProactiveSuggestion]) {
        suggestions = newSuggestions
        if let encodedSuggestionsData = try? JSONEncoder().encode(newSuggestions) {
            userDefaults.set(encodedSuggestionsData, forKey: Self.suggestionsDefaultsKey)
        }
    }
}
