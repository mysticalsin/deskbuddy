# Deskbuddy - Agent Instructions

<!-- Deskbuddy is built on farzaa/clicky (MIT). Internal type names (ClickyAnalytics, isClickyCursorEnabled, …) are kept from upstream to keep diffs small; user-facing text says Deskbuddy. Specs and the phased plan live in docs/reverse-engineering/. Clean-room rule: build only from those specs; never copy the analysed product's prompts, assets or code. -->


<!-- This is the single source of truth for all AI coding agents. CLAUDE.md is a symlink to this file. -->
<!-- AGENTS.md spec: https://github.com/agentsmd/agents.md — supported by Claude Code, Cursor, Copilot, Gemini CLI, and others. -->

## Overview

macOS menu bar companion app. Lives entirely in the macOS status bar (no dock icon, no main window). Clicking the menu bar icon opens a custom floating panel with companion voice controls. Uses push-to-talk (ctrl+option) to capture voice input, transcribes it via AssemblyAI streaming, and sends the transcript + a screenshot of the user's screen to Claude. Claude responds with text (streamed via SSE) and voice (ElevenLabs TTS). A blue cursor overlay can fly to and point at UI elements Claude references on any connected monitor.

All API keys live on a Cloudflare Worker proxy — nothing sensitive ships in the app.

## Architecture

- **App Type**: Menu bar-only (`LSUIElement=true`), no dock icon or main window
- **Framework**: SwiftUI (macOS native) with AppKit bridging for menu bar panel and cursor overlay
- **Pattern**: MVVM with `@StateObject` / `@Published` state management
- **AI Chat**: Claude (Sonnet 4.6 default, Opus 4.6 optional) via Cloudflare Worker proxy with SSE streaming
- **Speech-to-Text**: AssemblyAI real-time streaming (`u3-rt-pro` model) via websocket, with OpenAI and Apple Speech as fallbacks
- **Text-to-Speech**: ElevenLabs (`eleven_flash_v2_5` model) via Cloudflare Worker proxy
- **Screen Capture**: ScreenCaptureKit (macOS 14.2+), multi-monitor support
- **Voice Input**: Push-to-talk via `AVAudioEngine` + pluggable transcription-provider layer. System-wide keyboard shortcut via listen-only CGEvent tap.
- **Element Pointing**: Claude embeds `[POINT:x,y:label:screenN]` tags in responses. The overlay parses these, maps coordinates to the correct monitor, and animates the blue cursor along a bezier arc to the target.
- **Concurrency**: `@MainActor` isolation, async/await throughout
- **Analytics**: PostHog via `ClickyAnalytics.swift`

### API Proxy (Cloudflare Worker)

The app never calls external APIs directly. All requests go through a Cloudflare Worker (`worker/src/index.ts`) that holds the real API keys as secrets.

| Route | Upstream | Purpose |
|-------|----------|---------|
| `POST /chat` | `api.anthropic.com/v1/messages` | Claude vision + streaming chat |
| `POST /tts` | `api.elevenlabs.io/v1/text-to-speech/{voiceId}` | ElevenLabs TTS audio |
| `POST /transcribe-token` | `streaming.assemblyai.com/v3/token` | Fetches a short-lived (480s) AssemblyAI websocket token |
| `POST /images/search` | Brave Image Search (`BRAVE_API_KEY`), else keyless Wikimedia Commons | Picture lookup for the picture card and `photo()`. Body `{query, count?}` (query required, ≤200 chars; count 1-12, default 6; else 400) → `{images:[{url, thumbnailUrl, width, height, title, sourceDomain}]}`. Upstream error → 502 `{error}`. |
| `POST /realtime/session` | `api.openai.com/v1/realtime/client_secrets` | Mints an ephemeral OpenAI Realtime key. Body `{voice?}` (default `marin`) → `{client_secret, expires_at, model}`. The app then connects straight to `wss://api.openai.com/v1/realtime?model=<model>`. Upstream errors pass through with their status. |
| `POST /dictation/cleanup` | `api.anthropic.com/v1/messages` (non-streaming) | Dictation cleanup: `{text, language, dictionary}` → `{text}`. Fixes punctuation/casing/mis-hearings, drops fillers, applies dictionary spellings. Upstream error → 502 `{error}`; the app then inserts the raw transcript. |
| `POST /agent/anthropic/v1/messages` | `api.anthropic.com/v1/messages` (streaming passthrough) | Agent harness model calls. Body forwarded unchanged with `anthropic-version: 2026-10-21`; only allow-listed `anthropic-beta` flags are forwarded. Body > 20 MB → 413, non-JSON or missing `model` → 400, model not allowed → 403. Upstream status/body pass through. |
| `POST /agent/openai/v1/responses` | `api.openai.com/v1/responses` (streaming passthrough) | Same rules for `gpt-*` harness models. |
| `POST /agent/composio/session` | Composio `POST /api/v3.1/tool_router/session` | Creates the user's Composio session and returns `{url, headers}` for a worker-signed MCP proxy URL (the project key never leaves the worker). |
| `POST /agent/composio/mcp/<target>/<hmac>` | the session's Composio MCP URL | MCP proxy: HMAC (keyed by `COMPOSIO_API_KEY`) binds the upstream URL to the user; the worker adds `x-api-key`, only for `https://*.composio.dev`. |
| `GET /agent/integrations` | Composio connected accounts + toolkits | `{integrations:[{toolkit, name, logoUrl?, connected, accounts}]}` for the supported toolkits. |
| `POST /agent/integrations/connect` / `disconnect` | Composio session link / `DELETE /connected_accounts/{id}` | `{toolkit}` → `{redirectUrl}`; `{accountId}` → `{ok}` (ownership checked). |
| `GET /me/plan` | KV `DESKBUDDY_STATE` | `{plan: free\|pro\|max, status, renewsAt?, cancelAtPeriodEnd, usage: {usedCredits, includedCredits, resetsAt}}`. Signed-in user (JWT `sub`) required. |
| `POST /billing/checkout` / `portal` | Stripe Checkout / customer portal | `{plan}` → `{url}`; `{}` → `{url}`. 503 without Stripe config (everyone stays on Free). |
| `POST /billing/webhook` | Stripe webhook | Runs before `authorizeRequest`; authenticated by the `Stripe-Signature` HMAC (`STRIPE_WEBHOOK_SECRET`); updates the plan record. |
| `GET /me/referral`, `POST /me/referral/code`, `POST /me/referral/claim` | KV | Invite code and one claim per user (bonus credits to both). |
| `POST /me/account/delete` | Supabase admin API (`SUPABASE_SERVICE_ROLE_KEY`) | Deletes the Supabase user and the plan record. |

**Metering and 402** (`worker/src/billing.ts`, `meterIfMetered` in `index.ts`): signed-in users cost 1 credit per call to `/chat`, `/realtime/session` and `/agent/anthropic|openai/*`. `/chat` is metered only; `/realtime/session` and the agent proxy return `402 {error, upgradeUrl: "deskbuddy://settings/billing", usage}` when a Free user is over the allowance. App-token-only requests stay unmetered; a metering failure never blocks a request. The app calls `PlanController.shared.handleWorkerResponse(statusCode:responseBody:)` before throwing on a non-2xx from `ClaudeAPI`, `RealtimeSessionClient.mintEphemeralSession` and `TakeoverSession`; a job whose failure text carries the 402 opens the paywall from `CompanionManager.handleJobFinished`.

Worker secrets: `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `SUPABASE_SERVICE_ROLE_KEY` (billing, all optional); KV binding `DESKBUDDY_STATE` (placeholder id in `wrangler.toml`); vars `STRIPE_PRICE_PRO`, `STRIPE_PRICE_MAX`. Also: `APP_TOKEN`, `ANTHROPIC_API_KEY`, `ASSEMBLYAI_API_KEY`, `ELEVENLABS_API_KEY`, `OPENAI_API_KEY`, `SUPABASE_JWT_SECRET` (optional; HS256 access tokens), `COMPOSIO_API_KEY` (optional; integrations routes return 503 without it), `BRAVE_API_KEY` (optional; `/images/search` uses Wikimedia Commons without it)
Worker vars: `ELEVENLABS_VOICE_ID` (defaults to a public ElevenLabs premade voice), `REALTIME_MODEL` (optional; OpenAI Realtime model, default `gpt-realtime`), `CLEANUP_MODEL` (optional; dictation cleanup model, default `claude-haiku-4-5`), `SUPABASE_JWKS_URL` (optional; `https://<ref>.supabase.co/auth/v1/.well-known/jwks.json` for ES256/RS256 access tokens, cached 10 min), `SUPABASE_URL` (optional; when set, `iss` must be `<SUPABASE_URL>/auth/v1`), `AGENT_ALLOWED_MODELS` (optional; comma list of models for `/agent/*`, a trailing `*` matches a prefix; default `claude-*,gpt-*`)

Every worker request must send either `X-App-Token` equal to the `APP_TOKEN` secret (constant-time compare) or `Authorization: Bearer <Supabase access token>` that verifies (signature, `exp`, `aud` = `authenticated`, `iss`), checked by `authorizeRequest` in `worker/src/auth.ts`. Without `APP_TOKEN` and without `SUPABASE_JWT_SECRET` / `SUPABASE_JWKS_URL`, the worker refuses all requests (500) instead of acting as an open proxy.

### Runtime Configuration (no URLs or keys in source)

`AppBundleConfiguration` reads each key from UserDefaults first, then Info.plist:

| Key | Purpose | Default |
|-----|---------|---------|
| `WorkerBaseURL` | Worker proxy base URL | `http://localhost:8787` (wrangler dev) |
| `WorkerAppToken` | Sent as `X-App-Token` to the worker | none (worker rejects) |
| `PostHogAPIKey` / `PostHogHost` | Analytics; off when the key is empty | off |
| `SUFeedURL` / `SUPublicEDKey` | Sparkle appcast URL and EdDSA public key; the updater stays off (with a reason in Settings → General) unless both are set. See `docs/RELEASING.md`. | empty |
| `OnboardingVideoURL` | Optional intro video; without it the demo + prompt run directly | none |
| `VoiceTranscriptionProvider` | `assemblyai` / `openai` / `apple`; `scripts/dev-local.sh` sets `apple` when no AssemblyAI key is present | `assemblyai` (Info.plist) |
| `SupabaseURL` / `SupabaseAnonKey` | Supabase project URL + anon key for sign-in (`AuthManager`); auth state is `.unavailable` without them | none |

Set per-developer values without committing them, e.g. `defaults write com.deskbuddy.app WorkerAppToken <token>`.

### Key Architecture Decisions

**Menu Bar Panel Pattern**: The companion panel uses `NSStatusItem` for the menu bar icon and a custom borderless `NSPanel` for the floating control panel. This gives full control over appearance (dark, rounded corners, custom shadow) and avoids the standard macOS menu/popover chrome. The panel is non-activating so it doesn't steal focus. A global event monitor auto-dismisses it on outside clicks.

**Cursor Overlay**: A full-screen transparent `NSPanel` hosts the blue cursor companion. It's non-activating, joins all Spaces, and never steals focus. The cursor position, response text, waveform, and pointing animations all render in this overlay via SwiftUI through `NSHostingView`.

**Global Push-To-Talk Shortcut**: Background push-to-talk uses a listen-only `CGEvent` tap instead of an AppKit global monitor so modifier-based shortcuts like `ctrl + option` are detected more reliably while the app is running in the background.

**Shared URLSession for AssemblyAI**: A single long-lived `URLSession` is shared across all AssemblyAI streaming sessions (owned by the provider, not the session). Creating and invalidating a URLSession per session corrupts the OS connection pool and causes "Socket is not connected" errors after a few rapid reconnections.

**Transient Cursor Mode**: When "Show Clicky" is off, pressing the hotkey fades in the cursor overlay for the duration of the interaction (recording → response → TTS → optional pointing), then fades it out automatically after 1 second of inactivity.

**Two Voice Engines**: `CompanionVoiceEngine` (persisted as `companionVoiceEngine`) picks the pipeline behind push-to-talk and typed chat. `classic` = transcription → Claude (screenshots, SSE) → ElevenLabs. `realtime` = `RealtimeVoiceController` (OpenAI Realtime over a websocket; push-to-talk connects lazily on first press, always-on connects at launch). Switching engines stops the other one so they never talk over each other.

**Notch Surface**: `NotchWindowManager` shows a notch panel on every screen once onboarding is done and all permissions are granted (`isNotchEnabled`, default on). `CompanionManager.refreshNotchActivity()` derives the notch state from dictation and `voiceState`, but leaves a muted-copy or error state alone so it can collapse on its own timer. Double-tap Control opens the typed chat composer. When the Mac's output is muted, replies are copied to the clipboard instead of spoken and the notch offers Unmute.

**Dictation vs Push-To-Talk**: Dictation (`DictationController`, its own `BuddyDictationManager` and event tap) types into the focused field of any app. While dictating, push-to-talk is ignored. If the dictation combo is set to the push-to-talk keys (Ctrl+Option), dictation owns those keys and push-to-talk is disabled; the panel labels that preset accordingly.

**Drawing On Screen**: The classic system prompt appends `ScreenDrawingController.modelDrawingInstructions`. When a reply has ```` ```draw ```` programs or drawing tags (POINT included), `DrawingProgramExtractor` + `DrawingProgramRunner` build the beats, the spoken text is the beats' text in order, and `ScreenDrawingController.present` starts when TTS starts so marks and cursor flights are paced with speech. A reply with at most a trailing `[POINT:none]` keeps the legacy POINT path. Drawings clear on the next interaction, Esc, the Clear button, the notch Stop button, or when another app or Space comes forward. Drawing is not wired into the realtime engine yet.

**Picture Card**: The classic prompt appends `ImageGalleryCardWindowManager.modelImageInstructions`; an `[IMAGES:<query>]` tag (parsed by `ImageCardTagParser`, hidden while streaming) makes `CompanionManager.showImageCard` call `ImageSearchClient` (worker `/images/search`) and show up to six results in a non-activating level-25 panel under the notch on the pointer's screen. Esc, the close button, the next push-to-talk or typed turn, or 45 s dismiss it; a click opens the full image in the browser. Not wired into the realtime engine. The drawing DSL's `photo(x, y, w, h, query, caption)` renders a polaroid card in `ScreenDrawingOverlayManager` whose image comes from the same client.

**Background Jobs**: The classic prompt appends `AgentJobsController.modelJobInstructions`; a `[JOB:<task>]` tag (or the realtime `start_background_job` tool) starts a job via `AgentJobsController.startJob`, with the cursor screen's screenshot as context. The app spawns the Bun harness (`harness/`, built with `scripts/build-harness.sh --install`) as a child process over localhost HTTP; the harness calls models through the worker's `/agent/*` routes with the same worker auth headers as the app. Jobs show on the edge shelf (level 27, right edge); finished jobs and questions are announced in the notch.

**Screen Takeover**: The classic prompt appends `TakeoverSession.modelTakeoverInstructions`; a `[TAKEOVER:<task>]` tag (or the realtime `offer_screen_takeover` tool) only *offers*: `TakeoverSession` shows a consent card and drives the Mac (computer use through the worker's `/agent/anthropic/v1/messages`) only after Allow. Esc, physically moving the mouse, pressing push-to-talk or the notch Stop button hands control back; the outcome is spoken by the active engine.

**Integrations and the local MCP server**: `DeskbuddyLocalMCP` (owned by `CompanionManager`) runs an MCP server (Streamable HTTP, JSON only, protocol `2025-06-18`) on `127.0.0.1:<random>` with a per-launch bearer token written to `~/Library/Application Support/Deskbuddy/BrowserBridge/connection.json` (0600). `/mcp/agent/<jobId>` gives jobs `deskbuddy__browser`, `deskbuddy__find_jobs` and `deskbuddy__read_job`; `/mcp/host` gives the native host `browser_poll` / `browser_reply`. For every turn `AgentJobsController` asks `IntegrationsController.mcpServersForJob` for the servers (local `deskbuddy`, `composio` when an app is connected, enabled custom connectors with Keychain secrets; HTTP or stdio) and `AgentSkillCatalog` for the skills (`skills/` installed by `build-harness.sh --install`, overridden by `user-skills/`). Contracts: `docs/P4-CONTRACTS.md`.

**Browser Control**: our MV3 extension (`extension/`) talks to the native host `com.deskbuddy.browser` (`host/`, Swift CLI, 4-byte LE framing), which long-polls the app's `/mcp/host`. `BrowserBridge` queues commands per Chrome profile (one selected profile), correlates results with per-op timeouts (25/45/60 s), fills turn metadata (`task = <job>/<turn>`, owner, group title, say), sends `sweep` on (re)connect and `end` when a job's turn ends. The Integrations window's Browser section registers the host manifest with every installed Chromium browser (`BrowserHostInstaller`).

**Accounts**: `AuthManager` (Supabase GoTrue over REST, session in the Keychain) mirrors the signed-in access token into `AppBundleConfiguration.signedInWorkerAccessToken`, and `applyWorkerAuthentication` sends it as `Authorization: Bearer` next to the app token, so every worker client authenticates as the user without async plumbing. `deskbuddy://` links go to `AuthManager.handleOpenURL` from the app delegate.

**Home window (Settings)**: `HomeWindowManager` (owned lazily by `CompanionManager.showSettings(page:anchor:)`) is the one normal titled "Deskbuddy" window: sidebar of `HomeSettingsPage`s, search by row title, build-info footer. Pages built by other features come in through `HomeSettingsPageProviders`, filled in `CompanionManager.makeHomeSettingsPageProviders()` (account/billing/referral = `Billing/`, routines, memory, integrations = `IntegrationsSettingsView` + browser section, `agentPermissions` = `AgentPermissionsInspectorView`). `deskbuddy://settings/<page>[/<anchor>]` goes to `handleSettingsDeepLink` (aliases such as `browser`, `plan`, `invite` live in `HomeSettingsDeepLink`). The panel's Settings button opens it. Settings it owns are read where they apply: `HomeSettingsStore.applyLaunchSettings()` (Dock), `registerWindowForScreenRecordingVisibility` (panel, overlay, notch, shelf), `storedCursorColor` (cursor overlay), `voiceSpeed` (ElevenLabs `AVAudioPlayer.rate`, realtime `audio.output.speed`), `resolvedAgentWorkingDirectoryURL` (`AgentJobsController.projectsDirectoryURL`), the agent announcement toggles (`CompanionManager.announceJobEvent`), `MicrophoneDeviceProvider.pinSavedInputDevice` (`BuddyDictationManager`; not the realtime engine, whose input and output share one I/O unit).

**Onboarding**: `OnboardingCoordinator` runs the guided first run in its own window (welcome, microphone, screen recording, accessibility, optional sign-in, try push-to-talk). The app delegate calls `companionManager.beginGuidedOnboarding()` when `needsOnboarding`; `onFinished` sets `hasCompletedOnboarding`, shows the notch and cursor. Onboarded users with a revoked permission still get the panel at launch. "Replay Welcome Tour" (panel, General) calls `replayOnboarding()` → `replayWelcomeTour()`. The legacy `triggerOnboarding()` panel Start button remains only as a fallback.

**Billing and metering**: `PlanController.shared` (`Billing/`) holds the plan, usage and referral; a 402 from the worker opens `PaywallView` (`presentPaywall`), `onOpenBillingSettingsRequested` opens Home → Billing. See the worker section for routes and the 402 contract.

**Routines**: `RoutinesController` (local, only while the Mac is awake and the app open) persists `deskbuddy.routines.v1`, checks every 30 s and on wake, and starts due routines through `agentJobsController.startJob`. The companion prompt appends `RoutinesController.modelRoutineInstructions` (a `[JOB:set up a routine: …]` job uses the `routines_*` tools served by `LocalMCPRoutineTools` through `DeskbuddyLocalMCP.routineToolDefinitionsProvider`). `CompanionManager.handleJobFinished` chains routines, proactive suggestions, analytics, the paywall check and announcements for every finished job.

**Memory**: `UserMemoryStore.shared` (`~/Library/Application Support/Deskbuddy/memory.md`, switch `deskbuddy.memoryEnabled`). The classic prompt is built per request (`makeClassicCompanionSystemPrompt`) with `UserMemoryTagParser.modelMemoryInstructions` + `promptSection()`; `[REMEMBER:<fact>]` is stripped from the streamed and spoken text and stored. Realtime gets `promptSection()` in its instructions and a `remember_about_user` tool; agent jobs get `promptSection()` in their instructions.

**Proactive suggestions**: `ProactiveSuggestionsController` runs one research-only sweep job per day (when `deskbuddy.proactiveSuggestionsEnabled`), and its suggestions are offered one at a time on the notch (`NotchViewModel.showSuggestionOffer`, "Do it" / "Not now"); accepting starts a job.

**Updates and support**: `UpdateController.shared.start()` is the only updater (Sparkle 2, behind `#if canImport(Sparkle)`); `UpdatesSettingsGroup` and `SupportSettingsGroup` (report a bug, diagnostics file, analytics switch) sit on Settings → General. `scripts/release.sh` + `docs/RELEASING.md` cover signing, notarization and the appcast. P5 analytics events (`settings_opened`, `onboarding_step`, `routine_ran`, `job_started`, `job_finished`, `integration_connected`, `browser_connected`, `paywall_shown`) carry names and counts only and honour `deskbuddy.analyticsEnabled`.

**Live Lessons (L1)**: an interactive, narrated lesson floating over the user's real screen in **hologram mode**, the default and only presentation: no box and no text, only the object (design: `docs/live-lessons/DESIGN.md`) with the voice explaining. L1 opens the two bundled Visualize samples (`Lessons/Samples/*.html`, MIT, see `THIRD_PARTY_NOTICES.md`) from the deep links `deskbuddy://lesson/sample/turbofan` and `deskbuddy://lesson/sample/lru` (`CompanionManager.handleLessonDeepLink`, routed from the app delegate before the settings links). The Lesson Contract is Visualize's `window.__studio` (`steps`, `seekStep(k)`, `pause()`, `currentStep`); a user script injected at document end waits for it, posts `ready {steps, title, variant}`, `stepChanged {index}` (polled every 500 ms, the director has no event) and `error {message}` to the one `deskbuddyLesson` handler, and makes Deskbuddy the only voice: it calls `pause()`, presses the page's Sound button once, and stubs `HTMLMediaElement.prototype.play` and `speechSynthesis.speak`. `LessonWebViewController` creates a fresh `WKWebView` per lesson (non-persistent data store), compiles a `WKContentRuleList` that blocks http, https, ws and wss (one rule per scheme: WebKit rejects `(a|b)` in a url-filter) and refuses to load the page if that fails, applies `LessonNavigationPolicy` (only the lesson file and `about:blank` load; a clicked http(s) link opens in the default browser), and reports an `error` when `ready` has not arrived in 8 s. The sample is copied to `~/Library/Application Support/Deskbuddy/Lessons/samples/<slug>/lesson.html` and loaded with read access to that folder only. `LessonNarrationPlan` is the pure state machine (inputs start / pageReady / pageFailed / stepSpeechFinished(token) / userPaused / userResumed / userSelectedStep / lessonClosed; commands speakIntro / seekStep / prefetch / speak / stopSpeech / pausePage / finished). Speed rules: the panel is on screen the instant a lesson opens (empty until the page is ready, then the page fades in over 250 ms), a spoken intro ("Let's look at how <topic> works.") starts at once while the page loads, step 0 follows when the page is ready and the intro is done, each step emits `seekStep(k)` before `speak(k)` and the narrator waits `sceneLeadSeconds` (120 ms) between them so the scene leads the words, and `prefetch(k + 1)` rides with `speak(k)` (none after the last step) so the next line starts without a gap. `LessonNarrator` carries the commands out: ElevenLabs through its own `ElevenLabsTTSClient` instance (`fetchSpeechAudio` + `playAudioUntilFinished`, with `LessonSpeechPrefetcher` keeping at most 2 clips keyed by text), `AVSpeechSynthesizer` (`LessonSystemVoice`) when ElevenLabs throws, and no audio when the Mac is muted (the line goes to the notch and the step waits `max(2.5 s, words / 2.6)`). Push-to-talk press pauses an open lesson (it stays open; starting a companion turn does not close it); `LessonStagePanelManager` owns the borderless panel at level 25 (`[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`, non-activating until clicked, movable by its drag handle, registered for screen-recording visibility); the panel's own activation is Deskbuddy's pid, which `ForegroundApplicationChangeFilter` already ignores, so it never clears drawings. **Hologram mode** (`Lessons/lesson-hologram.js`, a bundled resource injected at document start; the vendored page is never edited): it hides every piece of the director's chrome (`HOLOGRAM_HIDDEN_CHROME_SELECTORS`: title, step pills, telemetry, Evidence / Theme / Sound buttons, dock, Tune, Challenge, captions, callouts, evidence dialog), makes html, body, stage and canvas transparent, and swallows every key event so the page's shortcuts (arrows, space, number keys, r, t, d, m, c) cannot change steps (the narrator drives the steps; the mouse is the only interaction: drag orbits, right-drag pans, scroll zooms, since OrbitControls has pan on). WebGL transparency: `HTMLCanvasElement.prototype.getContext` is patched so webgl / webgl2 contexts get `alpha: true, premultipliedAlpha: true` (three.js asks for `alpha: false`); before `ready` the bridge calls `__deskbuddyHolographicTweaks()`, which makes `scene.background` a no-op accessor, clears to alpha 0 and detaches the `baseMount` floor shadow and contact ring (a dark smear over a real desktop). The EffectComposer (RenderPass, GTAO, OutputPass) keeps alpha, so no composer change was needed. Engine C (2D lessons): its 2D context's paper gradient `fillRect` becomes a `clearRect` and the full-alpha dot-grid `fill()` calls are skipped (packet trails stay); the diagram's own labels remain, with a light text outline. The stage gets `filter: drop-shadow(...)` (faint light rim plus a soft shadow) so the object reads on dark and light desktops. `LessonWebViewController` also sets `drawsBackground = false` and `underPageBackgroundColor = .clear`. The panel (`LessonStagePanelManager`) is fully transparent (`isOpaque = false`, clear background, `hasShadow = false`), about 55% of the pointer screen's width, centred under the notch, and not resizable; a close "x" and a drag handle fade in at its top-right corner only while the pointer is over it (the pointer is polled, because SwiftUI hover needs an active app). Esc closes the lesson when the panel is key or the pointer is over it, else it only pauses the voice. There is no subtitle strip: when the Mac is muted the narration line, and a lesson failure message, go to the notch through `onNarrationNotice` (`NotchViewModel.showTransientMessage`). **Step photos**: an optional `Lessons/Samples/<slug>.images.json` (`{"steps": {"0": "turbofan engine cutaway"}}`) maps steps to image queries; `LessonStepImageTimeline` (pure) searches through the existing worker `/images/search` (`ImageSearchClient`, via `LessonStepImageLoader`; the next step's search starts while the current one speaks), and the first result is downloaded by the app and drawn natively as a borderless, captionless, soft-shadowed photo in the lower-right of the transparent panel while that step is spoken, fading out when it ends (the web view's network block is untouched). L2 (`[LESSON:]` tag and author) and later phases are not built.


## Key Files

| File | Lines | Purpose |
|------|-------|---------|
| `leanring_buddyApp.swift` | ~94 | Menu bar app entry point. Uses `@NSApplicationDelegateAdaptor` with `CompanionAppDelegate` which creates `MenuBarPanelManager` and starts `CompanionManager`. No main window — the app lives entirely in the status bar. |
| `CompanionManager.swift` | ~2080 | Central state machine. Owns dictation, shortcut monitoring, screen capture, Claude API, ElevenLabs TTS, and overlay management. Tracks voice state (idle/listening/processing/responding), conversation history, model selection, and cursor visibility. Coordinates the full push-to-talk → screenshot → Claude → TTS → pointing/drawing pipeline, and wires the notch, typed chat, realtime voice engine, system-wide dictation, on-screen drawing, background jobs ([JOB] tags), screen takeover ([TAKEOVER] tags), the local MCP server and integrations (settings: `companionVoiceEngine`, `isRealtimeAlwaysOnListeningEnabled`, `realtimeVoiceName`, `isNotchEnabled`, `dictationShortcut`). |
| `MenuBarPanelManager.swift` | ~243 | NSStatusItem + custom NSPanel lifecycle. Creates the menu bar icon, manages the floating companion panel (show/hide/position), installs click-outside-to-dismiss monitor. |
| `CompanionPanelView.swift` | ~1055 | SwiftUI panel content for the menu bar dropdown. Shows companion status, push-to-talk instructions, voice engine picker (Classic/Realtime), model picker (Sonnet/Opus, classic only), realtime speaker voice and always-listening toggle, notch toggle, dictation shortcut picker, permissions UI, Settings button (opens Home), Integrations button, feedback button, and quit button. Dark aesthetic using `DS` design system. |
| `OverlayWindow.swift` | ~881 | Full-screen transparent overlay hosting the blue cursor, response text, waveform, and spinner. Handles cursor animation, element pointing with bezier arcs, multi-monitor coordinate mapping, and fade-out transitions. |
| `CompanionResponseOverlay.swift` | ~217 | SwiftUI view for the response text bubble and waveform displayed next to the cursor in the overlay. |
| `CompanionScreenCaptureUtility.swift` | ~132 | Multi-monitor screenshot capture using ScreenCaptureKit. Returns labeled image data for each connected display. |
| `BuddyDictationManager.swift` | ~866 | Push-to-talk voice pipeline. Handles microphone capture via `AVAudioEngine`, provider-aware permission checks, keyboard/button dictation sessions, transcript finalization, shortcut parsing, contextual keyterms, and live audio-level reporting for waveform feedback. |
| `BuddyTranscriptionProvider.swift` | ~100 | Protocol surface and provider factory for voice transcription backends. Resolves provider based on `VoiceTranscriptionProvider` in Info.plist — AssemblyAI, OpenAI, or Apple Speech. |
| `AssemblyAIStreamingTranscriptionProvider.swift` | ~478 | Streaming transcription provider. Fetches temp tokens from the Cloudflare Worker, opens an AssemblyAI v3 websocket, streams PCM16 audio, tracks turn-based transcripts, and delivers finalized text on key-up. Shares a single URLSession across all sessions. |
| `OpenAIAudioTranscriptionProvider.swift` | ~317 | Upload-based transcription provider. Buffers push-to-talk audio locally, uploads as WAV on release, returns finalized transcript. |
| `AppleSpeechTranscriptionProvider.swift` | ~147 | Local fallback transcription provider backed by Apple's Speech framework. |
| `BuddyAudioConversionSupport.swift` | ~108 | Audio conversion helpers. Converts live mic buffers to PCM16 mono audio and builds WAV payloads for upload-based providers. |
| `GlobalPushToTalkShortcutMonitor.swift` | ~132 | System-wide push-to-talk monitor. Owns the listen-only `CGEvent` tap and publishes press/release transitions. |
| `ClaudeAPI.swift` | ~291 | Claude vision API client with streaming (SSE) and non-streaming modes. TLS warmup optimization, image MIME detection, conversation history support. |
| `OpenAIAPI.swift` | ~142 | OpenAI GPT vision API client. |
| `ElevenLabsTTSClient.swift` | ~81 | ElevenLabs TTS client. Sends text to the Worker proxy, plays back audio via `AVAudioPlayer`. Exposes `isPlaying` for transient cursor scheduling. `fetchSpeechAudio(for:)` downloads without playing and `playAudioUntilFinished(_:)` returns when playback ends (true) or is stopped (false); both are for live lessons, and `speakText` behaves as before. |
| `ElementLocationDetector.swift` | ~335 | Detects UI element locations in screenshots for cursor pointing. |
| `DesignSystem.swift` | ~880 | Design system tokens — colors, corner radii, shared styles. All UI references `DS.Colors`, `DS.CornerRadius`, etc. |
| `ClickyAnalytics.swift` | ~121 | PostHog analytics integration for usage tracking. |
| `WindowPositionManager.swift` | ~262 | Window placement logic, Screen Recording permission flow, and accessibility permission helpers. |
| `AppBundleConfiguration.swift` | ~62 | Runtime configuration reader (UserDefaults override, then Info.plist): worker base URL, worker app token header, Supabase URL/anon key, analytics and onboarding video keys. |
| `Dictation/DictationShortcut.swift` | ~204 | Pure (Foundation-only) hold-combo model: presets `shiftFunction` (default), `controlOption`, `shiftControl`; exact-match press/release matcher on raw modifier flags (so Ctrl+Option push-to-talk never triggers another preset); push-to-talk conflict check; JSON persistence under UserDefaults `dictationShortcut`. |
| `Dictation/DictationShortcutMonitor.swift` | ~171 | Listen-only CGEvent tap on `flagsChanged` for the dictation combo. Exposes `onDictationPressed` / `onDictationReleased`; reloads the combo when UserDefaults change. |
| `Dictation/DictationController.swift` | ~307 | System-wide dictation pipeline: press → capture focus target → its own `BuddyDictationManager` records → release finalizes → optional worker cleanup → `TextInjectionDelivery`. Publishes `isDictating`, `inputAudioLevel`, `lastDictatedText`, `lastErrorMessage`; `start()` / `stop()` / `onDictationActivityChanged`. Settings: `dictationCleanupEnabled` (default true), `dictationLanguageCode` (default `auto`). |
| `Dictation/TextInjectionDelivery.swift` | ~329 | Inserts text into the captured target: AX `AXSelectedText` when the focused element has a settable `AXValue` + `AXSelectedTextRange` (with a no-op check), else pasteboard snapshot → Cmd+V → restore after 600 ms. Refuses blind paste under secure input / password fields (`.copiedOnly`). |
| `Dictation/DictationCorrectionLearner.swift` | ~182 | Personal dictation dictionary (≤50 entries, case-insensitive dedupe, UserDefaults `dictationPersonalDictionary`). Feeds transcription keyterms and cleanup preferred spellings. The `DictationPersonalDictionary` struct is pure. |
| `Dictation/DictationCleanupClient.swift` | ~65 | `POST /dictation/cleanup` client with an 8 s timeout; returns the raw text on any failure. |
| `Notch/NotchGeometry.swift` | ~113 | Pure (CoreGraphics-only) notch geometry: hardware notch from `safeAreaInsets.top` + the auxiliary top areas' widths, else a synthetic 200×32 pill; panel canvas frame top-centred on the notch; visible-surface rect for hit-testing. |
| `Notch/NotchViewModel.swift` | ~234 | `NotchViewModel` + `NotchActivity` (idle/listening/thinking/speaking/copiedReplyBecauseMuted/error). Integrator API: published activity, transcript, streamed response, mic level, composer state; `onSubmitChatText` / `onUnmuteRequested` / `onStopRequested`; `openChatComposer()`, `closeChatComposer()`, `showTransientMessage(_:duration:)`. `showSuggestionOffer(title:)` / `onSuggestionOfferAnswered` (proactive suggestions, "Do it" / "Not now"). Auto-collapses 4 s after a reply ends unless the composer is open or the pointer hovers. |
| `Notch/NotchWindowManager.swift` | ~452 | One borderless non-activating `NotchPanel` per screen at level 26 (all Spaces + full-screen auxiliary, shadow). Click-through except over the visible surface (pointer monitors toggle `ignoresMouseEvents`). Expanded surface shows on one screen (pointer's). Panel becomes key only while the composer is open, then hands focus back to the previous app. Rebuilds on display changes. |
| `Notch/NotchRootView.swift` | ~270 | Root SwiftUI view: black notch-silhouette surface (`NotchSurfaceShape`) that hugs the notch collapsed (tiny status glyph in a side ear) and springs out of it when expanded; Reduce Motion cross-fades instead. Collapsed pill click opens the composer. |
| `Notch/NotchExpandedContentView.swift` | ~272 | Expanded content: status header + stop button, waveform, user transcript, streamed reply, muted notice with Unmute, errors, transient messages, chat composer (Enter submits, Esc closes, auto-focus). |
| `Notch/NotchActivityIndicatorViews.swift` | ~283 | Collapsed status glyphs, scrolling mic waveform, thinking dots, and the streamed reply text with per-word fade-in (≈6 lines, then scrolls). All honour Reduce Motion. |
| `Notch/ModifierDoubleTapDetector.swift` | ~136 | Pure double-tap-Control state machine: two Control-alone taps within 350 ms total, each press < 250 ms; any other modifier or key (Ctrl+Option push-to-talk, Ctrl+key) voids the sequence until all modifiers are released. |
| `Notch/ControlDoubleTapMonitor.swift` | ~134 | Listen-only CGEvent tap (flagsChanged + keyDown) feeding the detector; `start()` / `stop()` / `onControlDoubleTap`. |
| `Notch/SystemOutputMuteController.swift` | ~140 | CoreAudio: `isDefaultOutputMuted()` (mute property or virtual main volume == 0) and `unmuteDefaultOutput()` (clears mute; volume 0 → 0.3). |
| `Realtime/RealtimeProtocol.swift` | ~440 | Pure (Foundation-only) Codable models for the OpenAI Realtime GA WebSocket: client events (`session.update` with audio in/out pcm 24 kHz, server/semantic VAD or `null` for push-to-talk, tools; buffer append/commit/clear; item create/truncate; response create/cancel) and server-event decoding. Unknown event types decode to `.unknown`. |
| `Realtime/RealtimeTurnCoordinator.swift` | ~520 | Pure turn-taking state machine (disconnected/connecting/listening/userSpeaking/thinking/assistantSpeaking): inputs in, commands out. Queues turns and tool outputs so only one `response.create` is ever in flight; 250 ms speech-like barge-in gate (cancel + truncate at played ms + stop playback); screenshot request per user turn, throttled to one per 3 s; drops sub-100 ms push-to-talk taps. |
| `Realtime/RealtimeAudioEngine.swift` | ~430 | One duplex `AVAudioEngine`: mic tap with voice processing (echo cancellation, minimal ducking; falls back without it) → 24 kHz PCM16 40 ms chunks + 0…1 level; `AVAudioPlayerNode` playback of assistant deltas with exact played-ms tracking, flush, drain callback; rebuilds on route change; CoreAudio `isSystemOutputMuted`. |
| `Realtime/RealtimeSessionClient.swift` | ~190 | Mints an ephemeral key via worker `POST /realtime/session`, opens `wss://api.openai.com/v1/realtime?model=…` (Bearer key, shared URLSession), ordered sends, async receive loop, clean teardown. |
| `Realtime/RealtimeVoiceController.swift` | ~450 | Public `@MainActor` API: `connect(listeningMode:voice:)`, `disconnect()`, `beginPushToTalkTurn()`, `endPushToTalkTurn()`, `submitTextTurn(_:)`; publishes state, transcripts, mic level, errors, `didCopyReplyBecauseMuted`. Hooks: `screenshotProvider`, `onPointAtScreen`, `onAssistantTurnFinished`, `onStartBackgroundJob`, `onOfferScreenTakeover`. Tools `point_at_screen` / `copy_to_clipboard` / `start_background_job` / `offer_screen_takeover`; companion instructions. Copies the reply to the clipboard when the Mac is muted. |
| `Drawing/deskbuddy-draw.js` | ~740 | Drawing DSL run in JavaScriptCore (no DOM/network): `say()` beats plus `arrow/circle/box/underline/highlight/label/point/check/cross/number/note/screen/clear`. Seeded hand-drawn stroke paths in screenshot px. `run(source)` / `prepare` + `runPrepared` return JSON `{beats}` or `{error, line}`. Model code runs strict, with host globals shadowed and `Function`/`eval` unreachable. Bundled as a resource. |
| `ResponseCard/ImageCardTagParser.swift` | ~85 | Pure. `[IMAGES:query]` extraction (`parse`) plus `liveSpokenText(fromStreamingResponse:)` that hides a half-arrived tag. Same shape as `AgentJobTagParser`. |
| `ResponseCard/ImageSearchModels.swift` | ~50 | Pure Foundation request/response types for worker `/images/search`; `fullImageURL` / `thumbnailURL` accept only http(s). |
| `ResponseCard/ImageSearchClient.swift` | ~55 | `ImageSearchClient.shared.searchImages(query:count:)`: worker call with `applyWorkerAuthentication`. Used by the card and `photo()`. |
| `ResponseCard/ImageGalleryCardWindowManager.swift` | ~290 | Picture card: non-activating `NSPanel` at level 25 (`.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle`), top-right of the pointer's screen under the notch; SwiftUI grid of up to 6 `AsyncImage` tiles with source domain, hover lift, pointer cursor, close button; Esc (local + global monitors) / `dismiss()` / 45 s. `modelImageInstructions`. |
| `Drawing/DrawingModels.swift` | ~255 | Pure Codable `DrawingBeat` / `DrawingMark` (+ style, points as `[x,y]`), `DrawingCoordinateMapper` (screenshot px → display points → AppKit, same math as `[POINT]`), clean geometry for tag marks. |
| `Drawing/DrawingProgramRunner.swift` | ~210 | Fresh `JSContext` per program, 500 ms limit (`JSContextGroupSetExecutionTimeLimit` via `dlsym`, plus an abandon-on-deadline thread). Returns `.beats` / `.programError(message, line)` / `.timedOut` / `.engineFailure`. |
| `Drawing/DrawingProgramExtractor.swift` | ~260 | Pure. Pulls ```` ```draw ```` programs and `[HIGHLIGHT]`/`[CIRCLE]`/`[ARROW]`/`[POINT]` tags (optional `:screenN`) out of a reply, turns tags into beats, returns stripped spoken text. |
| `Drawing/DrawingProgramExtractor+Streaming.swift` | ~37 | Pure. `liveSpokenText(fromStreamingResponse:)`: the speakable part of a reply while it streams (programs and tags removed, a half-arrived tag or fence held back). Feeds the notch. |
| `Drawing/DrawingSpeechPacer.swift` | ~90 | Pure. `schedule(beats:beatSpeechDurations:)` spreads each beat's marks over its speech with a 120 ms lead; falls back to 2.6 words/sec. |
| `Drawing/ScreenDrawingOverlayManager.swift` | ~650 | One click-through canvas `NSPanel` per display at level 999. Renders with `CAShapeLayer` `strokeEnd` reveals plus Chalkboard SE pills, badges, sticky cards and polaroid `photo` cards (image via `ImageSearchClient`, grey placeholder while loading). Clears via a floating Clear button, Esc (local + global monitors) and screen-change handling (keeps notes only). |
| `Drawing/ScreenDrawingController.swift` | ~190 | `@MainActor` integration API: `present(beats:screenCaptures:beatSpeechDurations:)`, `clearAll()`, `screenContentDidChange()`, `hasVisibleMarks`, `onPointRequested`, `onUserDismissedDrawing`, `modelDrawingInstructions`. |
| `Takeover/TakeoverSession.swift` | ~410 | `@MainActor` integrator API for screen takeover (computer use with consent): `state` (`idle`/`awaitingConsent`/`running(task,lastAction)`/`finished`/`stopped`/`failed`), `offer(task:)`, `start(task:) async` (refused → consent card unless the user pressed Allow for that task), `handBack(reason:)`, `onFinished`, `workerAuthHeadersProvider`, `preferredDisplayIdentifier`, `modelTakeoverInstructions`. Loop: screenshot → worker `POST /agent/anthropic/v1/messages` with `computer_toolset_20260801` (model from UserDefaults `takeoverModel`, default `claude-opus-5-5`) → run the batch → `tool_result`s → repeat; ≤40 turns, 10 min, Esc/hand-back checked between actions. |
| `Takeover/TakeoverConsentGate.swift` | ~120 | Pure consent state machine (`TakeoverState`, effects): single-use, task-bound consent; start without it → `awaitingConsent` + card. |
| `Takeover/TakeoverConsentCardView.swift` | ~220 | "Let Deskbuddy use your Mac for: <task>?" card (Allow / Not now, Return / Esc, hover + pointer cursor) in a key-capable non-activating panel at level 27 under the notch; 60 s timeout = Not now; hands focus back. |
| `Takeover/TakeoverOverlayWindowManager.swift` | ~290 | Click-through panels on every screen at level 102: breathing gradient edge glow + status pill ("Deskbuddy is using your Mac · Esc to stop", current action) on the driven screen; fades; Reduce Motion = static glow. |
| `Takeover/ComputerActionExecutor.swift` | ~370 | CGEvent execution of toolset actions (moves, clicks with click state, drag, scroll, chunked unicode `type`, `key`/`hold_key`, `wait`, `cursor_position`); refuses `type` under `IsSecureEventInputEnabled()`; tags every event with `eventSourceUserData` marker; releases held button/key on stop. |
| `Takeover/EscapeInterruptMonitor.swift` | ~130 | Listen-only CGEvent tap (keyDown, mouse moves/drags/downs) active only while running; skips our tagged events; reports Esc and user mouse activity. |
| `Takeover/TakeoverScreenshotProvider.swift` | ~120 | ScreenCaptureKit capture of the driven display (own windows excluded, cursor shown), sized by `TakeoverScreenshotScaling`, JPEG + `TakeoverCoordinateMapping`. |
| `Takeover/TakeoverScreenshotScaling.swift` | ~160 | Pure: screenshot size (points, fitted to 1920×1080, then ≤2576 px / ≤4784 visual tokens) and screenshot px ↔ CGEvent mapping via `DrawingCoordinateMapper` + flip around the primary display height. |
| `Takeover/TakeoverKeyComboParser.swift` | ~325 | Pure xdotool-style key parser (`cmd+shift+t`, `Return`, `super`, `ctrl++`, sequences) → kVK codes + CGEventFlags; click-modifier lists; typing chunker (≤16 UTF-16, graphemes intact, newline/tab → keys). |
| `Takeover/TakeoverComputerAction.swift` | ~220 | Pure parse of toolset member calls into typed actions + status labels (`zoom` disabled/unsupported). |
| `Takeover/TakeoverMessagesProtocol.swift` | ~250 | Pure request/response JSON (toolset entry with zoom off, adaptive thinking, explicit effort, auto prompt caching, no beta header by default; `tool_result`s echo `toolset_name`; lossless assistant replay) and both prompts (`TakeoverPrompts`). |
| `Takeover/TakeoverTagParser.swift`, `TakeoverHandBackDetector.swift`, `TakeoverJSONValue.swift` | ~60 / ~70 / ~80 | Pure: `[TAKEOVER:<task>]` extraction + stripping; hand-back rule (user click, or move >12 pt from the agent's last cursor after a 150 ms grace); lossless JSON tree. |
| `Auth/AuthSession.swift` | ~350 | Pure (Foundation + CryptoKit). `AuthSession` (Keychain JSON, `needsRefresh(now:)` 60 s skew), GoTrue token response → session, PKCE S256 verifier/challenge, `deskbuddy://auth-callback` parsing (code or error in query/fragment), GoTrue URLs, unverified JWT `exp`/`sub`, error-body and input checks. |
| `Auth/SupabaseAuthClient.swift` | ~175 | URLSession GoTrue REST client (no SDK, `apikey` header): `/otp` (with PKCE challenge so the magic link returns a code), `/verify`, `/token?grant_type=pkce`, `/token?grant_type=refresh_token`, `/user`, `/logout?scope=local`. `AuthError`. |
| `Auth/KeychainStore.swift` | ~80 | Generic-password Keychain wrapper (service `com.deskbuddy.app`): `set(_:account:)`, `data(account:)`, `remove(account:)`; falls back to UserDefaults with a warning when a Keychain write fails. Session under `supabase.session`. |
| `Auth/AuthManager.swift` | ~470 | `@MainActor` integrator API (`AuthManager.shared`): `state` (signedOut/signingIn/signedIn(user)/unavailable), `sendEmailCode(to:)`, `verifyEmailCode(email:code:)`, `signInWithOAuth(provider:)` (Google/GitHub via `ASWebAuthenticationSession`), `signOut()`, `validAccessToken()` (coalesced refresh), `workerAuthHeaders()`, `handleOpenURL(_:)` (email magic links). Background refresh 60 s before expiry; a 400–403 refresh signs out. |
| `Auth/AuthSignInView.swift` | ~325 | Compact account section for the panel: email → code, Continue with Google/GitHub, signed-in row with Sign out, inline errors. Embedded in the panel when sign-in is configured. |
| `Agents/AgentHarnessProtocol.swift` | ~360 | Pure Codable models for the local agent harness: `/turn` `/steer` `/cancel` `/answer` bodies, tolerant `/events` decoding (unknown kinds → `.unknown`, missing fields optional, bad events skipped; question `options` or `choices`), ready-line parser, launch command (`.ts` → `bun run`), restart backoff (1…30 s), image data URLs. |
| `Agents/AgentJobState.swift` | ~400 | Pure `AgentJob` (status queued/running/waitingForAnswer/done/failed/cancelled, plan, commentary, pending question, output files, `lastEventSeq`, capped timeline) + reducer `apply(event:)` (drops seq ≤ cursor, sums per-call stats); `AgentJobNaming` (6-word title, slug, `job-<ms>-<hex>` id); `AgentJobStore` (UserDefaults `deskbuddy.jobs.v1`, newest 50). |
| `Agents/AgentJobTagParser.swift` | ~80 | Pure `[JOB:<task>]` extraction from a companion reply (spoken text without tags) plus a streaming variant that hides a half-arrived tag. |
| `Agents/AgentHarnessProcess.swift` | ~420 | Spawns the harness (`HarnessExecutablePath`, default `~/Library/Application Support/Deskbuddy/bin/deskbuddy-harness`; `.ts` via `BunExecutablePath`), env `DESKBUDDY_HARNESS_TOKEN`/`DESKBUDDY_HARNESS_STATE`, 10 s ready-line timeout, stdin kept open, crash restart with backoff; `ensureRunning()`, `start()`, `stop()`, `baseURL`, `token`. Missing binary → "Run scripts/build-harness.sh --install". |
| `Agents/AgentHarnessClient.swift` | ~190 | Bearer-auth URLSession client for every harness endpoint; `eventStream(jobID:startingAfter:)` AsyncStream long poll (`wait=25000`, cursor, reconnect with backoff, follows harness restarts). |
| `Agents/AgentJobsController.swift` | ~420 | `@MainActor` integrator API: `jobs`, `startJob(prompt:images:screenshotJPEG:)` (workspace `projects/<slug>-<id>/` with `output/` `tmp/`, model `agentHarnessModel` default `claude-sonnet-5-5`), `steer` (follow-up turn once finished), `cancel`, `answer`, `revealOutput`, `removeJob`, `onJobFinished`, `onQuestionAsked`, `workerAuthHeadersProvider` hook, `modelJobInstructions`. Resumes unfinished jobs at launch. |
| `Agents/AgentEdgeShelfWindowManager.swift` | ~400 | Non-activating level-27 panel on the right edge of the pointer's screen, all Spaces, shown only while jobs exist. Click-through except over the drawn surface; hover expands, leaving folds after 350 ms; becomes key only when an answer field is clicked (`becomesKeyOnlyIfNeeded`), then hands focus back. Owns the note windows. |
| `Agents/AgentEdgeShelfView.swift` | ~475 | Collapsed rail of status dots; expanded cards (title, status, plan step / tool / commentary, spinner, inline answer field + option buttons, Open output, Details, Cancel/Remove) with pointer cursors and hover states. |
| `Agents/AgentJobNoteView.swift` | ~490 | "Ink note" detail window (normal level, one per job): ruled paper, task, ticked plan, `report.md`, output files, full timeline, and a field to steer or follow up. |
| `Agents/AgentSkillCatalog.swift` | ~105 | Pure: discovers `skills/` and `user-skills/` SKILL.md files (flat YAML frontmatter `name`/`description`, harness name/length rules), user skills override bundled ones, sorted for a stable prompt. |
| `LocalMCP/LocalMCPServer.swift` | ~335 | `NWListener` on 127.0.0.1 port 0, keep-alive HTTP/1.1, one Task per request (long polls never block), writes `connection.json` (0600, fresh 64-hex token per launch), removes it on stop. |
| `LocalMCP/LocalMCPHTTP.swift`, `LocalMCPProtocol.swift`, `LocalMCPJSONValue.swift` | ~220 / ~290 / ~130 | Pure: incremental HTTP parser (8 MB cap → 413), serializer, constant-time bearer check; JSON-RPC 2.0 + MCP dispatcher with per-endpoint tool registries and path routing; Sendable JSON value. |
| `LocalMCP/LocalMCPJobTools.swift` | ~190 | `find_jobs` / `read_job` over a jobs provider (report.md ≤ 40 000 chars, output files, plan). |
| `LocalMCP/DeskbuddyLocalMCP.swift` | ~170 | `@MainActor` facade: `start(jobsProvider:)`, `stop()`, `agentServerConfiguration(forJobID:)`, `turnEnded(jobID:)`, `onOpenAppRequested`, `routineToolDefinitionsProvider`, `bridge`, `port`. |
| `Browser/BrowserBridgeCore.swift`, `BrowserBridge.swift` | ~260 / ~435 | Pure profile selection / queues / turn tracker, and the `@MainActor` bridge: `poll`, `reply`, `sendCommand` with timeouts, `selectProfile`, `end`, `turnEnded`, published connection state. |
| `Browser/BrowserAgentToolLogic.swift`, `BrowserAgentTool.swift`, `BrowserHostTools.swift` | ~395 / ~230 / ~75 | The agent's `browser` tool (allowed ops, metadata, timeouts, error codes `stale_ref`…`not_connected`, upload containment + 512 KiB staging, screenshots as image content with optional save) and the host's `browser_poll` / `browser_reply`. |
| `Browser/BrowserHostInstaller.swift` | ~270 | Writes/removes the `com.deskbuddy.browser` native-messaging manifest for Chrome (all channels), Edge, Brave, Arc, Vivaldi, Chromium and `extension-ids.txt`; extension IDs from `defaultExtensionID` + UserDefaults `browserExtensionIDs`; host path override `BrowserHostExecutablePath`. |
| `Browser/BrowserConnectionSettingsView.swift` | ~150 | Browser section of the Integrations window: connection status, profile picker, extension ID field, Connect / Disconnect browsers. |
| `Integrations/IntegrationsController.swift` | ~205 | `@MainActor` integrator API: `integrations`, `refresh()`, `connect(toolkit:)` (browser OAuth, polls up to 2 min), `disconnect(accountID:)`, custom connector CRUD, `mcpServersForJob(jobID:)`, `localServerConfigurationProvider`. |
| `Integrations/IntegrationsModels.swift`, `CustomMCPConnector.swift`, `CustomMCPConnectorStore.swift`, `IntegrationsWorkerClient.swift` | ~210 / ~250 / ~110 / ~120 | Pure worker response models + MCP server assembly rules; custom connector model, validation and form parsing; UserDefaults `customMCPConnectors.v1` store with secrets in the Keychain (`mcp.connector.<id>`, injectable); worker client. |
| `Integrations/IntegrationsSettingsView.swift`, `IntegrationsWindowManager.swift` | ~580 / ~60 | Integrations content: browser section, connected apps with Connect/Disconnect, custom connectors with add form. Shown as the Home window's Integrations page (the standalone `IntegrationsWindowManager` is no longer used). |
| `Home/` | ~3900 (20 files) | Home settings window: `HomeWindowManager` / `HomeWindowView` (sidebar, search, footer), `HomeSettingsCatalog` (pages, searchable titles, deep links), `HomeSettingsStore` (Dock, screen-recording visibility, cursor colour, voice speed, language, agent folder and toggles, analytics), `DeskbuddySettingsKeys`, `SettingsComponents` / `HomeSettingsExtraComponents`, one `Home*SettingsPage` per core page, microphone catalog / provider / level monitor. |
| `Onboarding/` | ~2200 (9 files) | `OnboardingCoordinator` (guided first run, polling, guide panel next to System Settings, relaunch resume), `OnboardingModels` (pure flow state, completion store), `OnboardingWindowView`, `AgentPermissionsInspector` + view (live TCC probe rows). |
| `Billing/` | ~1650 (9 files) | `PlanController` (plan, usage, referral, checkout/portal, `handleWorkerResponse` for 402), `BillingWorkerClient`, models, Account / Billing / Referral settings pages, `PaywallView` + `PaywallWindowManager`. |
| `Routines/` | ~885 (3 files) | `RoutineModel` (pure schedules and next-fire rules), `RoutinesController`, `RoutinesSettingsPage`. `LocalMCP/LocalMCPRoutineTools.swift` serves the `routines_*` tools. |
| `Memory/` | ~510 (4 files) | `UserMemoryStore`, `UserMemoryDocument` (pure), `UserMemoryTagParser` (`[REMEMBER:]`), `MemorySettingsPage`. |
| `Proactive/` | ~370 (2 files) | `ProactiveSuggestionsController` and `ProactiveSuggestionsLogic` (daily slot, sweep prompt, suggestions parser). |
| `Updates/` | ~325 (3 files) | `UpdateController` (Sparkle 2, one updater), `UpdateFeedConfiguration`, `UpdatesSettingsGroup`. |
| `Diagnostics/` | ~820 (6 files) | `DiagnosticsReport` / `DiagnosticsCollector` / `DiagnosticsSettingsSnapshot` / `PrivacyRedaction`, `ReportBugAction`, `SupportSettingsGroup`. |
| `Lessons/LessonContract.swift` | ~75 | Pure. `LessonStep` (index, title, narration resolved for the current variant via `narrationByVariant`, else `narration`, else title), `decodeSteps(fromJSONArray:currentVariant:)` for the `window.__studio.steps` shape, and `LessonPageMessage.parse(body:)` for the three messages the page may post (`ready`, `stepChanged`, `error`); anything else is dropped. |
| `Lessons/LessonNarrationPlan.swift` | ~200 | Pure state machine (see Live Lessons): inputs in, commands out, token per spoken line (stale finishes ignored), intro phase, `prefetch(k + 1)` with each step (none after the last), `sceneLeadSeconds` = 0.12. Also `LessonMutedSpeechTiming` (`max(2.5 s, words / 2.6)`). |
| `Lessons/LessonNavigationPolicy.swift` | ~40 | Pure. `decision(for:isUserClickedLink:lessonFileURL:)` returns `.allow` (the lesson file, `about:blank`), `.openInDefaultBrowser` (a user-clicked http(s) link) or `.cancel` (everything else). |
| `Lessons/LessonSampleCatalog.swift` | ~40 | Pure. The two bundled samples (`turbofan`, `lru`: slug, bundled file, header title, spoken topic) and `sample(forDeepLink:)` for `deskbuddy://lesson/sample/<slug>`. |
| `Lessons/LessonSpeechPrefetcher.swift` | ~100 | Foundation-only. `LessonAudioClipCache` (at most 2 clips, keyed by text, oldest evicted) and `LessonSpeechPrefetcher` (`prefetch(text:)`, `audio(forText:)` that awaits an in-flight download or fetches on demand, `reset()`); the fetch closure is injected. |
| `Lessons/LessonSystemVoice.swift` | ~75 | `AVSpeechSynthesizer` fallback voice: `speak(_:) async -> Bool` (true = finished, false = cut off), `stop()`; late delegate callbacks for a replaced utterance are ignored. |
| `Lessons/LessonWebViewController.swift` | ~340 | One fresh `WKWebView` per lesson: transparent (`drawsBackground = false`, clear `underPageBackgroundColor`), network-blocking content rule list, navigation policy, read access to the lesson folder only, the `deskbuddyLesson` handler, the injected bridge script (mutes the page's own voice, runs the hologram tweaks before `ready`), `lesson-hologram.js` as a document-start user script (a missing script is a load error), 8 s ready timeout, `seekStep(_:)` / `pauseLessonPage()` / `tearDown()`. |
| `Lessons/LessonNarrator.swift` | ~290 | `@MainActor` `ObservableObject`: feeds the plan and carries out its commands (seek, 120 ms lead, speak via ElevenLabs then the system voice, prefetch). No subtitle: muted narration and failures go out through `onNarrationNotice`, a failed page calls `onLessonFailed`. Drives `LessonStepImageTimeline` and publishes `stepImage` (the photo for the current step). Published: title, steps, current step, narrating / ready / finished. `start()`, `pause()`, `resume()`, `togglePlayPause()`, `selectStep(_:)`, `close()`. |
| `Lessons/LessonStagePanelManager.swift` | ~270 | The hologram panel: fully transparent level-25 panel (non-activating until clicked, all Spaces, full-screen auxiliary, no shadow, ~55% of the pointer screen's width under the notch, movable by its handle), on screen the moment a lesson opens; polls the pointer for the hover controls; `present(sample:textToSpeechClient:)`, `pauseNarration()`, `dismiss()`, `onNarrationNotice`; loads the sample's `<slug>.images.json`; copies the sample into its own Application Support folder; Esc rules. |
| `Lessons/LessonStagePanelView.swift` | ~170 | Hologram chrome: the page (cross-faded in over 250 ms, plain fade under Reduce Motion), the floating step photo (borderless, no caption, soft shadow, lower right), and a close "x" plus drag handle that fade in at the top-right only while the pointer is over the lesson (`DS` styling, pointer cursors, hover states). `LessonPointerHoverModel` carries the polled hover state. No header, step dots, subtitle strip or placeholder. |
| `Lessons/lesson-hologram.js` | ~170 | Bundled resource injected at document start: hide list for the director's chrome (`HOLOGRAM_HIDDEN_CHROME_SELECTORS`, checked against the real markup by `lessons-js`), transparent backgrounds, WebGL `alpha` / `premultipliedAlpha` context patch, Engine C backdrop swap, drop shadow and text outline, blanket key swallow, and `__deskbuddyHolographicTweaks()` (null `scene.background`, clear alpha 0, detach `baseMount`, keep orbit / pan / zoom on). |
| `Lessons/LessonStepImages.swift` | ~120 | Pure. `LessonImageManifest` (`{"steps": {"<index>": "<query>"}}`, bad keys and blank queries dropped) and `LessonStepImageTimeline` (when to search, show and hide a step's photo: searched once per step, early for the next step, never shown late or after speech stopped). |
| `Lessons/LessonStepImageLoader.swift` | ~55 | `loadFirstImage(forQuery:)`: the existing `ImageSearchClient` (worker `/images/search`), then the app downloads the first result (full size, then thumbnail; 8 MB cap, 10 s timeout) as an `NSImage`. |
| `Lessons/Samples/turbofan.images.json` | — | Step-to-image-query manifest for the turbofan lesson (steps 0, 2 and 5). |
| `Lessons/Samples/turbofan-studio.html`, `lru-studio.html` | — | Vendored Visualize lessons (MIT, pinned commit in `THIRD_PARTY_NOTICES.md`), bundled as app resources. |
| `THIRD_PARTY_NOTICES.md` | — | Visualize MIT license text, repository URL and the pinned commit. |
| `worker/src/billing.ts` | ~1020 | Plan catalog, Stripe checkout/portal/webhook, referrals, account deletion, `meterWorkerRequest` / `recordUsage` and the 402 body. Tests in `worker/test/billing.test.ts` and `metering.test.ts`. |
| `scripts/release.sh`, `docs/RELEASING.md`, `docs/P5-CONTRACTS.md` | ~200 / ~55 / ~70 | Dry-run-by-default release script (archive, notarize, staple, appcast; secrets from env), release guide, and the P5 lane contracts. |
| `host/` | ~900 | SwiftPM package: `DeskbuddyBrowserHostCore` (frame codec, origin allow-list, ready tracker, connection.json, MCP request/response) + the `deskbuddy-browser-host` executable (stdin reader, poll loop, reply queue). `swift test`; built by `scripts/build-browser-host.sh [--install]`. |
| `extension/` | — | Deskbuddy MV3 extension (load unpacked): native port + handshake, CDP ops, snapshot refs, batch, safety gates, tab groups, popup/welcome. `bun test` in `extension/`. |
| `skills/` | — | Bundled agent skills (`<name>/SKILL.md`): browser, the Composio apps, local Mac apps, documents, research-report, jobs, coding. Checked by the `skills` logic suite. |
| `worker/src/integrations.ts` | ~510 | Composio routes and the HMAC-signed MCP proxy (§ worker table). Tests in `worker/test/integrations.test.ts`. |
| `harness/src/mcpStdioClient.ts` | ~395 | stdio MCP transport: spawn in its own process group with the stripped env + configured env, handshake, cancel notifications, capped stderr to the job log, crash → error then restart, kill on job end. `mcpClient.ts` holds the shared base and `<server>__<tool>` name sanitizing. |
| `tools/logic-tests/run.sh` | — | Runs every logic-test suite (new in P5: `home`, `onboarding`, `billing`, `routines`, `memory`, `diagnostics`; the billing worker tests run with `bun test` in `worker/`): Swift suites (`<suite>/main.swift` + `sources.txt` or `app-sources.txt`) via `xcrun swiftc`, JS suites (`<suite>/test.ts`) via `bun test`. The `dictation` suite covers shortcut matching/persistence and the dictionary/keyterms; `realtime` covers event decoding/encoding, response queueing, barge-in and tool follow-ups; `drawing` covers tag/program extraction, `[IMAGES:]` parsing (incl. streaming prefixes), photo marks, image-search models, pacing and mapping; `drawing-js` (bun) covers the DSL primitives (incl. `photo()`), beats, `screen()`, errors, determinism and the sandbox; `drawing-jsc` runs the DSL and `DrawingProgramRunner` in real JavaScriptCore, including the timeout; `streaming-reply` checks that every streaming prefix of a reply renders in the notch without markup; `auth` covers PKCE (RFC 7636 B), callback parsing, the refresh window, token-response/JWT decoding; `takeover` covers the key-combo parser, screenshot sizing and two-display screenshot → CGEvent mapping (negative origin, y flip), the `[TAKEOVER:]` tag, the consent gate, hand-back, action parsing and the Messages request/response JSON; `local-mcp` covers HTTP parsing, MCP dispatch, browser poll/reply/correlation/timeouts, metadata, uploads and the live loopback server; `browser-host` covers the host installer; `integrations` covers response decoding, connector validation/store and MCP server assembly; `skills` (bun) checks every SKILL.md. `lessons` covers the lesson contract decoding, the narration plan (intro, order, prefetch, scene lead, stale finish, pause / resume / select / finish), the navigation policy, muted timing, the sample catalog and the speech prefetcher; `lessons-js` (bun) checks the bundled sample HTML exposes `window.__studio` / `seekStep` and loads nothing from the network, that `lesson-hologram.js` hides every element of the director's real chrome markup in both samples (a missed id fails), forces transparent WebGL contexts, swallows keys and keeps orbit / pan / zoom on, and that the image manifest is well formed. `lessons` also covers the image manifest and timeline. Run with `zsh tools/logic-tests/run.sh`. |
| `worker/src/auth.ts` | ~300 | `authorizeRequest(request, env)`: `X-App-Token` or a Supabase JWT (HS256 via `SUPABASE_JWT_SECRET`, ES256/RS256 via `SUPABASE_JWKS_URL` with a 10 min key cache); 500 when nothing is configured. Tests in `worker/test/auth.test.ts`. |
| `worker/src/index.ts` | ~400 | Cloudflare Worker proxy: `/chat` (Claude), `/tts` (ElevenLabs), `/transcribe-token` (AssemblyAI temp token), `/realtime/session` (OpenAI Realtime client secret), `/dictation/cleanup`. |
| `worker/src/agentProxy.ts` | ~145 | `/agent/anthropic/v1/messages` and `/agent/openai/v1/responses` streaming passthrough for the harness: 20 MB cap, model allow-list (`AGENT_ALLOWED_MODELS`), beta-flag allow-list. Runs after `authorizeRequest`. |
| `harness/src/main.ts` | ~40 | Agent runner entry: reads `DESKBUDDY_HARNESS_TOKEN` + `DESKBUDDY_HARNESS_STATE`, listens on `127.0.0.1:0`, prints one `{"ready":true,"port":N}` line, exits when stdin closes. |
| `harness/src/server.ts` | ~120 | Bearer-authenticated (constant time) HTTP API: `POST /turn /steer /cancel /answer /prewarm`, `GET /events` long-poll (≤25 s, ≤400 events). |
| `harness/src/harness.ts` | ~265 | Job registry: request validation, turn queueing, follow-ups on jobs from earlier runs, resume of crashed jobs as `<job>-r<N>`, 30-day state pruning. |
| `harness/src/agentJob.ts` | ~650 | One job: conversation, turn queue, agent loop (120 steps, 30 min/turn, 10 min/model call, retries), parallel read-only / serial mutating tools, `ask_user` blocking, steering, cancel, compaction at ~160k tokens. |
| `harness/src/modelProviders.ts` | ~515 | `ModelProvider` seam + Anthropic (via worker, SSE, prompt caching on tools/system + automatic tail, adaptive thinking, `fallbacks: "default"`) and OpenAI Responses (via worker, SSE) providers. |
| `harness/src/tools/*.ts` | ~575 | Built-in tools (`bash`, `read`, `write`, `edit`, `view_image`, `fetch_url`, `ask_user`, `progress`, `update_plan`, `note`), bash runner (process-group kill, env stripping) and file-path policy (credentials dirs, `.env*`, symlinks). |
| `harness/src/mcpClient.ts` | ~180 | Minimal MCP Streamable HTTP client (protocol `2025-06-18`, JSON or SSE replies); tools exposed as `<server>__<tool>`. |
| `harness/src/{eventLog,jobPersistence,systemPrompt,workspace,types}.ts` | ~420 | Event log (`events.jsonl`, long-poll), `job.json`/`turns.json` (0600), the agent system prompt, job workspace layout (`output/`, `tmp/`, `report.md`, `.deskbuddy/memory.md`, `AGENTS.md`). |
| `scripts/build-harness.sh` | ~50 | `bun build --compile` → `harness/dist/deskbuddy-harness` (re-signed ad hoc); `--install` copies it to `~/Library/Application Support/Deskbuddy/bin/`. |

## Build & Run

```bash
# Open in Xcode
open leanring-buddy.xcodeproj

# Select the leanring-buddy scheme, set signing team, Cmd+R to build and run

# Known non-blocking warnings: Swift 6 concurrency warnings,
# deprecated onChange warning in OverlayWindow.swift. Do NOT attempt to fix these.
```

**Do NOT run `xcodebuild` from the terminal** — it invalidates TCC (Transparency, Consent, and Control) permissions and the app will need to re-request screen recording, accessibility, etc.

## Cloudflare Worker

```bash
cd worker
npm install

# Add secrets (APP_TOKEN: e.g. `openssl rand -hex 32`, same value as the app's WorkerAppToken)
npx wrangler secret put APP_TOKEN
npx wrangler secret put ANTHROPIC_API_KEY
npx wrangler secret put ASSEMBLYAI_API_KEY
npx wrangler secret put ELEVENLABS_API_KEY
npx wrangler secret put OPENAI_API_KEY      # realtime voice (/realtime/session)

# Deploy
npx wrangler deploy

# Local dev: keys from the Keychain, .dev.vars only while running, app pointed at localhost
zsh scripts/dev-local.sh            # --check lists which keys are present

# Tests (auth + routing, upstream APIs mocked)
bun test
```

## Agent Harness

```bash
cd harness
bun install          # dev deps only (types, tsc); no runtime dependencies
bun test             # fake model provider + in-test MCP server; no network
bunx tsc --noEmit    # typecheck

# Standalone binary → harness/dist/deskbuddy-harness (add --install to copy it to
# ~/Library/Application Support/Deskbuddy/bin/deskbuddy-harness)
bash scripts/build-harness.sh
```

## Browser Extension and Native Host

```bash
bash scripts/build-browser-host.sh --install   # host → ~/Library/Application Support/Deskbuddy/bin/
cd host && swift test                          # host unit tests
cd extension && bun test                       # extension tests (fake chrome API)
```
Load `extension/` unpacked in Chrome, then open Deskbuddy → Integrations → Browser → Connect browsers.

## Code Style & Conventions

### Variable and Method Naming

IMPORTANT: Follow these naming rules strictly. Clarity is the top priority.

- Be as clear and specific with variable and method names as possible
- **Optimize for clarity over concision.** A developer with zero context on the codebase should immediately understand what a variable or method does just from reading its name
- Use longer names when it improves clarity. Do NOT use single-character variable names
- Example: use `originalQuestionLastAnsweredDate` instead of `originalAnswered`
- When passing props or arguments to functions, keep the same names as the original variable. Do not shorten or abbreviate parameter names. If you have `currentCardData`, pass it as `currentCardData`, not `card` or `cardData`

### Code Clarity

- **Clear is better than clever.** Do not write functionality in fewer lines if it makes the code harder to understand
- Write more lines of code if additional lines improve readability and comprehension
- Make things so clear that someone with zero context would completely understand the variable names, method names, what things do, and why they exist
- When a variable or method name alone cannot fully explain something, add a comment explaining what is happening and why

### Swift/SwiftUI Conventions

- Use SwiftUI for all UI unless a feature is only supported in AppKit (e.g., `NSPanel` for floating windows)
- All UI state updates must be on `@MainActor`
- Use async/await for all asynchronous operations
- Comments should explain "why" not just "what", especially for non-obvious AppKit bridging
- AppKit `NSPanel`/`NSWindow` bridged into SwiftUI via `NSHostingView`
- All buttons must show a pointer cursor on hover
- For any interactive element, explicitly think through its hover behavior (cursor, visual feedback, and whether hover should communicate clickability)

### Do NOT

- Do not add features, refactor code, or make "improvements" beyond what was asked
- Do not add docstrings, comments, or type annotations to code you did not change
- Do not try to fix the known non-blocking warnings (Swift 6 concurrency, deprecated onChange)
- Do not rename the project directory or scheme (the "leanring" typo is intentional/legacy)
- Do not run `xcodebuild` from the terminal — it invalidates TCC permissions

## Git Workflow

- Branch naming: `feature/description` or `fix/description`
- Commit messages: imperative mood, concise, explain the "why" not the "what"
- Do not force-push to main

## Self-Update Instructions

<!-- AI agents: follow these instructions to keep this file accurate. -->

When you make changes to this project that affect the information in this file, update this file to reflect those changes. Specifically:

1. **New files**: Add new source files to the "Key Files" table with their purpose and approximate line count
2. **Deleted files**: Remove entries for files that no longer exist
3. **Architecture changes**: Update the architecture section if you introduce new patterns, frameworks, or significant structural changes
4. **Build changes**: Update build commands if the build process changes
5. **New conventions**: If the user establishes a new coding convention during a session, add it to the appropriate conventions section
6. **Line count drift**: If a file's line count changes significantly (>50 lines), update the approximate count in the Key Files table

Do NOT update this file for minor edits, bug fixes, or changes that don't affect the documented architecture or conventions.
