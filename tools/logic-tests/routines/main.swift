// Standalone logic tests for routines and proactive suggestions: next-fire
// for every schedule kind across DST changes (America/Toronto and
// Europe/Paris), month and year ends and leap days; the due decision
// (missed runs, grace, no catch-up bursts, no drift); pause after three
// failures, resume, reschedule; the store; the routines_* MCP tools
// (validation, results, the backend edit path); and the proactive daily
// slot, sweep prompt and tolerant suggestions.json parsing.
// Compiled with the app sources in sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

func makeCalendar(timeZoneIdentifier: String) -> Calendar {
    var gregorianCalendar = Calendar(identifier: .gregorian)
    gregorianCalendar.timeZone = TimeZone(identifier: timeZoneIdentifier)!
    gregorianCalendar.locale = Locale(identifier: "en_US_POSIX")
    return gregorianCalendar
}

let torontoCalendar = makeCalendar(timeZoneIdentifier: "America/Toronto")
let parisCalendar = makeCalendar(timeZoneIdentifier: "Europe/Paris")

/// Parses an ISO 8601 timestamp with its offset ("2026-03-08T03:00:00-04:00").
func date(_ isoText: String) -> Date {
    let isoFormatter = ISO8601DateFormatter()
    isoFormatter.formatOptions = [.withInternetDateTime]
    guard let parsedDate = isoFormatter.date(from: isoText) else { fatalError("bad test date \(isoText)") }
    return parsedDate
}

func json(_ jsonText: String) -> LocalMCPJSONValue {
    (try? LocalMCPJSONValue.parse(Data(jsonText.utf8))) ?? .null
}

func nextFire(_ schedule: RoutineSchedule, after isoText: String, _ calendar: Calendar = torontoCalendar) -> Date? {
    schedule.nextFireDate(after: date(isoText), calendar: calendar)
}

// MARK: - Next fire: daily

print("Next fire: daily")
check(nextFire(.daily(hour: 9, minute: 0), after: "2026-03-02T08:00:00-05:00") == date("2026-03-02T09:00:00-05:00"), "daily 09:00 later the same day")
check(nextFire(.daily(hour: 9, minute: 0), after: "2026-03-02T09:00:00-05:00") == date("2026-03-03T09:00:00-05:00"), "strictly after: exactly 09:00 moves to the next day")
check(nextFire(.daily(hour: 9, minute: 0), after: "2026-03-07T10:00:00-05:00") == date("2026-03-08T09:00:00-04:00"), "daily 09:00 stays 09:00 local on the spring-forward day (23 h later)")
check(nextFire(.daily(hour: 9, minute: 0), after: "2026-10-31T09:00:00-04:00") == date("2026-11-01T09:00:00-05:00"), "daily 09:00 stays 09:00 local on the fall-back day (25 h later)")
check(nextFire(.daily(hour: 2, minute: 30), after: "2026-03-07T12:00:00-05:00") == date("2026-03-08T03:00:00-04:00"), "02:30 skipped by spring-forward fires at the next existing time, 03:00")
check(nextFire(.daily(hour: 2, minute: 30), after: "2026-03-08T03:00:00-04:00") == date("2026-03-09T02:30:00-04:00"), "after the shifted 03:00 run, the next run is 02:30 the next day (no double fire)")
check(nextFire(.daily(hour: 1, minute: 30), after: "2026-10-31T12:00:00-04:00") == date("2026-11-01T01:30:00-04:00"), "01:30 repeated by fall-back fires on its first occurrence")
check(nextFire(.daily(hour: 1, minute: 30), after: "2026-11-01T01:30:00-04:00") == date("2026-11-02T01:30:00-05:00"), "the repeated 01:30 does not fire a second time that night")
check(nextFire(.daily(hour: 2, minute: 30), after: "2026-03-28T12:00:00+01:00", parisCalendar) == date("2026-03-29T03:00:00+02:00"), "Paris: 02:30 on the spring-forward day fires at 03:00")
check(nextFire(.daily(hour: 2, minute: 30), after: "2026-10-24T12:00:00+02:00", parisCalendar) == date("2026-10-25T02:30:00+02:00"), "Paris: repeated 02:30 fires on its first occurrence")
check(nextFire(.daily(hour: 2, minute: 30), after: "2026-10-25T02:30:00+02:00", parisCalendar) == date("2026-10-26T02:30:00+01:00"), "Paris: and not again at the second 02:30")
check(nextFire(.daily(hour: 23, minute: 30), after: "2026-01-31T23:45:00-05:00") == date("2026-02-01T23:30:00-05:00"), "daily across January 31 → February 1")
check(nextFire(.daily(hour: 8, minute: 0), after: "2026-02-28T09:00:00-05:00") == date("2026-03-01T08:00:00-05:00"), "daily across February 28 → March 1 (non-leap year)")
check(nextFire(.daily(hour: 8, minute: 0), after: "2028-02-28T09:00:00-05:00") == date("2028-02-29T08:00:00-05:00"), "daily lands on February 29 in a leap year")
check(nextFire(.daily(hour: 0, minute: 0), after: "2026-12-31T12:00:00-05:00") == date("2027-01-01T00:00:00-05:00"), "daily midnight across the year end")
check(nextFire(.daily(hour: 18, minute: 0), after: "2026-04-30T19:00:00-04:00") == date("2026-05-01T18:00:00-04:00"), "daily across a 30-day month end")

// MARK: - Next fire: weekdays

print("Next fire: weekdays")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-03-02T08:00:00-05:00") == date("2026-03-02T09:00:00-05:00"), "Monday before 09:00 → Monday 09:00")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-03-06T10:00:00-05:00") == date("2026-03-09T09:00:00-04:00"), "Friday after 09:00 → Monday 09:00, across the spring-forward weekend")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-03-07T10:00:00-05:00") == date("2026-03-09T09:00:00-04:00"), "Saturday → Monday")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-10-30T10:00:00-04:00") == date("2026-11-02T09:00:00-05:00"), "Friday → Monday across the fall-back weekend")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-07-31T10:00:00-04:00") == date("2026-08-03T09:00:00-04:00"), "Friday July 31 → Monday August 3 (month end)")
check(nextFire(.weekdays(hour: 9, minute: 0), after: "2026-03-03T09:30:00-05:00") == date("2026-03-04T09:00:00-05:00"), "Tuesday after 09:00 → Wednesday")

// MARK: - Next fire: weekly

print("Next fire: weekly")
check(nextFire(.weekly(weekday: 2, hour: 9, minute: 0), after: "2026-03-04T12:00:00-05:00") == date("2026-03-09T09:00:00-04:00"), "weekly Monday 09:00 from a Wednesday, across spring-forward")
check(nextFire(.weekly(weekday: 2, hour: 9, minute: 0), after: "2026-10-26T10:00:00-04:00") == date("2026-11-02T09:00:00-05:00"), "weekly Monday 09:00 across fall-back (one week minus nothing local)")
check(nextFire(.weekly(weekday: 1, hour: 2, minute: 30), after: "2026-03-05T12:00:00-05:00") == date("2026-03-08T03:00:00-04:00"), "weekly Sunday 02:30 on the spring-forward Sunday fires at 03:00")
check(nextFire(.weekly(weekday: 1, hour: 2, minute: 30), after: "2026-03-08T03:00:00-04:00") == date("2026-03-15T02:30:00-04:00"), "then the following Sunday at 02:30")
check(nextFire(.weekly(weekday: 7, hour: 10, minute: 0), after: "2026-01-31T11:00:00-05:00") == date("2026-02-07T10:00:00-05:00"), "weekly Saturday from Saturday January 31 after 10:00 → February 7")
check(nextFire(.weekly(weekday: 7, hour: 10, minute: 0), after: "2026-01-31T09:00:00-05:00") == date("2026-01-31T10:00:00-05:00"), "weekly Saturday later the same Saturday")
check(nextFire(.weekly(weekday: 6, hour: 17, minute: 0), after: "2026-12-26T12:00:00-05:00") == date("2027-01-01T17:00:00-05:00"), "weekly Friday across the year end")

// MARK: - Next fire: every N hours

print("Next fire: every N hours")
let springIntervalFire = nextFire(.everyNHours(intervalHours: 3), after: "2026-03-08T00:30:00-05:00")
check(springIntervalFire == date("2026-03-08T04:30:00-04:00"), "every 3 hours across spring-forward is 3 real hours (00:30 EST → 04:30 EDT)")
let fallIntervalFire = nextFire(.everyNHours(intervalHours: 3), after: "2026-11-01T00:30:00-04:00")
check(fallIntervalFire == date("2026-11-01T02:30:00-05:00"), "every 3 hours across fall-back is 3 real hours (00:30 EDT → 02:30 EST)")
check(nextFire(.everyNHours(intervalHours: 24), after: "2026-02-28T12:00:00-05:00") == date("2026-03-01T12:00:00-05:00"), "every 24 hours across a month end")

// MARK: - Invalid schedules

print("Invalid schedules")
check(nextFire(.daily(hour: 24, minute: 0), after: "2026-03-02T08:00:00-05:00") == nil, "hour 24 never fires")
check(nextFire(.daily(hour: 9, minute: 60), after: "2026-03-02T08:00:00-05:00") == nil, "minute 60 never fires")
check(nextFire(.everyNHours(intervalHours: 0), after: "2026-03-02T08:00:00-05:00") == nil, "interval 0 never fires")
check(nextFire(.everyNHours(intervalHours: 25), after: "2026-03-02T08:00:00-05:00") == nil, "interval 25 never fires")
check(nextFire(.weekly(weekday: 8, hour: 9, minute: 0), after: "2026-03-02T08:00:00-05:00") == nil, "weekday 8 never fires")
check(RoutineSchedule.weekdays(hour: 9, minute: 5).englishSummary == "every weekday (Monday to Friday) at 09:05", "English summary for weekdays")
check(RoutineSchedule.weekly(weekday: 2, hour: 17, minute: 0).englishSummary == "every monday at 17:00", "English summary for weekly")

// MARK: - Due decision

print("Due decision")
let mondayMorningRoutine = Routine(
    id: "routine-1",
    title: "Inbox brief",
    prompt: "Summarise my unread email",
    schedule: .daily(hour: 9, minute: 0),
    createdAt: date("2026-03-02T08:00:00-05:00")
)
check(mondayMorningRoutine.dueDecision(now: date("2026-03-02T08:59:00-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-02T09:00:00-05:00")), "before the time: wait until 09:00")
check(mondayMorningRoutine.dueDecision(now: date("2026-03-02T09:00:10-05:00"), calendar: torontoCalendar) == .runNow(scheduledFireDate: date("2026-03-02T09:00:00-05:00")), "just after the time: run now for 09:00")

let runningRoutine = mondayMorningRoutine.beginningRun(scheduledFireDate: date("2026-03-02T09:00:00-05:00"), startedAt: date("2026-03-02T09:00:10-05:00"))
check(runningRoutine.isRunning && runningRoutine.dueDecision(now: date("2026-03-02T09:00:40-05:00"), calendar: torontoCalendar) == .alreadyRunning, "a started run is not started again")
check(runningRoutine.nextRunDate(now: date("2026-03-02T09:00:40-05:00"), calendar: torontoCalendar) == nil, "no next run shown while running")
let succeededRoutine = runningRoutine.attachingJob(jobID: "job-1").finishingRun(outcome: .succeeded)
check(succeededRoutine.dueDecision(now: date("2026-03-02T09:30:00-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-03T09:00:00-05:00")), "after a run: wait for tomorrow 09:00")
check(succeededRoutine.runCount == 1 && succeededRoutine.lastRunStatus == .succeeded && succeededRoutine.activeJobID == nil, "a finished run counts, records success and detaches the job")
check(succeededRoutine.lastRunAt == date("2026-03-02T09:00:10-05:00"), "lastRunAt is when the run started")

check(succeededRoutine.dueDecision(now: date("2026-03-03T11:30:00-05:00"), calendar: torontoCalendar) == .runNow(scheduledFireDate: date("2026-03-03T09:00:00-05:00")), "missed by 2.5 h (Mac asleep): runs on wake")
check(succeededRoutine.dueDecision(now: date("2026-03-03T14:00:00-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-04T09:00:00-05:00")), "missed by 5 h: skipped, waits for tomorrow")
check(succeededRoutine.nextRunDate(now: date("2026-03-03T14:00:00-05:00"), calendar: torontoCalendar) == date("2026-03-04T09:00:00-05:00"), "next run shown for a skipped occurrence is tomorrow")
check(succeededRoutine.dueDecision(now: date("2026-03-06T10:00:00-05:00"), calendar: torontoCalendar) == .runNow(scheduledFireDate: date("2026-03-06T09:00:00-05:00")), "several days missed: only the latest occurrence runs, once")

let intervalRoutine = Routine(id: "routine-2", title: "Flight price", prompt: "Check the flight price", schedule: .everyNHours(intervalHours: 3), createdAt: date("2026-03-02T00:00:00-05:00"))
check(intervalRoutine.dueDecision(now: date("2026-03-02T10:00:00-05:00"), calendar: torontoCalendar) == .runNow(scheduledFireDate: date("2026-03-02T09:00:00-05:00")), "interval routine catches up once with the latest grid slot")
let lateIntervalRun = intervalRoutine.beginningRun(scheduledFireDate: date("2026-03-02T09:00:00-05:00"), startedAt: date("2026-03-02T10:00:00-05:00")).finishingRun(outcome: .succeeded)
check(lateIntervalRun.dueDecision(now: date("2026-03-02T10:05:00-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-02T12:00:00-05:00")), "interval keeps its grid after a late start (no drift)")
let slightlyLateIntervalRun = intervalRoutine.beginningRun(scheduledFireDate: date("2026-03-02T03:00:00-05:00"), startedAt: date("2026-03-02T03:00:25-05:00")).finishingRun(outcome: .succeeded)
check(slightlyLateIntervalRun.nextRunDate(now: date("2026-03-02T03:01:00-05:00"), calendar: torontoCalendar) == date("2026-03-02T06:00:00-05:00"), "timer lag doesn't shift the next interval run")

let pausedRoutine = mondayMorningRoutine.pausing()
check(pausedRoutine.dueDecision(now: date("2026-03-02T09:00:10-05:00"), calendar: torontoCalendar) == .paused && pausedRoutine.nextRunDate(now: date("2026-03-02T09:00:10-05:00"), calendar: torontoCalendar) == nil, "a paused routine never runs and shows no next run")
check(pausedRoutine.resuming(now: date("2026-03-02T09:30:00-05:00")).dueDecision(now: date("2026-03-02T09:30:05-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-03T09:00:00-05:00")), "resuming after today's time doesn't fire a catch-up run")
check(pausedRoutine.resuming(now: date("2026-03-02T08:30:00-05:00")).dueDecision(now: date("2026-03-02T09:00:05-05:00"), calendar: torontoCalendar) == .runNow(scheduledFireDate: date("2026-03-02T09:00:00-05:00")), "resuming before today's time runs today")
check(mondayMorningRoutine.rescheduling(to: .daily(hour: 7, minute: 0), now: date("2026-03-02T08:00:00-05:00")).dueDecision(now: date("2026-03-02T08:00:05-05:00"), calendar: torontoCalendar) == .waitUntil(date("2026-03-03T07:00:00-05:00")), "rescheduling to an earlier time today waits for tomorrow")
let invalidScheduleRoutine = Routine(id: "routine-x", title: "x", prompt: "x", schedule: .daily(hour: 30, minute: 0), createdAt: date("2026-03-02T08:00:00-05:00"))
check(invalidScheduleRoutine.dueDecision(now: date("2026-03-02T09:00:00-05:00"), calendar: torontoCalendar) == .neverRuns, "an invalid schedule never runs")

// MARK: - Failure rules

print("Failure rules")
func runOnce(_ routine: Routine, outcome: RoutineRunOutcome) -> Routine {
    routine
        .beginningRun(scheduledFireDate: date("2026-03-02T09:00:00-05:00"), startedAt: date("2026-03-02T09:00:10-05:00"))
        .attachingJob(jobID: "job-x")
        .finishingRun(outcome: outcome, errorMessage: outcome == .failed ? "harness crashed" : nil)
}
let onceFailed = runOnce(mondayMorningRoutine, outcome: .failed)
let twiceFailed = runOnce(onceFailed, outcome: .failed)
let threeTimesFailed = runOnce(twiceFailed, outcome: .failed)
check(onceFailed.consecutiveFailures == 1 && !onceFailed.isPaused && onceFailed.lastRunStatus == .failed && onceFailed.lastErrorMessage == "harness crashed", "one failure is recorded with its message, not paused")
check(!twiceFailed.isPaused, "two failures in a row: still active")
check(threeTimesFailed.isPaused && threeTimesFailed.isPausedAfterFailures && threeTimesFailed.runCount == 3, "three failures in a row pause the routine")
check(runOnce(twiceFailed, outcome: .succeeded).consecutiveFailures == 0, "a success resets the failure count")
let cancelledAfterFailures = runOnce(twiceFailed, outcome: .cancelled)
check(cancelledAfterFailures.consecutiveFailures == 2 && !cancelledAfterFailures.isPaused && cancelledAfterFailures.lastRunStatus == .cancelled, "a cancel neither counts as a failure nor resets the count")
check(runOnce(cancelledAfterFailures, outcome: .failed).isPaused, "the third real failure after a cancel pauses it")
let resumedAfterFailures = threeTimesFailed.resuming(now: date("2026-03-03T08:00:00-05:00"))
check(!resumedAfterFailures.isPaused && resumedAfterFailures.consecutiveFailures == 0 && !runOnce(resumedAfterFailures, outcome: .failed).isPaused, "resume clears the failures, so one more failure doesn't re-pause")
check(mondayMorningRoutine.pausing().consecutiveFailures == 0 && !mondayMorningRoutine.pausing().isPausedAfterFailures, "a manual pause is not 'paused after failed runs'")
check(RoutineRunOutcome(finishedJobStatus: .done) == .succeeded && RoutineRunOutcome(finishedJobStatus: .failed) == .failed && RoutineRunOutcome(finishedJobStatus: .cancelled) == .cancelled, "job done/failed/cancelled map to run outcomes")
check(RoutineRunOutcome(finishedJobStatus: .running) == nil && RoutineRunOutcome(finishedJobStatus: .waitingForAnswer) == nil && RoutineRunOutcome(finishedJobStatus: .queued) == nil, "unfinished job statuses are not outcomes")

// MARK: - Store

print("Store")
let testDefaultsSuiteName = "deskbuddy-routines-tests-\(UUID().uuidString)"
let testUserDefaults = UserDefaults(suiteName: testDefaultsSuiteName)!
let routineStore = RoutineStore(userDefaults: testUserDefaults)
check(routineStore.loadRoutines().isEmpty, "no data → no routines")
routineStore.saveRoutines([mondayMorningRoutine, threeTimesFailed, intervalRoutine, invalidScheduleRoutine])
let reloadedRoutines = routineStore.loadRoutines()
check(reloadedRoutines.map(\.id) == ["routine-1", "routine-1", "routine-2"], "routines round-trip in order; an invalid schedule is dropped")
check(reloadedRoutines[1] == threeTimesFailed && reloadedRoutines[2].schedule == .everyNHours(intervalHours: 3), "every field round-trips")
testUserDefaults.set(Data("not json".utf8), forKey: RoutineStore.userDefaultsKey)
check(routineStore.loadRoutines().isEmpty, "unreadable data → no routines, no crash")
testUserDefaults.removePersistentDomain(forName: testDefaultsSuiteName)

// MARK: - Tools: schedule parsing

print("Tools: schedule parsing")
func parsedSchedule(_ scheduleJSONText: String) -> RoutineSchedule? {
    if case .success(let schedule) = LocalMCPRoutineTools.parseSchedule(json(scheduleJSONText)) { return schedule }
    return nil
}
check(parsedSchedule("{\"kind\":\"daily\",\"time\":\"09:00\"}") == .daily(hour: 9, minute: 0), "daily HH:MM")
check(parsedSchedule("{\"kind\":\"daily\",\"time\":\"9:05\"}") == .daily(hour: 9, minute: 5), "single-digit hour accepted")
check(parsedSchedule("{\"kind\":\"weekdays\",\"time\":\"17:30\"}") == .weekdays(hour: 17, minute: 30), "weekdays")
check(parsedSchedule("{\"kind\":\"weekly\",\"weekday\":\"Monday\",\"time\":\"08:00\"}") == .weekly(weekday: 2, hour: 8, minute: 0), "weekly day name, any case → Calendar weekday 2")
check(parsedSchedule("{\"kind\":\"weekly\",\"weekday\":\"sunday\",\"time\":\"08:00\"}") == .weekly(weekday: 1, hour: 8, minute: 0), "sunday → Calendar weekday 1")
check(parsedSchedule("{\"kind\":\"every_n_hours\",\"hours\":3}") == .everyNHours(intervalHours: 3), "every_n_hours")
for invalidScheduleText in [
    "\"daily\"", "{}", "{\"kind\":\"hourly\"}", "{\"kind\":\"daily\"}", "{\"kind\":\"daily\",\"time\":\"9am\"}",
    "{\"kind\":\"daily\",\"time\":\"24:00\"}", "{\"kind\":\"daily\",\"time\":\"09:60\"}", "{\"kind\":\"daily\",\"time\":\"9:5\"}",
    "{\"kind\":\"daily\",\"time\":\"09:00:00\"}", "{\"kind\":\"weekly\",\"time\":\"09:00\"}", "{\"kind\":\"weekly\",\"weekday\":\"funday\",\"time\":\"09:00\"}",
    "{\"kind\":\"every_n_hours\",\"hours\":0}", "{\"kind\":\"every_n_hours\",\"hours\":25}", "{\"kind\":\"every_n_hours\",\"hours\":1.5}", "{\"kind\":\"every_n_hours\"}",
] {
    check(parsedSchedule(invalidScheduleText) == nil, "refused: \(invalidScheduleText)")
}
for roundTripSchedule in [RoutineSchedule.daily(hour: 7, minute: 15), .weekdays(hour: 0, minute: 0), .everyNHours(intervalHours: 24), .weekly(weekday: 7, hour: 23, minute: 59)] {
    check(parsedSchedule(LocalMCPRoutineTools.scheduleJSON(roundTripSchedule).serializedString()) == roundTripSchedule, "schedule JSON round-trips: \(roundTripSchedule.englishSummary)")
}

// MARK: - Tools: create

print("Tools: create")
let toolNow = date("2026-03-02T08:00:00-05:00")
func create(_ argumentsText: String, existing existingRoutines: [Routine] = []) -> LocalMCPRoutineToolOutcome {
    LocalMCPRoutineTools.createRoutine(arguments: json(argumentsText), existingRoutines: existingRoutines, now: toolNow, calendar: torontoCalendar, newRoutineID: "routine-new")
}
let validCreateOutcome = create("{\"title\":\"  Inbox brief \",\"prompt\":\"Summarise my unread email\",\"schedule\":{\"kind\":\"weekdays\",\"time\":\"09:00\"}}", existing: [intervalRoutine])
let createdRoutineJSON = validCreateOutcome.result.structuredContent?["routine"]
check(!validCreateOutcome.result.isError && validCreateOutcome.updatedRoutines?.count == 2, "create appends a routine")
check(createdRoutineJSON?["id"]?.stringValue == "routine-new" && createdRoutineJSON?["title"]?.stringValue == "Inbox brief", "result has the id and the trimmed title")
check(createdRoutineJSON?["schedule"] == json("{\"kind\":\"weekdays\",\"time\":\"09:00\"}"), "result echoes the schedule JSON")
check(createdRoutineJSON?["nextRunAt"]?.stringValue == "2026-03-02T09:00:00-05:00", "nextRunAt is local time with its offset")
check(createdRoutineJSON?["summary"]?.stringValue == "every weekday (Monday to Friday) at 09:00" && createdRoutineJSON?["paused"] == .bool(false) && createdRoutineJSON?["runCount"]?.integerValue == 0, "result has the summary, paused and runCount")
check(validCreateOutcome.result.firstText == createdRoutineJSON.map { LocalMCPJSONValue.object(["routine": $0]).serializedString() }, "text content mirrors structuredContent")
check(validCreateOutcome.updatedRoutines?.last?.scheduleAnchorDate == toolNow && validCreateOutcome.updatedRoutines?.last?.createdAt == toolNow, "a new routine counts its schedule from now")

let longTitle = String(repeating: "t", count: Routine.maximumTitleLength + 1)
let longPrompt = String(repeating: "p", count: Routine.maximumPromptLength + 1)
let invalidCreateCases: [(String, String)] = [
    ("{\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "missing title"),
    ("{\"title\":\"   \",\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "blank title"),
    ("{\"title\":42,\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "non-string title"),
    ("{\"title\":\"\(longTitle)\",\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "title over 80 characters"),
    ("{\"title\":\"t\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "missing prompt"),
    ("{\"title\":\"t\",\"prompt\":\"\(longPrompt)\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", "prompt over 4000 characters"),
    ("{\"title\":\"t\",\"prompt\":\"p\"}", "missing schedule"),
    ("{\"title\":\"t\",\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"9am\"}}", "bad time"),
]
for (invalidArgumentsText, caseName) in invalidCreateCases {
    let invalidOutcome = create(invalidArgumentsText)
    check(invalidOutcome.result.isError && invalidOutcome.updatedRoutines == nil, "create refuses \(caseName) and changes nothing")
}
check(create("{\"title\":\"t\",\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"9am\"}}").result.structuredContent?["code"]?.stringValue == "invalid_schedule", "a bad schedule has code invalid_schedule")
let fullRoutineList = (0..<Routine.maximumRoutineCount).map { routineIndex in
    Routine(id: "routine-\(routineIndex)", title: "r", prompt: "p", schedule: .daily(hour: 9, minute: 0), createdAt: toolNow)
}
let overLimitOutcome = create("{\"title\":\"t\",\"prompt\":\"p\",\"schedule\":{\"kind\":\"daily\",\"time\":\"09:00\"}}", existing: fullRoutineList)
check(overLimitOutcome.result.isError && overLimitOutcome.result.structuredContent?["code"]?.stringValue == "limit_reached", "the 51st routine is refused with limit_reached")

// MARK: - Tools: list, update, delete

print("Tools: list, update, delete")
let existingToolRoutines = [mondayMorningRoutine, threeTimesFailed.attachingJob(jobID: "unused")]
let listOutcome = LocalMCPRoutineTools.listRoutines(existingRoutines: [mondayMorningRoutine, threeTimesFailed], now: toolNow, calendar: torontoCalendar)
let listedRoutines = listOutcome.result.structuredContent?["routines"]?.arrayValue
check(listOutcome.updatedRoutines == nil && listedRoutines?.count == 2, "list returns every routine and changes nothing")
check(listedRoutines?[1]["paused"] == .bool(true) && listedRoutines?[1]["consecutiveFailures"]?.integerValue == 3 && listedRoutines?[1]["lastRunStatus"]?.stringValue == "failed", "list shows paused, failures and last status")
check(listedRoutines?[1]["nextRunAt"] == nil && listedRoutines?[0]["nextRunAt"]?.stringValue == "2026-03-02T09:00:00-05:00", "paused routines have no nextRunAt")

func update(_ argumentsText: String, existing existingRoutines: [Routine] = existingToolRoutines) -> LocalMCPRoutineToolOutcome {
    LocalMCPRoutineTools.updateRoutine(arguments: json(argumentsText), existingRoutines: existingRoutines, now: toolNow, calendar: torontoCalendar)
}
let unknownUpdate = update("{\"id\":\"routine-missing\",\"title\":\"x\"}")
check(unknownUpdate.result.isError && unknownUpdate.result.structuredContent?["code"]?.stringValue == "not_found", "update of an unknown id → not_found")
check(update("{\"title\":\"x\"}").result.isError, "update needs an id")
check(update("{\"id\":\"routine-1\"}").result.isError && update("{\"id\":\"routine-1\"}").updatedRoutines == nil, "update with nothing to change is refused")
let renameOutcome = update("{\"id\":\"routine-1\",\"title\":\"Morning brief\"}")
check(renameOutcome.updatedRoutines?[0].title == "Morning brief" && renameOutcome.updatedRoutines?[0].prompt == mondayMorningRoutine.prompt, "update changes only the fields passed")
let rescheduleOutcome = update("{\"id\":\"routine-1\",\"schedule\":{\"kind\":\"weekly\",\"weekday\":\"friday\",\"time\":\"17:00\"}}")
check(rescheduleOutcome.updatedRoutines?[0].schedule == .weekly(weekday: 6, hour: 17, minute: 0) && rescheduleOutcome.updatedRoutines?[0].scheduleAnchorDate == toolNow, "reschedule replaces the schedule and counts from now")
let badRescheduleOutcome = update("{\"id\":\"routine-1\",\"title\":\"ok\",\"schedule\":{\"kind\":\"daily\",\"time\":\"25:00\"}}")
check(badRescheduleOutcome.result.isError && badRescheduleOutcome.updatedRoutines == nil, "an invalid field refuses the whole update (title not applied either)")
check(update("{\"id\":\"routine-1\",\"paused\":true}").updatedRoutines?[0].isPaused == true, "paused: true pauses")
let resumeOutcome = update("{\"id\":\"routine-1\",\"paused\":false}")
check(resumeOutcome.updatedRoutines?[1].isPaused == true && resumeOutcome.updatedRoutines?[0].isPaused == false, "update touches only the routine with that id")
let resumeFailedOutcome = update("{\"id\":\"routine-1\",\"paused\":false}", existing: [threeTimesFailed])
check(resumeFailedOutcome.updatedRoutines?[0].isPaused == false && resumeFailedOutcome.updatedRoutines?[0].consecutiveFailures == 0, "paused: false resumes and clears failures")
check(update("{\"id\":\"routine-1\",\"paused\":\"no\"}").result.isError, "paused must be a boolean")
check(update("{\"id\":\"routine-1\",\"prompt\":\"\"}").result.isError, "an empty prompt is refused")

let deleteOutcome = LocalMCPRoutineTools.deleteRoutine(arguments: json("{\"id\":\"routine-2\"}"), existingRoutines: [mondayMorningRoutine, intervalRoutine])
check(!deleteOutcome.result.isError && deleteOutcome.updatedRoutines?.map(\.id) == ["routine-1"] && deleteOutcome.result.structuredContent?["deleted"]?.stringValue == "routine-2", "delete removes the routine and reports its id")
let unknownDelete = LocalMCPRoutineTools.deleteRoutine(arguments: json("{\"id\":\"nope\"}"), existingRoutines: [mondayMorningRoutine])
check(unknownDelete.result.isError && unknownDelete.updatedRoutines == nil && unknownDelete.result.structuredContent?["code"]?.stringValue == "not_found", "delete of an unknown id → not_found")
check(LocalMCPRoutineTools.deleteRoutine(arguments: json("{}"), existingRoutines: [mondayMorningRoutine]).result.isError, "delete needs an id")

// MARK: - Tools: definitions through a backend

print("Tools: definitions through a backend")
actor InMemoryRoutineList {
    var routines: [Routine] = []
    func perform(_ routineListEdit: LocalMCPRoutineToolsBackend.RoutineListEdit) -> LocalMCPToolResult {
        let toolOutcome = routineListEdit(routines)
        if let updatedRoutines = toolOutcome.updatedRoutines { routines = updatedRoutines }
        return toolOutcome.result
    }
}
let inMemoryRoutineList = InMemoryRoutineList()
let routineToolRegistry = LocalMCPToolRegistry(tools: LocalMCPRoutineTools.toolDefinitions(
    backend: LocalMCPRoutineToolsBackend(performEdit: { routineListEdit in await inMemoryRoutineList.perform(routineListEdit) }),
    nowProvider: { toolNow },
    calendar: torontoCalendar
))
check(routineToolRegistry.tools.map(\.name) == ["routines_list", "routines_create", "routines_update", "routines_delete"], "four tools with the contract names")
check(routineToolRegistry.tools.allSatisfy { $0.inputSchema["type"]?.stringValue == "object" && $0.inputSchema["additionalProperties"] == .bool(false) }, "every schema is a closed object")
check(routineToolRegistry.tool(named: "routines_create")?.inputSchema["required"] == json("[\"title\",\"prompt\",\"schedule\"]"), "create requires title, prompt and schedule")
let createdThroughBackend = await routineToolRegistry.tool(named: "routines_create")!.handler(json("{\"title\":\"Weekly wins\",\"prompt\":\"List what I shipped\",\"schedule\":{\"kind\":\"weekly\",\"weekday\":\"friday\",\"time\":\"17:00\"}}"))
let createdRoutineIDThroughBackend = createdThroughBackend.structuredContent?["routine"]?["id"]?.stringValue ?? ""
check(!createdThroughBackend.isError && createdRoutineIDThroughBackend.hasPrefix("routine-"), "create through the backend returns a routine id")
let listedThroughBackend = await routineToolRegistry.tool(named: "routines_list")!.handler(.object([:]))
check(listedThroughBackend.structuredContent?["routines"]?.arrayValue?.first?["title"]?.stringValue == "Weekly wins", "list through the backend sees the new routine")
_ = await routineToolRegistry.tool(named: "routines_update")!.handler(json("{\"id\":\"\(createdRoutineIDThroughBackend)\",\"paused\":true}"))
check(await inMemoryRoutineList.routines.first?.isPaused == true, "update through the backend changes the live list")
_ = await routineToolRegistry.tool(named: "routines_delete")!.handler(json("{\"id\":\"\(createdRoutineIDThroughBackend)\"}"))
check(await inMemoryRoutineList.routines.isEmpty, "delete through the backend empties the list")

// MARK: - Proactive: daily slot

print("Proactive: daily slot")
check(ProactiveDailySlot.dayKey(for: date("2026-03-02T23:30:00-05:00"), calendar: torontoCalendar) == "2026-03-02", "day key uses local time (23:30 Toronto is still March 2)")
check(ProactiveDailySlot.dayKey(for: date("2026-03-02T23:30:00-05:00"), calendar: parisCalendar) == "2026-03-03", "the same instant is March 3 in Paris")
check(!ProactiveDailySlot.shouldStartSweep(now: date("2026-03-02T06:59:00-05:00"), lastSweepDayKey: "2026-03-01", calendar: torontoCalendar), "not before 07:00")
check(ProactiveDailySlot.shouldStartSweep(now: date("2026-03-02T07:00:00-05:00"), lastSweepDayKey: "2026-03-01", calendar: torontoCalendar), "at 07:00 when yesterday's sweep ran")
check(ProactiveDailySlot.shouldStartSweep(now: date("2026-03-02T10:30:00-05:00"), lastSweepDayKey: nil, calendar: torontoCalendar), "first wake after 07:00 with no sweep ever")
check(!ProactiveDailySlot.shouldStartSweep(now: date("2026-03-02T15:00:00-05:00"), lastSweepDayKey: "2026-03-02", calendar: torontoCalendar), "only once per day")
check(!ProactiveDailySlot.shouldStartSweep(now: date("2026-03-03T01:00:00-05:00"), lastSweepDayKey: "2026-03-02", calendar: torontoCalendar), "after midnight but before 07:00: wait")
check(ProactiveDailySlot.shouldStartSweep(now: date("2026-03-08T07:00:00-04:00"), lastSweepDayKey: "2026-03-07", calendar: torontoCalendar), "works on the spring-forward day")
check(ProactiveDailySlot.shouldStartSweep(now: date("2026-03-01T07:05:00-05:00"), lastSweepDayKey: "2026-02-28", calendar: torontoCalendar), "works across a month end")

// MARK: - Proactive: prompt

print("Proactive: prompt")
let sweepPrompt = ProactiveSweepPrompt.makePrompt(userContext: "- works in pre-sales", todayText: "Monday, March 2, 2026")
check(sweepPrompt.contains("output/suggestions.json") && sweepPrompt.contains("research-only") && sweepPrompt.contains("Monday, March 2, 2026"), "prompt names the file, the research-only rule and the day")
check(sweepPrompt.contains("- works in pre-sales") && ProactiveSweepPrompt.makePrompt(userContext: "  ", todayText: "x").contains("(nothing yet)"), "prompt carries the user context, or says there is none")
check(AgentJobNaming.title(fromPrompt: sweepPrompt).hasPrefix("Suggest up to 3 tasks"), "the sweep job gets a readable title")

// MARK: - Proactive: suggestions.json parsing

print("Proactive: suggestions.json parsing")
var stableSuggestionIDCounter = 0
func parseSuggestions(_ fileText: String) -> [ProactiveSuggestion] {
    stableSuggestionIDCounter = 0
    return ProactiveSuggestionsParser.parse(fileText, makeSuggestionID: {
        stableSuggestionIDCounter += 1
        return "s\(stableSuggestionIDCounter)"
    })
}
let cleanSuggestions = parseSuggestions("[{\"title\":\"Prep Acme call\",\"prompt\":\"Research Acme before the 2pm call\"},{\"title\":\"Expense report\",\"prompt\":\"Draft this week's expense report\"}]")
check(cleanSuggestions == [
    ProactiveSuggestion(id: "s1", title: "Prep Acme call", prompt: "Research Acme before the 2pm call"),
    ProactiveSuggestion(id: "s2", title: "Expense report", prompt: "Draft this week's expense report"),
], "a clean array parses in order")
check(parseSuggestions("```json\n[{\"title\":\"A\",\"prompt\":\"Do A\"}]\n```").map(\.title) == ["A"], "code fences are ignored")
check(parseSuggestions("Here are your suggestions:\n[{\"title\":\"A\",\"prompt\":\"Do A\"}]\nHope this helps!").map(\.title) == ["A"], "prose around the array is ignored")
check(parseSuggestions("\u{FEFF}[{\"title\":\"A\",\"prompt\":\"Do A\"}]").count == 1, "a byte-order mark is ignored")
check(parseSuggestions("{\"suggestions\":[{\"title\":\"A\",\"prompt\":\"Do A\"},{\"title\":\"B\",\"prompt\":\"Do B\"}]}").map(\.title) == ["A", "B"], "an object wrapping a suggestions array")
check(parseSuggestions("{\"tasks\":[{\"name\":\"A\",\"task\":\"Do A\"}]}").map(\.prompt) == ["Do A"], "tasks / name / task aliases")
check(parseSuggestions("{\"title\":\"Solo\",\"description\":\"Do the solo thing\"}").map(\.prompt) == ["Do the solo thing"], "a single suggestion object, description as prompt")
check(parseSuggestions("[\"Find three flights to Lisbon under 300 euros next weekend\"]").first?.title == "Find three flights to Lisbon under…", "a bare string is the prompt; the title comes from its first words")
check(parseSuggestions("[{\"prompt\":\"Summarise yesterday's meeting notes\"}]").first?.title == "Summarise yesterday's meeting notes", "a missing title is made from the prompt")
check(parseSuggestions("[{\"title\":\"No prompt\"},{\"title\":\"Blank\",\"prompt\":\"   \"},{\"title\":\"Good\",\"prompt\":\"Do it\"}]").map(\.title) == ["Good"], "items without a prompt are skipped")
check(parseSuggestions("[{\"title\":\"A\",\"prompt\":\"1\"},{\"title\":\"B\",\"prompt\":\"2\"},{\"title\":\"C\",\"prompt\":\"3\"},{\"title\":\"D\",\"prompt\":\"4\"}]").map(\.title) == ["A", "B", "C"], "at most three suggestions")
check(parseSuggestions("[{\"title\":\"Same\",\"prompt\":\"1\"},{\"title\":\"same\",\"prompt\":\"2\"},{\"title\":\"Other\",\"prompt\":\"1\"},{\"title\":\"Last\",\"prompt\":\"3\"}]").map(\.title) == ["Same", "Last"], "duplicate titles or prompts are dropped (before the cap)")
check(parseSuggestions("[{\"title\":\"  Prep\\n  the   call \",\"prompt\":\"  Do it  \"}]").first.map { [$0.title, $0.prompt] } == ["Prep the call", "Do it"], "titles are single-spaced and both fields trimmed")
check(parseSuggestions("[{\"title\":\"\(String(repeating: "t", count: 200))\",\"prompt\":\"\(String(repeating: "p", count: 5000))\"}]").first.map { [$0.title.count, $0.prompt.count] } == [80, 4000], "over-long title and prompt are cut")
check(parseSuggestions("[1, null, true, [\"nested\"], {\"title\":7,\"prompt\":8}, {\"title\":\"Ok\",\"prompt\":\"Fine\"}]").map(\.title) == ["Ok"], "wrong-typed items are skipped")
for junkText in ["", "   ", "not json at all", "[", "{\"suggestions\": 5}", "[]", "null", "42", "{\"title\":\"no prompt\"}", "]["] {
    check(parseSuggestions(junkText).isEmpty, "junk yields no suggestions: \(junkText.debugDescription)")
}
check(ProactiveSuggestionsParser.parse("[{\"title\":\"A\",\"prompt\":\"Do A\"}]").first?.id.isEmpty == false, "default ids are generated")
let encodedSuggestions = try! JSONEncoder().encode(cleanSuggestions)
check((try? JSONDecoder().decode([ProactiveSuggestion].self, from: encodedSuggestions)) == cleanSuggestions, "suggestions round-trip through Codable (persistence)")

// MARK: - Summary

print("")
if failedCheckNames.isEmpty {
    print("routines: all \(passedCheckCount) checks passed")
    exit(0)
} else {
    print("routines: \(failedCheckNames.count) FAILED of \(passedCheckCount + failedCheckNames.count)")
    for failedCheckName in failedCheckNames {
        print("  - \(failedCheckName)")
    }
    exit(1)
}
