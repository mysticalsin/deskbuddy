//
//  LocalMCPRoutineTools.swift
//  leanring-buddy
//
//  Pure (Foundation-only) `routines_list`, `routines_create`,
//  `routines_update` and `routines_delete` tools (contract §4): let a
//  background job set up and change the user's routines when the user asks
//  for something recurring ("every weekday at 9, summarise my inbox").
//
//  The tools never see `RoutinesController`. Each call hands the backend an
//  edit (a pure function from the current routine list to a result and,
//  when something changed, the new list); the controller applies it on the
//  main actor in one step, so two tool calls can't interleave between a
//  read and a write.
//
//  Schedule JSON (in and out):
//    {"kind": "daily" | "weekdays", "time": "HH:MM"}
//    {"kind": "weekly", "weekday": "monday" … "sunday", "time": "HH:MM"}
//    {"kind": "every_n_hours", "hours": 1…24}
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

/// The result of one tool call, plus the new routine list when it changed.
nonisolated struct LocalMCPRoutineToolOutcome: Sendable {
    let result: LocalMCPToolResult
    let updatedRoutines: [Routine]?

    static func unchanged(_ result: LocalMCPToolResult) -> LocalMCPRoutineToolOutcome {
        LocalMCPRoutineToolOutcome(result: result, updatedRoutines: nil)
    }
}

/// Applies an edit to the live routine list atomically and returns the
/// edit's result. Implemented by `RoutinesController`.
nonisolated struct LocalMCPRoutineToolsBackend: Sendable {
    typealias RoutineListEdit = @Sendable (_ currentRoutines: [Routine]) -> LocalMCPRoutineToolOutcome
    let performEdit: @Sendable (_ edit: @escaping RoutineListEdit) async -> LocalMCPToolResult
}

nonisolated enum LocalMCPRoutineTools {

    static func toolDefinitions(
        backend: LocalMCPRoutineToolsBackend,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) -> [LocalMCPToolDefinition] {
        [
            LocalMCPToolDefinition(
                name: "routines_list",
                description: "List the user's routines: prompts Deskbuddy runs as background jobs on a schedule, on this Mac while it is awake. Shows each routine's schedule, next run, and how recent runs went.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([:]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { _ in
                    let now = nowProvider()
                    return await backend.performEdit { currentRoutines in
                        listRoutines(existingRoutines: currentRoutines, now: now, calendar: calendar)
                    }
                }
            ),
            LocalMCPToolDefinition(
                name: "routines_create",
                description: "Create a routine that runs a prompt as a background job on a schedule (times are the Mac's local time). Only when the user asked for something recurring. Check routines_list first to avoid duplicates.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string"), "description": .string("Short name shown in Settings, at most \(Routine.maximumTitleLength) characters.")]),
                        "prompt": .object(["type": .string("string"), "description": .string("The full task the job should do each time, written as clear instructions with every detail the user gave.")]),
                        "schedule": scheduleInputSchema,
                    ]),
                    "required": .array([.string("title"), .string("prompt"), .string("schedule")]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { toolArguments in
                    let now = nowProvider()
                    let newRoutineID = Routine.makeRoutineID(createdAt: now)
                    return await backend.performEdit { currentRoutines in
                        createRoutine(arguments: toolArguments, existingRoutines: currentRoutines, now: now, calendar: calendar, newRoutineID: newRoutineID)
                    }
                }
            ),
            LocalMCPToolDefinition(
                name: "routines_update",
                description: "Change a routine: its title, prompt, schedule, or paused state. Only the fields you pass change. Resuming (paused: false) clears earlier failures.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string"), "description": .string("The routine id from routines_list.")]),
                        "title": .object(["type": .string("string")]),
                        "prompt": .object(["type": .string("string")]),
                        "schedule": scheduleInputSchema,
                        "paused": .object(["type": .string("boolean")]),
                    ]),
                    "required": .array([.string("id")]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { toolArguments in
                    let now = nowProvider()
                    return await backend.performEdit { currentRoutines in
                        updateRoutine(arguments: toolArguments, existingRoutines: currentRoutines, now: now, calendar: calendar)
                    }
                }
            ),
            LocalMCPToolDefinition(
                name: "routines_delete",
                description: "Delete a routine for good. Only when the user asked to remove it.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string"), "description": .string("The routine id from routines_list.")]),
                    ]),
                    "required": .array([.string("id")]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { toolArguments in
                    await backend.performEdit { currentRoutines in
                        deleteRoutine(arguments: toolArguments, existingRoutines: currentRoutines)
                    }
                }
            ),
        ]
    }

    static let scheduleInputSchema: LocalMCPJSONValue = .object([
        "type": .string("object"),
        "description": .string("daily / weekdays (Monday to Friday) need time; weekly needs weekday and time; every_n_hours needs hours."),
        "properties": .object([
            "kind": .object(["type": .string("string"), "enum": .array(["daily", "weekdays", "weekly", "every_n_hours"].map { .string($0) })]),
            "time": .object(["type": .string("string"), "description": .string("24-hour local time, HH:MM, e.g. 09:00.")]),
            "weekday": .object(["type": .string("string"), "enum": .array(RoutineSchedule.englishWeekdayNames.map { .string($0) })]),
            "hours": .object(["type": .string("integer"), "minimum": .integer(RoutineSchedule.minimumIntervalHours), "maximum": .integer(RoutineSchedule.maximumIntervalHours)]),
        ]),
        "required": .array([.string("kind")]),
        "additionalProperties": .bool(false),
    ])

    // MARK: - routines_list

    static func listRoutines(existingRoutines: [Routine], now: Date, calendar: Calendar) -> LocalMCPRoutineToolOutcome {
        .unchanged(.success(.object([
            "routines": .array(existingRoutines.map { routineJSON($0, now: now, calendar: calendar) }),
        ])))
    }

    // MARK: - routines_create

    static func createRoutine(
        arguments: LocalMCPJSONValue,
        existingRoutines: [Routine],
        now: Date,
        calendar: Calendar,
        newRoutineID: String
    ) -> LocalMCPRoutineToolOutcome {
        guard existingRoutines.count < Routine.maximumRoutineCount else {
            return .unchanged(.failure("routines_create: the user already has \(Routine.maximumRoutineCount) routines. Delete one first.", code: "limit_reached"))
        }

        let routineTitle: String
        switch validatedText(arguments["title"], fieldName: "title", maximumLength: Routine.maximumTitleLength, toolName: "routines_create") {
        case .valid(let validTitle): routineTitle = validTitle
        case .invalid(let failureResult): return .unchanged(failureResult)
        }

        let routinePrompt: String
        switch validatedText(arguments["prompt"], fieldName: "prompt", maximumLength: Routine.maximumPromptLength, toolName: "routines_create") {
        case .valid(let validPrompt): routinePrompt = validPrompt
        case .invalid(let failureResult): return .unchanged(failureResult)
        }

        guard let scheduleValue = arguments["schedule"], scheduleValue != .null else {
            return .unchanged(.failure("routines_create needs schedule.", code: "invalid_arguments"))
        }
        let routineSchedule: RoutineSchedule
        switch parseSchedule(scheduleValue) {
        case .success(let parsedSchedule): routineSchedule = parsedSchedule
        case .failure(let scheduleErrorMessage):
            return .unchanged(.failure("routines_create: \(scheduleErrorMessage)", code: "invalid_schedule"))
        }

        let newRoutine = Routine(id: newRoutineID, title: routineTitle, prompt: routinePrompt, schedule: routineSchedule, createdAt: now)
        return LocalMCPRoutineToolOutcome(
            result: .success(.object(["routine": routineJSON(newRoutine, now: now, calendar: calendar)])),
            updatedRoutines: existingRoutines + [newRoutine]
        )
    }

    // MARK: - routines_update

    static func updateRoutine(arguments: LocalMCPJSONValue, existingRoutines: [Routine], now: Date, calendar: Calendar) -> LocalMCPRoutineToolOutcome {
        guard let routineID = arguments["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !routineID.isEmpty else {
            return .unchanged(.failure("routines_update needs id: a routine id from routines_list.", code: "invalid_arguments"))
        }
        guard let routineIndex = existingRoutines.firstIndex(where: { $0.id == routineID }) else {
            return .unchanged(.failure("No routine with id \(routineID). Use routines_list to see the routines.", code: "not_found"))
        }

        var updatedRoutine = existingRoutines[routineIndex]
        var changedSomething = false

        if let titleValue = arguments["title"], titleValue != .null {
            switch validatedText(titleValue, fieldName: "title", maximumLength: Routine.maximumTitleLength, toolName: "routines_update") {
            case .valid(let newTitle): updatedRoutine.title = newTitle
            case .invalid(let failureResult): return .unchanged(failureResult)
            }
            changedSomething = true
        }

        if let promptValue = arguments["prompt"], promptValue != .null {
            switch validatedText(promptValue, fieldName: "prompt", maximumLength: Routine.maximumPromptLength, toolName: "routines_update") {
            case .valid(let newPrompt): updatedRoutine.prompt = newPrompt
            case .invalid(let failureResult): return .unchanged(failureResult)
            }
            changedSomething = true
        }

        if let scheduleValue = arguments["schedule"], scheduleValue != .null {
            switch parseSchedule(scheduleValue) {
            case .success(let newSchedule):
                updatedRoutine = updatedRoutine.rescheduling(to: newSchedule, now: now)
                changedSomething = true
            case .failure(let scheduleErrorMessage):
                return .unchanged(.failure("routines_update: \(scheduleErrorMessage)", code: "invalid_schedule"))
            }
        }

        if let pausedValue = arguments["paused"], pausedValue != .null {
            guard let shouldBePaused = pausedValue.boolValue else {
                return .unchanged(.failure("routines_update: paused must be true or false.", code: "invalid_arguments"))
            }
            if shouldBePaused && !updatedRoutine.isPaused {
                updatedRoutine = updatedRoutine.pausing()
            } else if !shouldBePaused && updatedRoutine.isPaused {
                updatedRoutine = updatedRoutine.resuming(now: now)
            }
            changedSomething = true
        }

        guard changedSomething else {
            return .unchanged(.failure("routines_update: pass at least one of title, prompt, schedule or paused.", code: "invalid_arguments"))
        }

        var updatedRoutines = existingRoutines
        updatedRoutines[routineIndex] = updatedRoutine
        return LocalMCPRoutineToolOutcome(
            result: .success(.object(["routine": routineJSON(updatedRoutine, now: now, calendar: calendar)])),
            updatedRoutines: updatedRoutines
        )
    }

    // MARK: - routines_delete

    static func deleteRoutine(arguments: LocalMCPJSONValue, existingRoutines: [Routine]) -> LocalMCPRoutineToolOutcome {
        guard let routineID = arguments["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !routineID.isEmpty else {
            return .unchanged(.failure("routines_delete needs id: a routine id from routines_list.", code: "invalid_arguments"))
        }
        guard existingRoutines.contains(where: { $0.id == routineID }) else {
            return .unchanged(.failure("No routine with id \(routineID). Use routines_list to see the routines.", code: "not_found"))
        }
        return LocalMCPRoutineToolOutcome(
            result: .success(.object(["deleted": .string(routineID)])),
            updatedRoutines: existingRoutines.filter { $0.id != routineID }
        )
    }

    // MARK: - Schedule JSON

    enum ScheduleParseResult: Equatable {
        case success(RoutineSchedule)
        case failure(String)
    }

    static func parseSchedule(_ scheduleValue: LocalMCPJSONValue) -> ScheduleParseResult {
        guard scheduleValue.objectValue != nil else {
            return .failure("schedule must be an object like {\"kind\": \"daily\", \"time\": \"09:00\"}.")
        }
        guard let scheduleKind = scheduleValue["kind"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .failure("schedule.kind must be one of daily, weekdays, weekly, every_n_hours.")
        }

        switch scheduleKind {
        case "daily", "weekdays", "weekly":
            guard let timeText = scheduleValue["time"]?.stringValue,
                  let parsedTimeOfDay = parseTimeOfDay(timeText) else {
                return .failure("schedule.time must be a 24-hour time HH:MM, for example 09:00.")
            }
            let hour = parsedTimeOfDay.hour
            let minute = parsedTimeOfDay.minute
            if scheduleKind == "daily" { return .success(.daily(hour: hour, minute: minute)) }
            if scheduleKind == "weekdays" { return .success(.weekdays(hour: hour, minute: minute)) }
            guard let weekdayName = scheduleValue["weekday"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let weekdayIndex = RoutineSchedule.englishWeekdayNames.firstIndex(of: weekdayName) else {
                return .failure("schedule.weekday must be a day name, monday to sunday.")
            }
            return .success(.weekly(weekday: weekdayIndex + 1, hour: hour, minute: minute))

        case "every_n_hours":
            guard let intervalHours = scheduleValue["hours"]?.integerValue,
                  (RoutineSchedule.minimumIntervalHours...RoutineSchedule.maximumIntervalHours).contains(intervalHours) else {
                return .failure("schedule.hours must be a whole number from \(RoutineSchedule.minimumIntervalHours) to \(RoutineSchedule.maximumIntervalHours).")
            }
            return .success(.everyNHours(intervalHours: intervalHours))

        default:
            return .failure("schedule.kind must be one of daily, weekdays, weekly, every_n_hours.")
        }
    }

    /// "9:05", "09:05" → (9, 5). Strict otherwise: "9am" or "25:00" is
    /// refused so the model corrects it instead of the app guessing.
    static func parseTimeOfDay(_ timeText: String) -> (hour: Int, minute: Int)? {
        let timeParts = timeText.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard timeParts.count == 2,
              (1...2).contains(timeParts[0].count), timeParts[1].count == 2,
              timeParts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let hour = Int(timeParts[0]), let minute = Int(timeParts[1]),
              RoutineSchedule.isValidTimeOfDay(hour: hour, minute: minute) else { return nil }
        return (hour, minute)
    }

    static func scheduleJSON(_ schedule: RoutineSchedule) -> LocalMCPJSONValue {
        switch schedule {
        case .daily(let hour, let minute):
            return .object(["kind": .string("daily"), "time": .string(RoutineSchedule.twentyFourHourTimeText(hour: hour, minute: minute))])
        case .weekdays(let hour, let minute):
            return .object(["kind": .string("weekdays"), "time": .string(RoutineSchedule.twentyFourHourTimeText(hour: hour, minute: minute))])
        case .everyNHours(let intervalHours):
            return .object(["kind": .string("every_n_hours"), "hours": .integer(intervalHours)])
        case .weekly(let weekday, let hour, let minute):
            let weekdayName = (1...7).contains(weekday) ? RoutineSchedule.englishWeekdayNames[weekday - 1] : "unknown"
            return .object([
                "kind": .string("weekly"),
                "weekday": .string(weekdayName),
                "time": .string(RoutineSchedule.twentyFourHourTimeText(hour: hour, minute: minute)),
            ])
        }
    }

    static func routineJSON(_ routine: Routine, now: Date, calendar: Calendar) -> LocalMCPJSONValue {
        var routineObject: [String: LocalMCPJSONValue] = [
            "id": .string(routine.id),
            "title": .string(routine.title),
            "prompt": .string(routine.prompt),
            "schedule": scheduleJSON(routine.schedule),
            "summary": .string(routine.schedule.englishSummary),
            "paused": .bool(routine.isPaused),
            "running": .bool(routine.isRunning),
            "runCount": .integer(routine.runCount),
            "consecutiveFailures": .integer(routine.consecutiveFailures),
        ]
        if let nextRunDate = routine.nextRunDate(now: now, calendar: calendar) {
            routineObject["nextRunAt"] = .string(isoTimestamp(nextRunDate, calendar: calendar))
        }
        if let lastRunAt = routine.lastRunAt {
            routineObject["lastRunAt"] = .string(isoTimestamp(lastRunAt, calendar: calendar))
        }
        if let lastRunStatus = routine.lastRunStatus {
            routineObject["lastRunStatus"] = .string(lastRunStatus.rawValue)
        }
        return .object(routineObject)
    }

    /// Local time with its offset, so the model reads "09:00" for a
    /// routine set for 09:00.
    static func isoTimestamp(_ date: Date, calendar: Calendar) -> String {
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.timeZone = calendar.timeZone
        isoFormatter.formatOptions = [.withInternetDateTime]
        return isoFormatter.string(from: date)
    }

    // MARK: - Validation

    enum TextValidation {
        case valid(String)
        case invalid(LocalMCPToolResult)
    }

    static func validatedText(_ textValue: LocalMCPJSONValue?, fieldName: String, maximumLength: Int, toolName: String) -> TextValidation {
        guard let rawText = textValue?.stringValue else {
            return .invalid(.failure("\(toolName) needs \(fieldName) as a string.", code: "invalid_arguments"))
        }
        let trimmedText = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return .invalid(.failure("\(toolName): \(fieldName) can't be empty.", code: "invalid_arguments"))
        }
        guard trimmedText.count <= maximumLength else {
            return .invalid(.failure("\(toolName): \(fieldName) is longer than \(maximumLength) characters.", code: "invalid_arguments"))
        }
        return .valid(trimmedText)
    }
}
