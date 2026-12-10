---
name: salesforce
description: Use to query Salesforce records with SOQL (accounts, contacts, leads, opportunities, cases) or create/update records through the connected Composio Salesforce account.
---

# Salesforce

## Finding the tools
- Salesforce tools come from the `composio` MCP server as `composio__<NAME>`. Do not guess names or arguments: use the server's search tool (name contains `SEARCH`) with a plain description, for example "Salesforce: run a SOQL query", and follow the schema. If they are listed directly, pick from those.
- If the search result points to an execute tool, run the found slug through it.
- Not connected: ask the user to connect Salesforce in Deskbuddy's Integrations settings.
- Several orgs/accounts (for example production and sandbox): ask which unless named, then pass that connected-account id on every call. Say which org you used in the report.

## Reading with SOQL
- Describe the object first when unsure of field API names (custom fields end in `__c`, custom objects in `__c`, relationships like `Account.Name`).
- Examples: `SELECT Id, Name, StageName, Amount, CloseDate FROM Opportunity WHERE IsClosed = false AND CloseDate = THIS_QUARTER ORDER BY Amount DESC LIMIT 50`; `SELECT Id, Name, Email FROM Contact WHERE Account.Name LIKE 'Acme%'`.
- Always add `LIMIT`. Follow `nextRecordsUrl` only as far as needed.
- Date literals (`TODAY`, `LAST_N_DAYS:30`, `THIS_QUARTER`) avoid time-zone mistakes.
- Records contain personal and commercial data: include only needed fields in outputs.

## Writing
- Single create/update the user asked for: go ahead, then report the record id and changed fields (old and new).
- Bulk changes (more than ~10 records), deletes, owner reassignments and stage changes on others' opportunities: show a count and sample, ask_user, then proceed.
- Check for an existing record (by email, name or external id) before creating to avoid duplicates.
- Validation rules may reject updates; report the rule message to the user rather than working around it.
- Never send emails, trigger flows or approvals that reach people without confirmation.

## Outputs
- Query results in `output/` as CSV, summaries as Markdown, with record ids.
- report.md: SOQL used, org, records changed, and anything rejected.

## Failure handling
- `INVALID_FIELD` / `MALFORMED_QUERY`: describe the object, fix the field names, retry once.
- `INSUFFICIENT_ACCESS`: the user's profile lacks permission; tell them.
- `REQUEST_LIMIT_EXCEEDED`: stop and report; do not loop.
