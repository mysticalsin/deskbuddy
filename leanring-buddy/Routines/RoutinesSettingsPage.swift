//
//  RoutinesSettingsPage.swift
//  leanring-buddy
//
//  Settings > Routines: the user's routines with their schedule, next run,
//  "Ran N×", failure state, pause/resume and delete (with confirmation).
//  Routines are created and edited by talking to Deskbuddy, not with a
//  form, so the empty state explains what to say.
//
//  The integrator passes this as `HomeSettingsPageProviders.routines`:
//  `{ AnyView(RoutinesSettingsPage(routinesController: routinesController)) }`.
//

import SwiftUI

struct RoutinesSettingsPage: View {
    @ObservedObject var routinesController: RoutinesController

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Routines"),
            subtitle: String(localized: "Things Deskbuddy does on a schedule. Routines run on this Mac while it's awake and Deskbuddy is open.")
        ) {
            if routinesController.routines.isEmpty {
                SettingsGroup {
                    RoutinesEmptyStateHint()
                }
            } else {
                // Re-render every 30 s so "Next" and "Running now" stay current.
                TimelineView(.periodic(from: .now, by: 30)) { timelineContext in
                    SettingsGroup(
                        String(localized: "Your routines"),
                        caption: String(localized: "To add or change a routine, just tell Deskbuddy.")
                    ) {
                        ForEach(Array(routinesController.routines.enumerated()), id: \.element.id) { routineIndex, routine in
                            if routineIndex > 0 {
                                SettingsRowDivider()
                            }
                            RoutineSettingsRow(
                                routine: routine,
                                nextRunDate: routinesController.nextRunDate(for: routine, now: timelineContext.date),
                                onPause: { routinesController.pause(routineID: routine.id) },
                                onResume: { routinesController.resume(routineID: routine.id) },
                                onDelete: { routinesController.delete(routineID: routine.id) }
                            )
                        }
                    }
                }
            }
        }
    }
}

/// What to say to create a routine, shown when there are none.
private struct RoutinesEmptyStateHint: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            Text("No routines yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text("Hold the talk shortcut and tell Deskbuddy what to do and when, for example:")
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("“Every weekday at 9, summarise my unread email.”")
                Text("“Every Friday at 5, list what I shipped this week.”")
                Text("“Every 3 hours, check the price of this flight.”")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RoutineSettingsRow: View {
    let routine: Routine
    let nextRunDate: Date?
    let onPause: () -> Void
    let onResume: () -> Void
    let onDelete: () -> Void

    @State private var isPromptExpanded = false
    @State private var isTitleHovered = false
    @State private var isDeleteConfirmationPresented = false

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.lg) {
            VStack(alignment: .leading, spacing: 3) {
                // The title toggles the full prompt; hover underlines it and
                // the chevron makes the expand affordance visible.
                Button {
                    isPromptExpanded.toggle()
                } label: {
                    HStack(spacing: DS.Spacing.xs) {
                        Text(routine.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(DS.Colors.textPrimary)
                            .underline(isTitleHovered, color: DS.Colors.textTertiary)
                        Image(systemName: isPromptExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(isTitleHovered ? DS.Colors.textSecondary : DS.Colors.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHovering in
                    isTitleHovered = isHovering
                }
                .pointerCursor()

                Text(RoutineScheduleText.localizedDescription(of: routine.schedule))
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)

                statusLine

                if isPromptExpanded {
                    Text(routine.prompt)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, DS.Spacing.xs)
                }
            }
            Spacer(minLength: DS.Spacing.md)
            HStack(spacing: DS.Spacing.xs) {
                if routine.isPaused {
                    SettingsPillButton(String(localized: "Resume"), action: onResume)
                        .help(Text("Turn this routine back on"))
                } else {
                    SettingsPillButton(String(localized: "Pause"), action: onPause)
                        .help(Text("Pause this routine"))
                }
                SettingsPillButton(String(localized: "Delete"), isDestructive: true) {
                    isDeleteConfirmationPresented = true
                }
                .help(Text("Delete this routine"))
            }
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: DS.Animation.fast), value: isPromptExpanded)
        .alert(Text("Delete “\(routine.title)”?"), isPresented: $isDeleteConfirmationPresented) {
            Button("Delete", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It won't run again. Past results stay in their job folders.")
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        HStack(spacing: DS.Spacing.sm) {
            if routine.isRunning {
                Text("Running now")
                    .foregroundColor(DS.Colors.accentText)
            } else if routine.isPausedAfterFailures {
                Text("Paused after \(routine.consecutiveFailures) failed runs")
                    .foregroundColor(DS.Colors.warningText)
            } else if routine.isPaused {
                Text("Paused")
                    .foregroundColor(DS.Colors.textTertiary)
            } else if let nextRunDate {
                Text("Next: \(nextRunDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                    .foregroundColor(DS.Colors.textTertiary)
            }

            if routine.runCount > 0 {
                Text("Ran \(routine.runCount)×")
                    .foregroundColor(DS.Colors.textTertiary)
            }

            if routine.lastRunStatus == .failed && !routine.isPausedAfterFailures {
                Text("Last run failed")
                    .foregroundColor(DS.Colors.destructiveText)
                    .help(Text(routine.lastErrorMessage ?? ""))
            }
        }
        .font(.system(size: 11))
    }
}

/// Localized schedule descriptions for the settings page ("Weekdays at
/// 9:00 AM"); times follow the user's locale.
enum RoutineScheduleText {
    static func localizedDescription(of schedule: RoutineSchedule) -> String {
        switch schedule {
        case .daily(let hour, let minute):
            return String(localized: "Every day at \(localizedTime(hour: hour, minute: minute))")
        case .weekdays(let hour, let minute):
            return String(localized: "Weekdays at \(localizedTime(hour: hour, minute: minute))")
        case .everyNHours(let intervalHours):
            return intervalHours == 1
                ? String(localized: "Every hour")
                : String(localized: "Every \(intervalHours) hours")
        case .weekly(let weekday, let hour, let minute):
            return String(localized: "Every \(localizedWeekdayName(weekday)) at \(localizedTime(hour: hour, minute: minute))")
        }
    }

    private static func localizedTime(hour: Int, minute: Int) -> String {
        var timeComponents = DateComponents()
        timeComponents.hour = hour
        timeComponents.minute = minute
        guard let timeDate = Calendar.current.date(from: timeComponents) else {
            return RoutineSchedule.twentyFourHourTimeText(hour: hour, minute: minute)
        }
        return timeDate.formatted(date: .omitted, time: .shortened)
    }

    private static func localizedWeekdayName(_ weekday: Int) -> String {
        let weekdayNames = Calendar.current.weekdaySymbols
        guard (1...weekdayNames.count).contains(weekday) else { return "?" }
        return weekdayNames[weekday - 1]
    }
}
