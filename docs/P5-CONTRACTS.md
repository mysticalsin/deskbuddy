# P5 contracts: Home window, settings, onboarding, billing, routines, memory, updates

Shared interfaces for the P5 lanes. Specs: `docs/reverse-engineering/SETTINGS_AUDIO_LLM.md` (§1 settings, §4 permissions), `REBUILD-SPEC.md` §8–§9, `MASTER_PLAN.md` P5. Behaviour parity only: our own copy, names (`Deskbuddy`), keys (`deskbuddy.*` prefix for new UserDefaults keys), icons and prompts. Never open `/tmp/claude-501/hc_*`.

Rules for every lane:
- Only the integrator (main session) edits `CompanionManager.swift`, `CompanionPanelView.swift`, `leanring_buddyApp.swift`, `AGENTS.md`/`CLAUDE.md`, `worker/src/index.ts` beyond a minimal route hook, and `leanring-buddy.xcodeproj` (except the updates lane, see §7). Lanes expose integrator APIs and list exactly what to wire.
- Settings pages use `leanring-buddy/Home/SettingsComponents.swift` (`SettingsPageScaffold`, `SettingsGroup`, `SettingsRow`, `SettingsToggleRow`, `SettingsActionRow`, `SettingsPillButton`, `SettingsChipPicker`, `SettingsRowDivider`). Do not restyle them; add components in your own folder if needed.
- User-facing strings are plain English literals in SwiftUI `Text("…")`/`Button("…")` (they become `LocalizedStringKey`, so the L10n lane can extract them). For strings built in code, use `String(localized: "…")`.
- Pure logic Foundation-only and covered by a `tools/logic-tests/<suite>/` (Swift: `main.swift` + `sources.txt`; JS: `test.ts`). Confirm a planted bug fails, then restore.
- No xcodebuild, no git commit/push. Full-app typecheck needs an unsandboxed run; if blocked, say so and the integrator runs it.

## 1. Home window (lane: home)

`leanring-buddy/Home/`. `HomeWindowManager` (`@MainActor`): one normal titled window ("Deskbuddy"), sidebar + content pane, opens with `show(page: HomeSettingsPage? = nil)`. Deep links `deskbuddy://settings/<page>` map to pages (the integrator routes the URL).

```swift
enum HomeSettingsPage: String, CaseIterable, Identifiable {
    case account, billing, general, language, referral, voice, microphone, dictation,
         shortcuts, cursor, agents, routines, memory, integrations, developer
}
struct HomeSettingsPageProviders {          // filled by the integrator
    var account: (() -> AnyView)?
    var billing: (() -> AnyView)?
    var referral: (() -> AnyView)?
    var routines: (() -> AnyView)?
    var memory: (() -> AnyView)?
    var integrations: (() -> AnyView)?
    var agentPermissions: (() -> AnyView)?  // "What agents can reach" block inside the Agents page
}
```
A page whose provider is nil is hidden from the sidebar. Sidebar groups: "Personal" (account, billing, referral), "Deskbuddy" (general, language, voice, microphone, dictation, shortcuts, cursor, agents, routines, memory, integrations), "Internal" (developer, shown only when UserDefaults `deskbuddy.developerSettingsVisible` is true or in DEBUG). A search field filters rows by title across pages (each page declares its searchable row titles). Build-info footer (version + build).

The home lane builds the core pages against existing APIs (`CompanionManager` setters: `setSelectedModel`, `setClickyCursorEnabled`, `setVoiceEngine`, `setRealtimeAlwaysOnListeningEnabled`, `setRealtimeVoiceName`, `setNotchEnabled`, `setDictationShortcut`; existing keys `dictationLanguageCode`, `dictationCleanupEnabled`, `dictationPersonalDictionary`, `agentHarnessModel`, `takeoverModel`). New settings it may own end to end (no CompanionManager change needed): Show in Dock (`deskbuddy.showInDock`, activation policy), Show in screen recordings (`deskbuddy.showInScreenRecordings`, published so window owners can apply `sharingType`), microphone device picker + live level (`deskbuddy.microphoneDeviceUID`), cursor colour (`deskbuddy.cursorColorHex`), voice speed (`deskbuddy.voiceSpeed`), app language (`AppleLanguages` override + relaunch prompt), agent folder (`deskbuddy.agentWorkingDirectoryPath`), agent announcements toggles (`deskbuddy.agentVoiceAnnouncements`, `deskbuddy.agentCursorTextAnnouncements`), suggest agent tasks (`deskbuddy.proactiveSuggestionsEnabled`), always approve file uploads (`deskbuddy.alwaysApproveFileUploads`), and a `DeskbuddySettingsKeys` enum listing every key. It reports which new keys need CompanionManager/other wiring.

## 2. Onboarding + permissions (lane: onboarding)

`leanring-buddy/Onboarding/`. `OnboardingCoordinator` (`@MainActor`): `needsOnboarding`, `start()`, `onFinished`, `replayWelcomeTour()`; steps: welcome → microphone → screen recording → accessibility → (optional) sign-in → try push-to-talk → done; each permission step requests, polls status, deep-links System Settings, and shows a floating guide panel pointing at the right toggle (spec §4.3/§4.4). Completion stored in `deskbuddy.onboarding.completedAt.v1` (plus keep writing the legacy `hasCompletedOnboarding` true). `AgentPermissionsInspectorView` (spec §4.5): live TCC probe rows (Files & Folders Desktop/Documents/Downloads, Pictures, Camera, Location, Contacts, Calendar, Reminders, Automation) with "Open System Settings" per row; used as the Agents page's `agentPermissions` provider.

## 3. Billing, account, referral (lane: billing)

Worker `worker/src/billing.ts` (+ tests), routes after `authorizeRequest`, signed-in user (JWT `sub`) required except the webhook:
| Route | Purpose |
|---|---|
| `GET /me/plan` | `{plan: "free"\|"pro"\|"max", status, renewsAt?, cancelAtPeriodEnd, usage: {usedCredits, includedCredits, resetsAt}}` |
| `POST /billing/checkout` `{plan}` | Stripe Checkout session URL |
| `POST /billing/portal` | Stripe customer portal URL |
| `POST /billing/webhook` | Stripe webhook (signature-verified with `STRIPE_WEBHOOK_SECRET`), updates the plan record |
| `GET /me/referral`, `POST /me/referral/code`, `POST /me/referral/claim` | invite code + claim (one claim per user, grants bonus credits to both) |
| `POST /me/account/delete` | deletes the Supabase user via the admin API (`SUPABASE_SERVICE_ROLE_KEY`) and the plan record |

Storage: a KV namespace binding `DESKBUDDY_STATE` (add to `wrangler.toml` with a placeholder id + docs). Secrets `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, vars `STRIPE_PRICE_PRO`, `STRIPE_PRICE_MAX`. Without Stripe config the plan is `free` and checkout returns 503. Metering: `recordUsage(env, userId, credits)` helper exported for the integrator to call from `/chat`, `/realtime/session`, `/agent/*` (1 credit per request, plan allowances in one table); `/agent/*` and `/realtime/session` return 402 `{error, upgradeUrl}` when a free user is over the allowance. The lane writes the helper and its tests; the integrator wires it into the routes.

App `leanring-buddy/Billing/`: `PlanController` (`@MainActor`: `plan`, `refresh()`, `openCheckout(plan:)`, `openPortal()`, `referral`, `claimReferral(code:)`, `deleteAccount()`), and the Account, Billing and Referral settings pages (signed-out state uses `AuthSignInView(authManager: AuthManager.shared)`), plus a `PaywallView` shown when a worker call returns 402 (`PlanController.presentPaywall()`).

## 4. Routines, memory, proactive suggestions (lane: routines)

App only (local-first, runs while the Mac is awake and the app is open).
- `leanring-buddy/Routines/`: `Routine {id, title, prompt, schedule, isPaused, lastRunAt, lastRunStatus, consecutiveFailures, runCount}`; schedule = daily at time / weekdays at time / every N hours / weekly day+time (pure next-fire computation, DST-safe, tested). `RoutinesController` (`@MainActor`): persists `deskbuddy.routines.v1`, timer + wake observer, runs a due routine by calling a `startJobHandler: (String) async -> AgentJob?` (the integrator passes `agentJobsController.startJob`), pauses after 3 consecutive failures, holds an `IOPMAssertion` only while a routine job runs. Routines page: list with next run, Ran N×, last failed, pause/resume, delete confirm; empty state explains "tell Deskbuddy: every weekday at 9, …". Local MCP tools for jobs/companion: `routines_list`, `routines_create`, `routines_update`, `routines_delete` — implement them in a new `LocalMCP/LocalMCPRoutineTools.swift` and register them in `DeskbuddyLocalMCP.swift` (this lane may edit that one file).
- `leanring-buddy/Memory/`: `UserMemoryStore` (`~/Library/Application Support/Deskbuddy/memory.md`, ≤ 8 000 chars, add/remove/clear, dedupe); `UserMemoryStore.promptSection()` for the integrator to append to the companion and job instructions; a `[REMEMBER:<fact>]` tag parser (pure, streaming-safe like `AgentJobTagParser`) plus `modelMemoryInstructions`; Memory settings page (view, delete a line, clear all, toggle `deskbuddy.memoryEnabled`).
- `leanring-buddy/Proactive/`: `ProactiveSuggestionsController`: once per day (first wake after 07:00 local, only when `deskbuddy.proactiveSuggestionsEnabled`), starts a research-only background job through the same `startJobHandler` asking for ≤ 3 task suggestions written to `output/suggestions.json` (`[{title, prompt}]`), parses it when the job finishes (`jobFinished(_ job: AgentJob)`), and publishes `suggestions` + `onSuggestionsReady` for the notch; `accept(suggestion)` starts it as a job, `dismiss`. Daily slot stored in `deskbuddy.proactive.lastRunDay.v1`.

## 5. Updates, diagnostics, analytics (lane: updates)

- Sparkle 2 via SPM: this lane may edit `leanring-buddy.xcodeproj/project.pbxproj` to add `XCRemoteSwiftPackageReference` for `https://github.com/sparkle-project/Sparkle` (upToNextMajor 2.x) and the `Sparkle` product dependency on the app target, following the existing PostHog package entries exactly (unique 24-hex IDs). All Sparkle code sits behind `#if canImport(Sparkle)` so the typecheck (which uses prebuilt modules without Sparkle) still passes. `UpdateController` (`@MainActor`): `checkForUpdates()`, `canCheckForUpdates`, `automaticallyChecksForUpdates`; feed URL + EdDSA public key from `AppBundleConfiguration` keys `SUFeedURL` / `SUPublicEDKey` (Info.plist entries empty by default → updater disabled with a clear message). `scripts/release.sh` (archive/export/notarize/staple/appcast with `generate_appcast`, every secret from env, dry-run by default) + `docs/RELEASING.md`.
- Diagnostics: `DiagnosticsReport` (app/OS version, settings snapshot without secrets, permission states, audio devices, last 200 lines of the app's own `os_log` via `OSLogStore`) → "Report a bug" opens a prefilled GitHub issue URL or a mail draft with the report attached as a file in a temp folder (never auto-sent).
- Analytics: extend `ClickyAnalytics.swift` events for the new features (settings_opened page, onboarding_step, routine_ran, job_started/finished, integration_connected, browser_connected, paywall_shown) — names only, no content or PII; respect `deskbuddy.analyticsEnabled` (default true, a General toggle).

## 6. Localization (lane: l10n, runs after the UI lanes)

`leanring-buddy/Localizable.xcstrings` (String Catalog, source language en) with every user-facing string from SwiftUI literals and `String(localized:)`, translated to 18 languages: ar, de, es, fr, hi, id, it, ja, ko, nl, pl, pt-BR, ru, sv, th, tr, uk, zh-Hans (+ en source). `CFBundleLocalizations` in Info.plist. A `tools/logic-tests/l10n/` check: valid JSON, every key has all 18 translations, format specifiers match.
