# P4 contracts: integrations, local MCP, browser bridge, skills

Shared interfaces for the P4 lanes. Every lane builds against this file. If a lane needs a contract change, it says so in its report instead of silently diverging.

Clean-room rules still apply: our own names (`deskbuddy`, `com.deskbuddy.*`), our own code, copy, icons and prompts. `docs/reverse-engineering/EXTENSION.md` describes behaviour only; never copy vendor code, and never open `/tmp/claude-501/hc_*`.

## 1. Paths

Root: `~/Library/Application Support/Deskbuddy/` (`DESKBUDDY_SUPPORT` below).

| Path | Owner | Contents |
|---|---|---|
| `BrowserBridge/connection.json` | app writes at launch, 0600 | `{"port": <int>, "token": "<64 hex>", "pid": <int>}` |
| `BrowserBridge/extension-ids.txt` | app (installer) | allowed extension IDs, one per line (dev ID and store ID) |
| `bin/deskbuddy-browser-host` | `scripts/build-browser-host.sh --install` | native-messaging host binary |
| `skills/<name>/SKILL.md` | `scripts/build-harness.sh --install` copies `skills/` | bundled skills |
| `user-skills/<name>/SKILL.md` | user | user skills |

Native-messaging host name: `com.deskbuddy.browser`. Manifest file `com.deskbuddy.browser.json` in each Chromium browser's `NativeMessagingHosts/` folder:
```json
{"name":"com.deskbuddy.browser","description":"Deskbuddy browser connection","path":"<absolute host binary path>","type":"stdio","allowed_origins":["chrome-extension://<id>/"]}
```

URL scheme for "open the app": `deskbuddy://settings/browser`.

## 2. App local MCP server

`LocalMCPServer` in the app listens on `127.0.0.1:<random>` (Network.framework `NWListener`), plain HTTP/1.1, writes `connection.json`, and requires `Authorization: Bearer <token>` (constant-time compare) on every request; anything else gets 401. Body ≤ 8 MB, else 413.

MCP over Streamable HTTP, protocol `2025-06-18`, JSON responses only (`content-type: application/json`, never SSE). JSON-RPC 2.0 methods: `initialize` (returns `protocolVersion`, `capabilities: {tools: {}}`, `serverInfo: {name: "deskbuddy", version}`), `notifications/initialized` (202, empty body), `tools/list`, `tools/call`, `ping`. Unknown method → JSON-RPC error -32601. A tool failure is a normal result with `isError: true` and a text content item holding the message.

Tool results: `content` is `[{type:"text", text:<JSON string of the result>}]`, plus `{type:"image", data:<base64>, mimeType:"image/jpeg"}` for screenshots; `structuredContent` is the result object.

### 2.1 Agent endpoint: `POST /mcp/agent/<jobId>`

The harness gets it as MCP server `{name: "deskbuddy", url: "http://127.0.0.1:<port>/mcp/agent/<jobId>", headers: {Authorization: "Bearer <token>"}}`, so tools appear to the model as `deskbuddy__browser`, `deskbuddy__find_jobs`, `deskbuddy__read_job`.

| Tool | Input | Result |
|---|---|---|
| `browser` | `{operation, ...params}` (EXTENSION.md §2.3/§2.4 ops and field names, minus `task`, `owner`, `groupTitle`, `cursorColor`, `say`, `sweep`, `end`, `show`, `stage_file`) plus app-only `status` and `screenshot.save: bool` | the extension's result; `status` → `{connected, profileSelected, extensionReachable, browsers:[…]}`; `screenshot` → image content + `{width,height,url, savedPath?}`; `upload` takes `paths` (absolute, must be inside the job workspace) and the app stages them in ≤ 512 KiB-decoded chunks |
| `find_jobs` | `{query?: string, limit?: int ≤ 50}` | `{jobs:[{id,title,status,createdAt,finishedAt?}]}` newest first, case-insensitive substring on title and task |
| `read_job` | `{job: string}` | `{id,title,status,task,plan:[{text,status}],report?: string (report.md ≤ 40 000 chars), outputFiles:[relative paths], workspace}` |

The app fills the turn metadata on every `browser` command: `task = "<jobId>/<turnNumber>"`, `owner = jobId`, `groupTitle` = job title, `cursorColor = "#3380FF"`, `say` = the job's latest progress line. Per-call timeouts: 25 s, 45 s for `batch`/`wait_for`, 60 s for `download`. A timeout ends the turn's browser access with `end{tidy:false}`.

Error classification keeps the EXTENSION.md message prefixes and adds a `code` to the result text when one matches: `stale_ref`, `action_timeout`, `read_timeout`, `page_loading`, `not_clickable`, `access_stopped`, `chrome_detached`, `tab_closed`, `not_connected` ("Browser not connected: install the Deskbuddy extension and open it once.").

Turn lifecycle: when the app sees a job's `turn_end` event, it sends `{operation:"end", task, tidy:true}` if that turn used the browser. When the extension (re)connects, the app sends `{operation:"sweep", running:[live task ids]}`.

### 2.2 Host endpoint: `POST /mcp/host`

Same server, same token, same MCP framing. Tools:

| Tool | Input | Result |
|---|---|---|
| `browser_poll` | `{profileId: string, protocol: 1, waitMs: int ≤ 25000}` | `{ready: {selected: bool, app: true}, messages: [<host→extension message>]}` — returns at once when messages are queued for this profile or its `selected` value changed since its last poll; else after `waitMs` with `messages: []` |
| `browser_reply` | `{profileId: string, message: <extension→host message>}` | `{ok: true}` |

Host→extension messages are exactly EXTENSION.md §7.3 (`command`, `stop`); `ready` is not in `messages`, the host builds it from the `ready` field. Extension→host messages are §7.2 (`result`, `stop`, `openApp`); the host forwards all of them through `browser_reply` (it also runs `open deskbuddy://settings/browser` itself on `openApp`).

Profile selection: the app stores the selected profile in UserDefaults `browserSelectedProfileID`. The first profile that polls when none is selected becomes selected. Only the selected profile receives commands; others get `selected:false`.

## 3. Native host (`host/`, SwiftPM executable `deskbuddy-browser-host`)

1. Reads frames from stdin: 4-byte little-endian uint32 length + UTF-8 JSON. Rejects frames > 64 MiB. Writes frames to stdout; host→extension frames must stay < 1 MB (drop and log oversize).
2. Origin check: Chrome passes the caller origin as the first argument (`chrome-extension://<id>/`). If its ID is not in `BrowserBridge/extension-ids.txt`, write one `{"type":"ready","selected":false,"app":false}` frame and exit 1.
3. Waits for `hello`, then loops `browser_poll` (reading `connection.json` before each attempt so an app restart picks up the new port/token). Sends `ready` to the extension when `{selected, app}` changes; forwards each message. When the app is unreachable, sends `ready{selected:false, app:false}` once and retries every 2 s.
4. Extension frames after `hello` go to `browser_reply` on a separate serial queue so replies never wait behind a long poll.
5. Exits when stdin closes. Logs only to stderr. No third-party deps.

## 4. Extension (`extension/`)

MV3, `minimum_chrome_version` 120, module service worker, permissions `debugger`, `tabs`, `tabGroups`, `downloads`, `storage`, `alarms`, `nativeMessaging`; no content scripts, no host permissions. Native host `com.deskbuddy.browser`, `hello{protocol:1, profileId}`. Implements EXTENSION.md behaviour with our own code and copy: the ops table, batch rules, snapshot/refs and the text format the model sees, safety gates, tab groups/claims/keeps, presence overlay, popup and welcome page, downloads/uploads, self-update when idle. Group title default "Deskbuddy". Plain modern JS (ES modules, no bundler) so Chrome loads `extension/` unpacked; logic lives in modules that take `chrome` as a parameter so `bun test` can drive them with a fake.

## 5. Integrations

### 5.1 Worker (Composio)

Secret `COMPOSIO_API_KEY` (optional; routes return 503 `{error:"Integrations are not configured."}` without it). User id = the Supabase JWT `sub`, or `"local-app-user"` when the request was authorised by the app token only. All routes run after `authorizeRequest`.

| Route | Body | Response |
|---|---|---|
| `POST /agent/composio/session` | `{}` | `{url, headers}` — an MCP endpoint for this user's Composio session the harness can call directly |
| `GET /agent/integrations` | – | `{integrations:[{toolkit, name, logoUrl?, connected: bool, accounts:[{id, label?, status}]}]}` for the supported toolkits: gmail, outlook, googledocs, googletasks, googlecalendar, dropbox, clickup, hubspot, jira, linear, microsoft_teams, salesforce, notion, slack, github |
| `POST /agent/integrations/connect` | `{toolkit}` | `{redirectUrl}` |
| `POST /agent/integrations/disconnect` | `{accountId}` | `{ok:true}` |

### 5.2 App

`IntegrationsController` (`@MainActor`, `leanring-buddy/Integrations/`): `integrations`, `refresh()`, `connect(toolkit:)` (opens `redirectUrl` in the default browser, then polls `refresh()` for up to 2 min), `disconnect(accountID:)`, `customConnectors`, `addCustomConnector`, `removeCustomConnector`, and `mcpServersForJob(jobID:) async -> [AgentHarnessMCPServer]`, which returns the local `deskbuddy` server, `composio` (when any toolkit is connected and the session call succeeds) and enabled custom connectors.

Custom connector: `{id, name, kind: .http(url, headerName?) | .stdio(command:[String], env keys), isEnabled}` in UserDefaults `customMCPConnectors.v1`; secrets (header value, env values) in the Keychain via `KeychainStore`, account `mcp.connector.<id>`. Names must match `^[a-z][a-z0-9_]{0,31}$` and must not be `deskbuddy` or `composio`.

### 5.3 Harness `/turn` additions

```ts
interface McpServerConfiguration {
  name: string;
  url?: string;                 // Streamable HTTP
  headers?: Record<string, string>;
  command?: string[];           // stdio: argv; exactly one of url/command
  env?: Record<string, string>; // stdio only, merged over the stripped harness env
}
interface SkillReference { name: string; description: string; path: string } // absolute path of SKILL.md
interface TurnRequestBody { /* existing */ skills?: SkillReference[] }
```
Skills are progressive disclosure: the system prompt lists `name — description (path)`; the model reads the SKILL.md (and files next to it) with `read` when relevant. The read tool may read inside skill folders even outside the workspace. Swift mirror: `AgentHarnessMCPServer` gains `command`/`env`; `AgentHarnessTurnRequest` gains `skills: [AgentHarnessSkillReference]?`.

## 6. Skills (`skills/`)

Each skill is `skills/<name>/SKILL.md` with YAML frontmatter `name`, `description` (one line: when to use it), then concise instructions written by us. Optional `references/*.md`. No vendor text.
