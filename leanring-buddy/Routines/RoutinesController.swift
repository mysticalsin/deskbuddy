//
//  RoutinesController.swift
//  leanring-buddy
//
//  Integrator API for routines (contract §4). Keeps the routine list
//  (UserDefaults `deskbuddy.routines.v1`), checks every 30 seconds and on
//  every wake whether a routine is due, starts it as a background job
//  through `startJobHandler`, and records how the job ended. Three failed
//  runs in a row pause the routine. While a routine's job runs, an
//  `IOPMAssertion` keeps the Mac from idle-sleeping so the job can finish.
//
//  Routines run locally, only while the Mac is awake and Deskbuddy is open.
//  The scheduling rules themselves live in the pure `Routine` model.
//
//  Integrator wiring:
//  - `startJobHandler = { prompt in await agentJobsController.startJob(prompt: prompt) }`
//  - `jobLookup = { jobID in agentJobsController.job(withID: jobID) }`
//  - call `jobFinished(_:)` from `agentJobsController.onJobFinished`
//  - `start()` at launch, `stop()` at quit
//  - `localMCPToolDefinitions()` for the local MCP server's agent tools
//

import AppKit
import Combine
import Foundation
import IOKit.pwr_mgt

@MainActor
final class RoutinesController: ObservableObject {

    /// Appended to the companion's system prompt next to
    /// `AgentJobsController.modelJobInstructions`: the companion has no
    /// routine tools itself, so it hands the request to a job, which does.
    static let modelRoutineInstructions: String = """
    routines:
    the user can set up routines: tasks deskbuddy runs on its own on a schedule (every day or every weekday at a time, weekly on a day, or every few hours), on this mac while it's awake. when the user asks for something recurring ("every morning at 9, brief me on…", "each friday, summarise…"), or asks to change, pause or delete a routine, start a job with a tag like [JOB:set up a routine: <schedule> — <the full task>] and say one short sentence that you'll set it up. the job has routines_create, routines_update, routines_delete and routines_list tools.
    """

    static let dueCheckIntervalSeconds: TimeInterval = 30

    @Published private(set) var routines: [Routine] = []

    /// Starts a background job for a prompt; nil when it couldn't start.
    var startJobHandler: ((String) async -> AgentJob?)?
    /// Looks a job up by id, so a run whose finish was missed (the job was
    /// removed, or Deskbuddy was closed) doesn't stay "running" forever.
    var jobLookup: ((String) -> AgentJob?)?
    /// A routine's job was started (analytics `routine_ran`).
    var onRoutineRunStarted: ((Routine, AgentJob) -> Void)?

    private let routineStore: RoutineStore
    private let calendar: Calendar
    private var dueCheckTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var timeZoneObserver: NSObjectProtocol?
    /// Routines whose `startJobHandler` call hasn't returned yet.
    private var routineIDsBeingStarted: Set<String> = []
    private var keepAwakeAssertionID: IOPMAssertionID?

    init(routineStore: RoutineStore = RoutineStore(), calendar: Calendar = .autoupdatingCurrent) {
        self.routineStore = routineStore
        self.calendar = calendar
        self.routines = routineStore.loadRoutines()
    }

    // MARK: - Lifecycle

    func start() {
        guard dueCheckTimer == nil else { return }

        dueCheckTimer = Timer.scheduledTimer(withTimeInterval: Self.dueCheckIntervalSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForDueRoutines() }
        }
        // Timers don't fire during sleep; a routine due while the Mac slept
        // should start as soon as it wakes, not up to 30 s later.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkForDueRoutines() }
        }
        timeZoneObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkForDueRoutines() }
        }
        checkForDueRoutines()
    }

    func stop() {
        dueCheckTimer?.invalidate()
        dueCheckTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let timeZoneObserver {
            NotificationCenter.default.removeObserver(timeZoneObserver)
        }
        wakeObserver = nil
        timeZoneObserver = nil
        releaseKeepAwakeAssertion()
    }

    // MARK: - Job events

    /// Call from `AgentJobsController.onJobFinished`. Jobs that don't belong
    /// to a routine are ignored.
    func jobFinished(_ job: AgentJob) {
        guard let routineIndex = routines.firstIndex(where: { $0.activeJobID == job.id }),
              let runOutcome = RoutineRunOutcome(finishedJobStatus: job.status) else { return }
        routines[routineIndex] = routines[routineIndex].finishingRun(outcome: runOutcome, errorMessage: job.errorMessage)
        routinesDidChange()
    }

    // MARK: - User actions (settings page)

    func pause(routineID: String) {
        updateRoutine(routineID: routineID) { $0.pausing() }
    }

    func resume(routineID: String) {
        updateRoutine(routineID: routineID) { $0.resuming(now: Date()) }
        checkForDueRoutines()
    }

    /// A run in progress keeps going as an ordinary job.
    func delete(routineID: String) {
        routines.removeAll { $0.id == routineID }
        routinesDidChange()
    }

    func nextRunDate(for routine: Routine, now: Date = Date()) -> Date? {
        routine.nextRunDate(now: now, calendar: calendar)
    }

    // MARK: - Local MCP tools

    /// `routines_list` / `_create` / `_update` / `_delete` for job turns.
    func localMCPToolDefinitions() -> [LocalMCPToolDefinition] {
        let routineToolsBackend = LocalMCPRoutineToolsBackend(performEdit: { [weak self] routineListEdit in
            guard let self else {
                return .failure("Routines aren't available right now.", code: "unavailable")
            }
            return await self.applyToolEdit(routineListEdit)
        })
        return LocalMCPRoutineTools.toolDefinitions(backend: routineToolsBackend, calendar: calendar)
    }

    /// Runs the edit against the live list in one main-actor step.
    private func applyToolEdit(_ routineListEdit: LocalMCPRoutineToolsBackend.RoutineListEdit) -> LocalMCPToolResult {
        let toolOutcome = routineListEdit(routines)
        if let updatedRoutines = toolOutcome.updatedRoutines {
            routines = updatedRoutines
            routinesDidChange()
            checkForDueRoutines()
        }
        return toolOutcome.result
    }

    // MARK: - Scheduling

    func checkForDueRoutines() {
        reconcileRunsWhoseFinishWasMissed()

        let now = Date()
        for routine in routines where !routineIDsBeingStarted.contains(routine.id) {
            guard case .runNow(let scheduledFireDate) = routine.dueDecision(now: now, calendar: calendar) else { continue }
            startRun(routineID: routine.id, scheduledFireDate: scheduledFireDate, startedAt: now)
        }
    }

    private func startRun(routineID: String, scheduledFireDate: Date, startedAt: Date) {
        guard let startJobHandler else { return }
        guard let routineToRun = routines.first(where: { $0.id == routineID }) else { return }

        // Mark the run before awaiting so the next check can't start this
        // occurrence a second time.
        routineIDsBeingStarted.insert(routineID)
        updateRoutine(routineID: routineID) { $0.beginningRun(scheduledFireDate: scheduledFireDate, startedAt: startedAt) }

        Task { [weak self] in
            let startedJob = await startJobHandler(routineToRun.prompt)
            guard let self else { return }
            self.routineIDsBeingStarted.remove(routineID)

            guard let startedJob else {
                self.updateRoutine(routineID: routineID) {
                    $0.finishingRun(outcome: .failed, errorMessage: String(localized: "The job couldn't start."))
                }
                return
            }

            self.updateRoutine(routineID: routineID) { $0.attachingJob(jobID: startedJob.id) }
            if let updatedRoutine = self.routines.first(where: { $0.id == routineID }) {
                self.onRoutineRunStarted?(updatedRoutine, startedJob)
            }
            // The harness can fail the job before `startJob` returns, and
            // `onJobFinished` then fired before the job id was attached.
            let latestJobState = self.jobLookup?(startedJob.id) ?? startedJob
            if latestJobState.status.isFinished {
                self.jobFinished(latestJobState)
            }
        }
    }

    /// A run marked running whose job is gone, finished unnoticed, or never
    /// got a job (Deskbuddy quit mid-start) is closed here.
    private func reconcileRunsWhoseFinishWasMissed() {
        for routine in routines where routine.isRunning && !routineIDsBeingStarted.contains(routine.id) {
            guard let activeJobID = routine.activeJobID else {
                updateRoutine(routineID: routine.id) { $0.finishingRun(outcome: .cancelled) }
                continue
            }
            guard let jobLookup else { continue }
            guard let activeJob = jobLookup(activeJobID) else {
                updateRoutine(routineID: routine.id) { $0.finishingRun(outcome: .cancelled) }
                continue
            }
            if activeJob.status.isFinished {
                jobFinished(activeJob)
            }
        }
    }

    // MARK: - Helpers

    private func updateRoutine(routineID: String, _ makeUpdatedRoutine: (Routine) -> Routine) {
        guard let routineIndex = routines.firstIndex(where: { $0.id == routineID }) else { return }
        let updatedRoutine = makeUpdatedRoutine(routines[routineIndex])
        guard updatedRoutine != routines[routineIndex] else { return }
        routines[routineIndex] = updatedRoutine
        routinesDidChange()
    }

    private func routinesDidChange() {
        routineStore.saveRoutines(routines)
        updateKeepAwakeAssertion()
    }

    /// Holds a "prevent idle sleep" assertion only while some routine's job
    /// is running, so an unattended routine at 3 am can finish but the Mac
    /// still sleeps normally the rest of the time.
    private func updateKeepAwakeAssertion() {
        let anyRoutineIsRunning = routines.contains { $0.isRunning }
        if anyRoutineIsRunning && keepAwakeAssertionID == nil {
            var newAssertionID = IOPMAssertionID(0)
            let creationResult = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Deskbuddy is running a routine" as CFString,
                &newAssertionID
            )
            if creationResult == kIOReturnSuccess {
                keepAwakeAssertionID = newAssertionID
            }
        } else if !anyRoutineIsRunning {
            releaseKeepAwakeAssertion()
        }
    }

    private func releaseKeepAwakeAssertion() {
        guard let keepAwakeAssertionID else { return }
        IOPMAssertionRelease(keepAwakeAssertionID)
        self.keepAwakeAssertionID = nil
    }
}
