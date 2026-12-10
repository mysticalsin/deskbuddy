# HeyClicky 1.1.7 — Rebuild Spec (functional clone)

Source: static RE of `HeyClicky.dmg` (sha256 8b1a05b4…7599). Findings fnd_1–12 in `HeyClicky-REA-evidence-report.md`.
Labels: **[O]** observed in the bundle · **[D]** derived from observations · **[I]** inferred.
Clean-room rule: rebuild the behaviour, architecture and protocols. Write your own prompts, copy, sounds, voices, videos, icons and branding. Don't reuse the vendor's.

---

## 1. Process topology

```
┌──────────────────────── HeyClicky.app (Swift/SwiftUI, LSUIElement) ────────────────────────┐
│ CompanionManager (orchestrator)                                                            │
│  ├─ Notch UI (NotchWindowManager) · overlays · pinned cards · edge shelf · Home window     │
│  ├─ Voice: OpenAI Realtime WS (always-on + PTT) · Gemini Live transcription · TTS speak    │
│  ├─ Dictation: hold/double-tap → transcribe → cleanup → TextInjection (paste)              │
│  ├─ Screen: ScreenCaptureKit capture · ScreenDrawing engine (JavaScriptCore → CoreAnim)    │
│  ├─ Local MCP server  http://127.0.0.1:<p>/mcp  (browser_*, find_jobs, read_job, mac_step) │
│  ├─ spawns ─► Helpers/clicky-harness  (Bun; agent runner "H1")  HTTP 127.0.0.1:<rand>       │
│  ├─ spawns ─► Codex app-server (JSON-RPC over stdio, isolated CODEX_HOME)  [optional runtime]│
│  └─ Sparkle · Sentry · PostHog · Supabase auth · Keychain                                  │
└────────────────────────────────────────────────────────────────────────────────────────────┘
        ▲ native messaging (stdio, 4-byte LE len + JSON)
Chrome ext ─► Helpers/ClickyBrowserHost ─► POST 127.0.0.1:<p>/mcp tools/call browser_poll|browser_reply
All LLM / voice / billing traffic ─► https://api.heyclicky.com (Cloudflare-Worker-style backend) [O/I]
```

## 2. Bundle layout [O]
| Path | Role |
|---|---|
| `MacOS/HeyClicky` | universal Swift app, about 135 MB, hardened runtime, **not sandboxed** |
| `Helpers/clicky-harness` | `bun build --compile` standalone; JS in `__BUN,__bun` (about 510 KB JS + photon wasm) |
| `Helpers/ClickyBrowserHost` | Swift CLI native-messaging host (about 225 KB) |
| `Frameworks/` | Sentry, Sparkle |
| `Resources/` | 18 `*.lproj` (3132 keys), sounds (`*.wav`), voice previews, onboarding/paywall MP4s, draw JS, three.js r186, fonts (Barlow, Patrick Hand), `ClickyModelInstructions.md` (agent system prompt), `ClickyCodexModelCatalog.json`, `ClickyBundledSkills/`, `ClickyIntegrationSkills/`, `languages.json` |

**Info.plist keys** [O]: `WorkerBaseURL`, `CodexWorkerBaseURL`, `SupabaseURL/AnonKey`, `PostHogAPIKey/Host`, `SentryDSN`, `SUFeedURL` (hourly, auto-install, EdDSA), URL schemes `clicky://` and `heyclicky://`.
**Entitlements** [O]: `allow-jit`, `device.audio-input`, `device.camera`, `network.client`, mach-lookup `com.apple.screencapturekit.picker`, `app-sandbox=false`.
**TCC prompts** [O]: Microphone, Screen Recording, Speech Recognition, Desktop/Documents/Downloads. Accessibility is needed for paste and computer driving [I].

## 3. Interaction model [O/D]
| Input | Action |
|---|---|
| Hold **Ctrl+Option** | push-to-talk to the companion (listens while held) |
| Hold the keys **and circle something** with the cursor | ask about that screen region |
| **Double-tap Ctrl** | typed chat in the notch ("ChatGPT style") |
| Double-tap a modifier while typing in another app | dictation, pasted into the focused field (`app.doubleTapToType`) |
| **Esc** | take back control while the agent is driving |
| Always-on mode | Realtime VAD with a client-side barge-in/interrupt gate |

Main surfaces: notch (chat, activity, agent status, morning suggestions, nudges), cursor-adjacent bubbles and a blue cursor, on-screen hand-drawn annotations, pinned cards, the "Clicky ink" paper/note view of agent work, the Home window (sidebar, conversation, settings, integrations, routines, referral, billing), paywall, and onboarding tour.

## 4. Voice pipeline [O/D]
1. `POST /agent/realtime/session` → ephemeral token and config, then connect to `wss://api.openai.com/v1/realtime?model=gpt-realtime[-2.1[-mini]]`.
2. Mic capture (`DuplexMicrophoneCaptureProcessor`, PCM16 mono resampler) feeds `input_audio_buffer`. Responses stream back as audio.
3. Turn control: `response.create` is queued while a response is in flight (separate queues for voice, text, tool follow-ups and announcements).
4. Tool calls go to `RealtimeToolDispatcher`. Long work is handed off to agent jobs (§5), and results return via `returnToolResult`.
5. Alternative "OneBrain" path: `/brain/{prewarm,turn,compact,session-end}` plus `/brain/ears/{token,transcribe}` (Gemini Live `BidiGenerateContentConstrained`).
6. Voices: OpenAI (alloy…verse), Gemini (30 named voices), and app persona voices. `/agent/realtime/speak` and `/voice-preview` handle TTS.

## 5. Agent runtime: H1 harness (rebuild this in TS/Bun) [D]
**Launch**: env `CLICKY_HARNESS_TOKEN` (bearer) and `CLICKY_HARNESS_STATE` (state dir). It listens on `127.0.0.1:0` and prints `{"ready":true,"port":N}` on stdout, and exits when stdin closes.
**API** (all `Authorization: Bearer`):
- `POST /turn` `{job, harness:"h1", place:"mac", text, images[], workspace, skills[], userSkills[], mcp[], model, instructions, leaseMetadata, worker:{base,sessionToken}, note:{…}, planTool}` → `{ok, after, turnRef}`
- `POST /steer {job,text,images,info}` · `POST /cancel {job}` · `POST /prewarm`
- `GET /events?job=&after=<seq>&wait=<≤25000>` → `{events[≤400], latest}`. Kinds: commentary, thinking, tool(start/end), batch, plan, compacted, note, tools_listed, apps_unreachable, question, answer, stats, turn_end, log.

**Loop**: durable step machine (replayable `step.do`), at most 120 steps, 30 min wall clock, 10 min per model call, bash 300 s.
**Models**: OpenAI Responses (SSE) via `{worker}/agent/openai/v1/responses`; `claude-*` via `{worker}/agent/anthropic/v1/messages` (translated, prompt-cached, adaptive thinking, server web_search). Default effort is medium.
**Compaction** at about 160k tokens: server `/responses/compact`, then an LLM summary that keeps the read-files, modified-files, side-effects and user-answers blocks, then old tool outputs are cleared. After that it re-injects the plan, `store()` keys and `.clicky/memory.md`.
**Tools**: `bash, read, write, edit, view_image, fetch_url, web_search(budgeted), ask_user, progress, update_plan, routines, exec{code}` (JS scripting with `tools.*`, `store/load`), plus `note, note_add, note_replace, note_remove, note_tick, note_answer`. MCP tools are named `<server>__<tool>`.
Reads run in parallel; writes run serially with an idempotency key `${job}:${call_id}`.
**MCP client**: Streamable HTTP JSON-RPC, protocol `2025-06-18`. Servers: `composio` (URL and token from `/agent/composio/session`), the app's local MCP (`browser`, `find_jobs`, `read_job`, …), user custom connectors (URL, or a stdio command the harness proxies at `127.0.0.1:<p>/mcp/<id>`).
**Workspace per job**: `output/` (deliverables), `tmp/`, `report.md`, `.clicky/memory.md`, `AGENTS.md` (read as workspace instructions), `../WORK.md` (index). Root is `~/Library/Application Support/Clicky/projects` [I].
**State**: `…/Clicky/AgentHarness/h1-local/<job>/{job.json,turns.json,flags.json,events.jsonl,blobs/}`, kept for 30 days. A crashed job restarts as `<job>-rN` and replays earlier turns.
**Safety**: no OS sandbox. The child env strips `CLICKY_*`, `OPENAI_*` and `ANTHROPIC_*`. File tools refuse `.ssh`, `.gnupg`, Keychains, `.aws`, `.config/gh` and `.env*`. Confirmation rules live in the prompt: confirm before delete, overwrite, send or spend.

**Alt runtime**: Codex app-server over JSON-RPC (`thread/start|resume|read|list|archive`, `turn/start|steer|interrupt`, `item/*` deltas, `item/*/requestApproval`), with an isolated `CODEX_HOME` under Application Support. A third option, "pi-coding-agent 0.87.1", appears in the runtime picker.

## 6. Browser control [D]
- Chrome extension (Web Store id `bphdnlcghkpiaoiplkhfofpfboddahce`, **not bundled**). The native host manifest is written into each Chromium browser's `NativeMessagingHosts/` (Chrome, Beta/Dev/Canary, Edge, Brave, Arc, Vivaldi, Chromium).
- Host: checks the caller origin, reads the frame, and handles `hello{protocol:1,profileId}`, `result`, `stop` and `openApp`. A poll thread loops `tools/call browser_poll` and writes `{type:"ready",selected,app}` plus commands back to the extension. Results go out via `browser_reply`. Connection details come from `Clicky/BrowserBridge/connection.json {port,token}`.
- Agent-facing `browser` tool commands: tabs, open, close, keep, snapshot (refs), extract, screenshot, click, fill, type, press, scroll, back, wait_for, dialog, click_at, hover_at, drag_at, javascript, batch (≤20 steps), download, upload. The agent works in its own tab group named after the task. Password, OTP and card fields are refused.

## 7. On-screen drawing engine [D]
- The model emits a JS program using a pieces API (label, point, target, ring, arrow, underline, check, strike, spotlight, sticky, photo, receipt, button, typeText, copyText, openPage, handOff, sfx, waitForUser, figure/scene3d).
- It runs in **JavaScriptCore** with a minimal SVG DOM shim. The host bridge `__host.{now,schedule,cancel,textWidth,pathLength,pathPoint,caption,markSound,shape3d,…}` is called from JS. Swift pulls ops with `__drainRender()` and renders them with Core Animation, revealing strokes in step with speech.
- 3D uses three.js r186 geometry builders, which return position/normal/uv/index buffers to a Metal stage.
- Fonts: handwriting for marks, Barlow for cards. Looping sound beds (felt, pencil, writing, eraser) plus one-shot effects.

## 8. Integrations & skills [O/D]
- Composio-backed: Gmail, Outlook, Google Docs, Google Tasks, Dropbox, ClickUp, HubSpot, Jira, Linear, Teams, Salesforce. Each has a SKILL.md mapping tasks to Composio tool slugs. Multiple accounts per app are supported (account id passed on each call).
- Other bundled skills: Apple Notes and Reminders, iMessage, Maps, Spotify, Notion, Obsidian, Airtable, Blender, Excalidraw, GitHub, PowerPoint, Find My, Polymarket, YouTube, Claude Code, Codex, Vercel deploy, clicky-browser. Some are vendored MIT (Hermes agent).
- Server-side: skills library, creation and activation sync (`/skills/*`), routines and crons (`/agent/cron/*`), proactive agents, morning suggestions.

## 9. Backend contract (api.heyclicky.com) [O paths; bodies unknown]
| Area | Routes |
|---|---|
| Auth | Supabase email/OAuth → `heyclicky://` callback; `/auth/start`; `/auth/v1/user`; refresh-token grant; token stored in Keychain |
| Config | `/app-config`, `/config`, `/runtime/model-policy`, `/runtime/tool-policy` |
| Voice | `/agent/realtime/{session,turn,speak,warmup,voice-preview,spotify/search,google-calendar/events[/create]}`, `/brain/*` |
| Chat / dictation | `/v2/chat`, `/v2/dictation/{transcribe,cleanup,gemini-token}` |
| Agents | `/agent/session-token`, `/agent/openai/v1/*`, `/agent/anthropic/v1/messages`, `/agent/web-search`, `/agent/composio/session`, `/agent/integrations[/…]`, `/agent/turn-lease/*`, `/agent/record-agent-launch`, `/agent/notifications[…]`, `/agent/cron/*`, `/codex-thread-{launch,title}`, `/agent-messages`, `/jobs[/…]`, `/proactive-agents` |
| User | `/me/{plan,memory,memory/save,devices,referral,referral/claim,referral/code,calendar/upcoming,credits/switch,voice-offer,discovery-channel,companion-history,account/delete}` |
| Billing | `/billing/{checkout,portal,cancel,manage,credits/reset}` (Stripe portal fallback). Plan prices seen: $8, $16, $20, $80, $100/mo |

## 10. Persistence [O/D]
- `~/Library/Application Support/Clicky/` → `projects/`, `AgentHarness/`, `CodexHome/`, `BrowserBridge/`, `Drive/`, `HeyClicky Chrome Extension/`
- Keychain (`ClickyKeychainStore`): Supabase session, custom connector secrets. Falls back to UserDefaults if a Keychain write fails.
- UserDefaults: `Clicky*` keys (selected model, harness flags, skill picks, starter agent pins, app language, cursor colour, shortcuts).

## 11. Suggested clone stack
- **macOS app**: Swift 6 / SwiftUI with an AppKit `NSPanel` for the notch and overlays. ScreenCaptureKit, AVAudioEngine, CGEvent tap for the hotkeys, AX API plus pasteboard for text injection, JavaScriptCore with Core Animation for drawing, Sparkle, KeychainAccess.
- **Agent runner**: Bun/TypeScript HTTP service implementing the §5 contract. Use the official MCP TS SDK in place of the hand-rolled client.
- **Backend**: Cloudflare Workers (or any server) with Supabase auth, Stripe, Composio, plus an OpenAI/Anthropic proxy with metering and a realtime ephemeral-token mint.
- **Browser**: an MV3 extension of your own, with a native host speaking the §6 framing.

## 12. Open unknowns
1. Request and response JSON schemas for the backend routes (high). Next step: decompile the `*RequestBody` and `*Response` Codable types, or capture live traffic with your approval.
2. Chrome extension internals (high). Next step: fetch the CRX from the Web Store and unpack it.
3. Server-side logic: metering, Composio OAuth, crons, the /brain pipeline (critical; not visible from the client).
4. Where the Codex app-server binary comes from (medium).
