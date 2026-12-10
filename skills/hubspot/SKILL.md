---
name: hubspot
description: Use to look up or update HubSpot CRM contacts, companies, deals, tickets, notes and tasks through the connected Composio HubSpot account.
---

# HubSpot CRM

## Finding the tools
- HubSpot tools come from the `composio` MCP server as `composio__<NAME>`. Do not guess names or arguments: use the server's search tool (name contains `SEARCH`) with a plain description, for example "HubSpot: search contacts by email", and follow the schema. If they are listed directly, pick from those.
- If the search result points to an execute tool, run the found slug through it.
- Not connected: ask the user to connect HubSpot in Deskbuddy's Integrations settings.
- Several portals/accounts: ask which unless named, then pass that connected-account id on every call.

## Reading
- Objects: contacts, companies, deals, tickets, plus engagements (notes, tasks, calls, emails, meetings). Associations link them (contact to company, deal to contact).
- Search with filters on property internal names (for example `email`, `domain`, `dealstage`, `hs_lastmodifieddate`), not display labels. List the object's properties once if unsure, and keep useful names in the note tool.
- Request only needed properties; page with the `after` cursor only as far as needed.
- Pipelines: deal stages are ids per pipeline; read the pipeline to map ids to names.
- CRM data contains personal information: keep exports in the workspace and include only fields the task needs.

## Writing
- Creating or updating a single record the user asked for: go ahead, then report what changed (old and new values).
- Bulk updates or imports (more than ~10 records), merges and deletions: show a count and sample, ask_user, then proceed.
- Avoid duplicates: search by email (contacts) or domain (companies) before creating.
- Notes and tasks: associate them with the right record. Logging an email or call is internal; sending marketing emails or enrolling contacts in sequences/workflows reaches people: confirm first.

## Outputs
- Lists and pipeline reports in `output/` (CSV for tables, Markdown for summaries) with record ids or links.
- report.md: what you queried, records created/changed, and anything skipped.

## Failure handling
- 400 property errors: check the internal property name and allowed option values, then retry once.
- 409 conflict on create: the record exists; update it instead (after confirming if not asked).
- 429: wait and retry once with a smaller page.
