---
name: dropbox
description: Use to find, download, upload, organise or share files in the user's Dropbox through the connected Composio Dropbox account.
---

# Dropbox

## Finding the tools
- Dropbox tools come from the `composio` MCP server as `composio__<NAME>`. Do not guess names or arguments: use the server's search tool (name contains `SEARCH`) with a plain description, for example "Dropbox: list folder contents", and follow the schema. If they are listed directly, pick from those.
- If the search result points to an execute tool, run the found slug through it.
- Not connected: ask the user to connect Dropbox in Deskbuddy's Integrations settings.
- Several accounts (personal and business): ask which unless named, then pass that connected-account id on every call.

## Local first
- If the Dropbox desktop app is installed, the files may already be on disk (usually `~/Library/CloudStorage/Dropbox*` or `~/Dropbox`). Check with `ls` before using the API; reading local files is faster. Online-only files there may download when opened.

## Paths and reading
- API paths start with `/` and are relative to the Dropbox root (for example `/Projects/Report.pdf`). The root is an empty string in some calls; check the schema.
- List folders with paging (cursor) only as deep as needed; use the search tool for names.
- Download into `tmp/` (inputs) or `output/` (deliverables), then process locally.

## Writing
- Uploading new files into a folder the user named: go ahead, and avoid overwriting: use a new name or the tool's "add/autorename" mode. Overwriting an existing file needs confirmation.
- Moving, renaming, deleting: confirm first, listing paths. Deleted files usually stay restorable in Dropbox for a while, but still ask.
- Sharing links and adding members expose files to others: confirm the file, the audience (anyone with the link vs specific people) and access level first.

## Outputs
- Downloaded or produced files in `output/`; mention their Dropbox paths too.
- report.md: files read, uploaded (paths), and links created.

## Failure handling
- `path/not_found`: list the parent folder and check case and spelling.
- `path/conflict`: a file exists; pick a new name or ask before overwriting.
- Large uploads may need a session/chunked tool; follow the search result. Rate limits: wait and retry once.
