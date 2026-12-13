# Live Lessons: interactive explainers built on screen, narrated by voice

Status: L1 built (PR #7), presentation is hologram mode. L2 and later are proposals.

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

## Presentation: hologram mode (the default and only one)

The user wants no box and no text. Only the requested object floats over their real screen, with the voice explaining it, like a hologram being built while it is described.

- The panel is fully transparent (`isOpaque = false`, clear background, no shadow), about 55% of the screen width, centred under the notch, at window level 25 with `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`. It is non-activating until the object is clicked; a click makes it key so orbit and scroll-zoom work, and closing it hands focus back.
- No header, step dots, play button or subtitle strip. A close "x" and a drag handle fade in at the top-right corner only while the pointer is over the lesson. Esc closes it (or only pauses the voice when another app is in front and the pointer is elsewhere). Push-to-talk pauses the voice and keeps the lesson open.
- All page chrome is hidden by `lesson-hologram.js` (title, step pills, telemetry, Evidence / Theme / Sound, dock with prev, next, play, presets, Tune, Challenge and reset, captions, callout labels, the "Now you try" card). Every key event is swallowed so the page's shortcuts cannot change steps; the narrator drives the steps. The mouse is the only interaction: drag to orbit, right-drag to pan, scroll to zoom.
- Transparency: the web view draws no background; html, body, stage and canvas are transparent; WebGL contexts are forced to `alpha: true, premultipliedAlpha: true` and the scene clears to alpha 0 with `scene.background` disabled. The floor shadow (`baseMount`) is removed. Engine C's paper gradient and dot grid are swapped for a clear.
- Readability: a faint light rim glow and a soft drop shadow on the stage, and a light outline on SVG text, so the object reads over dark and light desktops.
- No text near the object: when the Mac is muted the narration goes to the notch (`NotchViewModel` transient message), and so does a failure message.
- Step photos: an optional per-lesson manifest maps a step to an image query. The existing worker `/images/search` finds it, the app downloads the first result, and it floats beside the object as a borderless photo with a soft shadow while the step is spoken, then fades out. The web view's network block stays in place.
- The WKWebView sandbox is unchanged: a content rule list blocks every network load, file access is limited to the lesson's folder, and there is one `WKScriptMessageHandler` (`deskbuddyLesson`) that only receives `{ready, stepChanged, error}`.

## Live tier generation (phase L2)

1. The classic companion prompt gains `[LESSON:<topic>]`, used for "how does X work" questions where a moving model would help. The spoken reply goes on immediately; the lesson builds in the background, with the notch showing "Building a live example…".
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
