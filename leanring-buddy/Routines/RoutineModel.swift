//
//  RoutineModel.swift
//  leanring-buddy
//
//  Pure (Foundation-only) model of a routine: a prompt Deskbuddy runs as a
//  background job on a schedule (daily at a time, weekdays at a time, every
//  N hours, or weekly on a day and time). Holds the next-fire computation,
//  the "is it due now" decision, the run bookkeeping (pause after three
//  failures in a row) and persistence in UserDefaults
//  (`deskbuddy.routines.v1`).
//
//  Calendar times are computed with `Calendar.nextDate(after:matching:…)`
//  so daylight-saving changes are handled by Foundation: a time that does
//  not exist on a spring-forward day fires at the next existing time (02:30
//  becomes 03:00), and a time that happens twice on a fall-back day fires
//  only on its first occurrence. "Every N hours" counts real elapsed time,
//  so a DST change never shortens or stretches the interval.
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

// MARK: - Schedule

nonisolated enum RoutineSchedule: Codable, Equatable, Sendable {
    case daily(hour: Int, minute: Int)
    /// Monday to Friday. Fixed rather than locale-dependent so "every
    /// weekday" always means what the user most likely said.
    case weekdays(hour: Int, minute: Int)
    case everyNHours(intervalHours: Int)
    /// `weekday` uses Calendar numbering: 1 = Sunday … 7 = Saturday.
    case weekly(weekday: Int, hour: Int, minute: Int)

    static let minimumIntervalHours = 1
    static let maximumIntervalHours = 24

    /// Calendar weekday numbers (1 = Sunday) that count as weekdays.
    static let mondayToFridayWeekdayNumbers: Set<Int> = [2, 3, 4, 5, 6]

    /// English weekday names in Calendar order (index 0 = Sunday), used by
    /// the MCP tools and the model-facing summaries.
    static let englishWeekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// True when every number is in range. Invalid schedules never reach
    /// storage; this guards decoded data that was edited by hand.
    var isValid: Bool {
        switch self {
        case .daily(let hour, let minute), .weekdays(let hour, let minute):
            return Self.isValidTimeOfDay(hour: hour, minute: minute)
        case .everyNHours(let intervalHours):
            return (Self.minimumIntervalHours...Self.maximumIntervalHours).contains(intervalHours)
        case .weekly(let weekday, let hour, let minute):
            return (1...7).contains(weekday) && Self.isValidTimeOfDay(hour: hour, minute: minute)
        }
    }

    static func isValidTimeOfDay(hour: Int, minute: Int) -> Bool {
        (0...23).contains(hour) && (0...59).contains(minute)
    }

    /// The first time strictly after `referenceDate` this schedule fires, or
    /// nil for an invalid schedule.
    func nextFireDate(after referenceDate: Date, calendar: Calendar) -> Date? {
        guard isValid else { return nil }
        switch self {
        case .daily(let hour, let minute):
            return Self.nextCalendarDate(after: referenceDate, matching: DateComponents(hour: hour, minute: minute), calendar: calendar)

        case .weekdays(let hour, let minute):
            // Walk day by day from the next matching time until it lands on
            // Monday–Friday; at most three hops (Friday evening → Monday).
            var candidateDate = Self.nextCalendarDate(after: referenceDate, matching: DateComponents(hour: hour, minute: minute), calendar: calendar)
            var remainingHopCount = 7
            while let currentCandidateDate = candidateDate, remainingHopCount > 0 {
                let candidateWeekday = calendar.component(.weekday, from: currentCandidateDate)
                if Self.mondayToFridayWeekdayNumbers.contains(candidateWeekday) {
                    return currentCandidateDate
                }
                candidateDate = Self.nextCalendarDate(after: currentCandidateDate, matching: DateComponents(hour: hour, minute: minute), calendar: calendar)
                remainingHopCount -= 1
            }
            return nil

        case .everyNHours(let intervalHours):
            return referenceDate.addingTimeInterval(TimeInterval(intervalHours) * 3600)

        case .weekly(let weekday, let hour, let minute):
            return Self.nextCalendarDate(after: referenceDate, matching: DateComponents(hour: hour, minute: minute, weekday: weekday), calendar: calendar)
        }
    }

    /// How late a missed run (the Mac was asleep or Deskbuddy was closed)
    /// may still start. A "morning briefing at 9" should run when the Mac
    /// wakes at 10:30, but not when it is opened at 22:00. Interval routines
    /// always catch up once, since running late is what they are for.
    var missedRunGraceInterval: TimeInterval {
        switch self {
        case .everyNHours(let intervalHours):
            return TimeInterval(intervalHours) * 3600
        case .daily, .weekdays, .weekly:
            return 4 * 3600
        }
    }

    /// Plain English, for the model (MCP results). The settings page builds
    /// its own localized text.
    var englishSummary: String {
        switch self {
        case .daily(let hour, let minute):
            return "every day at \(Self.twentyFourHourTimeText(hour: hour, minute: minute))"
        case .weekdays(let hour, let minute):
            return "every weekday (Monday to Friday) at \(Self.twentyFourHourTimeText(hour: hour, minute: minute))"
        case .everyNHours(let intervalHours):
            return intervalHours == 1 ? "every hour" : "every \(intervalHours) hours"
        case .weekly(let weekday, let hour, let minute):
            let weekdayName = (1...7).contains(weekday) ? Self.englishWeekdayNames[weekday - 1] : "?"
            return "every \(weekdayName) at \(Self.twentyFourHourTimeText(hour: hour, minute: minute))"
        }
    }

    static func twentyFourHourTimeText(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    /// `.nextTime` moves a time skipped by spring-forward to the next
    /// existing time; `.first` picks the first of two repeated fall-back
    /// times, and the search after it then moves on to the next day.
    private static func nextCalendarDate(after referenceDate: Date, matching dateComponents: DateComponents, calendar: Calendar) -> Date? {
        calendar.nextDate(
            after: referenceDate,
            matching: dateComponents,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        )
    }
}

// MARK: - Routine

nonisolated enum RoutineRunStatus: String, Codable, Equatable, Sendable {
    case running
    case succeeded
    case failed
    /// The user cancelled or removed the job, or Deskbuddy quit before the
    /// job could start. Not counted as a failure.
    case cancelled
}

/// How one run ended.
nonisolated enum RoutineRunOutcome: Equatable, Sendable {
    case succeeded
    case failed
    case cancelled

    /// Nil while the job is still working.
    init?(finishedJobStatus: AgentJobStatus) {
        switch finishedJobStatus {
        case .done: self = .succeeded
        case .failed: self = .failed
        case .cancelled: self = .cancelled
        case .queued, .running, .waitingForAnswer: return nil
        }
    }
}

/// What the scheduler should do with a routine right now.
nonisolated enum RoutineDueDecision: Equatable, Sendable {
    /// Start a run for the occurrence at `scheduledFireDate`.
    case runNow(scheduledFireDate: Date)
    case waitUntil(Date)
    case paused
    case alreadyRunning
    /// Only for a schedule that can't fire (invalid data).
    case neverRuns
}

nonisolated struct Routine: Codable, Equatable, Identifiable, Sendable {
    static let maximumTitleLength = 80
    static let maximumPromptLength = 4000
    static let maximumRoutineCount = 50
    static let consecutiveFailuresBeforePause = 3

    let id: String
    var title: String
    var prompt: String
    var schedule: RoutineSchedule
    var isPaused: Bool
    let createdAt: Date
    /// When the last run started (for "Ran" and display), nil before the first.
    var lastRunAt: Date?
    var lastRunStatus: RoutineRunStatus?
    var consecutiveFailures: Int
    /// Finished runs (succeeded, failed or cancelled).
    var runCount: Int
    /// The schedule only fires after this date. It moves to the occurrence a
    /// run was started for (so interval routines keep their grid instead of
    /// drifting by the timer's granularity) and to "now" when the routine is
    /// created, resumed or rescheduled (so those never trigger a catch-up
    /// run for an occurrence the user did not expect).
    var scheduleAnchorDate: Date
    /// The job of the run in progress, once it has started.
    var activeJobID: String?
    var lastErrorMessage: String?

    init(
        id: String,
        title: String,
        prompt: String,
        schedule: RoutineSchedule,
        createdAt: Date,
        isPaused: Bool = false,
        lastRunAt: Date? = nil,
        lastRunStatus: RoutineRunStatus? = nil,
        consecutiveFailures: Int = 0,
        runCount: Int = 0,
        scheduleAnchorDate: Date? = nil,
        activeJobID: String? = nil,
        lastErrorMessage: String? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.createdAt = createdAt
        self.isPaused = isPaused
        self.lastRunAt = lastRunAt
        self.lastRunStatus = lastRunStatus
        self.consecutiveFailures = consecutiveFailures
        self.runCount = runCount
        self.scheduleAnchorDate = scheduleAnchorDate ?? createdAt
        self.activeJobID = activeJobID
        self.lastErrorMessage = lastErrorMessage
    }

    var isRunning: Bool { lastRunStatus == .running }

    /// Paused by the failure rule rather than by the user.
    var isPausedAfterFailures: Bool {
        isPaused && consecutiveFailures >= Self.consecutiveFailuresBeforePause
    }

    // MARK: Scheduling

    func dueDecision(now: Date, calendar: Calendar) -> RoutineDueDecision {
        if isPaused { return .paused }
        if isRunning { return .alreadyRunning }
        guard let firstPendingFireDate = schedule.nextFireDate(after: scheduleAnchorDate, calendar: calendar) else {
            return .neverRuns
        }
        if firstPendingFireDate > now {
            return .waitUntil(firstPendingFireDate)
        }

        // One or more occurrences were missed. Only the latest one can run
        // (no burst of catch-up runs); it runs if it is recent enough.
        var latestMissedFireDate = firstPendingFireDate
        var remainingStepCount = 10_000
        while remainingStepCount > 0,
              let followingFireDate = schedule.nextFireDate(after: latestMissedFireDate, calendar: calendar),
              followingFireDate <= now {
            latestMissedFireDate = followingFireDate
            remainingStepCount -= 1
        }

        if now.timeIntervalSince(latestMissedFireDate) <= schedule.missedRunGraceInterval {
            return .runNow(scheduledFireDate: latestMissedFireDate)
        }
        guard let upcomingFireDate = schedule.nextFireDate(after: now, calendar: calendar) else {
            return .neverRuns
        }
        return .waitUntil(upcomingFireDate)
    }

    /// When the routine will run next, for display: now when due, nil when
    /// paused or running.
    func nextRunDate(now: Date, calendar: Calendar) -> Date? {
        switch dueDecision(now: now, calendar: calendar) {
        case .runNow: return now
        case .waitUntil(let upcomingFireDate): return upcomingFireDate
        case .paused, .alreadyRunning, .neverRuns: return nil
        }
    }

    // MARK: Run bookkeeping

    /// Marks a run as started for one occurrence, before the job exists, so
    /// the scheduler never starts the same occurrence twice.
    func beginningRun(scheduledFireDate: Date, startedAt: Date) -> Routine {
        var updatedRoutine = self
        updatedRoutine.lastRunStatus = .running
        updatedRoutine.lastRunAt = startedAt
        updatedRoutine.scheduleAnchorDate = max(scheduledFireDate, scheduleAnchorDate)
        updatedRoutine.activeJobID = nil
        updatedRoutine.lastErrorMessage = nil
        return updatedRoutine
    }

    func attachingJob(jobID: String) -> Routine {
        var updatedRoutine = self
        updatedRoutine.activeJobID = jobID
        return updatedRoutine
    }

    /// Records how the run ended. Three failures in a row pause the
    /// routine; a success resets the count; a cancel leaves it as it was.
    func finishingRun(outcome: RoutineRunOutcome, errorMessage: String? = nil) -> Routine {
        var updatedRoutine = self
        updatedRoutine.activeJobID = nil
        updatedRoutine.runCount += 1
        switch outcome {
        case .succeeded:
            updatedRoutine.lastRunStatus = .succeeded
            updatedRoutine.consecutiveFailures = 0
            updatedRoutine.lastErrorMessage = nil
        case .failed:
            updatedRoutine.lastRunStatus = .failed
            updatedRoutine.consecutiveFailures += 1
            updatedRoutine.lastErrorMessage = errorMessage
            if updatedRoutine.consecutiveFailures >= Self.consecutiveFailuresBeforePause {
                updatedRoutine.isPaused = true
            }
        case .cancelled:
            updatedRoutine.lastRunStatus = .cancelled
            updatedRoutine.lastErrorMessage = nil
        }
        return updatedRoutine
    }

    func pausing() -> Routine {
        var updatedRoutine = self
        updatedRoutine.isPaused = true
        return updatedRoutine
    }

    /// Resuming forgets earlier failures (otherwise one more failure would
    /// pause it again) and counts the schedule from now.
    func resuming(now: Date) -> Routine {
        var updatedRoutine = self
        updatedRoutine.isPaused = false
        updatedRoutine.consecutiveFailures = 0
        updatedRoutine.scheduleAnchorDate = now
        return updatedRoutine
    }

    func rescheduling(to newSchedule: RoutineSchedule, now: Date) -> Routine {
        var updatedRoutine = self
        updatedRoutine.schedule = newSchedule
        updatedRoutine.scheduleAnchorDate = now
        return updatedRoutine
    }

    // MARK: Naming

    /// `routine-<unix milliseconds>-<random hex>`.
    static func makeRoutineID(createdAt: Date) -> String {
        let unixMilliseconds = Int64((createdAt.timeIntervalSince1970 * 1000).rounded())
        return "routine-\(unixMilliseconds)-\(String(format: "%06x", UInt32.random(in: 0...0xFFFFFF)))"
    }
}

// MARK: - Persistence

/// Keeps the routines as JSON in UserDefaults.
nonisolated struct RoutineStore: @unchecked Sendable {
    static let userDefaultsKey = "deskbuddy.routines.v1"

    let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    /// Unreadable data yields an empty list rather than a crash; routines
    /// with an invalid schedule (hand-edited data) are dropped.
    func loadRoutines() -> [Routine] {
        guard let storedRoutinesData = userDefaults.data(forKey: Self.userDefaultsKey) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .millisecondsSince1970
        guard let storedRoutines = try? jsonDecoder.decode([Routine].self, from: storedRoutinesData) else { return [] }
        return storedRoutines.filter { $0.schedule.isValid }
    }

    func saveRoutines(_ routines: [Routine]) {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .millisecondsSince1970
        guard let encodedRoutinesData = try? jsonEncoder.encode(routines) else { return }
        userDefaults.set(encodedRoutinesData, forKey: Self.userDefaultsKey)
    }
}
