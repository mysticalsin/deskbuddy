# Live Lessons: interactive explainers built on screen, narrated by voice

Status: proposal, 2026-12-13. Nothing here is built yet.

## Goal

When the user asks "how does X work", Deskbuddy builds a live, interactive example on screen and explains it out loud. The voice and the visual stay in step: each spoken line moves the scene to the matching step. The user can still orbit, drag sliders and pause at any time.

## Three tiers

| Tier | Latency | What appears | Status |
|---|---|---|---|
| Instant | ~1 s | Marks drawn on the real screen (arrows, circles, notes, polaroid photos) and an image gallery card | Built: drawing engine, PR #6 for pictures |
| Live lesson | ~10-40 s | A floating lesson panel with an interactive 2D instrument or 3D cutaway, written by the model on demand | This design |
| Verified lesson | minutes, runs as a background job | A full Visualize lesson with sources, an Evidence panel and independent review | This design, phase L3 |

## Sources reused

| Repo | License | Use |
|---|---|---|
| [Aaryan1524/Visualize](https://github.com/Aaryan1524/Visualize) | MIT (checked in its LICENSE file) | Lesson runtime (director shell, Engine A 3D CAD on three.js, Engine C 2D tactile instruments), the `studioPage()` config schema, the `window.__studio` control API, and the full skill pipeline for the verified tier |
| three.js | MIT (Visualize dependency) | 3D rendering inside lessons |
| kokoro-js | to verify before use | Optional offline voice (Visualize already uses it) |
| Mermaid | MIT (to re-check) | Optional quick diagrams inside a live lesson |

Not used: tldraw (its license restricts commercial use), Manim and Motion Canvas (they render videos, not interactive scenes).

Attribution: a NOTICE entry and the MIT text for every vendored file.

## How the voice drives the scene

Every Visualize page exposes `window.__studio` with `steps` (each with `title` and `narration`), `seekStep(k)`, `pause()`, `setSim(patch)` and `setTheme(t)`. The Deskbuddy Lesson Contract is that API. Any lesson, generated or verified, must expose it.

`LessonNarrator` (Swift, `@MainActor`) runs this loop for each step:
1. `seekStep(k)` in the web view.
2. Speak `steps[k].narration` through the active voice provider.
3. Wait for the audio to end, then go to step `k+1`.

Push-to-talk, Esc, or the panel's pause button stops the speech and calls `pause()`. The page's own built-in voice is turned off so the two never talk over each other.

Voice providers, in order:
1. ElevenLabs through the worker's `/tts` (existing).
2. macOS `AVSpeechSynthesizer`, used when ElevenLabs is missing or failing. It needs no key, and today's ElevenLabs key is a placeholder.
3. Kokoro offline, optional and later.

## Lesson panel (UI)

- `LessonStagePanel`: a borderless floating `NSPanel` at level 25, `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`, so it shows over full-screen apps. It is non-activating until clicked; a click makes it key so orbit and sliders work, then focus goes back.
- Default size is 60% of the screen, centered under the notch. It can be resized and moved.
- Dark rounded chrome matching `DS`. The header holds the title, step dots (clickable, each one jumps and speaks), play/pause, "Open in browser" and close.
- Every button has a pointer cursor and a hover state.
- Esc or close dismisses it. The next push-to-talk pauses it but keeps it open.
- `WKWebView` sandbox: a content rule list blocks every network load, file access is limited to the lesson's folder, and there is one `WKScriptMessageHandler` (`deskbuddyLesson`) that only receives `{ready, stepChanged, error}`. There is no other bridge.

## Live tier generation (phase L2): build while speaking

Target: the first spoken words within ~1.5 s of the question, and the first visual within ~3 s. The lesson is never "generated, then played". It is streamed beat by beat, and each beat is spoken while the next one is being written.

1. **Streamed beats.** The author model streams a lesson as ordered beats (`say` + scene ops), like the drawing DSL's `say()` beats and HeyClicky's streaming draw programs (`VISUALS.md` §2.2). The panel opens on the first token, with a skeleton stage.
2. **Speak beat 1 as soon as its `say` line closes.** The scene ops for beat 1 render as they arrive. While beat 1 is being spoken (~4-6 s), beats 2 and 3 stream in, so the voice never waits on the model.
3. **Two models.** A fast model (Haiku class) writes the opening beat and the scene skeleton. A stronger model (Sonnet class) continues from beat 2, given the skeleton. Both run through the worker's streaming `/agent/anthropic/v1/messages`.
4. **Primitives first.** Beats use a small locked set of scene ops on the vendored runtime (place part, label, flow, highlight, set slider, camera move), so the stream can be rendered incrementally and validated op by op. An op that fails is skipped and logged. It does not kill the lesson.
5. **Audio pipelined.** TTS for beat k+1 is requested the moment its `say` line closes, so speech runs back to back (the L1 prefetch).

Classic prompt hook:

1. The classic companion prompt gains `[LESSON:<topic>]`, used for "how does X work" questions where a moving model would help. The spoken reply goes on immediately and the lesson streams in, with the notch showing "Building a live example…".
2. `LessonAuthor` calls the worker's `/agent/anthropic/v1/messages` with a lesson-author system prompt built from Visualize's references (`studio-director.md`, `studio-engines.md`). The model writes only a compact `STUDIO_CONFIG` (5-7 steps with narration, controls, telemetry) plus a scene module against the locked primitives. It never writes a whole page.
3. The app fills a bundled template (Visualize runtime prebuilt as one JS file in app resources) and loads it.
4. If the page reports `error`, or doesn't report `ready` within 8 s, one repair turn is sent with the error text. If that fails too, the app says so and falls back to the instant tier.
5. Lessons are saved under `~/Library/Application Support/Deskbuddy/Lessons/<slug>/` so they can be reopened.

## Verified tier (phase L3)

`[JOB:visualize <topic>]` runs the full Visualize skill in the agent harness (sources, Evidence panel, two blind reviewers). When the job finishes, the notch offers "Your lesson on X is ready", which opens it in the same panel with the same narrator. Requirements: Node 24+ (this Mac has 22) and Chrome (present).

## Phases

| Phase | Scope | Testable without a valid Anthropic key? |
|---|---|---|
| L1 | Lesson panel, sandboxed web view, Lesson Contract, `LessonNarrator` with ElevenLabs or system-voice fallback, opening a bundled sample lesson built from Visualize's `lru-studio` example | Yes |
| L2 | `[LESSON:]` tag, lesson author, template, repair loop | No, needs the key |
| L3 | Verified tier through the harness and the Visualize skill | No |
| L4 | Realtime engine wiring (`build_live_lesson` tool) | No |

## Risks

- Model-written JavaScript runs in the web view. Mitigations: no network, no file access outside the lesson folder, the single narrow message handler, and a fresh `WKWebView` per lesson.
- Cost: a lesson is a large model output, and each one is metered as credits.
- Visualize evolves fast (v3 to v4 in its changelog). Vendor a pinned commit and record it in NOTICE.
