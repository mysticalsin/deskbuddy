# Zeus-native integration plan: Deskbuddy Live Lessons + all of OpenSky

Date: 2026-12-15. Author role: advisor/planner (Fable). Executors: Sonnet agents. Reviewer: Fable.
Read-only planning: nothing was edited, built, signed, installed or run.

Sources
- Surveys: `zeus.md`, `delta.md`, `opensky.md` in `/private/tmp/claude-501/s/430862650803/scratchpad/zeus-plan/`.
- `ZN` = `/private/tmp/claude-501/s/430862650803/scratchpad/repos/Zeus-native` (HEAD `4d51a77`, remote `github.com/mysticalsin/Zeus-native`, branch `main`).
- `OS` = `/private/tmp/claude-501/s/430862650803/scratchpad/repos/opensky` (HEAD `cb0ef2c`, MIT, "Copyright (c) 2026 Saad Kamal and Opensky contributors").
- `DB` = `/Users/tony/dev/deskbuddy/.claude/worktrees/agent-a9c130886c23c2163` (branch `feature/live-lessons`, HEAD `4a5a7bb`, MIT `LICENSE` + `NOTICE.md` + `THIRD_PARTY_NOTICES.md`).

Marks: **[V]** verified by me in the repo, **[S]** taken from a survey and not re-checked, **[U]** unverified / to be confirmed by the executor before coding.

---------------------------------------------------------------------------------------------------
## 0. What I verified, and where the surveys were wrong

| Claim | Result |
|---|---|
| No JavaScriptCore / WKWebView / WebKit / JSContext in `ZN/Sources` | **[V]** grep returns nothing. |
| Entitlements have no JIT, no unsigned-executable-memory, no disable-library-validation | **[V]** `ZN/Resources/Zeus.entitlements` has only sandbox=false, camera, audio-input, network.client, apple-events, calendars, location. |
| Bundle cap 150 MB | **[V]** `ZN/scripts/check-bundle-size.sh` (`BUDGET_MB` default 150). |
| ModelCap = Haiku/Sonnet size at most | **[V]** `ZN/Sources/ZeusCore/ModelCap.swift:9-19` (claude fast=haiku, deep=sonnet; overrides must pass `isAllowed`). |
| Visualize = NDJSON ops, 32 part kinds, ported from Aaryan1524/Visualize, JS not taken | **[V]** `VisualizeSceneIR.swift:323-355` (32 cases), `:1204-1218` (events and bounds), `NOTICES.md:826-839`. Docs lag: NOTICES and `qa/feature-map.json` still say "26". |
| Stream parser already accepts `"beat"` as an alias of `"step"` | **[V]** `VisualizeSceneIR.swift` `parseObject`: `case "step", "beat":`. Useful for lessons. |
| JS-to-Swift port precedent | **[V]** `ZN/docs/OPENWHISPR-INTEGRATION.md:1-25` (behaviour ported, source pinned by commit, notice kept). |
| Brain layer has no function-calling | **[V]** `ZN/Sources/ZeusCore/Brain.swift`: `BrainEvent` is `textDelta/sentence/tag/progress/done`; actions travel as `ZeusTag`s (`mac.drive` at `ZeusTag.swift:61`). OpenSky's `desktop` function tool therefore cannot be passed as a tool through `BrainProvider`; see D1.4. |
| `LineSpeaking` exposes a speech clock | **[V]** `ZN/Sources/Zeus/Voice/Speaker.swift:6-30` (`speak(_:onStart:)`, `scheduleCue`, `sampleSpeechCues`, `onPhraseBoundary`). Beat sync can ride the speech clock rather than wall timers. |
| delta.md row 16: "Zeus Drive hands back only on Esc (inferred)" | **Wrong.** **[V]** `DriveController.swift:577-586` cancels on any user keyDown, mouse move, mouse down, drag or scroll, and ignores Zeus's own events by `eventSourceUserData` (`DriveInputAttribution`). Zeus already has a user-takeover guard; the OpenSky port must reuse it, not add a second one. |
| Zeus already has Vision OCR for on-screen words | **[V]** `ZN/Sources/Zeus/Pointing/ScreenTextFinder.swift` (`import Vision`, no prompt). Replaces OpenSky's tesseract-wasm. |
| Zeus clean-room scanner bans some tokens in Swift sources | **[V]** `ZN/Sources/ZeusCore/Compliance/AtticusCleanRoom.swift:6-13` (`PostHog`, `posthog`, `Gumroad`, private SkyLight calls). Do not port Deskbuddy analytics; never use `SLEventPostToPid`. |
| Feature set in `qa/feature-map.json` is fixed (F01-F15, S01-S06); Visualize lives under F09 | **[V]** python load: 203 checks, 21 features; `F09.visualize-studio`, `F09.visualize-stage-native`. New work adds obligations under existing features, never a new feature id. |
| OpenSky `app/` = 13,333 lines, 40 test files = 8,296 lines | **[V]** `wc -l`. |
| OpenSky gate rules (`needsReview`, `safeKey`, patch thresholds 84 / 0.3% / 320) | **[V]** `OS/app/controls/guard.js:8-26`, `review.js` `patchMatches`. |
| Deskbuddy lesson runtime = WKWebView + `lesson-live.js` 3,757 lines + `three.min.js` | **[V]** `wc -l DB/leanring-buddy/Lessons/*`; spec in `DB/AGENTS.md:122-124`. |

---------------------------------------------------------------------------------------------------
## 1. Decisions

### D1. OpenSky: full native Swift port, staged. No sidecar, no Electron, no Node.

**Chosen:** port every OpenSky capability that applies to macOS into two new Swift modules, `Sources/ZeusCore/Desktop/` (pure, Linux-testable) and `Sources/Zeus/Desktop/` (AppKit, AX, CGEvent, ScreenCaptureKit), with OpenSky's 40 test files translated into Swift Testing suites as the specification. Pinned source: `saadkamal/opensky@cb0ef2c`, MIT, attributed in `NOTICES.md` and `Resources/NOTICES.txt`, with a map document `docs/OPENSKY-INTEGRATION.md` (same shape as `docs/OPENWHISPR-INTEGRATION.md`).

**Rejected alternatives**
1. *Embed the Electron app as a sidecar.* +120-200 MB **[S]** against a 150 MB cap **[V]**; needs `allow-jit`, `allow-unsigned-executable-memory`, `disable-library-validation` (OpenSky's own entitlements, `OS/packaging/entitlements.mac.plist` **[S]**), none of which Zeus grants **[V]**; a second TCC identity ("Opensky" and its helpers) with double prompts; two bars, two global shortcuts, two updaters; its windows cannot live in the notch.
2. *Headless Node/Bun sidecar of `app/`.* `main.js` and `review.js` are built on Electron APIs (`desktopCapturer`, `BrowserWindow`, `globalShortcut`, `safeStorage`, `nativeImage`) **[S]**, so a headless core is a rewrite anyway, and still ships a JS runtime (+45-60 MB **[S]**) plus `koffi.node` that needs library-validation disabled. Zeus's idle budget also forbids helper processes by default (`scripts/check-perf-budget.sh` **[S]**).
3. *Hybrid: Swift for OS glue, Node for provider streams.* Keys would cross a process boundary (Zeus keeps keys in the Keychain, in-process), and it saves only about 1.4k lines of protocol code that Zeus mostly already has (`OpenAILiveSession`, `GeminiLiveSession`, `OpenAICompatProvider`, `AnthropicAPIProvider`).
4. *JavaScriptCore in-process.* No precedent, interpreter-only without JIT, and OpenSky's value is OS calls, which JSC cannot make.

**Plain statement on "the whole code".** OpenSky's JavaScript cannot be kept as JavaScript inside Zeus: Zeus has no JS runtime, forbids the entitlements one would need, and caps the bundle. What is kept is **every behaviour**: each file in `app/` is mapped in section 2 to a Swift destination, an existing Zeus equivalent, or an explicit drop with a reason. The only drops are code that cannot run on a Mac notch app at all: the Windows and Linux drivers, the Electron packaging/updater, and OpenSky's own UI translation table. Nothing in the macOS control path, the safety gate, the command grammar, the provider list or the numbered/pointing features is dropped. The capability ledger in 2.4 is the acceptance list for "whole".

**D1.1 One control engine, not three.** Zeus already has `DriveController` (pre-made AX-ref plans, `mac.drive` tag), `HandsGate` (risk kinds and Allow card), `PointingController`, `BrowserAgent`. The OpenSky port adds the missing piece: a **screenshot-to-action closed loop with a per-step approval gate bound to pixels and AX identity**. Deskbuddy's Screen Takeover is the same capability built on Anthropic's computer-use toolset with an Opus-class model (`takeoverModel` default `claude-opus-5-5`, `DB/AGENTS.md` Takeover row **[V]**), which ModelCap forbids. So: **OpenSky's engine is the one closed loop; Deskbuddy's takeover contributes only its UI ideas** (task consent card, edge glow, "Esc to stop" pill). Deskbuddy's `Takeover/*` loop is not ported.

**D1.2 Reuse, do not duplicate.** Low-level event posting, own-event tagging and the user-takeover monitor come from `DriveController` / `DriveInputAttribution`; capture from `ScreenCapture`; OCR from `ScreenTextFinder`; overlay marks from `Mac/MarkOverlay.swift` + `AnnotationController`; risk words from `HandsGate`/`PointingActionRequest.Privilege`; autonomy setting from `DriveAutonomy` (`drive.autonomy`). A tiny `MacControlLease` makes Drive, Desktop loop and Walkthrough mutually exclusive.

**D1.3 OpenSky's gate is a floor.** The per-step review rules (`needsReview`) apply to every model-proposed step regardless of `drive.autonomy`. Zeus-only extras are added on top: refuse `type` while `IsSecureEventInputEnabled()`; privilege verbs (send/delete/purchase/publish) and terminal-front-app warnings shown on the review panel. (User decision U3 asks whether `trusted` may ever relax per-click review; my recommendation is no.)

**D1.4 Tool transport.** Because `BrainProvider` has no tool calls **[V]**, the loop asks for one strict JSON object per turn (`{"say": "...", "steps": [...]} ` or `{"say": "...", "done": true}`), validated by the ported `validate()` rules. This works on every Zeus engine including CLI brains, and mirrors `BrowserAgentLoop` ("one model round trip per step", pure logic with a fake brain, `ZN/Sources/ZeusCore/BrowserAgent/BrowserAgentLoop.swift:1-14` **[V]**). Native function tools are used only where the transport has them: OpenAI Realtime and Gemini Live sessions (package O5), and the optional Codex app-server bridge (O7).

**D1.5 Improvements kept deliberately small.** Multi-display (OpenSky is primary-display only **[S]**; Zeus captures the display under the pointer and maps through `ScreenCapture.globalPoint`), voice out through `Speaker` (OpenSky is text-only **[S]**), keys in Keychain. No other behaviour changes.

### D2. Live Lessons: extended native scene ops. No JS runtime.

**Chosen:** keep Zeus's model-streams-NDJSON contract and extend the IR with lesson ops, a larger part kit, beat-held reveal, a runtime auto-cutaway rule, default motion, and a hologram presentation. Deskbuddy's `lesson-live.js`, `lesson-hologram.js`, `three.min.js`, the vendored `*-studio.html` samples and `LessonWebViewController` are **not** brought over; their behaviour is.

**Rejected alternatives**
1. *WKWebView + three.js runtime as in Deskbuddy.* Adds WebKit and a second 3D stack beside the SceneKit engine merged two days ago; runs model-authored code, which Zeus forbids and tests against (`VoiceVisualScene.rejectExecutable` **[V]** at `VoiceVisualScene.swift:895`); Deskbuddy itself lists the missing loop watchdog as a weak spot **[V]**.
2. *Headless JavaScriptCore as a compiler from model JS to ops.* Still executable model content, interpreter-only, new dependency class. Rejected unless the user explicitly overturns the no-executable-content rule.
3. *New "Engine L" separate from Engine A.* Would fork geometry, materials and tests. Lessons are Engine A with a lesson grammar and a hologram presentation.

**What is lost and how it is covered.** Programs have loops and variables; ops do not. Covered by: a `repeat` field (linear or radial array, bounded) on parts, parametric kinds (blade count, cylinder count), `inside` placement by construction, anchors, and the existing zero-eval `VisualizeExpr` for motion. The model-facing vocabulary ends up the same size as Deskbuddy's helper API (section 3.2).

### D3. Hologram presentation in Zeus

**Chosen:** a second presentation of the same stage, `VisualizePresentation.hologram`: borderless, fully transparent, non-activating `NSPanel` with no shadow; `SCNView.backgroundColor = .clear` and `scene.background.contents = NSColor.clear` (pattern already used at `ExplanationSceneView.swift:246-250` **[V]**; image-based lighting is independent of the background so the studio look survives); no HUD, no dock, no title; only the object, part-label pills synced to the voice, and a close button and move handle that fade in on hover. Left-drag orbits, right-drag pans, scroll zooms, Option+left-drag or the handle moves the panel, Esc closes when the pointer is over it. A "Studio" hover button swaps to the existing card (Tune sliders, variants, telemetry, inspector), so nothing Zeus does better is removed.

**Rejected:** replacing the studio card (loses Tune/inspector), a full-screen overlay window (steals clicks or needs hit-test plumbing; a compact panel is simpler and movable), per-pixel click-through (unnecessary at this size).

### D4. What is NOT brought from Deskbuddy

| Not brought | Reason |
|---|---|
| Cloudflare worker proxy (`worker/`), `AppBundleConfiguration` worker URL/token | Zeus has no backend; keys in Keychain or CLI logins. |
| Accounts (`Auth/*`, Supabase), Billing/metering/referrals/paywall (`Billing/*`, `worker/src/billing.ts`) | Zeus sells seat licences (`ZeusCore/License`). |
| PostHog analytics (`ClickyAnalytics.swift`) | Banned token in Zeus sources **[V]**; local-first policy. |
| Lesson web runtime (`lesson-live.js`, `lesson-hologram.js`, `three.min.js`, `Samples/*.html`, `LessonWebViewController`, `LiveLessonSSEDecoder`, `LiveLessonProviders`) | D2. |
| Drawing DSL (`Drawing/deskbuddy-draw.js`, `DrawingProgramRunner`) | Executable model content; Zeus Whiteboard/VoiceVisual closed op list is ahead. |
| Takeover loop (`Takeover/TakeoverSession`, `ComputerActionExecutor`, `TakeoverMessagesProtocol`) | D1.1; needs an Opus-class model. UI ideas only. |
| Bun agent harness (`harness/`), Local HTTP MCP server (`LocalMCP/*`), skills catalogue | Bundled JS runtime; Zeus has `zeus mcp` and CLI brains. Jobs are a separate decision (U5). |
| Composio integrations (`Integrations/*`, `worker/src/integrations.ts`) | Needs a broker holding a project key. |
| Deskbuddy's MV3 extension + native host, Home settings window, onboarding, notch surface, dictation, STT/TTS clients, menu-bar panel | Zeus equivalents are ahead (delta.md section 4). |
| Sparkle updater, 18-language UI localisation | Out of scope here; listed as later options (U5). |

---------------------------------------------------------------------------------------------------
## 2. OpenSky module-by-module map

Legend: **PORT** = translate behaviour to the named Swift file; **REPLACE** = an existing Zeus component already does it, adapt through a thin adapter; **DROP** = not applicable, reason given. Line counts from `wc -l` **[V]**. New pure files go in `ZN/Sources/ZeusCore/Desktop/`, new app files in `ZN/Sources/Zeus/Desktop/`.

### 2.1 `app/` files

| OpenSky file | Lines | Verdict | Zeus destination | Notes |
|---|---:|---|---|---|
| `app/commands.js` | 227 | PORT | `ZeusCore/Desktop/DesktopStep.swift` (`DesktopAction`, `DesktopStep`), `DesktopToolSchema.swift` (`tool` JSON as `JSONValue`, `validate`), `DesktopAppCatalog.swift` (closed app/folder list), `DesktopCommandGrammar.swift` (built-in commands, "a little more" 15 s follow-up) | Limits copied exactly: 8 steps, text <= 5000, `abs(dy)` <= 3000, record 1-15 s, coords 0-1000. |
| `app/shortcuts.js` | 80 | PORT | `ZeusCore/Desktop/DesktopShortcuts.swift` | `primary` = Cmd. mac column of the pair table only. |
| `app/languages.js` | 151 | PORT | `ZeusCore/Desktop/DesktopLanguages.swift` | Whisper language token is replaced by Zeus's dictation language setting; quickCommand lookup kept. |
| `app/phrases.json` | 629 | PORT (data) | `ZeusCore/Desktop/DesktopPhrases.generated.swift`, produced by new `scripts/gen-desktop-phrases.py` from the pinned JSON | Generated Swift keeps the portable group Foundation-only and resource-free. About 30 KB. |
| `app/conversation.js` | 44 | PORT | `ZeusCore/Desktop/DesktopConversationRouting.swift` | "what did I just say" goes to a screen-free answer; uses Zeus `history`. |
| `app/controls/guard.js` | 240 | PORT | `ZeusCore/Desktop/DesktopGuard.swift` (`actor DesktopGuard`: `before`, `after`, `select`, `point`), `DesktopReviewPolicy.swift` (`needsReview`, `safeKey`, `mutates`, `signature`) | The heart of the port. All dependencies are protocols (2.2). |
| `app/controls/map.js` | 121 | PORT | `ZeusCore/Desktop/DesktopControlMap.swift` (`controlMap`, `hints`, `hit`, `pointTarget`, `findLabel`, `cleanName`) | <= 48 hints, names <= 96 chars, secret-looking names rejected, hints labelled untrusted. |
| `app/controls/numbers.js` | 115 | PORT | `ZeusCore/Desktop/DesktopNumbers.swift` (`DesktopNumberCommand.parse`, `DesktopNumberLayout`, `DesktopNumbersSession`) | 48 badges, 36x32 spacing, 20 s lifetime, single use. |
| `app/input-guard.js` | 109 | PORT (mac part) | `ZeusCore/Desktop/DesktopTakeoverPolicy.swift` (`PointerMode` sensitive 5 / standard 10 / controller 16, `movement`, drift rules) | Windows-only functions (`waitForApprovalRelease`, `windowsTyping`, `alignWindowsPointer`) DROP: Windows key-state API. |
| `app/controls/mac.js` | 371 | PORT | `Zeus/Desktop/DesktopAXAdapter.swift` (`final class DesktopAXAdapter: DesktopAccessing`) | Direct `AXUIElement` calls, `AXUIElementSetMessagingTimeout` 40 ms, budgets 160/240 ms, BFS queue 256, max 64 controls, roles list, never `AXValue`, secure fields skipped, occlusion check by `AXUIElementCopyElementAtPosition`, UUID identity, single-use press. Runs on a dedicated serial queue with cancellation. Overlaps `Mac/AXSnapshotter.swift` (171 lines): **do not merge**; `AXSnapshot` issues plan refs for `mac.drive`, this issues short-lived opaque ids bound to an observation. Share only helper functions if they already exist as statics. |
| `app/controls/platform.js` | 98 | REPLACE | serial `DispatchQueue` + `Task` cancellation inside `DesktopAXAdapter`; timeouts 310/520 ms in `DesktopGuard` | Worker-thread plumbing is not needed in Swift. Behaviour to keep: a hung target app never blocks the main actor; a timed-out call's late result is discarded. |
| `app/controls/worker.js` | 23 | DROP | n/a | Node worker entry. |
| `app/native.js` | 187 | PORT (quartz half) | `Zeus/Desktop/DesktopCGEventDriver.swift` (`DesktopInputDriving`) | Reuse `DriveController`'s `post` and `quartz` helpers (raise `post` from `private` to internal; that is the only edit to `DriveController.swift`) and tag every event with the `DriveInputAttribution` user-data marker so the existing takeover monitor ignores them. Key table, chord parser (max 5 keys, always release in `defer`), typing in 12 UTF-16-unit chunks, `isUserTyping` via `CGEventSource.secondsSinceLastEventType(.hidSystemState, .keyDown) < 0.032`. `windows()` half DROP. Check `DriveTypingFlow.swift` first: if it already chunks typing, call it. |
| `app/controls/review.js` | 212 | PORT | `ZeusCore/Desktop/DesktopPatchPolicy.swift` (pure RGBA compare: Manhattan > 84, limit min(320, 0.3%)), `DesktopReviewRequest.swift`; `Zeus/Desktop/DesktopReviewPanel.swift` (`DesktopApproving`), `DesktopBitmapPatch.swift` (crop 240x108 around the target with CoreGraphics) | Panel properties to preserve: always on top, non-activating, `sharingType = .none`, excluded from Zeus's own captures, sender must be a real user event (events carrying the own-event marker are refused, so the model cannot click Allow), painted before it can be accepted, 24 s timeout = cancel, single use, Cmd+Shift+Return registered only while visible. |
| `app/controls/review.html` / `review.css` / `review-preload.js` | 29 / 81 / 52 | REPLACE | `Zeus/Desktop/DesktopReviewPanelView.swift` (SwiftUI, Zeus `PanelKit`/design tokens) | Shows: cropped screenshot with marker, exact text for `type`/`press`, seconds for `record`, clipboard warning for `copy_region`, Cancel / Allow once. |
| `app/main.js` | 1306 | PORT (control flow) + REPLACE (shell) | `ZeusCore/Desktop/DesktopExecutor.swift` (order of operations of `execute`), `DesktopLoop.swift` (model loop), `Zeus/Desktop/DesktopController.swift` (`@MainActor` facade and wiring) | Shell parts replaced by Zeus: tray = status item; global shortcuts = talk key and Chat hotkey; single-instance = `main.swift`; Esc double-press = existing Drive Esc watch; windows = notch/overlay. Constants to copy **[S]**: pointer poll 45 ms (replaced by event monitor), post-approval settle 85 ms, verify resample 120 ms, label auto-clear 7 s, type 60-char chunks with 12 ms gaps. |
| `app/visibility.js` | 43 | PORT | inside `DesktopController` (`parkOwnSurfaces()` hides the notch expansion / review panel before pointer actions, restores after) | Prevents clicking Zeus's own UI. |
| `app/permissions.js` | 91 | REPLACE | `App/PermissionsModel.swift` | Accessibility, Screen Recording, Microphone already modelled. Add nothing. |
| `app/pointing.js` | 87 | REPLACE | `Pointing/ScreenTextFinder.swift` + new `ZeusCore/Desktop/DesktopPointMatch.swift` (exact-one-line match policy, confidence >= 0.78 equivalent) | Result only moves a label, never input (keep). Check `SpokenPointingAsk.swift`/`PointingSceneResolver.swift`: if "point to X" already resolves locally, add only the AX-map preference from `guard.point`. |
| `app/label-worker.js` | 72 | DROP | n/a | tesseract-wasm worker; Vision replaces it. Removes the wasm blobs and traineddata. |
| `app/overlay.html` / `overlay.js` / `label.js` / `label.css` | 32 / 44 / 17 / 57 | REPLACE | `Zeus/Desktop/DesktopOverlayMarks.swift` (`DesktopMarking`) over `Mac/MarkOverlay.swift` and `AnnotationController` | label, box, line, numbered badges; auto-clear 7 s. Add a badge mark kind to `MarkOverlay` only if absent. |
| `app/bar.html` / `bar.js` / `style.css` / `bar-bounds.js` | 332 / 310 / 564 / 54 | REPLACE | Chat window composer and the notch (plus notch quick composer from package D1) | Capture path (getDisplayMedia, canvas JPEG 1440 px, q 0.78) becomes `Zeus/Desktop/DesktopCaptureAdapter.swift` over `Screen/ScreenCapture.swift`; recording (`record N`, 1-15 s) becomes `Zeus/Desktop/DesktopRecorder.swift` (ScreenCaptureKit, `.mov` in `~/Movies/Zeus-<ms>.mov`; check `Recordly/RecordlyCaptureEngine.swift` for a reusable one-shot API first). `bar-bounds` DROP (no bar). |
| `app/audio.js` | 19 | REPLACE | `Voice/SpeechInput.swift` | AudioWorklet PCM framing. |
| `app/speech.js` | 101 | REPLACE | Zeus push-to-talk + `SFSpeechRecognizer`/dictation engines | Energy VAD and speculative early Whisper are OpenSky's answer to having no streaming STT; Zeus has streaming STT. Port nothing; record the latency comparison as an open question in `docs/OPENSKY-INTEGRATION.md`. |
| `app/local-services.js` | 227 | PORT (rules) | `ZeusCore/Desktop/LocalModelEndpoints.swift` | Loopback-only, port-only override, redirect = error, 3 s timeouts, Ollama model must have vision and not be a cloud model. Applied to Zeus's existing Ollama path and the new Studio/MiniCPM entries. |
| `app/providers.js` | 244 | PORT (rules) + REPLACE (storage) | `ZeusCore/Providers/GatewayKeyRules.swift` (prefix sniffing so a key cannot go in the wrong slot; custom key bound to its base URL), storage = `KeychainStore` | Env-var stripping: port as `ChildProcessEnvironment.stripped()` (remove every `*_API_KEY`) and apply wherever the desktop feature spawns a child (Codex bridge). Check whether Zeus's CLI launchers already strip. |
| `app/gateway-url.js` | 32 | PORT | `ZeusCore/Providers/GatewayURLRules.swift` | https except loopback, no credentials/query/fragment, redirects rejected. |
| `app/chat-stream.js` | 204 | REPLACE | `Brain/Providers/OpenAICompatProvider.swift` SSE parsing | Port only test cases Zeus lacks (10 cases in `chat-stream.test.js`). |
| `app/chat-completions.js` | 204 | REPLACE | `OpenAICompatProvider` + `DesktopLoop` | History and tool-result framing become the JSON-turn protocol of D1.4. |
| `app/openrouter.js` | 31 | PORT | `ProviderID.openRouter` entry + model catalogue fetch in `Brain/Providers/GatewayCatalog.swift` | New Keychain account `assistant.key.openrouter`. |
| `app/vercel.js` | 55 | PORT | `ProviderID.vercelGateway`, `ProviderID.customGateway` over `OpenAICompatProvider` with a configurable base URL | Accounts `assistant.key.vercel`, `assistant.key.custom` (value `baseURL\nkey`). |
| `app/realtime.js` | 347 | REPLACE + PORT (tool) | `Voice/OpenAILiveSession.swift`, `ZeusCore/Voice/OpenAILiveProtocol.swift` | Add `tools: [desktop]` to `session.update` and route `response.function_call_arguments.done` (already decoded at `OpenAILiveProtocol.swift:420` **[V]**) into `DesktopController`. System prompt text ported to `DesktopPrompt.swift`. |
| `app/gemini.js` / `gemini-wire.js` | 513 / 182 | REPLACE + PORT (tool, 1 fps screen stream, session resumption) | `Voice/GeminiLiveSession.swift` + new `ZeusCore/Voice/GeminiLiveToolProtocol.swift` | Only what `GeminiLiveSession` lacks. Key stays out of logs. |
| `app/codex.js` | 458 | PORT (optional, O7) | `Brain/Providers/CodexAppServerBridge.swift` + `ZeusCore/Brain/CodexAppServerProtocol.swift` | `codex app-server --stdio` JSON-RPC with `dynamicTools: [desktop]`, shell/apps/web off, `sandbox: read-only`, `approvalPolicy: never`. User-installed CLI, not bundled. ModelCap: effort capped as for `codexCLI`. |
| `app/local-vision.js` | 310 | REPLACE + PORT (Studio) | existing Ollama provider + `ProviderID.localStudio` (loopback OpenAI-compatible, port 8080) | Vision capability check from `local-services`. |
| `app/minicpm.js` | 168 | PORT (last, O6) | `Brain/Providers/MiniCPMProvider.swift` | Loopback 9060. Lowest priority; behind an off-by-default setting. |
| `app/setup.js` / `setup-guide.js` | 808 / 187 | REPLACE | `Settings/GSDesktopControlCard.swift` (new) + existing `GSAIConnectionsPage.swift` | Settings to carry over: pointer tolerance, share control names (off), custom instructions (<= 3000 chars), language. "Help me choose" guide: PORT the decision table as `ZeusCore/Desktop/DesktopProviderGuide.swift` only if Settings has room (U6). |
| `app/preload.js` | 37 | DROP | n/a | Electron IPC allow-list. The principle (UI never receives key values) already holds in Zeus. |
| `app/updates.js` | 297 | DROP | n/a | Electron updater for OpenSky releases. Zeus has `ZeusCore/Updates`. |
| `app/i18n.js` | 1117 | DROP | n/a | OpenSky UI strings; Zeus UI is English-only today. Phrase tables for commands are kept (`phrases.json`). |
| `app/paste.js` | 119 | DROP | n/a | GNOME clipboard-paste fallback. |
| `app/controls/windows.js` | 404 | DROP | n/a | Windows UIAutomation via PowerShell. |
| `app/controls/linux.js`, `app/linux.js` | 288 / 223 | DROP | n/a | AT-SPI / xdotool. |
| `app/gnome.js`, `app/gnome-portal.py` | 317 / 663 | DROP | n/a | GNOME Wayland portal. |
| **Total** | **13,333** | PORT/REPLACE: 9,773 lines of behaviour kept. DROP as whole files: 3,560 lines (Windows/Linux/GNOME incl. `paste.js` 2,014; `i18n.js` 1,117; `updates.js` 297; Node/Electron worker and preload files 132), plus the Windows-only halves of `native.js` and `input-guard.js` and `bar-bounds.js` | | |

### 2.2 Protocol seams (frozen here so O1, O2 and O3 can run in parallel)

All in `ZeusCore/Desktop/DesktopProtocols.swift`, `Sendable`, Foundation-only:

```swift
public enum DesktopAction: String, Codable, Sendable, CaseIterable {
    case open, move, click, doubleClick = "double_click", rightClick = "right_click", scroll, press, type,
         label, box, line, copyRegion = "copy_region", record, wait
}
public struct DesktopStep: Codable, Equatable, Sendable {
    public var action: DesktopAction
    public var x, y, w, h: Double?      // 0...1000, origin top-left of the observed display
    public var text: String?            // <= 5000
    public var dy: Int?                 // |dy| <= 3000
    public var seconds: Double?         // 1...15
}
public struct DesktopFrame: Sendable { public let id: UUID; public let displayID: UInt32
    public let pixelWidth, pixelHeight: Int; public let boundsInPoints: DesktopRect; public let jpeg: Data }
public struct DesktopControl: Equatable, Sendable { public let id: UUID; public let role: DesktopControlRole
    public let label: String?; public let frame: DesktopRect /* 0...1000 */ }
public protocol DesktopAccessing: Sendable {
    func snapshot(timeout: Duration) async -> DesktopControlSnapshot?
    func matches(_ control: DesktopControl, in snapshot: DesktopControlSnapshot, timeout: Duration) async -> Bool
    func press(_ control: DesktopControl, in snapshot: DesktopControlSnapshot, timeout: Duration) async -> DesktopPressOutcome // pressed / failed / uncertain
}
public protocol DesktopInputDriving: Sendable {
    func cursor() async -> DesktopPoint
    func move(to: DesktopPoint) async throws
    func click(at: DesktopPoint, button: DesktopButton, count: Int) async throws
    func scroll(dy: Int) async throws
    func press(chord: DesktopChord) async throws
    func type(_ text: String) async throws          // throws .secureInput when secure input is on
    func open(_ target: DesktopOpenTarget) async throws
    func isUserTyping() async -> Bool
}
public protocol DesktopScreenReading: Sendable { func frame() async throws -> DesktopFrame
    func patch(of frame: DesktopFrame, around step: DesktopStep) async -> DesktopPatch? } // RGBA 240x108
public protocol DesktopApproving: Sendable { func approve(_ request: DesktopReviewRequest) async -> DesktopApproval } // allowed(byKeyboard:) / cancelled / timedOut
public protocol DesktopMarking: Sendable { func show(_ mark: DesktopMark) async; func clear() async }
public protocol DesktopTakeoverSensing: Sendable { func userTookControl(since baseline: DesktopPoint, mode: DesktopPointerMode) async -> Bool; func resetBaseline() async }
public protocol DesktopBrain: Sendable { func next(_ turn: DesktopLoopTurn) async throws -> String } // raw model text
public protocol DesktopClock: Sendable { func sleep(_ d: Duration) async throws; var now: ContinuousClock.Instant { get } }
```

### 2.3 OpenSky tests as the Swift specification

Swift Testing suites under `ZN/Tests/ZeusCoreTests/` (pure, fakes for every protocol) unless marked App. Test names are translated one-to-one so a reviewer can diff the lists.

| OpenSky test file | Lines / cases | Swift suite | Package |
|---|---|---|---|
| `test/control-guard.test.js` | 347 / 15 | `DesktopGuardTests` (all 15, names below) | O2 |
| `test/numbers.test.js` | 230 / 10 | `DesktopNumbersTests` (all 10) | O2 |
| `test/input-guard.test.js` | 196 / 11 | `DesktopTakeoverPolicyTests`: the 5 non-Windows cases (bounded pointer modes with malformed prefs; drift relative to target incl. diagonal; standard tolerates 7 px, sensitive keeps old thresholds; controller tolerates slow drift but stops at outer limit; controller catches jumps and sustained movement). 6 Windows cases DROP with a line each in `docs/OPENSKY-INTEGRATION.md`. | O2 |
| `test/mac-controls.test.js` | 273 / 7 | `DesktopAXAdapterTests` (App suite; adapter takes an injected `DesktopAXAPI` protocol so synthetic AX objects are used, never the real desktop): stable opaque ids and absolute logical coordinates; omits sensitive labels, fields, hidden and off-window controls; rejects stale data, other windows, overlays, unsupported actions; distinguishes replacement controls and invalidates failed observations; caption only as direct child; stops after cancellation or lost focus, never retries a timeout; limits traversal and never presses non-buttons. | O3 |
| `test/core.test.js` | 303 / 13 | `DesktopToolSchemaTests` (validation cases); socket cases go to `OpenAILiveDesktopToolTests` | O1 / O5 |
| `test/shortcuts.test.js` | 293 / 11 | `DesktopShortcutsTests` | O1 |
| `test/typed-command.test.js` | 73 / 1 | `DesktopCommandGrammarTests` | O1 |
| `test/languages.test.js` | 256 / 7 | `DesktopLanguagesTests` (phrase lookup per language) | O1 |
| `test/conversation.test.js` | 185 / 5 | `DesktopConversationRoutingTests` | O1 |
| `test/realtime.test.js` | 277 / 11 | `OpenAILiveDesktopToolTests` (tool declaration, call decode, tool output, interruption) | O5 |
| `test/gemini.test.js` | 735 / 23 | `GeminiLiveDesktopToolTests` (only cases for behaviour Zeus adds: tool call, 1 fps frames, resumption, transcript-only output) | O5 |
| `test/subscription.test.js`, `codex-protocol.test.js`, `codex-environment.test.js` | 414 / 182 / 52 | `CodexAppServerProtocolTests`, `ChildProcessEnvironmentTests` | O7 |
| `test/provider-environment.test.js` | 90 / 4 | `ChildProcessEnvironmentTests`, `GatewayKeyRulesTests` | O6 |
| `test/chat-stream.test.js`, `chat-completions.test.js` | 301 / 111 | add missing cases to the existing OpenAI-compatible provider tests (`OpenAICompatSSETests` if none exists **[U]**) | O6 |
| `test/custom-gateway.test.js`, `vercel.test.js` | 205 / 277 | `GatewayURLRulesTests`, `GatewayProvidersTests` | O6 |
| `test/local.test.js`, `local-services.test.js`, `local-vision.test.js`, `ollama.test.js`, `minicpm.test.js` | 290 / 77 / 211 / 187 / 88 | `LocalModelEndpointsTests`, `MiniCPMProviderTests` | O6 |
| `test/early-transcription.test.js` | 158 / 7 | DROP (Zeus STT replaces `speech.js`) | n/a |
| `test/onboarding.test.js` | 324 / 12 | partly `DesktopProviderGuideTests` if the guide is ported (U6); rest DROP (Electron setup UI) | O6 |
| `test/window-lifecycle.test.js`, `bar-bounds.test.js`, `updates.test.js`, `i18n.test.js`, `paste.test.js` | 92 / 97 / 262 / 114 / 222 | DROP (Electron shell, updater, UI strings, GNOME) | n/a |
| `test/windows-controls.test.js`, `windows-extended-keys.test.js`, `linux-controls.test.js`, `linux.test.js`, `gnome.test.js` | 298 / 79 / 243 / 103 / 460 | DROP (other OS) | n/a |
| `test/benchmarks.test.js`, `costs.test.js`, `demo.test.js`, `desktop-demo.test.js` | 72 / 15 / 54 / 50 | DROP (OpenSky's docs tooling) | n/a |

**Safety-gate behaviours that must each have a named fail-first test** (from `control-guard.test.js` **[V]**):
1. *Approval:* "centered navigation buttons require approval before native activation"; "an approval applies once to the original target and cannot come from model text"; "open aliases resolve to listed programs and still run without review".
2. *Pixel recheck:* "a fresh patch is checked at the raw click even if the app lacks controls"; "a late screen update is sampled once without sending more input".
3. *AX identity recheck:* "only named, in-bounds controls are eligible and native identities stay private"; "exact local pointing rechecks identity and never presses a button"; "if an approved target changes, or a native press fails, never retry with the pointer".
4. *No-progress guard:* "no progress stops a dependent batch and blocks even a slightly shifted repeat of a native press".
5. *Cancellation and timeouts:* "cancellation discards pending approval and verification"; "timeouts cancel a slow native request and discard its late result".
6. *Privacy:* "sharing is explicit, and changing a custom destination revokes it"; "local detection starts with no wait for the helper, labels are optional".
7. *User-takeover guard:* the five `DesktopTakeoverPolicyTests` above, plus an App test that an event carrying the own-event marker never counts as takeover and never counts as approval.
8. *Zeus additions:* `type` refused under secure input; review panel window is excluded from `DesktopFrame` capture; `MacControlLease` blocks a second controller.

### 2.4 Capability ledger (acceptance list for "whole OpenSky")

Each line must be demonstrably present after phase 4, or explicitly dropped above.
1. One `desktop` tool, 14 actions, <= 8 steps per batch, normalised coordinates.
2. 45+ local commands that never call a model (open app/folder, type, label, press, click, double/right click, scroll with "a little more", screenshot, record N, tab/zoom/select/copy shortcuts), in ~74 languages via phrase tables.
3. Per-step review gate with cropped screenshot, exact text, Allow once, 24 s timeout.
4. Approval bound to a pixel patch and an AX identity; AXPress preferred over a synthetic click; never a second click when uncertain.
5. No-visible-change detection, batch abort, repeat block.
6. Takeover detection with three pointer tolerances; Esc stops.
7. AX control map with privacy filters; optional, off-by-default control-name hints to the model.
8. Numbered navigation: "show numbers", "click 7", "hide numbers".
9. Local "point to X" (AX map first, OCR second), label only.
10. Overlay marks: label, box, line, badges.
11. Screenshot to clipboard, region copy, screen recording 1-15 s.
12. Providers: ChatGPT via Codex, OpenAI Realtime, Gemini Live (Google and OpenRouter), OpenRouter, Vercel AI Gateway, custom OpenAI-compatible gateway, Ollama, Studio, MiniCPM.
13. Key rules: wrong-slot refusal, custom key bound to URL, env stripping for children, UI never sees key values.
14. Custom instructions (<= 3000 chars), language choice, pointer tolerance setting.
15. Conversation follow-up routing.
Added by Zeus: voice replies, multi-display, notch surfaces.

---------------------------------------------------------------------------------------------------
## 3. Deskbuddy feature map

### 3.1 Items to bring

| # | Deskbuddy capability | Zeus destination | Acceptance criteria | Package |
|---|---|---|---|---|
| A | **Live Lessons L1/L2**: hologram, beat-synced narration, any topic authored live | `ZeusCore/Visualize/*` + `Zeus/Visualize/*` (3.2) | Saying or typing "show me how a jet engine works" opens a transparent floating object within 1 s, parts appear with the sentence that introduces them, labels appear when named, the user can rotate, pan, zoom, move and close it; works with Reduce Motion; a keyless sample plays with no provider. | L1-L5 |
| B | Lesson preview and metrics harness (`tools/lesson-preview`) | `Zeus --visualize-preview`, `ZeusCore/Visualize/VisualizeSceneMetrics.swift`, fixtures | Each fixture produces PNGs on light and dark backdrops, a motion pair 0.35 s apart, and a metrics JSON; budgets enforced in tests. | L1, L2 |
| C | Screen takeover UI: task consent card, edge glow, "Zeus is using your Mac, Esc to stop" pill | `Zeus/Desktop/DesktopSessionOverlay.swift`, consent in the notch plan card | Glow and pill visible on the driven display only while a loop runs; fade out within 600 ms of stop; static under Reduce Motion. | O4 |
| D | Realtime function tools (`point_at_screen`, `copy_to_clipboard`, `remember_about_user`, plus `desktop`) | `ZeusCore/Voice/OpenAILiveProtocol.swift`, `Voice/OpenAILiveSession.swift`, `GeminiLiveSession.swift` | A live session can point, copy, remember and propose desktop steps; every desktop step still passes `DesktopGuard`. | O5 |
| E | Persistent `[REMEMBER:]` memory | `ZeusCore/Memory/UserMemoryDocument.swift`, `UserMemoryTag.swift`; `Zeus/Memory/UserMemoryStore.swift` (`~/Library/Application Support/Zeus/memory.md`); Settings row list with delete | A fact said in one launch is in the system prompt after relaunch; tag is stripped from spoken and shown text; switch off stops both reading and writing; capped size. First read `ZeusCore/AboutYou.swift` and `Wiki/` and extend them if they already persist confirmed facts **[U]**. | D1 |
| F | Muted-output fallback | `ZeusCore/Voice/MutedOutputPolicy.swift`; hook in `Speaker`/`VoiceTurnController` | Default output muted: reply text shown in the notch and copied, with an Unmute action; no silent failure. Reuse the mute read in `ZeusCore/MenuBar/MenuBarSound.swift`. | D1 |
| G | Typed one-line ask on the notch (double-tap Control) | `ZeusCore/Notch/ModifierDoubleTapDetector.swift` (pure port), composer in `Notch/NotchView.swift` | Double-tap Control opens a one-line field, Return runs the same companion turn as voice, Esc closes and returns focus; Ctrl+Option talk chord never triggers it. | D1 |
| H | Picture card and lesson step photos | `ZeusCore/Images/ImageSearchModels.swift`, `Zeus/Images/ImageSearchClient.swift`, `Zeus/Visualize/VisualizeStepPhotoView.swift` | Needs a search source without a proxy (U4). A lesson `photo` op shows one captionless photo bottom-right for its beat; attribution kept in metadata. | D2 |
| I | Lesson entry points | `ZeusTag` case `visualize.lesson`, `App/DeepLinks.swift` (`zeus://lesson?topic=`, `zeus://lesson/sample/<slug>`) | The brain can open a lesson from a normal reply after its audio ends; deep links open live and sample lessons. | L2 |
| J | Push-to-talk pauses an open lesson; lesson stays open | `VisualizeLessonPlan` input `userPaused` wired from `VoiceTurnController` | Pressing the talk key pauses narration and motion; releasing with no ask resumes. | L2 |
| K | Multi-Chromium native-host registration (Arc, Brave, Edge, Vivaldi) | `Chrome/ChromeInstaller.swift` | Manifest written for each installed Chromium browser; removal symmetric. Small; verify the gap first **[U]**. | D1 |

### 3.2 Live Lessons design

**Grammar (NDJSON, one object per line; `op` or `type` key as today).** Existing: `header`, `part`, `element`, `rig`, `step`. In lesson mode `step` is the beat (the alias `beat` already parses **[V]**).

New header fields: `"mode": "lesson"`, `"presentation": "hologram" | "studio"`.

Beat-held reveal: a `part`, `flow`, `label`, `cutaway`, `motion` line that arrives **after** a `step` line belongs to that step (positional, like Deskbuddy's "statements after a `say()`"); an explicit `"beat": "<stepId>"` overrides. Lines before the first step belong to step 0. The parser records `revealStep` per id; the presenter keeps a part hidden until the lesson plan seeks to its step, 120 ms before the voice.

New ops (new cases on `VisualizeStreamEvent`, bounds in brackets):

| Op | Fields | Meaning |
|---|---|---|
| `cutaway` | `target`, `mode: plane \| wedge`, `axis: x\|y\|z`, `offset` (-1...1 of bounds), `angleDeg` (30...270, default 100), `cap: tone` | Opens a part. [<= 12 per scene] |
| `flow` | `id`, `path: [vec3 or "part.anchor"]` (2...24 points), `medium: air\|liquid\|gas\|heat\|electric`, `rate`, `width` | Moving stream along a path; renders with the existing `flowRibbon` builder plus medium presets. [<= 12] |
| `motion` (alias `animate`) | `target`, `kind: spin\|oscillate\|pulse\|path`, `axis`, `rate`, `amplitude`, `path` | One-call motion; compiled into rig bindings, so `VisualizeExpr` stays the only evaluator. [<= 32] |
| `label` | `target` (`part` or `part.anchor`), `text` (<= 40 chars), `at` (optional word in the narration) | Voice-synced pill with leader line. [<= 2 visible per beat, <= 24 total] |
| `highlight` | `targets: [id]`, `beat` | Accent tone for the beat (maps to existing `step.accent`). |
| `view` | `camera` pose or `frame: [id]` | Camera for the beat (maps to existing `step.camera`); default is progressive auto-framing. |
| `ghost` / `remove` | `target` | Make a part glass / take it away from this beat on. |
| `photo` | `query` (<= 80 chars) | Step photo (package D2; ignored until then). |

New optional `part` fields: `attach: "partId.anchor"` (position relative to a named anchor), `inside: "housingId"` (placed and shrunk to fit, never through a wall), `repeat: {count (<= 48), axis, spacing}` or `{count, radial: true, radius}`, `role` (palette role `shell body metal dark hot cold fluid accent organic glass`, mapped onto the existing Color Lock tones), `solid: true` (opt out of auto-cut), `params: {String: Double}` (per-kind clamped parameters).

Bounds for lesson mode: parts 96 (studio stays 64), steps 10, triangle budget 600k estimated by `VisualizeSceneMetrics`, sculpt 36k triangles **[tune]**.

**New part kinds** (added to `VisualizePartKind`; each gets clamped params, named anchors, a default motion and a builder). Existing kinds reused for Deskbuddy's `gear bladeRing shaft spring pipe pistonCylinder(pistonPlunger) wheel(forgedWheel) sphere cone torus box(boxPlate) cyl(shaft)`.
- Generic geometry: `extrude` (2D profile + depth), `lathe` (profile revolved, with sweep angle), `tube` (path + radius), `sweep` (profile along path), `surface` (height grid, bounded 32x32), `sculpt` (smooth union of spheres/ellipsoids/capsules/rounded boxes, surface-nets mesher).
- Mechanical: `turbineDisc`, `bearing`, `crank`, `valve`, `compressor`, `motor`, `pump`, `chainDrive`, `beltDrive`, `engine` (in-line, section view).
- Electrical: `battery`, `capacitor`, `wire`, `chip`, `led`, `magnet`, `coil`.
- Containers and flow: `tank`, `chamber` (opaque hollow shell), `nozzle`, `duct`, `cabinet`.
- Natural: `cell`, `planet`, `wave` (travelling, fixing Deskbuddy's known weak spot), `heart`.
Total 32 new kinds; kit becomes 64. `VisualizeLessonKit.describe()` generates the prompt catalogue from the same table the builders read, and a test asserts prompt == table == `allCases` (ports Deskbuddy's `lessons-scene` drift check).

**Cutaways in SceneKit (no CSG).** Three tiers, chosen per part by pure code in `VisualizeEnclosure`:
1. *Constructive section (preferred).* Every revolved or shell kind (`lathe`, `tube`, `tank`, `chamber`, `duct`, `nozzle`, `cabinet`, `compressor`, `motor`, `pump`, `cell`, `heart`, existing `cutawayCylinder`, `glassVessel`, `loftedShell`) is built with a sweep angle of `360 - angleDeg` and real cap faces in the `cut` tone. Generalises `buildCutawayCylinder` (`VisualizeCADGeometry.swift:703`). `engine` and `sculpt` carve the section out of the field before meshing, as Deskbuddy does.
2. *Clip section for any other solid.* An `SCNShaderModifier` at the fragment entry point discards fragments on the cut side of one plane (`plane`) or two planes (`wedge`), in the part's local space, with the planes passed as material uniforms; the material is double-sided and a second pass (cloned node, `cullMode = .front`, constant lighting in the `cut` tone) paints the visible interior so the opening reads as a capped section. **[U]** to prove in L3's first day: `discard_fragment()` with PBR lighting and 4x MSAA on SCNView's Metal renderer, and that runtime shader-modifier compilation needs no entitlement (it is Metal shader compilation, not JIT; believed fine).
3. *Ghost glass fallback.* If tier 2 fails its probe or under the `--snapshots` software path, the part becomes glass (opacity 0.25, double-sided), the same fallback Deskbuddy uses when CSG fails.
Rejected: a Swift mesh-boolean library (1-2 weeks, numerically fragile, not needed for teaching scenes).

**Internals visible by default (enforced in code, not in the prompt).** `VisualizeEnclosure.autoCuts(scene:)` (pure): an opaque, non-`solid` part whose bounds fully contain another part's bounds gets a wedge cutaway facing the camera; self-housing kinds are cut at creation; transparent housings with parts inside are counted as `glassEnclosures` with budget 0; parts crossing a housing wall are counted as `escapingParts`.

**Motion defaults** (`VisualizeMotionDefaults`, pure table): spin for `gear bladeRing turbineDisc forgedWheel motor(rotor) pump(impeller) compressor planet`; oscillate for `spring pistonPlunger crank valve`; pulse for `heart led`; travel for `wave chainDrive beltDrive` and every `flow`; none otherwise. A new part grows in over 300 ms (scale 0.85 to 1, opacity 0 to 1, ease-out); the camera reframes progressively to the bounding sphere of revealed parts (0.6 s ease, suspended while the user orbits, existing manual-takeover flag). Reduce Motion: no grow-in, no continuous motion, discrete beat changes (extends the existing reduced-motion step loop).

**Beat and voice sync.** `ZeusCore/Visualize/VisualizeLessonPlan.swift` is a pure, token-guarded state machine ported from `DB/leanring-buddy/Lessons/LessonNarrationPlan.swift` (401 lines):
- inputs `start, stageReady, stageFailed, beatsAppended(count), beatStreamEnded, beatSpeechFinished(token), userPaused, userResumed, userSelectedBeat(k), lessonClosed`
- commands `speakIntro(text), seekBeat(k), speak(k, token), prefetch(k), stopSpeech, pauseStage, finished`
- rules: stage is on screen at once; intro line ("Let's look at how <topic> works.") starts immediately; `seekBeat(k)` is issued 120 ms (`sceneLeadSeconds`) before `speak(k)`; `prefetch(k+1)` rides with `speak(k)`; a late beat plays on arrival; the lesson finishes after the stream ended and the last beat was spoken; after one narrated pass, motion loops silently.
`Zeus/Visualize/VisualizeLessonNarrator.swift` (`@MainActor`) executes commands through the injected `LineSpeaking`: `speak(_:onStart:)` gives the audio start; label reveals are scheduled on the speech clock with `scheduleCue` when `drivesSpeechClock` is true, else by `VisualizeLessonTiming.labelRevealOffsets(narration:labels:speechDuration:)` (pure port: first mention by whole label, else part id words, else last word, plural-insensitive; position / total words x duration, fallback 2.6 words/s). `prefetch` maps to whatever prefetch `Speaker` offers; if none exists it is a no-op and the gap is measured in the preview report **[U]**. Muted output uses package D1's fallback (text in the notch, beat waits `max(2.5 s, words / 2.6)`).
The presenter's existing timer-based step advance (`VisualizePresenter.swift:480-486`) stays for studio mode; lesson mode is driven only by the plan.

**Hologram panel.** `Zeus/Visualize/VisualizeHologramPanel.swift`: `NSPanel`, style `[.borderless, .nonactivatingPanel]`, `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`, level one above `.floating` (below the notch layer `GlanceTopBar.windowLayer`), `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`, screen-share policy through `ZeusWindowSharing` like the stage. Frame from pure `VisualizeHologramLayout.frame(screen:notch:)`: about 55% of the pointer screen's width, centred under the notch, not resizable; a moved position is kept for the rest of that lesson. `VisualizeSCNHostView` changes: clear background in hologram mode (IBL kept), `baseMount` floor shadow and contact ring detached, `acceptsFirstMouse(for:) = true` so the first drag orbits an inactive panel, right-drag pan added, scroll zoom kept. Legibility on any desktop: stronger rim light plus an outline pass on silhouettes (start with the existing edge lines at 18-26 degrees; add a soft dark halo only if the light-desktop snapshot fails the contrast check). Gesture routing from pure `VisualizePointerGesture.action(button:modifiers:overHandle:)` (`orbit / pan / zoom / moveWindow`); `moveWindow` calls `performDrag(with:)`. `VisualizeHologramChromeView.swift`: close and move handle at top-right, shown only while the pointer is over the panel (pointer polled, because hover needs an active app), plus a "Studio" button. Esc closes when the panel is key or the pointer is over it, else pauses the voice.

**Preview and metrics harness (ported to Zeus QA).**
- `ZeusCore/Visualize/VisualizeSceneMetrics.swift` (pure): parts, estimated triangles, `floatingParts` (not touching any other part or anchor), `escapingParts`, `glassEnclosures`, `motionParts`, `framingFit` (scene bounds vs camera frustum), `skippedLines`, per-beat part counts.
- Fixtures: `Tests/ZeusCoreTests/Fixtures/visualize-lessons/{bicycle,engine,fridge,heart,jetengine,kidney,lungs,toaster}.ndjson`, hand-translated from `DB/tools/lesson-preview/fixtures/*.js` (same subjects, ops instead of programs).
- `Zeus/Visualize/VisualizePreviewHarness.swift`: `Zeus --visualize-preview <fixtures-dir> <out-dir>` early-exit mode beside `SnapshotRenderer.runIfRequested()` in `App/main.swift:97` **[V]**. For each fixture it feeds the real `VisualizeStreamParser` in chunks, renders offscreen (`SCNRenderer`), and writes `<slug>-light.png`, `<slug>-dark.png` (object composited on a light and a dark desktop backdrop), `<slug>-motion-a.png` / `-b.png` 0.35 s apart, and `<slug>.json` (metrics + frame-time series over 3 s + `slowFrameBreakdown`). This gives the temporal and Reduce Motion evidence `AGENTS.md` asks for, labelled "offscreen render", not device proof.
- `tools/visualize-preview.sh`: wrapper that runs the built app binary in that mode and prints the budget table. Evidence only; it installs nothing.
- Tests: `VisualizeLessonFixtureTests` asserts budgets for all eight fixtures (0 floating, 0 escaping, 0 glass enclosures, >= 1 motion part where the subject moves, triangles <= 600k, 0 skipped lines) on Linux through the pure metrics.

---------------------------------------------------------------------------------------------------
## 4. Phases and work packages

Two independent lanes that never share source files: **Lane L** (Visualize: `Sources/ZeusCore/Visualize`, `Sources/Zeus/Visualize`) and **Lane O** (Desktop: `Sources/ZeusCore/Desktop`, `Sources/Zeus/Desktop`). **Lane D** (Deskbuddy extras) starts after the first slices.

**Shared hot files** (only one open PR may touch each at a time; the reviewer sets merge order; executors merge `main` into their branch, never rebase-and-force-push): `qa/feature-map.json`, `qa/portable-core/prepare.py`, `qa/regressions.json`, `NOTICES.md`, `Resources/NOTICES.txt`, `scripts/gen-settings-catalog.py` + generated `Sources/Zeus/App/SettingsCatalog.swift`, `Sources/ZeusCore/ZeusTag.swift`, `Sources/ZeusCore/StartupPolicy.swift`, `Sources/Zeus/App/AppDelegate.swift`, `Sources/Zeus/App/VoiceTurnController.swift`, `Sources/Zeus/App/main.swift`, `Sources/Zeus/Chat/ChatModel.swift`. Each package puts its edits to these in one final commit named "gate bindings and wiring" so conflicts are small and reviewable.

**Every package, without exception:** fail-first tests committed before the implementation (the PR shows the red run, then the green run); `./tools/check.sh development --output <new dir>` green; focused `swift test --filter <Suite>` output attached; no new launch-time process; no permission prompt in any test; Reduce Motion path for anything that moves; before touching `qa/feature-map.json` the executor reads `qa/closed-loop/contracts.py` and `qa/feature-map.schema.json` and uses only existing check kinds (`portable`, `native-fixture`, `trusted-native-fixture`, `unimplemented`).

### Phase 0. Baseline (1 package, serial, half a day)

**R0. Integration documents and notices skeleton.**
- Goal: give every later package the feature plan `AGENTS.md` requires, and fix the documentation lag.
- Files: new `docs/OPENSKY-INTEGRATION.md` (source pin `cb0ef2c`, the table of section 2, drops with reasons, capability ledger), new `docs/LIVE-LESSONS-PLAN.md` (section 3.2), `NOTICES.md` + `Resources/NOTICES.txt` (add "OpenSky: desktop control (MIT)" with the copyright line, "Adapted" and "Not taken" paragraphs; add "Deskbuddy: live lessons (MIT)" using the exact copyright lines from `DB/LICENSE` and `DB/NOTICE.md`; correct "26" to "32" in the Visualize section), `qa/feature-map.json` (correct "26" to "32" in the two Visualize texts only).
- Tests: existing `AtticusCleanRoomTests` and notices checks stay green; `./tools/check.sh development`.
- Acceptance: documents reviewed by Fable; no source change.
- Depends on: user decisions U1, U7.

### Phase 1. Lesson vertical slice: a hologram lesson with beat-synced voice, existing 32 kinds

**L1. Lesson core (pure).** Parallel with O1 and O2.
- Goal: lesson grammar, beat-held reveal, the lesson plan state machine, timing, metrics, fixtures, sample stream.
- Files (new unless noted): `Sources/ZeusCore/Visualize/VisualizeLessonPlan.swift`, `VisualizeLessonTiming.swift`, `VisualizeSceneMetrics.swift`, `VisualizeHologramLayout.swift`, `VisualizePointerGesture.swift`, `VisualizeLessonSamples.swift` (two NDJSON samples as string literals + `VisualizeFixtureStream` that replays a sample in timed chunks through the real parser), edit `VisualizeSceneIR.swift` (header `mode`/`presentation`; `revealStep` recording; `VisualizeScene.revealStepByPart`), edit `VisualizePrompt.swift` (lesson system prompt: step line first, then that step's parts; two worked examples), edit `VisualizeRouter.swift` (`isLessonAsk`, presentation choice). Tests: `Tests/ZeusCoreTests/VisualizeLessonPlanTests.swift`, `VisualizeLessonStreamTests.swift`, `VisualizeLessonTimingTests.swift`, `VisualizeSceneMetricsTests.swift`, fixtures under `Tests/ZeusCoreTests/Fixtures/visualize-lessons/` (bicycle and jetengine in this package, using existing kinds).
- Interfaces: `VisualizeLessonPlan` (`mutating func handle(_ input: Input) -> [Command]`), `VisualizeLessonTiming.labelRevealOffsets(...)`, `VisualizeSceneMetrics.measure(_ scene:) -> Report`, `VisualizeHologramLayout.frame(screenFrame:notchRect:) -> CGRect`-free struct of doubles, `VisualizePointerGesture.action(...)`.
- Fail-first tests: plan emits `seekBeat(k)` before `speak(k)` and `prefetch(k+1)` with it; stale token ignored; held beats released on `stageReady`; late beat plays on arrival; finishes only after `beatStreamEnded` and last speech; pause/resume; parts after step N get `revealStep == N`, explicit `beat` overrides; studio streams unchanged (existing 12 tests still pass untouched); label offsets for whole-label, id-word, last-word and never-mentioned cases; metrics on the two fixtures.
- Acceptance: all new suites green on Linux portable run and macOS; existing `VisualizeStudioTests` unchanged and green.
- Gate obligations: add the new core files and tests to the `visualize` group in `qa/portable-core/prepare.py`; new obligation `F09.visualize-lesson-core` bound to `portable-visualize` with named cases.
- Depends on: R0.

**L2. Hologram stage, narrator, entry points, preview harness (app).** After L1's interface commit (L1 pushes type signatures on day one; L2 then proceeds in parallel).
- Goal: the visible slice, end to end.
- Files: new `Sources/Zeus/Visualize/VisualizeHologramPanel.swift`, `VisualizeHologramChromeView.swift`, `VisualizeLessonNarrator.swift`, `VisualizePreviewHarness.swift`; edit `VisualizePresenter.swift` (lesson mode: reveal gating by `revealStepByPart`, plan-driven beats, presentation switch, `presentLesson(topic:)`, `presentSample(slug:)`), `VisualizeEngineAView.swift` (clear background, right-drag pan, `acceptsFirstMouse`, grow-in, progressive framing, floor detach), `VisualizeStagePanel.swift` (hand-off to and from hologram), `VisualizeStageView.swift` (only the "Hologram" button); wiring commit: `App/main.swift` (`--visualize-preview`), `App/DeepLinks.swift`, `ZeusCore/ZeusTag.swift` (`visualize.lesson`), `App/VoiceTurnController.swift` (lesson route in `runVisualizeStudioTurn`, talk key pauses a lesson), `Chat/ChatModel.swift`, `scripts/gen-settings-catalog.py` (+ regenerate): `visualize.presentation` (choice Hologram/Studio, default per U2), `visualize.lessonLabels` (toggle, on); new `tools/visualize-preview.sh`. Tests: `Tests/ZeusAppTests/VisualizeHologramAppTests.swift`.
- Fail-first tests (own-process windows, fake `LineSpeaking`, fake brain): panel is borderless, non-opaque, clear, shadowless, non-activating; host view background alpha is 0 in hologram mode and the theme colour in studio mode; a part with `revealStep 2` has no node until `seekBeat(2)`; narrator calls `seek` then `speak` in order with the fake clock showing >= 120 ms lead; labels reveal at computed offsets; right-drag changes the camera target, left-drag the orbit, Option-drag requests a window move; Esc closes only when key or hovered; sample lesson plays to `finished` with no provider; Reduce Motion: no grow-in animation and no display link; preview harness writes the five artefacts for one fixture into a temp dir.
- Acceptance: tests green; preview artefacts for bicycle and jetengine attached to the PR; a 20 s screen recording of the sample lesson made by the user on the Mac (see section 5).
- Gate obligations: new check `native-VisualizeHologramAppTests` (kind `native-fixture`, tier `native-integration`) and obligation `F09.visualize-hologram-native`; settings catalog regenerated; no new `StartupService` (nothing starts at launch).
- Depends on: L1.

### Phase 2. OpenSky vertical slice: a typed or spoken command, gated, on the real desktop

**O1. Desktop command core (pure).** Parallel with L1, O2.
- Goal: grammar, tool schema and validation, shortcuts, phrases, numbers parsing, conversation routing.
- Files: `Sources/ZeusCore/Desktop/DesktopProtocols.swift` (section 2.2, committed first), `DesktopStep.swift`, `DesktopToolSchema.swift`, `DesktopAppCatalog.swift`, `DesktopCommandGrammar.swift`, `DesktopShortcuts.swift`, `DesktopLanguages.swift`, `DesktopPhrases.generated.swift`, `DesktopConversationRouting.swift`, `DesktopPrompt.swift` (OpenSky system prompt adapted: "You are Zeus..."; untrusted-screen rule kept verbatim in meaning); new `scripts/gen-desktop-phrases.py`. Tests: `DesktopToolSchemaTests`, `DesktopCommandGrammarTests`, `DesktopShortcutsTests`, `DesktopLanguagesTests`, `DesktopConversationRoutingTests`.
- Fail-first tests: the translated cases of `core.test.js` (validation), `shortcuts.test.js`, `typed-command.test.js`, `languages.test.js`, `conversation.test.js`; plus numeric safety (NaN, overflow, fractional) through `MacActionNumbers`-style conversion.
- Acceptance: suites green on Linux; a table in the PR mapping each OpenSky test name to its Swift test.
- Gate obligations: new portable group `desktop` in `prepare.py`, check `portable-desktop`, obligation `F09.desktop-command-core`.
- Depends on: R0.

**O2. Desktop safety core (pure).** Parallel with O1 once `DesktopProtocols.swift` is pushed.
- Goal: guard, control map, numbers session, takeover policy, patch policy, executor ordering.
- Files: `Sources/ZeusCore/Desktop/DesktopGuard.swift`, `DesktopReviewPolicy.swift`, `DesktopControlMap.swift`, `DesktopNumbers.swift`, `DesktopTakeoverPolicy.swift`, `DesktopPatchPolicy.swift`, `DesktopReviewRequest.swift`, `DesktopExecutor.swift`, `DesktopPointMatch.swift`, `ZeusCore/Mac/MacControlLease.swift`. Tests: `DesktopGuardTests` (15), `DesktopNumbersTests` (10), `DesktopTakeoverPolicyTests` (5), `DesktopPatchPolicyTests`, `DesktopExecutorTests`.
- Fail-first tests: the named behaviours in 2.3 items 1-7; patch policy at the exact thresholds (difference of 84 passes, 85 counts; 320-pixel cap; 0.3%; size mismatch fails; identical frames pass only if non-empty); executor order: takeover check before each step, park own surfaces before pointer actions, approval, 85 ms settle, takeover re-check, patch re-check, AX press preferred for centred buttons, verify after each mutating step, abort the batch on `unverified`.
- Acceptance: suites green on Linux; reviewer diff of test-name lists shows no missing safety case.
- Gate obligations: files added to the `desktop` portable group; obligation `F09.desktop-safety-core` on `portable-desktop`.
- Depends on: `DesktopProtocols.swift` from O1.

**O3. macOS adapters, review panel, local commands end to end (app).** After O1 and O2.
- Goal: built-in commands and numbered navigation working on the real desktop with the real gate, no model.
- Files: `Sources/Zeus/Desktop/DesktopAXAdapter.swift` (+ `DesktopAXAPI` protocol with a live and a synthetic implementation), `DesktopCGEventDriver.swift`, `DesktopCaptureAdapter.swift`, `DesktopBitmapPatch.swift`, `DesktopReviewPanel.swift`, `DesktopReviewPanelView.swift`, `DesktopOverlayMarks.swift`, `DesktopTakeoverMonitor.swift` (adapter over the existing Drive monitor + pointer drift), `DesktopRecorder.swift`, `DesktopController.swift`; `Sources/Zeus/Settings/GSDesktopControlCard.swift`; one-line access change in `Mac/DriveController.swift` (`post`); wiring commit: `VoiceTurnController.swift` and `ChatModel.swift` (local command match before the brain, behind `desktop.enabled`), `AppDelegate.swift`, `StartupPolicy.swift` (case `desktopControl`, denied in QA startup), `scripts/gen-settings-catalog.py`: `desktop.enabled` (toggle, **off**), `desktop.pointerTolerance` (Sensitive/Standard/Controller, default Sensitive), `desktop.shareControlNames` (off), `desktop.customInstructions` (text). Tests: `Tests/ZeusAppTests/DesktopAXAdapterTests.swift` (7, synthetic AX), `DesktopControlAppTests.swift`.
- Fail-first tests: the seven `mac-controls` cases; review panel has `sharingType == .none`, is non-activating, times out to cancel at 24 s on a fake clock, cannot be accepted before first paint, refuses an event tagged as Zeus's own; capture adapter excludes Zeus windows and caps at 1440 px; normalised (0-1000) to global point mapping on a synthetic two-display layout with a negative origin; `type` throws under secure input (injected flag); `MacControlLease` refuses while Drive is running; "show numbers" then "click 3" on an own-process fixture window (`OwnedWindowEventDriver` precedent in `Tests/ZeusAppTests`) presses the right button once after approval through the fake approver, and never after a decline.
- Acceptance: tests green; trusted journey script written (`scripts/trusted-desktop-journey.sh`, modelled on `scripts/trusted-ax-journey.sh`) but run only by the user; user-run proof in section 5.
- Gate obligations: check `native-DesktopControlAppTests` + obligation `F09.desktop-control-native`; check `device-DesktopTrustedJourney` (kind `trusted-native-fixture`, stays open until a user-run receipt exists) + obligation `F09.desktop-trusted-journey`; settings catalog; `StartupService`; `Resources/NOTICES.txt` unchanged (done in R0).
- Depends on: O1, O2.

**O4. Model loop, consent and session overlay.** After O3.
- Goal: "do X on my Mac" by voice or text runs the closed loop with any image-capable Zeus brain.
- Files: `Sources/ZeusCore/Desktop/DesktopLoop.swift` (max turns 20, max 8 steps per turn, stop on done / unverified twice / takeover / decline / time limit 5 min), `DesktopReplyParser.swift` (strict JSON object, fenced tolerated, anything else = no action), `DesktopLoopTurn.swift`; `Sources/Zeus/Desktop/DesktopBrainAdapter.swift` (`BrainRequest` with one screenshot, `ModelTier.deep`, image-capable candidates from `RouterSettings.brainEngineCandidates`), `DesktopSessionOverlay.swift` (edge glow + pill), task consent card through the existing notch plan card; wiring: `ZeusTag.swift` (`mac.desktop` with a task string), `VoiceTurnController.swift` (tag handling; outcome spoken), `Brain/ZeusPrompt.swift` (when to emit the tag), settings `desktop.loopEnabled` (off).
- Fail-first tests (`DesktopLoopTests`, fake brain and fake everything): injection text inside a "screenshot" transcript never bypasses validation; a reply with a self-granted `"confirmed": true` is ignored; unknown action rejects the whole batch; loop stops on takeover mid-batch; loop never repeats an action flagged no-visible-change; consent is task-bound and single-use; decline produces a spoken "stopped" and zero input events. App test: overlay shows only on the driven display and is excluded from capture.
- Acceptance: tests green; user-run proof.
- Gate obligations: extend `desktop` group; obligation `F09.desktop-loop-core`; extend `native-DesktopControlAppTests`.
- Depends on: O3. ModelCap respected: no model id outside `ModelCap`.

### Phase 3. Lesson vocabulary to Deskbuddy parity

**L3. Ops, cutaways, enclosure rule, motion defaults, kit registry.** After L2.
- Files: `ZeusCore/Visualize/VisualizeLessonOps.swift` (specs for `cutaway flow motion label highlight view ghost remove photo`), `VisualizeEnclosure.swift`, `VisualizeMotionDefaults.swift`, `VisualizeLessonKit.swift` (table: kind, params with clamps, anchors, default motion, `implemented` flag, `describe()`); edit `VisualizeSceneIR.swift` (new events, part fields `attach inside repeat role solid params`, all 32 new enum cases with aliases, lesson bounds); `Zeus/Visualize/VisualizeCutaway.swift` (tier 1 helper, tier 2 shader modifier + probe, tier 3 fallback), `VisualizeLabelLayer.swift` (pills with leader lines projected each frame), edit `VisualizeCADGeometry.swift` (dispatch new kinds to family files; placeholder is a labelled clay block and is reported by metrics as `placeholderParts`), new empty-but-compiling family files `VisualizeCADGeometry+Generic.swift`, `+Mechanical.swift`, `+Electrical.swift`, `+Natural.swift`.
- Fail-first tests: each op parses, clamps and respects bounds; `motion` compiles to rig bindings evaluated only by `VisualizeExpr`; auto-cut selects the enclosing opaque part and skips `solid: true`; `inside` never yields an escaping part (property test, 500 seeds); prompt catalogue lists exactly the kinds with `implemented == true`; tier-2 probe decides the tier and tier 3 is used when the probe fails; label pill tracks a rotating part.
- Gate: extend `visualize` group; obligations `F09.visualize-lesson-ops` (portable) and extend the hologram native check.
- Day-one spike inside this package: the tier-2 shader-modifier probe. If it fails, ship tiers 1 and 3 and record it in `docs/LIVE-LESSONS-PLAN.md`.

**L4. Part kit A: generic geometry + mechanical + containers.** After L3, parallel with L5.
- Files: `VisualizeCADGeometry+Generic.swift` (`extrude lathe tube sweep surface`), `+Mechanical.swift` (`turbineDisc bearing crank valve compressor motor pump chainDrive beltDrive engine`, `tank chamber nozzle duct cabinet`), its rows in `VisualizeLessonKit+Mechanical.swift`; fixtures engine, fridge, toaster, jetengine (upgraded). Tests: `VisualizeLessonKitMechanicalAppTests`, fixture budgets.
- Fail-first tests: every kind builds a valid node at min, default and max params; anchors exist and lie on or inside bounds; constructive section produces cap faces in the cut tone; chain and belt links move (motionParts > 0); triangle estimate within 15% of the built geometry.

**L5. Part kit B: electrical + natural + sculpt.** After L3, parallel with L4 (disjoint files).
- Files: `ZeusCore/Visualize/VisualizeSurfaceNets.swift` (pure mesher: SDF of spheres, ellipsoids, capsules, rounded boxes, smooth union, subtract, 36k triangle cap), `VisualizeCADGeometry+Electrical.swift` (`battery capacitor wire chip led magnet coil`), `+Natural.swift` (`cell planet wave heart sculpt`), `VisualizeLessonKit+Electrical.swift`, `+Natural.swift`; fixtures heart, kidney, lungs. Tests: `VisualizeSurfaceNetsTests` (watertight, finite, within cap, deterministic for a seed, under 25 ms for the reference shape on the CI Mac as a recorded number, not a gate), kit tests as in L4.
- Both L4 and L5 flip their kinds' `implemented` flag in their own kit file, so the prompt never advertises a kind without a builder and the two packages never edit the same file. Gate: extend native check and `F09.visualize-lesson-kit`; update NOTICES count.

### Phase 4. OpenSky parity: realtime, providers, remaining actions

**O5. Realtime tools.** After O4. Files: `ZeusCore/Voice/OpenAILiveProtocol.swift`, `Voice/OpenAILiveSession.swift`, new `ZeusCore/Voice/GeminiLiveToolProtocol.swift`, `Voice/GeminiLiveSession.swift`, `ZeusCore/Voice/LiveToolCatalog.swift` (`desktop`, `point_at_screen`, `copy_to_clipboard`, `remember_about_user`, `open_lesson`). Tests: `OpenAILiveDesktopToolTests`, `GeminiLiveDesktopToolTests`. Acceptance: a tool call from a fake socket reaches `DesktopController` and returns a tool output; a declined step returns a refusal output, not silence. Feature item D.

**O6. Gateways and local servers.** Parallel with O5 (disjoint files). Files: `ZeusCore/Providers/GatewayURLRules.swift`, `GatewayKeyRules.swift`, `ZeusCore/Desktop/LocalModelEndpoints.swift`, `ZeusCore/ChildProcessEnvironment.swift`, `Brain/Providers/GatewayCatalog.swift`, `MiniCPMProvider.swift`, edits to `Brain.swift` (`ProviderID` cases), `OpenAICompatProvider.swift` (configurable base URL), `KeychainStore.swift` (accounts), `Settings/GSAIConnectionsPage.swift`, `ModelCap.swift` only if a gateway model id needs an allow rule (state the size class in the PR; nothing above Sonnet class). Tests per 2.3. Note: check `ModelCap.isAllowed` semantics for gateway model ids first **[U]**.

**O7. Codex app-server bridge (optional, U6).** Files and tests per 2.1/2.3.

**O8. Remaining actions.** After O3; parallel with O5/O6. `copy_region`, `screenshot` to clipboard, `record N`, local "point to X" through `ScreenTextFinder` with the exact-match rule, "a little more" scrolling, custom instructions in the prompt. Tests: `DesktopPointMatchTests`, recorder duration clamps, clipboard replacement always reviewed when model-proposed.

### Phase 5. Deskbuddy extras

**D1. Memory, muted-output fallback, notch composer, Chromium hosts** (items E, F, G, K). Files as in 3.1. Obligations under F10 (memory) and F09. Four small features in one package because they share `VoiceTurnController` wiring.
**D2. Image search card and lesson photos** (item H). Blocked on U4.
**D3. Background jobs over CLI brains** (delta.md #5). Not planned in detail; blocked on U5.

### Parallelism at a glance

| Wave | Can run at the same time | Then |
|---|---|---|
| 0 | R0 | |
| 1 | L1, O1, O2 (after O1's protocols commit) | |
| 2 | L2, O3 | merge order: L2 wiring first, then O3 wiring (both touch `VoiceTurnController`, `AppDelegate`, settings generator) |
| 3 | L3, O4 | |
| 4 | L4, L5, O5, O6, O8 | serial merges for hot files |
| 5 | D1, O7, D2 | |

---------------------------------------------------------------------------------------------------
## 5. End-to-end proof per phase

Rule for all phases: consent and permission prompts are answered by the user's own hand. No script, test or agent clicks Allow, grants TCC, or types a password. Agents prepare the build and the checklist; the user performs the journey and records it (or Fable observes a screen share the user starts).

| Phase | Real-surface journey (production controls, built and signed `build/Zeus.app`) | Evidence kept | Needs the user |
|---|---|---|---|
| 1 (L1+L2) | (a) Open `zeus://lesson/sample/bicycle`: transparent object appears under the notch, voice starts within 1 s, parts appear with their sentence, labels appear when named. Rotate, right-drag pan, scroll zoom, Option-drag move, hover close. (b) Hold the talk key, say "show me how a jet engine works": live lesson from the user's own provider. (c) Repeat (a) with Reduce Motion on. (d) Press the talk key mid-lesson: it pauses. (e) Mute the Mac: text appears instead of silence (after D1). | Screen recording of (a)-(d); preview artefacts (PNG pairs, motion pair, metrics JSON) with hashes; `swift test --filter` outputs; `check.sh development` directory. | Build signed with "Zeus Local Dev" (`scripts/make-dev-identity.sh` already run once, then `scripts/bundle.sh`); unlock the screen; Microphone and Speech permissions for (b); one provider available by name: Keychain item `assistant.key.anthropic` or `assistant.key.openAI`, or a logged-in `claude` CLI. No key needed for (a). |
| 2 (O1-O4) | With Desktop control switched on in Settings by the user: (a) type "open calculator" in Chat: opens with no review. (b) Say "show numbers", then "click 7": badges appear, the review panel shows the cropped target, the user presses Allow once, the button is pressed without the pointer jumping (AXPress). (c) Ask "type hello in TextEdit": review shows the exact text; user declines; nothing is typed. (d) Start a model task "open Notes and make a new note called Test"; move the mouse mid-run: "You took control". (e) During a review, change the window under the target: "The target changed. Ask again." (f) Second display: repeat (b) there. | Screen recording; `scripts/trusted-desktop-journey.sh` receipt for the feature map (run by the user from a terminal that already has Accessibility); test outputs. | Accessibility and Screen Recording granted to `Zeus.app` by the user in System Settings; screen unlocked; a provider as above for (d). TextEdit/Notes/Calculator are test targets; no personal windows open. |
| 3 (L3-L5) | Live lessons on a heart, a fridge, an in-line engine and a battery: internals visible without asking, flows move, chain and belt move, cut faces coloured; on a light and a dark desktop. | Preview artefacts for all eight fixtures with budgets; screen recording of two live topics. | Provider as above. |
| 4 (O5-O8) | Realtime session: "click the blue button" goes through the same review panel. Switch provider to OpenRouter, then to a custom gateway URL: wrong-slot key refused, http non-loopback URL refused. "record 5": a 5 s file in `~/Movies`. "point to Pause": label only, no click. | Screen recording; provider test outputs. | Keys by name only: `assistant.key.openAI` (Realtime), `gemini-tts.api-key` or a new `assistant.key.gemini` **[U which account Gemini Live reads]**, `assistant.key.openrouter`, `assistant.key.vercel`, `assistant.key.custom`; optional local Ollama/Studio/MiniCPM servers the user starts. |
| 5 (D1-D2) | Tell Zeus a fact, quit, relaunch, ask about it. Double-tap Control and type an ask. Mute and ask something. | Screen recording; test outputs. | Nothing new. |

What automated tests prove, and their label: pure logic (portable), own-process windows with fakes (native-integration). They do **not** prove the journeys above; those stay as `trusted-native-fixture` / open obligations until a user-run receipt exists, exactly as the feature map already treats Scribe's accessibility journey.

---------------------------------------------------------------------------------------------------
## 6. Risks and unknowns

| # | Risk / unknown | Mitigation |
|---|---|---|
| 1 | **TCC identity.** Grants attach to the signing identity. Ad hoc builds reset them; `swift build` binaries and test hosts are different identities; the user sees re-prompts and may think the feature is broken. | Journeys only from `scripts/bundle.sh` output signed "Zeus Local Dev" (stable designated requirement, `bundle.sh:2-6` **[S]**). Tests never need TCC (synthetic AX, fake approver). Never run `tccutil`. Document in `docs/OPENSKY-INTEGRATION.md`. |
| 2 | **Prompt injection from screen content.** Pixels and control names reach the model. | OpenSky's layers ported intact: untrusted-screen system prompt; hints off by default, filtered by `cleanName`, labelled untrusted; closed action set and app list; per-step human review showing the real target and text; approval bound to pixels and AX identity; no shell, file or network tool. Zeus additions: review panel excluded from capture and deaf to Zeus's own events (model cannot approve itself); `type` refused under secure input; terminal-front-app and privilege-verb warnings on the panel; loop turn and time caps; `desktop.enabled` and `desktop.loopEnabled` off by default. Residual risk stated in Settings copy: unreviewed safe keys and scrolling can still navigate. |
| 3 | **Bundle size.** | Port adds Swift only; OCR via Vision removes the wasm and traineddata; phrases are ~30 KB generated Swift; no three.js. `scripts/check-bundle-size.sh` run by the reviewer on the user's build output. |
| 4 | **ModelCap.** Coordinate clicking with Haiku/Sonnet-size models is less accurate than computer-use-trained large models. | AX control map and numbered navigation give exact targets; AXPress on centred buttons; no-visible-change guard; `ModelTier.deep` (Sonnet) for the loop; measure click accuracy on the trusted journey before enabling the loop by default. No model above Sonnet class anywhere. |
| 5 | **Licence notices.** A line-by-line port is a derivative work; MIT requires the notice. Zeus's README says "nothing is copied from other apps: behaviour only" **[S]**. | R0 adds OpenSky and Deskbuddy sections with copyright lines and Adapted / Not-taken lists (precedents: OpenWhispr, Visualize). Translated tests and the adapted system prompt are named as adapted material. Deskbuddy's lesson kit descends from Visualize (already noticed) and three.js is **not** taken. No GPL/MPL code involved (OpenSky's MPL item is a dev-only dependency **[S]**). |
| 6 | **SceneKit clip-plane cutaway** may not behave with PBR + MSAA. **[U]** | Day-one probe in L3; tiers 1 and 3 cover every kit part without it. |
| 7 | **`Speaker` prefetch and exact audio duration** may not be exposed. **[U]** | Narrator uses `onStart` and the speech-cue clock, which exist **[V]**; prefetch is optional; gap measured in the preview report. |
| 8 | **Model output quality for the larger lesson grammar** (prompt grows; first-audio latency). | Step-first ordering kept; catalogue generated and compact; `maxTokens` raised only for lessons; fixture-based budgets catch regressions; fallback to the existing 32-kind prompt if the kit prompt exceeds a token budget set in L3. |
| 9 | **Hot-file merge conflicts** (`VoiceTurnController` 3,786 lines, `AppDelegate` 2,791, feature map). | One "gate bindings and wiring" commit per package; serial merges in the order of the table in section 4; merge `main` into the branch, never force-push. |
| 10 | **Feature-map strictness.** A new check kind or a missing case name fails `contracts.py`. | Executors read `contracts.py` and the schema first; copy the Visualize precedent exactly; device obligations added honestly as open. |
| 11 | **Two control engines confuse the brain** (`mac.drive` vs `mac.desktop`). | Prompt rule: `mac.drive` for a known plan in a native app with AX refs; `mac.desktop` for open-ended visual tasks. `MacControlLease` prevents overlap. Revisit merging after phase 4, not before. |
| 12 | **OpenSky upstream moves** (50 commits, active). | Pin `cb0ef2c`; `docs/OPENSKY-INTEGRATION.md` keeps the file map so a later diff of upstream can be replayed file by file. |
| 13 | **Public repository.** Recordings and fixtures could leak personal screen content. | Fixtures are synthetic; journey recordings stay with the user and are not committed; PR evidence is test output, preview renders and hashes only. |
| 14 | **Readiness context.** The repo's own plan says no feature is fully accepted and full mode fails by design **[V]**. | This plan does not claim release readiness; it adds obligations and keeps the same honesty labels. |
| 15 | Unverified items to resolve in-package: `AboutYou`/Wiki overlap for memory; whether `ChromeInstaller` already covers other Chromium browsers; `DriveTypingFlow` reuse; existing OpenAI-compatible SSE tests; which Keychain account Gemini Live reads; `Recordly` reuse for `record N`; `ModelCap.isAllowed` for gateway ids. | Each is the first task of its package, reported in the PR before implementation. |

---------------------------------------------------------------------------------------------------
## 7. Review protocol and branch strategy

**Roles.** Sonnet executor per package; Fable reviews every diff and its evidence before merge; Sonnet fixes exactly what the review reports and re-runs only the affected checks. If Fable or Sonnet is unavailable for a package, the PR says which model actually executed and reviewed (AGENTS.md: do not invent model runs).

**Branches (public repo, no force-push).**
- One task branch per package from current `main`: `feature/lessons-l1-core`, `feature/lessons-l2-hologram`, `feature/desktop-o1-commands`, `feature/desktop-o2-guard`, `feature/desktop-o3-macos`, and so on. `docs/integration-r0` for R0.
- Executors work in separate git worktrees of a Zeus clone so lanes cannot touch each other's files.
- To pick up `main`, merge it into the branch. Never rebase a pushed branch, never `push --force`.
- One draft PR per package into `main`; squash-merge by the repository owner only after Fable's approval. Agents do not merge, do not push to `main`, and push branches only when the user has authorised pushing for this work.
- Commit messages: imperative, explain why; attribution lines as configured for the session.

**PR contents (required).**
1. Package id, goal, and the list of files changed against the plan's file list (any extra file is justified or removed).
2. Red-then-green: the failing output of the new tests before implementation, then the passing output.
3. `swift test --filter <suite>` output for each mapped suite; path and summary of a fresh `./tools/check.sh development --output <new dir>` run.
4. For Visualize packages: preview artefacts and metrics JSON with SHA-256.
5. For Desktop packages: the OpenSky-test-name to Swift-test-name table.
6. Gate bindings: the exact `qa/feature-map.json`, `prepare.py`, settings generator and NOTICES hunks.
7. Unverified items resolved, and anything deviating from this plan.

**Fable review checklist.**
- Scope: only planned files; no drive-by refactors; hot files touched only in the wiring commit.
- Safety (Desktop): every behaviour in 2.3 has a test that fails when the guard line is removed (spot-check by reading the test, and by asking the executor for one mutation run per safety group); no path from model text to input that skips `DesktopGuard`; no retry after an uncertain press; review panel properties; own-event tagging on every posted event.
- Policy: no JS runtime, no WebKit, no new entitlement, no launch-time process, no model id beyond ModelCap, keys only via `KeychainStore`, no banned tokens, tests free of TCC and real credentials.
- Evidence labels: portable vs native-integration vs device-proof kept distinct; no "PASS" sentence accepted in place of output.
- Design: `docs/DESIGN-DIRECTION.md` principles for new surfaces (one primary action on the review panel, restrained chrome on the hologram, Reduce Motion).
- Verdict per PR: approve, or a numbered list of exact failures. Sonnet fixes those and nothing else; Fable re-reviews only the delta.

**Stop conditions (executor must stop and report, not improvise).** A planned file does not exist or differs materially from this plan; a gate cannot be satisfied without a missing-proof override; a test would need a real permission, key or the user's data; the tier-2 cutaway probe fails; two failed attempts at the same step.

---------------------------------------------------------------------------------------------------
## 8. Decisions needed from the user

| # | Decision | My recommendation |
|---|---|---|
| U1 | Accept that OpenSky is brought in as a complete Swift port (every macOS capability kept, section 2.4), not as running JavaScript. | Accept. The alternative breaks the bundle cap, entitlements and single TCC identity. |
| U2 | Default presentation for Visualize: hologram or the current studio card. | Hologram for lesson asks, studio one click away. |
| U3 | May `drive.autonomy = Trusted` ever skip the per-click review in the desktop loop? | No for now; revisit with accuracy data. |
| U4 | Image search source for picture cards and lesson photos (no proxy exists): keyless open-licence search, or a keyed API with the user's own key. | Keyless open-licence source first **[U endpoints]**; skip D2 if neither is acceptable. |
| U5 | Background jobs (over the user's CLI brains), Sparkle self-update, UI localisation: in or out. | Out of this plan; separate plans later. |
| U6 | OpenSky provider breadth: port all of Codex app-server bridge, OpenRouter, Vercel, custom gateway, Studio, MiniCPM (literal "whole"), or only those the user will use. | Port all rules and gateways (O6); make O7 (Codex bridge) and MiniCPM last. |
| U7 | Public attribution wording for Deskbuddy in `NOTICES.md` (own project, MIT), and confirmation that publishing OpenSky-derived code in the public repo is intended. | Follow the "Polyglot (Tony's own project)" precedent plus the MIT text. |
| U8 | Authorisation to push task branches and open draft PRs on `mysticalsin/Zeus-native`. | Needed before wave 1 can be reviewed on GitHub; otherwise review happens on local branches. |
