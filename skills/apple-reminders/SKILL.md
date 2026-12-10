---
name: apple-reminders
description: Use to list, add, complete or organise reminders in the Apple Reminders app on this Mac via osascript.
---

# Apple Reminders (local, via AppleScript)

## Permissions
- The first call makes macOS ask the user to let Deskbuddy control Reminders, and possibly to allow access to Reminders data. Tell the user a prompt may appear.
- Declined: error -1743 (Automation) or an access error. Tell the user to allow it in System Settings → Privacy & Security (Automation, and Reminders), then stop.

## Passing text safely
Pass user text as arguments, never inside the script source:
```bash
osascript - "Groceries" "Buy oat milk" <<'APPLESCRIPT'
on run argv
  set listName to item 1 of argv
  set reminderTitle to item 2 of argv
  tell application "Reminders"
    tell list listName
      make new reminder with properties {name:reminderTitle}
    end tell
  end tell
end run
APPLESCRIPT
```
Unsure about a property? Check: `sdef /System/Applications/Reminders.app | grep -i '<term>'`.

## Dates
AppleScript date strings depend on the Mac's locale, so build dates from parts:
```applescript
set dueDate to current date
set day of dueDate to 1 -- avoid month overflow while changing fields
set year of dueDate to 2026
set month of dueDate to 3
set day of dueDate to 14
set time of dueDate to (9 * hours + 30 * minutes)
```
Pass the numbers as arguments and convert with `(item 3 of argv) as integer`. Work out "tomorrow" or "next Friday" with `date` in bash first.

## Reading
- Lists: `get name of every list`.
- Open items: `get name of every reminder of list "X" whose completed is false`. Fetch `due date`, `priority` and `body` only when needed; large lists are slow, so read one list at a time.
- Use the reminder `id` to change a specific item later.

## Writing
- Properties: `name`, `body` (notes), `due date`, `remind me date` (alert), `priority` (0 none, 1 high, 5 medium, 9 low), `completed`.
- Adding reminders the user asked for: go ahead. More than ~10 at once (for example from a document): show the list first.
- Check for an open reminder with the same name in that list before adding to avoid duplicates.
- Completing: set `completed` to true when asked.
- Deleting reminders or lists, or creating new lists: confirm first.
- Shared lists notify other people: mention that when adding to one.
- Location-based reminders, tags, sections and subtasks are not reliably scriptable; tell the user to add those in the app.

## Outputs
- If you produced a plan or export, save it in `output/reminders.md`. Report added/completed items and their lists in report.md.

## Failure handling
- -1728: list or reminder not found; list names and retry once.
- Slow calls: narrow to one list, or use `with timeout of 120 seconds`.
