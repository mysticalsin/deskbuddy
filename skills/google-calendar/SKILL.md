---
name: google-calendar
description: Use to read schedules, find free time, or create/update/cancel Google Calendar events (with confirmation when others are invited) through the connected Composio Google Calendar account.
---

# Google Calendar

## Finding the tools
- Calendar tools come from the `composio` MCP server as `composio__<NAME>`. Do not guess names or arguments: use the server's search tool (name contains `SEARCH`) with a plain description such as "Google Calendar: list events between two times", and follow the schema. If the tools are listed directly, pick from those.
- If the search result points to an execute tool, run the found slug through it.
- Not connected: ask the user to connect Google Calendar in Deskbuddy's Integrations settings.
- Several Google accounts: ask which unless named, then pass that connected-account id on every call.

## Times and time zones
- Get the local time zone and current date with `date` (bash) before computing anything like "tomorrow" or "next Tuesday".
- Send RFC 3339 times with an explicit offset (`2026-03-04T15:00:00+01:00`) or the time-zone field the schema offers. All-day events use dates, not times.
- When you report times, use the user's local zone and say it.

## Reading
- List events for a bounded window (`timeMin`/`timeMax` or the schema's equivalent). Expand recurring events into instances when the tool supports it.
- Finding free time: use a free/busy tool if one exists; otherwise list events and compute gaps yourself. Respect working hours unless the user says otherwise.
- Calendar ids: `primary` is the user's main calendar; list calendars when the user mentions another one.

## Writing
- Creating an event with no other attendees: fine when the user asked; report title, time and calendar.
- Adding attendees, sending updates, creating a video-meeting link that others will receive, moving or cancelling an event others attend: ask_user first with title, date, start/end, time zone, attendees and whether invitations/updates will be sent. Proceed only on a clear yes.
- Deleting any event: confirm first.
- Never accept or decline invitations on the user's behalf without asking.

## Outputs
- Schedules or availability summaries go in `output/` (for example `output/availability.md`), listing times with zone.
- report.md: events created/changed (with links if returned) and anything pending.

## Failure handling
- Conflicts or "not found" errors: re-list the window and retry with the right event id.
- Permission errors on a shared calendar: tell the user; do not create the event elsewhere without asking.
- Rate limits: wait and retry once.
