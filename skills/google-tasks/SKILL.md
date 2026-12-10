---
name: google-tasks
description: Use to list, add, complete or reorganise Google Tasks to-dos and task lists through the connected Composio Google Tasks account.
---

# Google Tasks

## Finding the tools
- Tasks tools come from the `composio` MCP server as `composio__<NAME>`. Do not guess names or arguments: use the server's search tool (name contains `SEARCH`) with a plain description, for example "Google Tasks: insert a task into a list", and follow the schema. If they are listed directly, pick from those.
- If the search result points to an execute tool, run the found slug through it.
- Not connected: ask the user to connect Google Tasks in Deskbuddy's Integrations settings.
- Several Google accounts: ask which unless named, then pass that connected-account id on every call.

## Working with lists
- List the task lists first; use the default list ("My Tasks" or the first list) unless the user names another. Match list names case-insensitively and confirm if two are close.
- Tasks have a title, optional notes and an optional due date. Google Tasks stores due dates as dates (the time part is ignored), so do not promise a due time.
- Subtasks: set the parent when the tool supports it; otherwise put the parent's name in the notes.

## Adding and updating
- Adding tasks the user asked for: go ahead, then list what you added.
- Turning a document, email or meeting notes into tasks: show the proposed list first if there are more than ~5, then add after the user agrees.
- Completing tasks: fine when asked. Deleting tasks or clearing completed tasks: confirm first.
- Avoid duplicates: check for an existing open task with the same title before adding.

## Outputs
- If you produced a task plan, also save it to `output/tasks.md` (list, title, due date).
- report.md: tasks added/completed/changed, with list names.

## Failure handling
- "Not found" on a list or task id: re-list and retry once.
- Date errors: send the format the schema asks for (usually RFC 3339 with `T00:00:00Z`).
- Rate limits: wait and retry once.
