# OSS_GAP: from open-source Clicky to a HeyClicky 1.1.7 functional clone

Inputs: `/tmp/claude-501/oss/clicky-main` (MIT, "Copyright (c) 2026 Farza"), `../HeyClicky-REBUILD-SPEC.md`, `../HeyClicky-REA-evidence-report.md`, `../types.txt`.
Labels: **[O]** observed in OSS source or in the commercial bundle, **[I]** inferred, **[R]** recommendation.

Key finding up front: the OSS repo is a direct ancestor of the commercial app. **[O]** Its app target has `DEVELOPMENT_TEAM = 2UDAY4J48G`, the same team that signs HeyClicky 1.1.7. 13 OSS type names survive in the 1.1.7 binary (`CompanionManager`, `OverlayWindowManager`, `BlueCursorView`, `CompanionScreenCaptureUtility`, `BuddyPushToTalkShortcut`, `BuddyTranscriptionProvider`, `BuddyStreamingTranscriptionSession`, `AppleSpeechTranscriptionSession`, `BuddyDictationDraftCallbacks`, `BuddyDictationStartSource`, `ClaudeAPI`, `ClickyAnalytics`, `AppBundleConfiguration`). The commercial bundle also ships OSS assets byte-for-byte: `enter.mp3`, `eshop.mp3`, `steve.jpg` and `codex-add-project.png` (verified identical with `cmp`), plus `ff.m4a`, which is probably `ff.mp3` re-encoded **[I]**. That makes the OSS a sound base. It also means provenance discipline matters (see §5).

---

## 1. The OSS architecture as it stands

### 1.1 Shape
A menu-bar-only app (`LSUIElement=true`) built with SwiftUI and AppKit bridging. It has two kinds of `NSPanel`: a dropdown control panel under an `NSStatusItem`, and one full-screen, click-through, transparent overlay per display that hosts a blue triangle "buddy" cursor. All work runs on `@MainActor` with async/await (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`). The pattern is MVVM with `ObservableObject` and `@Published`, built around one god object, `CompanionManager` (1,026 lines).

### 1.2 Core loop (push-to-talk → screenshot → Claude → TTS → point) [O]
1. **Hotkey**: `GlobalPushToTalkShortcutMonitor` installs a listen-only `CGEvent` tap (`.cgSessionEventTap`, `.flagsChanged/.keyDown/.keyUp`) and re-enables itself on `tapDisabledByTimeout`. It needs Accessibility. `BuddyPushToTalkShortcut.ShortcutOption` offers `shiftFunction`, `controlOption` (the default), `shiftControl`, `controlOptionSpace` and `shiftControlSpace`. A Combine `PassthroughSubject` publishes `.pressed`/`.released` transitions.
2. **Capture audio**: `BuddyDictationManager` (866 lines) runs `AVAudioEngine`. `BuddyPCM16AudioConverter` resamples to PCM16 mono at any target rate (currently 16 kHz). The manager also handles permission checks, contextual keyterms and the audio power level that drives the waveform.
3. **Transcription**: `BuddyTranscriptionProviderFactory` picks a provider from the Info.plist key `VoiceTranscriptionProvider`:
   - **AssemblyAI** (the default): gets a 480 s temporary token from the worker `/transcribe-token`, then opens `wss://streaming.assemblyai.com/v3/ws?sample_rate=16000&encoding=pcm_s16le&format_turns=true&speech_model=u3-rt-pro[&keyterms_prompt=…]`. It assembles the turn-based transcript and finalises it on key-up. One `URLSession` is shared across sessions, on purpose.
   - **OpenAI**: uploads a WAV to `api.openai.com/v1/audio/transcriptions` using `OpenAIAPIKey` **read from Info.plist**, which puts a key in the bundle.
   - **Apple Speech**: on-device `SFSpeechRecognizer` fallback.
4. **Screen capture**: `CompanionScreenCaptureUtility.captureAllScreensAsJPEG()` uses ScreenCaptureKit (`SCScreenshotManager.captureImage`) on every display. It excludes the app's own windows, scales the long edge to 1280, encodes JPEG at quality 0.8, and labels each image ("primary focus" means the cursor's screen) with its pixel size.
5. **LLM**: `ClaudeAPI` POSTs Anthropic Messages JSON to `{worker}/chat` with `stream:true` and `max_tokens:1024`. It parses SSE, warms up TLS, detects the image MIME type, and keeps the last 10 exchanges of history. The default model is `claude-sonnet-4-6`, with Opus 4.6 selectable. The system prompt lives inline in `CompanionManager`.
6. **Pointing**: the model appends `[POINT:x,y:label(:screenN)]` or `[POINT:none]`. `CompanionManager.parsePointingCoordinates` parses it with a regex. The point is then clamped, scaled from screenshot pixels to display points, flipped to AppKit bottom-left coordinates, and offset by the display frame. That sets `detectedElementScreenLocation`. `BlueCursorView` flies a quadratic Bézier arc to the target (tangent rotation, frame-timer driven), streams a speech-bubble label character by character, then flies back.
7. **TTS**: `ElevenLabsTTSClient` POSTs `{text, model_id:"eleven_flash_v2_5", voice_settings}` to `{worker}/tts`. It downloads the whole MP3 and plays it with `AVAudioPlayer`, so playback is not streamed. On error it falls back to `NSSpeechSynthesizer` with a hard-coded "out of credits, DM Farza" line.
8. **Transient mode**: when "Show Clicky" is off, the overlay fades in for one interaction and fades out 1 s after TTS and pointing finish.

### 1.3 Per-file inventory [O]
| File | Lines | Purpose / key types | Fate in clone [R] |
|---|---|---|---|
| `leanring_buddyApp.swift` | 89 | `@main leanring_buddyApp` (Settings-only scene) and `CompanionAppDelegate`: PostHog setup, `MenuBarPanelManager`, `companionManager.start()`, `SMAppService.mainApp.register()` (auto login item, no consent), and Sparkle `SPUStandardUpdaterController` (**start call commented out**) | keep the structure, rewrite as the composition root |
| `CompanionManager.swift` | 1026 | `CompanionVoiceState` (idle/listening/processing/responding) and `CompanionManager`: permission polling (1.5 s), shortcut handling, the response pipeline, POINT parsing, conversation history, onboarding video (Mux HLS), music, a demo-pointing prompt, and email capture to FormSpark | split into `SessionCoordinator`, `ClassicVoicePipeline`, `PointTagParser`, `PermissionCenter` and `OnboardingController` |
| `MenuBarPanelManager.swift` | 243 | `NSStatusItem`, a borderless `KeyablePanel` (NSPanel), click-outside dismissal, a menu-bar icon drawn in code, and `Notification.Name.clickyDismissPanel` | keep as the status-item fallback. The notch becomes the primary surface |
| `CompanionPanelView.swift` | 761 | Panel UI: header, permission rows (accessibility, screen recording, screen content, mic), email and start button, Show-cursor toggle, STT provider row, Sonnet/Opus picker, "DM Farza" button, footer | replace with notch tabs and the HomeSpace window. Reuse the permission rows |
| `OverlayWindow.swift` | 881 | `OverlayWindow` (NSWindow at `.screenSaver` level, `ignoresMouseEvents`, all Spaces), `BlueCursorView` (follow, navigate, point, Bézier flight, welcome animation, waveform, spinner), `OverlayWindowManager` (one per screen, fade), AVPlayer onboarding video | keep as the base for the cursor layer. Add the drawing layer beside it |
| `CompanionResponseOverlay.swift` | 217 | `CompanionResponseOverlayManager`, a cursor-following response bubble panel. **Unused** (comment in CompanionManager) | reuse for cursor-adjacent bubbles |
| `CompanionScreenCaptureUtility.swift` | 132 | `CompanionScreenCapture`, multi-display SCK capture | keep. Add region crop and a capture-at-native-scale option |
| `BuddyDictationManager.swift` | 866 | `BuddyPushToTalkShortcut`, `BuddyDictationManager`, `BuddyDictationDraftCallbacks` and `StartSource`. Mic engine, provider sessions, keyterms. Originally written for a chat composer ("help chat and brainstorm buddy") | keep the mic and provider parts. Split hotkey parsing out |
| `BuddyTranscriptionProvider.swift` | 100 | Protocols `BuddyTranscriptionProvider` and `BuddyStreamingTranscriptionSession`, plus the factory | keep |
| `AssemblyAIStreamingTranscriptionProvider.swift` | 478 | AssemblyAI v3 streaming | keep as an optional provider |
| `OpenAIAudioTranscriptionProvider.swift` | 317 | Upload-based Whisper/gpt-transcribe; the **key is in Info.plist** | route through worker `/v2/dictation/transcribe` |
| `AppleSpeechTranscriptionProvider.swift` | 147 | Local `SFSpeechRecognizer` | keep (offline fallback) |
| `BuddyAudioConversionSupport.swift` | 108 | `BuddyPCM16AudioConverter` (target rate is a parameter, so 24 kHz for Realtime works) and `BuddyWAVFileBuilder` | keep |
| `GlobalPushToTalkShortcutMonitor.swift` | 132 | Listen-only CGEvent tap | keep. Extend with a double-tap detector, Esc takeover and circle gesture |
| `ClaudeAPI.swift` | 291 | Anthropic SSE client (streaming and non-streaming) | keep for the classic and text-chat path |
| `OpenAIAPI.swift` | 142 | Chat Completions vision client with a direct key. **Unused** | delete |
| `ElevenLabsTTSClient.swift` | 81 | Worker TTS and AVAudioPlayer | keep behind a `SpeechOutput` protocol |
| `ElementLocationDetector.swift` | 335 | Claude computer-use pixel locator calling `api.anthropic.com` **directly with a key**. **Unused** | delete, or re-home behind the worker as a precise-locate tool |
| `DesignSystem.swift` | 880 | `DS` tokens (Colors, Spacing, CornerRadius, Animation, StateLayer), seven button styles, pointer and I-beam cursor helpers, tooltip | keep the structure. Re-skin to your own brand |
| `ClickyAnalytics.swift` | 121 | PostHog with a **hard-coded vendor project key**, about 15 `track*` events (including transcript and response text) | rewrite: own key, consent, no raw transcripts |
| `WindowPositionManager.swift` | 262 | Accessibility and screen-recording permission helpers (`permissionRequestPresentationDestination`), plus AX window move/resize left over from an earlier app | keep the permission parts. Delete the window-resize parts |
| `AppBundleConfiguration.swift` | 28 | Reads Info.plist string keys | keep (`WorkerBaseURL` etc.) |
| `leanring-buddyTests/…` | 3 tests | Swift Testing on permission helpers | fix target config (see §1.5) |
| `leanring-buddy/AGENTS.md` | stale | Describes `FloatingSessionButton`, `ContentView` and `ScreenshotManager`, none of which exist | delete |

Resources [O]: `ff.mp3` (7.8 MB onboarding music, commented in code as "Besaid theme"), `eshop.mp3`, `enter.mp3`, `steve.jpg`, `codex-add-project.png`, and `Assets.xcassets` with AppIcon plus leftover imagesets (codex and makesomething screenshots, discord and google logos). All except `ff.mp3` are unreferenced by code.

### 1.4 Worker (`worker/src/index.ts`, 142 lines, wrangler ^3) [O]
| Route | Upstream | Notes |
|---|---|---|
| `POST /chat` | `api.anthropic.com/v1/messages` (anthropic-version 2023-06-01) | passes the body through unchanged, so any model and any `max_tokens`. Streams SSE back |
| `POST /tts` | `api.elevenlabs.io/v1/text-to-speech/{ELEVENLABS_VOICE_ID}` | returns `audio/mpeg` |
| `POST /transcribe-token` | `GET streaming.assemblyai.com/v3/token?expires_in_seconds=480` | |

Secrets: `ANTHROPIC_API_KEY`, `ASSEMBLYAI_API_KEY`, `ELEVENLABS_API_KEY`. Var: `ELEVENLABS_VOICE_ID = <vendor-voice-id>` (in `wrangler.toml`). **There is no auth, no rate limit and no metering.** Anyone with the URL can spend your credits. Non-POST methods return 405 and unknown paths return 404.

### 1.5 Build [O, plus a static assessment]
- Xcode project `leanring-buddy.xcodeproj`, `objectVersion = 77` (file-system-synchronized groups), `CreatedOnToolsVersion = 26.2`. Settings `SWIFT_APPROACHABLE_CONCURRENCY` and `SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor` need **Xcode 26+**. The README's "Xcode 15+" is wrong. Swift language mode is 5.0 and the deployment target is macOS 14.2.
- SPM (Package.resolved): **Sparkle 2.9.0** and **posthog-ios 3.47.0**, plus transitive **PLCrashReporter 1.12.2**.
- Signing: Automatic. The app target uses `DEVELOPMENT_TEAM = 2UDAY4J48G` (the vendor's team) and the test targets use `6D7X9GGZAW`. Bundle id is `com.yourcompany.leanring-buddy` and the product is `Clicky.app`. Hardened runtime is on and the sandbox is off. Entitlements: audio-input, camera, network.client, and a mach-lookup exception for `com.apple.screencapturekit.picker`.
- No shared scheme (`xcshareddata/` is missing; only per-user `xcuserdata`), so CI must create one.
- **Does it compile as-is? Not verified by a build.** The project's `CLAUDE.md` forbids terminal `xcodebuild` (TCC churn). I started an isolated, unsigned build of a copy in `$TMPDIR` and stopped it during SPM resolution, before any compile, to respect that rule. Static assessment:
  - App target: all referenced types exist and the imports resolve to SPM products or system frameworks. **Likely compiles** on Xcode 26+ with the known Swift 6 concurrency and deprecated `onChange` warnings. **Signing fails** until the team is changed. **Runtime is broken** until the placeholder `https://your-worker-name.your-subdomain.workers.dev` is replaced in `CompanionManager.swift:73` and `AssemblyAIStreamingTranscriptionProvider.swift:22`.
  - Test targets: **likely broken**. `TEST_HOST` points to `leanring-buddy.app/.../leanring-buddy`, but the product is `Clicky.app/.../Clicky`. The tests also use `@testable import leanring_buddy`, while the module name is derived from `PRODUCT_NAME = Clicky`.
  - Local toolchain present: Xcode 27.2, Swift 6.4.2.
- Release: `scripts/release.sh` runs archive, create-dmg, `notarytool` (keychain profile `AC_PASSWORD`), Sparkle `sign_update` and `generate_appcast`, then a GitHub release. The `appcast.xml` and Info.plist `SUFeedURL`/`SUPublicEDKey` belong to an unrelated app (`julianjear/makesomething-mac-app`).

---

## 2. Gap matrix (commercial 1.1.7 vs OSS)

Status: **P** present, **Pa** partial, **M** missing. "Files" lists the existing OSS files that change; anything new goes in the module named (§3).

| # | Commercial subsystem (evidence types) | OSS | What exists / what is missing | OSS files touched → new module |
|---|---|---|---|---|
| 1 | Push-to-talk to the companion (`BuddyPushToTalkShortcut`, `GlobalPushToTalkShortcutMonitor`) | **P** | Ctrl+Option hold works. Missing: hold-and-circle region selection, Esc takeover, and a user-editable shortcut recorder | `GlobalPushToTalkShortcutMonitor`, `BuddyDictationManager` → `KitInput` |
| 2 | Screen capture and pointing (`CompanionScreenCaptureUtility`, `BlueCursorView`) | **P** | Multi-display capture, POINT tag, Bézier flight. Missing: region crop, ActiveDocumentReader (AX text of the focused doc), cursor colour setting | `CompanionScreenCaptureUtility`, `OverlayWindow`, `CompanionManager` → `KitScreen`, `KitOverlay` |
| 3 | LLM chat through the backend (`ClaudeAPI`, `/v2/chat`) | **Pa** | Claude via `/chat`. Missing: `/v2/chat` with a model policy, OpenAI models, typed chat (double-tap Ctrl), persistent history (`/me/companion-history`) | `ClaudeAPI`, `CompanionManager`, `worker/src/index.ts` → `KitBackend` |
| 4 | **Notch UI** (`NotchWindowManager`, about 118 `*Notch*` types: tabs, home body, apps pill, update surface, onboarding cards, skill pinned surface, muted-speaker reply) | **M** | Only the status-item panel. Reusable: the `KeyablePanel` non-activating NSPanel pattern, `DS` tokens | `MenuBarPanelManager`, `CompanionPanelView` → `KitNotch` |
| 5 | **Realtime voice** (`RealtimeVoiceController`, `RealtimeToolDispatcher`, `RealtimeAudioPlaybackSink`, `RealtimeEphemeralSessionRequest`, `DuplexMicrophoneCaptureProcessor`) | **M** | The OSS is turn-based STT → LLM → TTS. Reusable: the mic engine and the PCM16 converter at 24 kHz. Missing: the WS client, ephemeral token mint, response queues, tool dispatch, playback sink, voice picker | `BuddyAudioConversionSupport`, `BuddyDictationManager`, worker → `KitVoice` |
| 6 | **Always-on mode** (Realtime VAD, client barge-in gate) | **M** | No VAD, no echo handling, no interrupt | → `KitVoice` |
| 7 | OneBrain / Gemini Live alternative (`OneBrainSpeechSocket`, `OneBrainGeminiTranscriber`) | **M** | Optional. Defer [R] | → `KitVoice` (later) |
| 8 | **Dictation and text injection** (`ClickyDictationController`, `TextInjectionDelivery`, `DictationCorrectionLearner`, `ModifierDoubleTapDetector`, `DictationAnnouncement*`) | **Pa** | Mic, transcription providers and finalisation exist. Missing: the double-tap modifier trigger, `/v2/dictation/{transcribe,cleanup}`, AX focused-element detection, pasteboard paste with clipboard restore, the secure-input refusal, the correction learner, the dictation language picker | `BuddyDictationManager`, `BuddyTranscriptionProvider`, `OpenAIAudioTranscriptionProvider` → `KitDictation` |
| 9 | **Screen drawing engine** (`ScreenDrawingNativeEngine`, `…NativePainter`, `…3DStage`, `…PenCursorController`, `…Clock`, `AnnotationShapeOverlayView`, `ScreenAnnotationOverlay`) | **M** | Only the cursor flight and bubble. Reusable: the per-screen click-through overlay windows and the coordinate mapping. Missing: a JavaScriptCore runtime, a pieces API, render-op drain, a Core Animation painter, speech pacing, sound beds, fonts, the 3D Metal stage | `OverlayWindow` → `KitDrawing` |
| 10 | **Pinned cards** (`PinnedCardsPanel`, `PinnedCardView`, `PinnedCardFlight`, `ScreenDrawingPinnedCardViewer`), edge shelf (`ClickyEdgeShelfView`), "Ink" pages (about 125 `*Ink*` types) | **M** | Nothing | → `KitCards` |
| 11 | **Agent harness H1** (`AgentHarnessRuntime`, `AgentHarnessRunnerProcess`, `AgentHarnessReadyLineReader`, `Helpers/clicky-harness`) | **M** | Nothing | → `KitAgents` and `harness/` |
| 12 | Local MCP server (`browser_*`, `find_jobs`, `read_job`, `mac_step`) and computer driving (`ClickyLocalRootToolExecutor`, `PermissionDriver`) | **M** | Nothing | → `KitMCPServer`, `KitComputerUse` |
| 13 | **Codex runtime** (`CodexProcessManager`, `CodexAgent*`, `CodexThreadTranscriptCache`) | **M** | Nothing | → `KitAgents/Codex` |
| 14 | **Composio integrations** (`ComposioAgentSessionCache`, `AgentComposioMultiAccountToolkit`, `/agent/composio/session`, 11 SKILL.md) | **M** | Nothing | → `KitIntegrations`, `worker/` |
| 15 | **Custom MCP connectors** (`ClickyCustomConnector`, `…Secrets`, `…CapabilityDeriver`, `HomeSpaceCustomConnector*`) | **M** | Nothing (and no Keychain) | → `KitIntegrations`, `KitCore/Keychain` |
| 16 | **Browser extension bridge** (`ClickyBrowserBridge`, `Helpers/ClickyBrowserHost`, `HomeSpaceBrowserConnectionSettings`) | **M** | Nothing | → `KitBrowserBridge`, `Helpers/BrowserHost`, `extension/` |
| 17 | **Supabase auth** (`SupabaseAuthManager`, `ClickyKeychainStore`, `heyclicky://` callback) | **M** | Only email → FormSpark plus PostHog identify | `CompanionManager.submitEmail` (delete) → `KitAuth` |
| 18 | **Billing and paywall** (`BillingClient`, 45 `Billing*`, 28 `Paywall*`, `AgentPaywallHUDView`) | **M** | Only a credits-exhausted spoken fallback | → `KitBilling`, `worker/` |
| 19 | **Onboarding** (`OnboardingTutorialView`, `DrawnOnboardingTour`, `OnboardingInterviewPage`, `PreSignInIntroModalView`, `PermissionGuideAssistant`/`…Panel`/`…DragSource*`, `NotchOnboardingCardSurface`) | **Pa** | Start button, permission rows with a polling and System Settings deep-link flow, welcome animation, remote video plus music, a demo pointing call. Missing: the notch onboarding cards, drag-to-grant permission guide, interview, skill picker, drawn tour | `CompanionPanelView`, `CompanionManager`, `WindowPositionManager`, `OverlayWindow` → `KitOnboarding` |
| 20 | **Settings window "HomeSpace"** (141 `Home*` types: account, agents, billing, browser, cursor, voice, language, routines, connectors, referral, conversation transcript) | **M** | Only the panel's model picker, cursor toggle and STT row | `CompanionPanelView` → `KitHome` |
| 21 | **Proactive and morning suggestions** (`ProactiveAgentsClient`, `ProactiveSuggestedAgentCard`, `GoodMorningBrief`, `MorningDeck*`, `/proactive-agents`, `/me/calendar/upcoming`) | **M** | Nothing | → `KitProactive`, `worker/` |
| 22 | **Routines and crons** (`ClickyRoutine`, `ClickyInkRoutineEditor`, `ScheduledAgentCron*`, `/agent/cron/*`, harness `routines` tool) | **M** | Nothing | → `KitProactive`, `harness/`, `worker/` |
| 23 | **Skills library** (`ClickySkillLibraryBackend`, `PowerUpCreateSkillForm`, `CreateSkillPanelView`, `RemoteSkillCategory`, `/skills/*`) | **M** | Nothing | → `KitSkills`, `skills/`, `worker/` |
| 24 | **Memory** (`UserMemoryProfileResponse`, `/me/memory[/save]`, harness `.clicky/memory.md`) | **M** | Only a 10-exchange in-memory history | `CompanionManager` → `KitMemory`, `harness/` |
| 25 | **Referral** (20 `*Referral*` types, `/me/referral*`) | **M** | Nothing | → `KitBilling/Referral`, `worker/` |
| 26 | **Localization, 18 languages** (`AppLanguage`, `AppLanguageCatalog`, 18 `*.lproj`, about 3,132 keys) | **M** | Hard-coded English strings. `SWIFT_EMIT_LOC_STRINGS` and `STRING_CATALOG_GENERATE_SYMBOLS` are already on | every view file → `Localizable.xcstrings` |
| 27 | **Sparkle** (hourly, auto-install, EdDSA) | **Pa** | SPM dependency and controller code exist but are disabled. Feed and key belong to another app. `release.sh` already notarizes, signs and builds the appcast | `leanring_buddyApp.swift`, `Info.plist`, `scripts/release.sh` |
| 28 | **Analytics** (PostHog, Sentry, PLCrashReporter) | **Pa** | PostHog with the vendor key and about 15 events. No Sentry, no consent | `ClickyAnalytics.swift` → `KitTelemetry` |
| 29 | TTS / voice personas (`/agent/realtime/speak`, `/voice-preview`, 13 persona, 10 OpenAI and 30 Gemini voices) | **Pa** | ElevenLabs with a single voice | `ElevenLabsTTSClient` → `KitVoice/SpeechOutput` |
| 30 | Backend contract (about 67 routes) | **Pa** | 3 routes | `worker/src/index.ts` → `worker/src/routes/*` |

Score: 2 present, 8 partial, 20 missing. In code mass, about 85–90% of the commercial surface is net-new **[I]**.

---

## 3. Proposed module layout for the clone [R]

Principles: extract the OSS files from the single app target into a **local Swift package** so the modules can be unit-tested and built headless in CI. Keep a thin Xcode app target for signing, entitlements and helper embedding. Use your own brand everywhere (shown here as `Kit`/`<Brand>`).

```
<brand>/
├─ LICENSE, NOTICE.md                  # MIT notice for Farza's code + third-party (Sparkle, PostHog, OFL fonts, three.js, Hermes skills)
├─ App/                                # Xcode project <Brand>.xcodeproj (shared schemes committed)
│  ├─ <Brand>/                         # app target: @main, AppDelegate (composition root), Info.plist, entitlements, Assets, Localizable.xcstrings
│  └─ Helpers/BrowserHost/             # Swift CLI target → Contents/Helpers/<Brand>BrowserHost
├─ Packages/<Brand>Kit/Package.swift   # swift-tools 6.x, macOS 14.2, Swift 6 language mode per target as migrated
│  ├─ Sources/
│  │  ├─ KitCore/          # AppBundleConfiguration, paths (~/Library/Application Support/<Brand>/…), KeychainStore, Settings (UserDefaults keys), Logger, EventBus, FeatureFlags
│  │  ├─ KitDesign/        # DesignSystem.swift (DS) re-skinned, fonts, sounds registry (own .wav)
│  │  ├─ KitPermissions/   # from WindowPositionManager + CompanionManager.refreshAllPermissions; PermissionGuide UI
│  │  ├─ KitInput/         # GlobalPushToTalkShortcutMonitor, ShortcutOption, ModifierDoubleTapDetector, EscTakeover, CircleGestureRecognizer, ShortcutRecorder
│  │  ├─ KitAudio/         # mic engine (from BuddyDictationManager), BuddyPCM16AudioConverter, WAV builder, duplex capture + AEC, playback sink, earcons
│  │  ├─ KitTranscription/ # BuddyTranscriptionProvider + AssemblyAI / Apple / Worker-upload providers
│  │  ├─ KitVoice/         # ClassicVoicePipeline (OSS flow), RealtimeVoiceController (WS), ResponseQueue, BargeInGate, RealtimeToolDispatcher, SpeechOutput (ElevenLabs/Realtime/System), VoiceCatalog
│  │  ├─ KitScreen/        # CompanionScreenCaptureUtility, CoordinateMapper, PointTagParser, RegionCapture, ActiveDocumentReader (AX)
│  │  ├─ KitOverlay/       # OverlayWindow/OverlayWindowManager, BlueCursorView, CursorMessageBubble (from CompanionResponseOverlay)
│  │  ├─ KitDrawing/       # JSCRuntime, HostBridge (__host.*), RenderOp model, CAPainter, SpeechPacer, SoundBeds; Resources/draw/*.js (own); later Stage3D (Metal)
│  │  ├─ KitCards/         # PinnedCardsPanel, EdgeShelf, InkPage renderer
│  │  ├─ KitNotch/         # NotchWindowManager, notch geometry (safeAreaInsets/auxiliaryTopLeftArea), tabs: chat, activity, jobs, suggestions
│  │  ├─ KitDictation/     # DictationController, CleanupClient, TextInjection (AX + pasteboard + CGEvent ⌘V, secure-input check), CorrectionLearner
│  │  ├─ KitAgents/        # HarnessProcess (spawn, ready-line, token), HarnessClient (/turn,/steer,/cancel,/events), JobStore, Codex/AppServerBridge (JSON-RPC stdio)
│  │  ├─ KitMCPServer/     # local Streamable-HTTP MCP server 127.0.0.1 (Network.framework), tools: browser_*, find_jobs, read_job, mac_step
│  │  ├─ KitComputerUse/   # AX/CGEvent executor for mac_step, takeover HUD
│  │  ├─ KitBrowserBridge/ # connection.json writer, native-host manifest installer for Chromium browsers, poll/reply queue
│  │  ├─ KitIntegrations/  # Composio session cache, CustomConnector model + secrets + stdio proxy config
│  │  ├─ KitBackend/       # typed WorkerClient for all routes (Codable request/response you define), SSE, retry, gzip
│  │  ├─ KitAuth/          # Supabase (supabase-swift) session, URL-scheme callback, refresh
│  │  ├─ KitBilling/       # plan, checkout/portal, paywall gating, referral
│  │  ├─ KitSkills/        # bundled + remote skills, activation sync, create-skill form
│  │  ├─ KitMemory/        # profile memory fetch/save, conversation history persistence
│  │  ├─ KitProactive/     # proactive agents, morning deck, routines/crons UI models
│  │  ├─ KitOnboarding/    # tour, interview, permission guide flow
│  │  ├─ KitHome/          # HomeSpace window (NavigationSplitView): account, voice, cursor, language, agents, connectors, browser, routines, billing, referral
│  │  ├─ KitTelemetry/     # PostHog + Sentry behind consent; event schema
│  │  └─ KitApp/           # SessionCoordinator (successor to CompanionManager), DI container
│  └─ Tests/<Module>Tests/  # Swift Testing; fixtures for SSE, Realtime WS transcripts, render-op snapshots
├─ harness/                # Bun + TypeScript; `bun build --compile` → Helpers/<brand>-harness
│  ├─ src/server.ts        # 127.0.0.1:0, bearer auth, ready line, stdin-close exit
│  ├─ src/loop/            # step machine (replayable), limits, compaction
│  ├─ src/models/          # Responses SSE client, Anthropic Messages adapter (via worker)
│  ├─ src/tools/           # bash, read, write, edit, view_image, fetch_url, web_search, ask_user, progress, update_plan, routines, exec, note_*
│  ├─ src/mcp/             # @modelcontextprotocol/sdk client (Streamable HTTP) + stdio proxy
│  ├─ src/state/           # jobs/<id>/{job,turns,flags}.json, events.jsonl, blobs/
│  ├─ prompts/             # YOUR OWN instructions (clean-room)
│  └─ test/                # bun test: contract, replay, safety
├─ worker/                 # Cloudflare Workers (wrangler v4), Hono router, D1/KV/Durable Objects, Cron Triggers
│  ├─ src/routes/{auth,config,chat,voice,dictation,agent,composio,cron,me,billing,skills,proactive}.ts
│  ├─ src/lib/{supabase,stripe,metering,ratelimit,openai,anthropic}.ts
│  └─ test/ (vitest + @cloudflare/vitest-pool-workers)
├─ extension/              # Chrome MV3: service worker (native messaging), content scripts (snapshot/refs, actions), tab-group manager; Playwright e2e
├─ skills/                 # your own SKILL.md set (+ upstream-vendored MIT Hermes skills with attribution)
└─ scripts/                # release.sh (adapted), ci/, gen-strings, sign-helpers
```

OSS file → module migration: `leanring_buddyApp` → App; `CompanionManager` → `KitApp.SessionCoordinator`, `KitVoice.ClassicVoicePipeline`, `KitScreen.PointTagParser`/`CoordinateMapper` and `KitOnboarding`; `MenuBarPanelManager`/`CompanionPanelView` → `KitNotch` (status-item fallback) and `KitHome`; `OverlayWindow`/`CompanionResponseOverlay` → `KitOverlay`; capture → `KitScreen`; dictation, transcription and audio → `KitAudio`, `KitTranscription` and `KitDictation`; `GlobalPushToTalkShortcutMonitor` → `KitInput`; `ClaudeAPI`/`ElevenLabsTTSClient` → `KitBackend` and `KitVoice`; `DesignSystem` → `KitDesign`; `ClickyAnalytics` → `KitTelemetry`; `WindowPositionManager` → `KitPermissions`; `AppBundleConfiguration` → `KitCore`. Delete `OpenAIAPI` and `ElementLocationDetector` (or move the latter behind the worker).

SPM dependencies [R]: Sparkle and posthog-ios (already present), `sentry-cocoa`, `supabase-swift`, `KeychainAccess` (or plain `SecItem`). No dependency for the Realtime WS (`URLSessionWebSocketTask`) or the MCP server (Network.framework plus a small JSON-RPC layer). Harness: `@modelcontextprotocol/sdk`, `openai`, `zod`. Worker: `hono`, `stripe`, `@supabase/supabase-js`.

---

## 4. Phased build order (each phase gives a demo and has acceptance tests) [R]

### P0: fork hygiene and OSS parity under your brand
Work: rename the product, bundle id, URL scheme and team. Remove every vendor identifier and third-party asset (§5). Move the code into `<Brand>Kit`. Commit shared schemes. Fix the test target (TEST_HOST and module name). Add a `WorkerBaseURL` Info.plist key that replaces the hard-coded URLs. Delete dead code. Add device-token auth and a per-IP rate limit to the worker, and an allow-list of models and `max_tokens` on `/chat`. Set up CI (GitHub Actions macOS runner: `xcodebuild build test` unsigned, `swift test`, worker `vitest`).
**Demo**: hold the hotkey, ask "where's the Wi-Fi menu?", get a spoken answer and the cursor flies to it, on a two-monitor setup.
**Acceptance**:
- CI is green: app build, `swift test` (POINT parser cases including `:screen2` and `none`, coordinate mapping across Retina/non-Retina and negative-origin displays, PCM16 resample length).
- `grep -rE "2UDAY4J48G|6D7X9GGZAW|phc_xcQ|submit-form.com|stream.mux.com|farza|Farza|makesomething|kPzsL2i3|Besaid"` over the repo returns nothing (except the LICENSE/NOTICE attribution).
- No audio, image or video files remain whose provenance is undocumented. `NOTICE.md` is present.
- A worker request without the token returns 401, and an off-list model returns 400.

### P1: notch, Realtime voice, always-on, typed chat
Work: `KitNotch` (geometry on notched and non-notched displays, collapsed and expanded states, chat transcript). Worker `POST /agent/realtime/session` mints an OpenAI Realtime ephemeral client secret. `RealtimeVoiceController` covers WS connect, `input_audio_buffer` at 24 kHz PCM16, a response queue (voice, text, tool follow-up, announcement), a barge-in gate and a playback sink. Tools: `point_at` and `look_at_screen`, which reuse the capture and pointing code. Add always-on toggle, double-tap Ctrl for typed chat and the hold-and-circle region ask. The classic pipeline stays as a fallback.
**Demo**: with always-on enabled, say "hey, what's this error?". The notch shows a live transcript, the cursor points, and you interrupt mid-sentence and it stops.
**Acceptance**:
- Barge-in: playback stops within 300 ms of the user's speech start (measured with a log timestamp).
- `response.create` is never sent while a response is in flight (unit test against a recorded WS fixture or mock server).
- The ephemeral token is never persisted and expires at 60 s or less.
- Median time to first audio is under 1.2 s on a wired network.
- The notch renders correctly on a built-in notched display, an external non-notched display, and a full-screen Space (snapshot tests plus a manual checklist).
- Typed chat works with the mic denied.

### P2: dictation and text injection, drawing engine v1, pinned cards
Work: `ModifierDoubleTapDetector`. Worker `/v2/dictation/transcribe` and `/cleanup`. `TextInjection`: focused element via AX, then pasteboard write, synthetic ⌘V and clipboard restore. It refuses when `IsSecureEventInputEnabled()` or the field is AXSecureTextField, and AX value-set is the fallback. Drawing: design **your own** JS pieces API (label, arrow, ring, underline, check, spotlight, sticky, button). Run it in `JSContext` with a minimal DOM shim, drain render ops, and paint with `CAShapeLayer` stroke-end animation paced to the speech clock. Sounds are original. Add pinned cards and the edge shelf.
**Demo**: double-tap ⌥ in Slack, dictate a messy sentence, and clean text is pasted. Then ask "how do I rebase?" and the companion draws numbered arrows on the terminal while speaking.
**Acceptance**:
- Injection works in TextEdit, Notes, Safari `<textarea>`, VS Code, Slack and Terminal (a matrix test script with AX read-back).
- It is refused in a password field, and the clipboard is byte-identical afterwards.
- Drawing: golden tests run a JS program, drain the ops and compare to a JSON snapshot. Rendering is 60 fps at 20 simultaneous strokes (Instruments).
- A malformed program cannot crash the app: there is a JSC exception handler and a 50 ms per-tick watchdog.
- Pinned cards persist across relaunch.

### P3: accounts and the agent runtime
Work: Supabase auth (OAuth and magic link via the `<brand>://auth` callback) with the Keychain session, and worker JWT verification replacing the device token. Build `harness/` from the H1 contract in the spec, written fresh: HTTP API, event long-poll, step loop with limits, tools, workspace layout, compaction, crash replay, and secret-path denial. Worker `/agent/openai/v1/responses` and `/agent/anthropic/v1/messages` proxies with metering. `KitAgents` spawns the harness (token and state env, ready line). Build the `KitMCPServer` with `find_jobs`/`read_job`, the jobs UI in the notch, and a basic HomeSpace window (account, voice, cursor).
**Demo**: say "research the three best standing desks under $500 and write me a comparison". A job card appears in the notch with live progress, and `output/report.md` opens when it's done.
**Acceptance**:
- `bun test` contract suite covers: the ready line, a 401 without the bearer token, `/events` long-poll timing (returns at 25 s or less, honours `after`), `/cancel` stopping within 2 s, the 120-step cap, and the 30-minute wall clock (with an injected fake clock).
- Kill -9 mid-job, then relaunch: the job resumes as `<job>-r1` and replays turns.
- `read ~/.ssh/id_rsa` and `.env` are refused. The child environment has no `*_HARNESS_*`, `OPENAI_*` or `ANTHROPIC_*` variables.
- Sign-out wipes the Keychain items.

### P4: integrations and the browser
Work: worker `/agent/composio/session` with your own Composio project, multi-account support, and **your own** SKILL.md files per toolkit. Custom MCP connectors (URL plus header secrets in the Keychain, and a stdio command proxied by the harness). The `extension/` MV3 extension, `Helpers/BrowserHost` (4-byte LE length framing, 1 MiB cap, origin check against your own extension ID) and the `browser` tool command set, with a tab group per job and sensitive fields refused. Skills library (`/skills/*`) and an optional Codex app-server runtime (isolated `CODEX_HOME`, JSON-RPC `thread/*`, `turn/*` and approval callbacks).
**Demo**: "summarise this tab and draft a Gmail to Sam with the summary". The agent reads the page through the extension and a Gmail draft appears.
**Acceptance**:
- Native messaging framing unit tests cover boundary sizes, oversize rejection and a wrong origin.
- Playwright on Chromium with the unpacked extension: snapshot, click, fill and screenshot pass on fixture pages, and a password field is refused.
- A Composio sandbox account creates a draft end to end.
- A custom connector against the reference MCP "everything" server lists tools and calls one.
- Removing a connector deletes its Keychain item.

### P5: business, retention, release
Work: Stripe checkout and portal with webhooks into D1. Plan gating, the paywall and metering limits. Onboarding tour with the drag-to-grant permission guide. Memory (`/me/memory`) injected into voice and agent context. Routines and crons via Cloudflare Cron Triggers or Durable Object alarms that launch harness jobs. Proactive and morning suggestions (calendar plus recent activity, generated server-side). Referral codes and credits. `Localizable.xcstrings` for 18 languages (your own translations). Sparkle with your own EdDSA key and appcast, auto-install. PostHog and Sentry behind a consent toggle.
**Demo**: on a fresh Mac, install the notarized DMG, sign up, go through the onboarding tour, use the free quota until the paywall appears, upgrade with a Stripe test card, and see the limits lift. The next morning a brief appears in the notch, and an update auto-installs.
**Acceptance**:
- A Stripe test-mode webhook flips the plan within 5 s.
- Requests over quota return 402 and the UI shows the paywall.
- A cron fires within 1 minute of schedule (staging).
- Pseudo-localisation and an RTL (ar/he/ur) snapshot pass with no truncation in the notch or HomeSpace.
- `spctl -a -vv` accepts the app, and Sparkle updates from N-1 to N on a clean VM.
- With telemetry consent off, no PostHog or Sentry traffic is seen (verified with a proxy).

---

## 5. Reuse risks against the clean-room rule

**Fine to reuse (MIT, keep the notice):** all 25 Swift files and the worker code, with Farza's copyright and permission notice kept in `LICENSE`/`NOTICE.md`. The MIT grant covers only what the licensor owns, so the items below are excluded even though they sit in the repo.

| # | Item in OSS repo | Risk | Action [R] |
|---|---|---|---|
| R1 | `ff.mp3` (code comment: "Besaid theme", a Final Fantasy X track), `eshop.mp3` (name suggests the Nintendo Wii Shop theme, **unverified**), `enter.mp3`, `steve.jpg` (unknown person or photo), `clicky-demo.gif`, `dmg-background.png`, `AppIcon` set, menu-bar glyph drawn in `MenuBarPanelManager.makeClickyMenuBarIcon` | Third-party copyrighted music and image rights are not covered by MIT. `enter.mp3`, `eshop.mp3` and `steve.jpg` (plus `codex-add-project.png`, R2) **ship byte-identical inside the commercial 1.1.7 bundle**, and `ff.m4a` is probably `ff.mp3` re-encoded. Reusing them would also mean copying commercial assets | Delete all of them. Commission or generate original audio and icons. Record provenance in `NOTICE.md` |
| R2 | `Assets.xcassets` leftovers (codex and makesomething screenshots, `discord-logo`, `google-logo`) and `codex-add-project.png` | Third-party trademarks and screenshots, unused by code. The last also ships commercially | Delete |
| R3 | Brand: product name "Clicky", the blue-triangle mascot, the "you're clicky" persona, `clickyDismissPanel` and `isClickyCursorEnabled` keys, "DM Farza" copy, `x.com/farzatv` link, `"I'm all out of credits…"` line | "Clicky"/"HeyClicky" is the vendor's live brand. Passing-off and trademark risk | Pick your own name, mascot, persona voice, URL scheme (not `clicky://` or `heyclicky://`) and bundle id. Rename the keys |
| R4 | Vendor identifiers: `DEVELOPMENT_TEAM 2UDAY4J48G` (signs commercial HeyClicky) and `6D7X9GGZAW`; PostHog project key `phc_xcQ…` (`ClickyAnalytics.swift:18`); FormSpark form `submit-form.com/RWbGJxmIs` (sends user emails to the vendor); Mux onboarding video URL; `SUFeedURL`/`SUPublicEDKey` and `appcast.xml` (another app's update channel); `ELEVENLABS_VOICE_ID <vendor-voice-id>` (the vendor's chosen, possibly custom, voice); `scripts/release.sh` repo names | Leaking your users' data to the vendor, impersonating the vendor's signing identity, using vendor-hosted content | Replace every one with your own (or remove). Add a CI grep gate (P0) |
| R5 | Inline prompts in `CompanionManager` (`companionVoiceResponseSystemPrompt`, `onboardingDemoSystemPrompt`) | MIT, so legally reusable. But they are persona-branded and likely the seed of the commercial prompts | **Rewrite in your own words** to keep provenance clean. The `[POINT:x,y:label:screenN]` wire format is a functional protocol and fine to keep |
| R6 | Direct-key code paths: `OpenAIAudioTranscriptionProvider` (`OpenAIAPIKey` in Info.plist), `OpenAIAPI` and `ElementLocationDetector` (keys passed into the app) | Not clean-room, but a security problem: shipping keys contradicts the worker-proxy design | Delete, or route through the worker |
| R7 | Worker with no auth or limits | Cost abuse | Fix in P0 |
| R8 | **Process risk (the biggest one):** the analysis workspace `hc_work/` holds vendor material: `harness/harness.js`, `harness.pretty.js`, `bun.bin`, `main_strings.txt` (contains embedded prompts), and the bundle's `ClickyModelInstructions.md`, `clicky-draw-*.js`, `clicky-three-parts.js`, SKILL.md files, `languages.json` and `*.lproj` strings | Anyone who writes `harness/`, `KitDrawing`, skills, prompts or translations while reading those files taints the clean room | Split the roles. Implementers work only from `HeyClicky-REBUILD-SPEC.md` and this file (behaviour and protocol), never from carved JS, strings or prompts. Keep a provenance log per module. Design the drawing pieces API and the harness tool schemas yourself; matching behaviour is the goal, not matching identifiers |
| R9 | Wire-level names copied from the vendor (`CLICKY_HARNESS_TOKEN/STATE`, `clicky-h1next`, route names, `__drainRender`, the vendor's extension ID `bphdnlc…`) | You don't need wire compatibility with the vendor's backend or extension, and copying identifiers weakens the clean-room story | Use your own names (`<BRAND>_HARNESS_*`, your own extension ID). Keep only standard protocols (MCP 2025-06-18, OpenAI Realtime, Chrome native messaging) |
| R10 | Third-party components the commercial app vendors: Hermes-agent SKILL.md files (MIT), Barlow and Patrick Hand (OFL), three.js (MIT), Gemini and OpenAI voice-preview MP3s | Permissive licences are fine, but get them **from upstream**, not by copying from the commercial bundle. Voice previews are vendor recordings | Pull from upstream repos or Google Fonts with licences. Generate your own previews |
| R11 | Stale `leanring-buddy/AGENTS.md`, and a `CLAUDE.md` rule banning terminal `xcodebuild` | Not legal; it misleads agents and blocks CI | Replace with accurate docs. Do CI builds on runners and keep TCC churn away from developer machines by using a separate bundle id for CI builds |
| R12 | `SMAppService.mainApp.register()` on first launch without asking | UX and policy (not clean-room) | Make it opt-in in onboarding |

---

### Verification notes
- Facts in §1 come from reading the OSS source, `project.pbxproj`, `Package.resolved`, Info.plist and entitlements. Commercial facts come from the spec, the evidence report, `types.txt` and a directory listing of the extracted bundle's `Resources/`.
- Compilation was **not** confirmed by a build (see §1.5). The P0 acceptance gate is the first real build.
- `eshop.mp3` and `steve.jpg` provenance is inferred from file names, not verified. Treat both as unlicensed until proven otherwise.
