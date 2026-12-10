# Investigation report

**Question:** How does HeyClicky (shipped as HeyClicky.dmg) work end to end: architecture, UI and flows, data and storage, network and APIs, permissions? Enough detail to rebuild it with the same behaviour.

**Purpose:** Rebuild a functionally equivalent clone (learning and reimplementation).

**Done when:** A rebuild spec covering bundle layout, tech stack, entry and startup flow, UI screens, features, persistence, network endpoints and protocols, permissions and entitlements, plus third-party dependencies, all backed by findings, with the remaining unknowns listed.

## What we looked at

- ClickyBrowserHost (A Mac or iPhone program)
- HeyClicky.app (A folder)
- bun.bin (A file we don't recognise yet)
- HeyClicky (A Mac or iPhone program)
- /Users/tony/Downloads/HeyClicky.dmg

## What we found

### HeyClicky 1.1.7 (build 76) has bundle id com.humansongs.clicky and is signed by team 2UDAY4J48G with the hardened runtime. It's a menu-bar/agent app (LSUIElement=true), needs macOS ≥14.2, and is not sandboxed. Entitlements: allow-jit, audio-input, camera, network.client, and a mach-lookup exception for com.apple.screencapturekit.picker. TCC usage strings: mic, screen capture, speech recognition, Desktop/Documents/Downloads. URL schemes: clicky:// and heyclicky:// (auth).

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_8d96ffc7c0396328de0657d822d3e2d663c5b27b0ed7b4023959fa8c86ccf2ca` — Info.plist (xml plist, bundle-info-plist) with 48 top-level key(s); bundle id com.humansongs.clicky. (path=/tmp/claude-501/hc_app/HeyClicky/HeyClicky.app/Contents/Info.plist)
  - `ev_5c04b4e99febe281f63bc66daf458805a3dc85e28205412a049b259f0d533481` — HeyClicky (arm64) is signed as com.humansongs.clicky (team 2UDAY4J48G); 1 code directory, 1 requirement(s), 6 entitlement(s); CMS signature present but not checked. (path=/tmp/claude-501/hc_app/HeyClicky/HeyClicky.app/Contents/MacOS/HeyClicky)

### Backend config in Info.plist: WorkerBaseURL and CodexWorkerBaseURL point to https://api.heyclicky.com. Direct LLM endpoints are api.anthropic.com/v1/messages and api.openai.com/v1/chat/completions. Auth is Supabase (<vendor-supabase-ref>.supabase.co, anon key). Analytics go to PostHog (us.i.posthog.com) and crash reports to Sentry. Sparkle updates check hourly against farzaa.github.io/clicky-releases/appcast.xml (EdDSA key) and install automatically.

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_8d96ffc7c0396328de0657d822d3e2d663c5b27b0ed7b4023959fa8c86ccf2ca` — Info.plist (xml plist, bundle-info-plist) with 48 top-level key(s); bundle id com.humansongs.clicky. (path=/tmp/claude-501/hc_app/HeyClicky/HeyClicky.app/Contents/Info.plist)

### The bundle ships three executables: MacOS/HeyClicky (the main universal Swift app, 135 MB), Helpers/clicky-harness (a Bun standalone executable with a __BUN segment and embedded JS; the background agent worker) and Helpers/ClickyBrowserHost (a small Swift helper, probably the browser-extension bridge). Frameworks: Sentry and Sparkle. Resource bundles: PostHog and PLCrashReporter.

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_7ef9f515bf7e7643b1e257880df526501eb42fe5b67786e0e4a77f834c3fe5ec` — HeyClicky.app (directory) holds 319 files in 429 entries; 0 nested container(s). (path=/tmp/claude-501/hc_app/HeyClicky/HeyClicky.app)
  - `ev_646a4909e30d796da809b4463d10465dcd95ed9d02114a64ed93f069df9b5f5e` — clicky-harness is a program for Mac, built for arm64 (64-bit). (address=0x10000463c (entry point))
  - `ev_47af55c8b1436dd7518b51ef423eae8fbe8774ab45a3221d9955b436deaca091` — ClickyBrowserHost is a program for Mac, built for arm64 (64-bit). It looks like it was made with Swift. (address=0x100000e30 (entry point))

### The main app is native Swift/SwiftUI with module name HeyClicky (the source tree was originally 'leanring-buddy'). Its Swift type metadata names the core subsystems: CompanionManager (orchestrator), NotchWindowManager and OverlayWindowManager (a notch/Dynamic-Island UI plus overlays), RealtimeVoiceController, RealtimeToolDispatcher, OneBrainSpeechSocket and OneBrainGeminiTranscriber (voice), GlobalPushToTalkShortcutMonitor and ModifierDoubleTapDetector (hotkeys), ScreenDrawingNativeEngine (on-screen drawing), ActiveDocumentReader, TextInjectionDelivery and DictationCorrectionLearner (dictation), AgentHarnessRuntime, CodexProcessManager and ClickyLocalRootToolExecutor (agents), ComposioAgentSessionCache (integrations), SupabaseAuthManager and ClickyKeychainStore (auth), BillingClient, ProactiveAgentsClient, ClickyBrowserBridge and PermissionGuideAssistant.

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_64cc4333af85658eb1c53f3314194976d8d4a64d86be6fff4c6900e44873a681` — 24 strings match "^(NotchWindowManager|RealtimeVoiceController|CodexProcessManager|ComposioAgentSessionCache|SupabaseAuthManager|ScreenDrawingNativeEngine|AgentHarnessRuntime|GlobalPushToTalkShortcutMonitor|ModifierDoubleTapDetector|OneBrainSpeechSocket|OneBrainGeminiTranscriber|ClickyBrowserBridge|ActiveDocumentReader|CompanionManager|ClickyKeychainStore|ProactiveAgentsClient|BillingClient|DictationCorrectionLearner|TextInjectionDelivery|PermissionGuideAssistant|OverlayWindowManager|ClickyLocalRootToolExecutor|RealtimeToolDispatcher)$".

### The api.heyclicky.com backend surface comes from 67 route strings. Voice/realtime: /agent/realtime/{session,turn,speak,warmup,voice-preview,spotify/search,google-calendar/events[/create]}, plus /brain/{turn,compact,prewarm,session-end,ears/token,ears/transcribe}. Chat: /v2/chat. Dictation: /v2/dictation/{transcribe,cleanup,gemini-token}. Agents: /agent/{session-token,openai/v1,composio/session,integrations,cron,notifications,turn-lease,record-agent-launch}, /codex-thread-{launch,title}, /agent-messages, /jobs, /proactive-agents, /runtime/{model-policy,tool-policy}, /skills/{library,create,creations,activations/sync}. User: /me/{plan,memory,memory/save,referral[/claim|/code],devices,calendar/upcoming,credits/switch,voice-offer,discovery-channel,companion-history,account/delete}. Billing: /billing/{checkout,portal,cancel,manage,credits/reset}. Config and auth: /app-config, /config, /auth/start, plus Supabase /auth/v1/user and /auth/v1/token?grant_type=refresh_token.

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_c7573b2c6516d2d31709e74f0cf9cabf4211cc788c0ebca16c70875786306739` — 67 strings match "^/(agent|v2|brain|billing|me|skills|jobs|codex-thread|proactive|auth|config|app-config|runtime)[/a-z-]*".

### Agent runtime: the main app launches Helpers/clicky-harness and passes CLICKY_HARNESS_TOKEN and CLICKY_HARNESS_STATE as env vars (set in sub_100026b28). It waits for a ready line, then logs 'harness runner up on 127.0.0.1:<port>' (sub_100028194). Separately it drives a Codex app-server under an isolated CODEX_HOME using Codex JSON-RPC: thread/start|resume|read|list|archive|unsubscribe, turn/start|steer|interrupt, the item/* deltas and the item/*/requestApproval callbacks. Voice uses OpenAI Realtime (wss://api.openai.com/v1/realtime?model=…) and Gemini Live (BidiGenerateContentConstrained websocket).

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_4ac1838c3088edb30fd4bfb1eca130b19a390729168727d52437db5f2fdb28b6` — 35 strings match "^(thread|turn|item)/[A-Za-z/]+$|CLICKY_HARNESS_(TOKEN|STATE)|harness runner\] up on|Started app-server|wss://".
  - `ev_646a4909e30d796da809b4463d10465dcd95ed9d02114a64ed93f069df9b5f5e` — clicky-harness is a program for Mac, built for arm64 (64-bit). (address=0x10000463c (entry point))

### Voice: an OpenAI Realtime session (always-on mode) with a client-side gate for speech_start, barge-in and interrupt; response.create calls are queued while a response is in flight, and tool results come back through returnToolResult. It runs alongside push-to-talk (settings.pushToTalk) and 'double-tap modifier to type' dictation (app.doubleTapToType), which pastes text via TextInjection and refuses blind paste while secure input is on. Storage lives under ~/Library/Application Support/Clicky/{projects,Drive,BrowserBridge,HeyClicky Chrome Extension}. Custom connectors are arbitrary MCP servers (a URL or a local command) with secrets in the Keychain. The binary also carries Windows-variant UI strings, which suggests a shared cross-platform codebase.

- **Confidence:** Seen it (observed)
- **Evidence:**
  - `ev_0bac6e7a4b720d76c3c8e5395abd75d48876d42b4080c09aa02dd798d6dde12c` — 29 strings match "\[Realtime\] (submitTextTurn|returnToolResult|always-on)|Dictation blind-pasted|TextInjection pasted|Screenshot compatibility mode enabled|Attached screenshot as localImage|^settings\.pushToTalk$|^app\.doubleTapToType$|Library/Application Support/Clicky|Custom connectors are any MCP server".

### clicky-harness ('H1') protocol: it reads CLICKY_HARNESS_TOKEN and CLICKY_HARNESS_STATE, serves HTTP on 127.0.0.1 at a random port, and prints a JSON ready line with that port. Authenticated routes: POST /turn {job,harness:'h1',place:'mac',text,images,workspace,skills,mcp[],model,instructions,worker{base,sessionToken},note,planTool}, POST /steer, POST /cancel, and GET /events?job&after&wait, a long poll of commentary/thinking/tool/plan/note/answer/turn_end events. Internally it runs a durable step loop (maxSteps 120, 30 min wall clock) with job state in ~/Library/Application Support/Clicky/AgentHarness/h1-local/<job>/ (overridable by CLICKY_H1_STATE_DIR). Verified by literal strings in the carved __BUN blob; the route and event details come from a subagent's reading of the prettified JS.

- **Confidence:** Worked it out (derived)
- **Evidence:**
  - `ev_56c52aac240a4de8db5d6cb738dce07df91d076e2aa9274c615f7d1c9ffed22e` — 1 match(es) for utf8 in bun.bin; showing 1 from #0. (file_offset=0x6d297)
  - `ev_4ac1838c3088edb30fd4bfb1eca130b19a390729168727d52437db5f2fdb28b6` — 35 strings match "^(thread|turn|item)/[A-Za-z/]+$|CLICKY_HARNESS_(TOKEN|STATE)|harness runner\] up on|Started app-server|wss://".
  - `ev_646a4909e30d796da809b4463d10465dcd95ed9d02114a64ed93f069df9b5f5e` — clicky-harness is a program for Mac, built for arm64 (64-bit). (address=0x10000463c (entry point))

### LLM calls from the harness go through the HeyClicky worker proxy rather than straight to vendors. OpenAI Responses goes to H1_RESPONSES_URL = {worker}/agent/openai/v1/responses: SSE, store:false, parallel tool calls, encrypted reasoning, gzip if x-clicky-accepts-gzip. claude-* models go to {worker}/agent/anthropic/v1/messages with Responses-to-Messages translation, adaptive thinking and the web_search tool. Compaction runs at about 160k tokens: first /responses/compact, then an LLM summary, then clearing old tool output ('[Old tool result content cleared]'). The MCP client is hand-written Streamable HTTP, protocol 2025-06-18, clientInfo 'clicky-h1next'. Built-in tools: bash, read, write, edit, view_image, fetch_url, web_search, ask_user, progress, update_plan, routines, exec (tools.* scripting), and the note_* tools. Composio, browser, find_jobs and read_job arrive as MCP servers from the app.

- **Confidence:** Worked it out (derived)
- **Evidence:**
  - `ev_c848ff1d4b500401000c90d8eac81f31ee302901b4788eccab0c8b874fb5817e` — 3 match(es) for utf8 in bun.bin; showing 3 from #0. (file_offset=0x4d517, file_offset=0x6541c, file_offset=0x71b04)
  - `ev_bfeceeca6f55f6b685c06e6895d56eafb444e8ca3b73104456b62cfb1ee31343` — 1 match(es) for utf8 in bun.bin; showing 1 from #0. (file_offset=0x71b57)
  - `ev_a964e75b9650e030043322dae11729eeaaf1246eb12b6fa27dc85512a82924da` — 1 match(es) for utf8 in bun.bin; showing 1 from #0. (file_offset=0x57f3b)
  - `ev_8b9a1fa1e95a1a220c93db5a2c7639eb969461c068ab8046a294479f2ddf76b2` — 1 match(es) for utf8 in bun.bin; showing 1 from #0. (file_offset=0x6426e)

### ClickyBrowserHost is a Chrome native-messaging host. It checks argv[1] against chrome-extension://<id from ClickyBrowserExtensionID.txt>/ and reads 4-byte length-prefixed JSON (≤1 MiB) of type hello, result, stop or openApp. It relays each message as MCP JSON-RPC tools/call (browser_poll or browser_reply) to http://127.0.0.1:<port>/mcp on the main app, using the port and token in BrowserBridge/connection.json, and returns result.structuredContent. If the app isn't running it launches it with heyclicky://settings/browser. The extension is bphdnlcghkpiaoiplkhfofpfboddahce on the Chrome Web Store and is not bundled.

- **Confidence:** Worked it out (derived)
- **Evidence:**
  - `ev_076ff767c9698e87baa7bdcbb72aec88b089e56bce10d1405283c0ddda50f406` — 5 strings match "browser_poll|browser_reply|connection\.json|tools/call|heyclicky://settings/browser|chrome-extension://|ClickyBrowserExtensionID|^hello$|^openApp$|structuredContent".
  - `ev_47af55c8b1436dd7518b51ef423eae8fbe8774ab45a3221d9955b436deaca091` — ClickyBrowserHost is a program for Mac, built for arm64 (64-bit). It looks like it was made with Swift. (address=0x100000e30 (entry point))

### On-screen drawing: the model writes small JS 'programs' using the clicky-draw-pieces API (label, point, ring, arrow, sticky, photo, button, typeText, sfx…). They are run in JavaScriptCore (not a WKWebView) through clicky-draw-native.js, which has an SVG DOM shim and a __host.* bridge. Swift pulls render ops out with __drainRender() and draws them with Core Animation, paced to speech, using the Patrick Hand and Barlow fonts and looping pen/pencil sound beds. 3D figures come from three.js r186 (clicky-three.js) plus clickyThreeBuild() in clicky-three-parts.js, which returns mesh buffers for a Metal stage.

- **Confidence:** Worked it out (derived)
- **Evidence:**
  - `ev_3f28a2991dfb694f3abe2687c9f117d62c34767971bbee53b9a1a67af8caf171` — 2 match(es) for utf8 in clicky-draw-native.js; showing 2 from #0. (file_offset=0x1f5, file_offset=0x3cad)
  - `ev_b2a72ef084f73dc05697f2ecd5573cd2eb367db8a8b34e92cd563a6b1165c3c5` — 2 match(es) for utf8 in clicky-three-parts.js; showing 2 from #0. (file_offset=0x18a, file_offset=0xa376)
  - `ev_7ef9f515bf7e7643b1e257880df526501eb42fe5b67786e0e4a77f834c3fe5ec` — HeyClicky.app (directory) holds 319 files in 429 entries; 0 nested container(s). (path=/tmp/claude-501/hc_app/HeyClicky/HeyClicky.app)

### Integrations: 11 bundled SKILL.md files (gmail, outlook, googledocs, googletasks, dropbox, clickup, hubspot, jira, linear, microsoft_teams, salesforce) tell the agent which Composio tool slugs to call, e.g. GMAIL_CREATE_EMAIL_DRAFT, through the 'composio' MCP server. The app gets that server's URL and token from /agent/composio/session and passes them to the harness in mcp[].

- **Confidence:** Worked it out (derived)
- **Evidence:**
  - `ev_65c6903cc66b157115f311d6c091047b0fa82fb21af1b5847b3faacabaa3ea6c` — 1 match(es) for utf8 in SKILL.md; showing 1 from #0. (file_offset=0x703)
  - `ev_c7573b2c6516d2d31709e74f0cf9cabf4211cc788c0ebca16c70875786306739` — 67 strings match "^/(agent|v2|brain|billing|me|skills|jobs|codex-thread|proactive|auth|config|app-config|runtime)[/a-z-]*".

## Open questions

- How does the HeyClicky Chrome extension (bphdnlcghkpiaoiplkhfofpfboddahce) work, and what is the full shape of its command payload? It isn't in the bundle, so the browser-tool commands are known only from the skill docs. _(severity High, Open)_
  - would settle it: Download the CRX from the Chrome Web Store and unpack it
  - would settle it: Capture native-messaging traffic at runtime (needs approval)
- Where does the Codex app-server binary come from? Strings show '/usr/bin/env node' plus an isolated CODEX_HOME, but no codex binary is bundled. Is it installed separately, or is it the harness itself? _(severity Medium, Open)_
  - would settle it: Decompile CodexProcessManager launch (CodexRuntimeBridge.swift)
  - would settle it: Look up how the runtime picker labels the codex runtime
- What request/response schemas do the api.heyclicky.com routes use (e.g. /agent/realtime/session, /brain/turn, /v2/chat)? Static strings give only paths and Codable type names. _(severity High, Open)_
  - would settle it: Decompile the Codable CodingKeys for the *RequestBody types
  - would settle it: Capture live traffic through a proxy (runtime, needs approval)
- What does the backend at api.heyclicky.com do server-side (worker): the LLM proxy and metering, the Composio OAuth flow, Stripe billing, the cron/proactive agents, and the /brain voice pipeline? None of it is visible client-side; the client strings point to a Cloudflare Workers backend (worker/src/draw/…). _(severity Critical, Open)_
  - would settle it: Reimplement the backend from the client contract
  - would settle it: Capture live traffic (needs approval and an account)

## How this was done

- **Mode:** Deep (the original's code and files could be read)
- **Engines:** builtin
- **Limitations:**
  - Authenticity is verified cryptographically (the CMS signature over the signed attributes, that the signed messageDigest covers the CodeDirectory, and the certificate chain's internal links); certificate revocation (OCSP/CRL), signing-time validity against a trusted timestamp, and full Apple notarization/policy evaluation are NOT checked.
  - DER-encoded entitlements are present; their size is reported, the XML form is decoded.
  - Disk images (DMG), installers (PKG/MSI) and compressed tarballs are listed as single files, not opened.
  - The file's bytes are searched as stored: compressed, encrypted or packed regions and data built at run time are not seen, so no match is not proof of absence.
  - This file is not a readable ELF, PE or Mach-O program, so matches carry file offsets only.
  - classes registered at run time (objc_allocateClassPair) are not listed
  - only strings stored in the file are searched (absence is not proof)
  - the kind is detected from the first bytes and, to break ties, the file name
  - toolchain and packer hints come from markers that can be faked or borrowed
  - types are classified from the mangled names without a full demangler; nested generic types may be misfiled

## Handoff

State: the DMG was extracted with 7z to /tmp/claude-501/hc_app/HeyClicky/HeyClicky.app (hdiutil is blocked by the sandbox). The active target is MacOS/HeyClicky (t_ff825ecc564a). The arm64 slice was thinned to /tmp/claude-501/hc_work/main_arm64 and its strings dumped to main_strings.txt; demangled type names are in hc_work/types.txt (1101 types). The harness JS blob is at hc_work/bun.bin. Findings fnd_1 to fnd_7 are recorded and two unknowns are open (default hotkey, API schemas). Two background subagents are running: one on the harness JS (protocol, tools, job model), one on ClickyBrowserHost, the draw/3D JS and the integration skills. Next: fold the subagent reports into findings, then write the rebuild spec report (core_report_write). Traps: the main binary's own Swift symbols are stripped from the symbol table, so use strings and type metadata instead; apple_swift_types_list only shows imported types. Don't re-run hdiutil. The embedded prompts and ClickyModelInstructions.md are the vendor's text: describe them, don't copy them into the clone.

