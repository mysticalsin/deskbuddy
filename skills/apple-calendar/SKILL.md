---
name: apple-calendar
description: Use to read the user's schedule or add personal events in the macOS Calendar app (all accounts synced to it) via osascript; for invitations to others prefer the google-calendar or outlook skill.
---

# Apple Calendar (local, via AppleScript)

## Permissions
- The first call makes macOS ask the user to let Deskbuddy control Calendar and possibly to access calendars. Tell the user a prompt may appear.
- Declined: error -1743 or an access error. Tell them to allow it in System Settings → Privacy & Security (Automation, and Calendars), then stop.

## Passing values safely
Pass text and numbers as arguments; never splice user text into script source:
```bash
osascript - "Work" "Dentist" 2026 3 14 9 30 60 <<'APPLESCRIPT'
on run argv
  set calendarName to item 1 of argv
  set eventTitle to item 2 of argv
  set startDate to current date
  set day of startDate to 1
  set year of startDate to (item 3 of argv) as integer
  set month of startDate to (item 4 of argv) as integer
  set day of startDate to (item 5 of argv) as integer
  set time of startDate to ((item 6 of argv) as integer) * hours + ((item 7 of argv) as integer) * minutes
  set endDate to startDate + ((item 8 of argv) as integer) * minutes
  tell application "Calendar"
    tell calendar calendarName
      make new event at end with properties {summary:eventTitle, start date:startDate, end date:endDate}
    end tell
  end tell
end run
APPLESCRIPT
```
Dates are built from parts because date strings depend on the locale. Compute relative dates ("next Tuesday") with `date` in bash first. Check terms with `sdef /System/Applications/Calendar.app | grep -i '<term>'`.

## Reading
- Calendars: `get name of every calendar` (names can repeat across accounts; mention which one you used).
- Events in a window: `every event of calendar "X" whose start date ≥ d1 and start date < d2`, reading `summary`, `start date`, `end date`, `location`, `allday event`.
- Limits: AppleScript returns stored events, so recurring events may only appear at their first occurrence, and whole-library queries are slow. If `command -v icalBuddy` finds icalBuddy, prefer it for ranges (check `icalBuddy -h` for flags). Otherwise say recurrences may be missing.
- To find free time, list events for each relevant calendar in the window and compute gaps; state the time zone.

## Writing
- Creating a personal event (no attendees) the user asked for: go ahead; report calendar, title, start/end.
- Use a calendar that syncs (iCloud, Google, Exchange) unless the user named one.
- Inviting other people: AppleScript attendee support is unreliable. Use the google-calendar or outlook skill if connected, otherwise create the event without attendees and tell the user.
- Changing or deleting existing events, or events on shared calendars: confirm first.
- Alerts: `make new display alarm at end of display alarms of theEvent with properties {trigger interval:-15}` (minutes); verify with sdef if it errors.

## Outputs
- Schedules or availability summaries in `output/` (Markdown with times and zone). List created events in report.md.

## Failure handling
- -1728: calendar or event not found; list calendars and retry once.
- Read-only calendars (holidays, subscriptions) reject writes; pick another and say so.
- Timeouts: narrow the window or calendar; use `with timeout of 120 seconds`.
