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
- All page chrome is hidden by `lesson-hologram.js` (title, step pills, telemetry, Evidence / Theme / Sound, dock with prev, next, play, presets, Tune, Challenge and reset, captions, the "Now you try" card). The one thing kept is the per-step part labels (see below). Every key event is swallowed so the page's shortcuts cannot change steps; the narrator drives the steps. The mouse is the only interaction: drag to orbit, right-drag to pan, scroll to zoom.
- Transparency: the web view draws no background; html, body, stage and canvas are transparent; WebGL contexts are forced to `alpha: true, premultipliedAlpha: true` and the scene clears to alpha 0 with `scene.background` disabled. The floor shadow (`baseMount`) is removed. Engine C's paper gradient and dot grid are swapped for a clear.
- Part labels synced to the voice: the director's per-step callouts ("Rear power turbine") are restyled as a small light pill with a dark outline plus a leader line, readable on any desktop, and stay hidden until the voice says the part. `labelRevealOffsets(narration, callouts, speechDuration)` finds the first mention of each label (whole label, else the part key, else the label's last word) and turns its word position into seconds, using the real audio duration when known, else 2.6 words per second; a callout never mentioned shows at the start of the step; all fade out when the step ends. They are positioned every frame from the part's projected position, so they follow the part when the object rotates or moves. Everything else stays text-free.
- Gestures: left-drag rotates, right-drag pans the object inside the panel, scroll zooms, and Option + left-drag anywhere on the object (or a drag on the hover move-handle) moves the whole panel with `performDrag`; the moved position is kept for the rest of the lesson. The first click on an inactive panel already works: `WKWebView.acceptsFirstMouse` is false by default, which made AppKit use the first click only to make the panel key, so `LessonWebView` overrides it.
- Readability: a faint light rim glow and a soft drop shadow on the stage, and a light outline on SVG text, so the object reads over dark and light desktops.
- No text near the object: when the Mac is muted the narration goes to the notch (`NotchViewModel` transient message), and so does a failure message.
- Step photos: an optional per-lesson manifest maps a step to an image query. The existing worker `/images/search` finds it, the app downloads the first result, and it floats beside the object as a borderless photo with a soft shadow while the step is spoken, then fades out. The web view's network block stays in place.
- The WKWebView sandbox is unchanged: a content rule list blocks every network load, file access is limited to the lesson's folder, and there is one `WKScriptMessageHandler` (`deskbuddyLesson`) that only receives `{ready, stepChanged, error}`.

## Live tier generation (phase L2, built)

Any topic, authored by a model while Deskbuddy talks, in hologram style. This replaces the earlier idea of a model-written `STUDIO_CONFIG` plus scene module: a small locked op set is far easier to validate, stream and render than a whole page, and one bad op can be skipped without losing the lesson.

1. **Protocol.** The model streams NDJSON beats, one per line: `{"say": "...", "ops": [...]}`. Ops (locked): `part{id, shape: box|cylinder|sphere|cone|torus|tube, size, position, rotation, color, parent?}`, `label{partId, text}`, `flow{from, to}` (animated arrow), `highlight{partId}`, `camera{position, target}`, `photo{query}`.
2. **Validation.** `LessonStreamParser` buffers partial lines and skips prose, code fences and broken JSON with a logged reason. `LessonBeatValidator` enforces the schema and limits (60 parts, 40 ops per beat, finite numbers, capped strings, references to existing parts) and skips an invalid op with a reason instead of failing the lesson.
3. **Author.** `LiveLessonAuthor` POSTs `/agent/anthropic/v1/messages` with `stream: true` (model from UserDefaults `liveLessonModel`, default `claude-haiku-4-5`) and the lesson-author prompt, decodes the Anthropic SSE and yields each beat as its line closes. Beat 1 is spoken as soon as it closes while later beats keep streaming (`LessonNarrationPlan(isStreamingLesson: true)`); the narrator, prefetch, 120 ms scene lead and web view sandbox are reused.
4. **Page.** `lesson-live.html` + `lesson-live.js` on a vendored three.js (a transparent stage with OrbitControls) exposes the director's surface, so the bridge, narrator and hologram script work unchanged. Beats are stored on arrival and their ops run when the voice reaches them. `photo{query}` is handled by the app (the same image search and download as step photos); the page never touches the network.
5. **Entry points.** `[LESSON:<topic>]` in the classic companion reply (parsed and stripped like `[JOB:]`), `deskbuddy://lesson/live?topic=...`, and `deskbuddy://lesson/sample/bicycle`, a bundled 5-beat fixture streamed through the same SSE, parser and validator path with no key.
6. **Verified without a key.** Fake provider and fixture tests; the page in a WebKit harness (transparent corners, labels reveal on schedule and track a part when the camera moves, no network); the real author against a stand-in worker that relays the `claude` CLI as SSE.
7. **Known limits.** Free-form geometry is only as good as the model: a small model tends to draw a big solid cabinet that hides the parts inside it, so the prompt tells it to build open frames and keep parts visible. The op set has no opacity or remove. The repair loop and saving lessons for reopening are not built.

## Verified tier (phase L3)

`[JOB:visualize <topic>]` runs the full Visualize skill in the agent harness (sources, Evidence panel, two blind reviewers). When the job finishes, the notch offers "Your lesson on X is ready", which opens it in the same panel with the same narrator. Requirements: Node 24+ (this Mac has 22) and Chrome (present).

## Phases

| Phase | Scope | Testable without a valid Anthropic key? |
|---|---|---|
| L1 | Lesson panel, sandboxed web view, Lesson Contract, `LessonNarrator` with ElevenLabs or system-voice fallback, opening a bundled sample lesson built from Visualize's `lru-studio` example | Yes |
| L2 | `[LESSON:]` tag, NDJSON beat author, validator, live three.js page, bicycle fixture | Mostly: fixture and a stand-in worker; the real Anthropic key path is untested in the app |
| L3 | Verified tier through the harness and the Visualize skill | No |
| L4 | Realtime engine wiring (`build_live_lesson` tool) | No |

## Risks

- Model-written JavaScript runs in the web view. Mitigations: no network, no file access outside the lesson folder, the single narrow message handler, and a fresh `WKWebView` per lesson.
- Cost: a lesson is a large model output, and each one is metered as credits.
- Visualize evolves fast (v3 to v4 in its changelog). Vendor a pinned commit and record it in NOTICE.
