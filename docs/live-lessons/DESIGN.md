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
- Gestures: left-drag rotates, right-drag pans the object inside the panel, there is no zoom (scroll over the transparent panel reaches the app underneath: the panel ignores mouse events wherever no part of the object is under the pointer), and Option + left-drag anywhere on the object (or a drag on the hover move-handle) moves the whole panel with `performDrag`; the moved position is kept for the rest of the lesson. The first click on an inactive panel already works: `WKWebView.acceptsFirstMouse` is false by default, which made AppKit use the first click only to make the panel key, so `LessonWebView` overrides it.
- Readability: a faint light rim glow and a soft drop shadow on the stage, and a light outline on SVG text, so the object reads over dark and light desktops.
- No text near the object: when the Mac is muted the narration goes to the notch (`NotchViewModel` transient message), and so does a failure message.
- Step photos: an optional per-lesson manifest maps a step to an image query. The existing worker `/images/search` finds it, the app downloads the first result, and it floats beside the object as a borderless photo with a soft shadow while the step is spoken, then fades out. The web view's network block stays in place.
- The WKWebView sandbox is unchanged: a content rule list blocks every network load, file access is limited to the lesson's folder, and there is one `WKScriptMessageHandler` (`deskbuddyLesson`) that only receives `{ready, stepChanged, error}`.

## Live tier generation (phase L2, built)

Any topic, authored by a model while Deskbuddy talks, in hologram style. The first L2 design was a closed NDJSON op set (box, cylinder, sphere ...). It was easy to validate but capped quality: the model could only assemble boxes. The current design lets the model write a short **JavaScript program** against a helper library, the way a studio generator does, and puts the art direction in the runtime instead of the prompt.

1. **Protocol.** The model streams a JS program: `say("...")` statements interleaved with scene code. A pure statement scanner (strings, template literals, comments, nested brackets) emits each complete top-level statement; the page runs each in order as it arrives, in a sandbox, with a try/catch per statement. A failing statement is skipped and logged; the lesson goes on. `say()` closes a beat: the narrator speaks it while the statements after it build.
2. **Sandbox.** Model code runs as a strict-mode function whose parameters are the helper API, earlier variables, and `undefined` for about 70 dangerous globals; `Function`/`eval` are unreachable, endless-loop patterns are rejected. The page has no network: `photo(query)` becomes a message and the app downloads the picture.
3. **Helper API.** Primitives (`lathe extrude tube sweep surface group` plus box/sphere/cyl/cone/torus), 37 parametric parts (gear, bladeRing, turbineDisc, shaft, bearing, spring, pistonCylinder, crank, valve, pipe, coil, compressor, motor, pump, chainDrive, beltDrive, wheel, battery, capacitor, wire, chip, led, magnet, tank, chamber, nozzle, duct, cabinet, cell, planet, wave, heart, cutawayShell, combustor, flame, jetPlume, airflow), booleans (`subtract`, `cutaway` via three-bvh-csg), motion and flow (`animate`, `flow`), and `label highlight view photo pos`.
4. **Internals visible by default.** The runtime, not the prompt, enforces this: housing kinds (chamber, cutawayShell, tank, compressor, motor, pump, nozzle, pistonCylinder, heart) are BUILT open toward the camera (`openShell`: a revolved wall with a wedge left out and flat cut faces, ported from Visualize's cutawayCylinder), so there is no boolean and no cut colour; a solid shape the model builds itself (box, lathe, sculpt) that encloses other parts is still cut open with a CSG wedge (cap in the shell's own clay tone, ghost glass if CSG fails), and `sculpt(..., {slice})` takes the front away with a flat cut; moving parts get a default motion.
5. **Locked look.** Ported from Visualize Engine A: the model picks palette roles only (shell, body, metal, dark, hot, cold, fluid, accent, organic, glass), satin standard materials, soft edge lines, ACES tone mapping, a fixed light rig. A part grows in over about 300 ms and the camera frames the scene as it grows.
6. **Author.** `LiveLessonAuthor` POSTs `/agent/anthropic/v1/messages` with `stream: true` (UserDefaults `liveLessonModel`, default `claude-sonnet-4-6`) and a prompt of about 2.1k tokens (rules, helper catalogue with defaults and anchors, two worked examples). The app only forwards text deltas to the page. The narrator, prefetch, 120 ms scene lead and web view sandbox are reused.
7. **Entry points.** `[LESSON:<topic>]`, `deskbuddy://lesson/live?topic=...`, and `deskbuddy://lesson/sample/bicycle` (a bundled program streamed through the same path with no key).
8. **Verified without a key.** Scanner, sandbox, every helper at default and extreme parameters within a triangle budget, auto-cutaway, prompt-versus-library drift, and the page in a WebKit harness (corner alpha stays 0, no network); the real author against a stand-in worker that relays the `claude` CLI as SSE.
9. **Known limits.** Quality still depends on the model placing parts sensibly (anchors and `pos()` help). Weak: crank rod, chain and belt do not move, the wave oscillates, perspective camera only, label reveal not synced to audio offsets, no regex literals, no infinite-loop watchdog beyond a pattern check. Repair loop and saving lessons are not built.

### Sculpt and real housings

Rounded natural forms (organs, food, animals) are built with `sculpt()`: a smooth-union signed distance field of spheres, ellipsoids, capsules and rounded boxes, meshed with surface nets (own code, smooth SDF normals, adaptive cell size, 36k triangle cap, about 12 to 25 ms). Appliances and machines get one opaque hollow shell (`chamber()`), opened by the automatic cutaway, instead of a glass box; anatomy gets no box. Glass is kept only when the real object is glass, and the `glassEnclosures` metric (budget 0) flags the diagram look.

### The Visualize kit (open housings, airfoil blades, flame and flow)

The look gap against Visualize's turbofan was the geometry kit, not the model. `lesson-live.js` now carries the Engine A kit: `openShell(profile, {openDeg, facing})` revolves any closed wall profile with an open sector (ear-clipped flat cut faces, per-edge crisp normals); `bladeRing` makes real twisted NACA-style airfoil blades (up to 40, merged into one mesh) with an optional spinner; `combustor` is a ring of burners with a flame shader; `flame`, `jetPlume` (two shells, Mach diamonds) and `airflow` (three layered fbm shells) are `ShaderMaterial` volumes whose time uniform follows the motion phase. The three bundle was rebuilt with `ShaderMaterial`, `InstancedMesh`, `BufferAttribute`, `Matrix3`, `Points`, `BackSide`, `AdditiveBlending`, `PCFSoftShadowMap`. Volumes are exempt from the escape check (they cross housings by design), and a part bigger than a housing is never "inside" it.

### Round 5 look: orthographic hero view, light rig, recipes, no shadows

- Camera: orthographic, 6.4 units tall at zoom 1, fixed hero direction; framing is a zoom fitted to the solid parts only (airflow, plume and flame volumes do not count), so the object fills 0.74 to 0.84 of the limiting axis.
- Light: the Visualize rig (warm key, cool fill, rim, hemisphere, environment 0.72). **There are no shadows** (Tony's call): no shadow map, no cast or receive flags, no contact shadow, no ground or base. The object floats; depth comes from the rig, the tones and the contour lines. (The page's CSS drop shadow on the stage, for readability over a desktop, is separate and stays.)
- Flows are instanced streaks (stretched spheres at 0.68 opacity, no guide line or cone), with `blood_red` and `blood_blue` media; a flow inside an airflow or plume is skipped; `jetPlume` carries 44 sparks.
- Recipes: `turbofan({show})` and `reveal(recipe, stage)` build a whole machine stage by stage; `LiveLessonAuthor.userPrompt(forTopic:)` appends one short recipe card when a keyword matches. The system prompt stays under 13,000 characters.
- Sculpts have no contour lines and a darker tissue cap; roles `artery` and `vein` exist.
- More recipes: `fridge` (cabinet, shelves, evaporator, compressor, condenser, valve, closed colour-coded loop) and `lungs` (trachea with rings, three-lobe and two-lobe lungs, bronchial tree, diaphragm breathing with the lungs, alveoli inset). Toaster, coffee maker and the rebuilt heart are not done yet.
- Labels: the dot sits on the first camera-ray hit of its own part (not hidden behind another), chip weight 500, a 1 px graphite leader on a white underlay, an orange dot with a white ring.
- Moving the panel: a plain left-drag on the empty space around the object, or on the pill grab bar at the top centre, moves it (the page tells the app when the pointer is over the object, so a drag on the object still orbits it); Option + drag anywhere also moves, right-drag pans. At least 80 pt of the panel always stays on a display, and another display is allowed.
- Metrics (`design()` in the preview): solid fill, flow sphere markers, shaft/spinner contrast, dark-pixel share, label dots on their own part.

### Reliability and motion

Mistakes that make a lesson look wrong are made hard to write: `inside()` places and shrinks a part into a housing, so it cannot escape; the prompt shows it as the only way to put a part in a housing. Moving things move: library mechanisms and organs animate by themselves, the prompt asks for `animate()` on anything sculpted that really moves, and the `motionParts` metric (a fixture budget of at least one for engine, fridge, heart, lungs, bicycle) checks it. A frame spike was a single CSG cut of one big sculpt, so sculpts are built coarse enough to cut in about 15 ms. The preview records the ten slowest frames split into update, render and `renderer.info` counts to prove where a spike comes from.

## Verified tier (phase L3)

`[JOB:visualize <topic>]` runs the full Visualize skill in the agent harness (sources, Evidence panel, two blind reviewers). When the job finishes, the notch offers "Your lesson on X is ready", which opens it in the same panel with the same narrator. Requirements: Node 24+ (this Mac has 22) and Chrome (present).

## Phases

| Phase | Scope | Testable without a valid Anthropic key? |
|---|---|---|
| L1 | Lesson panel, sandboxed web view, Lesson Contract, `LessonNarrator` with ElevenLabs or system-voice fallback, opening a bundled sample lesson built from Visualize's `lru-studio` example | Yes |
| L2 | `[LESSON:]` tag, scene-code author (JS program), scanner and sandbox, parts library with CSG cutaways, live three.js page, bicycle fixture | Mostly: fixture and a stand-in worker; the real Anthropic key path is untested in the app |
| L3 | Verified tier through the harness and the Visualize skill | No |
| L4 | Realtime engine wiring (`build_live_lesson` tool) | No |

## Risks

- Model-written JavaScript runs in the web view. Mitigations: no network, no file access outside the lesson folder, the single narrow message handler, and a fresh `WKWebView` per lesson.
- Cost: a lesson is a large model output, and each one is metered as credits.
- Visualize evolves fast (v3 to v4 in its changelog). Vendor a pinned commit and record it in NOTICE.
