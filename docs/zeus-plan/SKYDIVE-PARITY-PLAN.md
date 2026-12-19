# Zeus desktop agent: speed and parity plan (Fable, 2026-12-16)

Sources: surveys in `/private/tmp/claude-501/s/430862650803/scratchpad/refs/` of Freefall (MIT), DeskDive (MIT/Apache), OpenSky (MIT), Altitude (Apache), localdive (Apache), opendive (MIT) and OpenSkydive (MIT); clones in `/Users/tony/dev/Zeus-native-wt/_refs/`. Base: Zeus main `0085301f`.

Path prefixes: `Z/` = `Sources/Zeus/`, `C/` = `Sources/ZeusCore/`, `T/` = `Tests/`.

Facts confirmed on main:
- `Z/DesktopCopilot/DesktopCopilotAgent.swift:144` still has `runLocalOnly = !fromVoice || ...`, so G2 (#1260) is a hard prerequisite.
- The executor already has test seams (`frameCaptureOverride` and friends at `DesktopCopilotExecutor.swift:85-88`).
- Partials already flow (`VoiceTurnController.swift:222-266`, `C/Voice/PartialActionGate.swift`).

Every target below is unmeasured today. L0 records the baseline first. Simulated (Freefall) or Linux-only (DeskDive capture) reference numbers are not used as bars.

## 1. Target latency budget (Apple Silicon, warm, push-to-talk)

| Stage | Best real reference | Zeus p50 / p95 | How |
|---|---|---|---|
| Key-up to transcript | OpenSkydive 104 ms (M4 Pro) | 80 / 200 ms | Early transcription: for local engines, run `transcribeVoice` at each in-hold pause of 180 ms or more; reuse it at key-up if no voiced audio followed, else transcribe only the tail |
| Router | opendive parse 0.0008 ms, Freefall about 1 ms | under 0.3 / 1 ms to a tier decision | Tiered router ahead of the 30-check chain: T0 sync tables (stop, approval, phrasebook, InstantTable), T1 AX label match from cache, T2 existing awaited lanes, T3 model. Partials pre-classify, never dispatch |
| Local path, transcript to first visible action | OpenSkydive 65 ms | 30 / 70 ms (key-up to action 120 / 280 ms) | T0/T1 hit, cached AX element, AXPress, no screenshot for `needsReview == false` steps, no fixed sleeps |
| Model path, key-up to first action | OpenSky Gemini Live 1.31 s median, OpenSkydive local Qwen 551 ms | cloud 900 / 1500 ms, local decider 250 / 500 ms | Streamed one-step-per-line dispatch, warm connections for every provider, cached prefix, frame captured during the hold, JPEG encode concurrent with the AX read |
| Per-step capture | Altitude 17 to 18 ms | 2 / 17 ms frame read; encode off the action path | Persistent single-display `SCStream` holding the latest frame as a `CGImage`; JPEG only for model upload; pixel-hash skip |
| AX | OpenSkydive 20 ms per probe, opendive 2 s cache | cached under 1 / 3 ms, cold walk 40 / 120 ms | Per-pid element cache invalidated by `AXObserver` and frontmost-pid change; `CFEqual` identity recheck at dispatch |
| Verify | opendive settle 100/160/600 ms, DeskDive VLM 404 ms | 60 / 250 ms keyboard, 120 / 400 ms pointer | Settle-by-quiet on stream frames; cascade: AX value/focus predicate, region hash, full compare, model only if inconclusive |
| Stop / takeover ack | DeskDive 10.7 ms stop | 4 / 10 ms | Event-based monitor replacing the 45 ms poll (`Executor:200`), consumed global Esc, kill flag checked before every posted event |

Parallel safety checks: secure-input state, patch recheck, AX identity and blocklist run concurrently while the overlay shows the target. The event posts only after all pass; a reviewed step still waits for the card.

## 2. Feature parity matrix

| Feature | Zeus now | Take? | Source | Lane |
|---|---|---|---|---|
| Hot-path trace, synthetic Desktop bench | missing | yes | OpenSkydive Practice, Freefall bench | L0 |
| Persistent single-display capture, hash-skip | all displays + JPEG round trip | yes | OpenSkydive, Altitude | L1 |
| Settle-by-quiet, verify cascade | fixed sleeps, double capture | yes | opendive, DeskDive | L1 |
| Click-time recheck (G5) | missing | yes | OpenSkydive | L1 |
| AX element cache with ids | one walk per turn | yes | Freefall, opendive | L2 |
| Numbered navigation (G8) | missing | yes, always reviewed, 20 s refs | OpenSky | L2 |
| Drag | missing | yes, always reviewed, buttons released on every exit | Altitude, Freefall | L3 |
| `postToPid` background clicks | AXPress only | yes, tier 2 after AXPress | Freefall | L3 |
| Unicode chunk typing, own-event tags, secure-input refusal (G4) | partial | yes | OpenSkydive | L3 |
| Event takeover, global Esc (G6) | 45 ms poll, local Esc | yes | DeskDive, Altitude | L3 |
| Tiered router | linear chain | yes | OpenSkydive | L4 |
| Early STT | batch after release | yes, local engines only | Freefall, OpenSky | L5 |
| Voice barge-in with echo gating | key press only | yes, extends `SpeechEchoGate` | localdive | L5 |
| Streamed line-per-command dispatch | buffered JSON | yes | Freefall, opendive | L6 |
| Warm connections, prompt caching, reject feedback, forced verify before done | Anthropic/OpenAI warm only | yes | Altitude | L6 |
| Provider boundary (G9) | open | yes | OpenSky | L6 |
| Approval modes | single | partly: "sensitive" (default) and "everything"; no "never"; resets on provider change | OpenSky | L7 |
| Guide mode | missing | yes, downgrade to marks in code | OpenSkydive | L7 |
| Private mode | missing | yes, fail closed | Freefall | L7 |
| Multi-display Copilot (G11) | primary only | yes, display under target | Altitude, DeskDive | L7 |
| Unify Drive and Copilot | two engines | yes, one executor, Drive as adapter | Zeus | L7 |
| Permission UX | lazy checks | yes, without `tccutil` | Altitude | L7 |
| MCP desktop tools | missing | yes: observe, act, point, status, stop | DeskDive, Freefall | L8 |
| MCP elicitation for confirms | missing | notice only; the on-screen card stays the authority | localdive, DeskDive | L8 |
| CLI approval via tty one-time code | CLI skips review until G2 | yes | OpenSky headless | L8 |
| Saved workflows | LearnedSteps only | yes, up to 8 local steps, approvals apply | OpenSky, Freefall | L8 |
| Logprob decider | missing | yes, optional | localdive | L9 |
| Per-app notes, "again" window | partial | fold into L4 tables | Freefall | L4 |
| Dexter / VLX grounding | missing | no | n/a | n/a |

## 3. Lanes

Prerequisites: G2 (#1260) merges first; G10 (notices, integration doc, bindings) right after as a qa-only PR.

**L0. P0 speed: trace, seam, bench.** Add Copilot stages to `VoiceStage` (route, ax, frame, model first line, review shown, post, settle, stop ack) and per-round marks. A `DesktopHost` protocol (frames, AX, input poster, clock) with a `SyntheticDesktop` fake note app (scripted frames, AX tree, recording poster, scripted transcript and model stream; stand-in STT and model delays labelled simulated). Pure-move split of `DesktopCopilotExecutor.swift` into `+Capture`, `+Input`, `+Verify` so later lanes are disjoint. Files: `C/Voice/VoiceLatencyTrace.swift`, new `C/DesktopCopilot/DesktopHost.swift`, `DesktopLatencyBudget.swift`, `Z/DesktopCopilot/DesktopCopilotExecutor*.swift`, `scripts/voice-latency.py`, new `T/ZeusCoreTests/DesktopLatencyTraceTests.swift`, `T/ZeusAppTests/DesktopBenchAppTests.swift`. Tests: trace ordering, first-mark-wins; the bench counts captures, JPEG decodes and sleeps per step (fails first at today's 3 captures). Acceptance: baseline table committed; log line carries no transcript or screen text. Risk: the pure move hides behaviour changes; no-logic-diff review.

**L1. Frame stream, settle, verify cascade (absorbs G5).** One display, no JPEG round trip, no fixed sleeps. Files: new `Z/Screen/DesktopFrameStream.swift`, `Executor+Capture.swift`, `Executor+Verify.swift`, new `C/DesktopCopilot/DesktopSettle.swift`. The stream starts at key-down or wake, stops 10 s after the run, and stops immediately when a review opens. Tests: fake-clock settle (quiet, late change, timeout), cascade order, patch recheck at click time, full-resolution compare (S8). Acceptance: at most 1 frame read per step; capture and verify rows met. Risk: stale frames; each frame carries a sequence number and age limit.

**L2. AX cache and numbered navigation (G7, G8).** Files: `Z/DesktopCopilot/DesktopAXScanner.swift`, `C/DesktopCopilot/DesktopControlMap.swift`, new `C/DesktopCopilot/DesktopElementCache.swift`, `DesktopNumbers.swift`, `Z/DesktopCopilot/DesktopOverlayMarks.swift`. Tests: OpenSky's mac-controls (7) and numbers (10) cases reimplemented, invalidation on notification and pid change, stale identity refused, privacy filters on cached names. Acceptance: AX row met; numbered picks always reviewed. Risk: stale cache; `CFEqual` recheck mandatory before any press.

**L3. Input seam and actions (G4, G6, drag, background clicks).** Files: new `Z/DesktopCopilot/DesktopInputPoster.swift`, `Executor+Input.swift`, `C/DesktopCopilot/DesktopInputGuard.swift`, `C/DesktopCopilot/DesktopAction.swift`, `Z/DesktopCopilot/DesktopCopilotBarPanel.swift`. Tests through the recording poster: every event tagged; `IsSecureEventInputEnabled` refuses type and press; refusal while Drive runs; drag releases on cancel; AXPress then `postToPid` order; control-guard (15) cases; Esc consumed while busy; own events ignored by the takeover monitor. Acceptance: stop-ack row; pointer never moves in background mode. Risk: apps ignoring `postToPid`; settle must confirm, otherwise report failure, no silent HID retry.

**L4. Tiered router.** Files: new `C/Intent/TurnTierRouter.swift`, `Z/App/VoiceTurnController.swift` (`understand`, `complete`), `C/DesktopCopilot/DesktopLocalCommands.swift`. Keeps precedence for stop, approval answers and explicit lanes; tightened pointing regex (S9). Tests: golden table of about 150 synthetic utterances failing first where a desktop command is reached late; precedence; partials never dispatch. Risk: route regressions in Visualize, SecondBrain, Explain; the golden table covers them.

**L5. Early STT and voice barge-in** (after L4, same file). Files: new `C/Voice/EarlyTranscription.swift`, `BargeInPolicy.swift`, `Z/Voice/SpeechInput.swift`, `Z/Voice/Speaker.swift`, `finishTurn`. Tests on generated audio: reuse when only quiet follows, discard on resumed speech, at most 2 early runs, cloud engines excluded, echo rejection by level plus text overlap, stop word alone cancels. Risk: clipped final words, self-triggered barge-in.

**L6. Streamed model path (G9).** Files: `Z/DesktopCopilot/DesktopCopilotAgent.swift`, new `C/DesktopCopilot/DesktopStepStream.swift`, `Z/Brain/KeyDownWarmer.swift`. One JSON step per line, each through the existing validator and review gate; 8-step cap and repeat block enforced incrementally; a later invalid line aborts the rest; `cache_control` on system and tool prefix; redirect-rejecting session. Tests: parser fuzz, first step dispatched before stream end, reviewed step blocks later lines, redirect refused, LM Studio loopback only. Risk: early dispatch cannot be retracted; unreviewed classes stay as narrow as today.

**L7. Modes, multi-display, unification, permission UX.** Files: new `C/DesktopCopilot/DesktopSafetyMode.swift`, `Z/DesktopCopilot/DesktopCopilotSettings.swift`, `Z/Settings/GSDesktopCopilotCard.swift`, `Z/DesktopCopilot/DesktopActionReviewPanel.swift`, `Z/Mac/DriveController.swift`, `C/Mac/DrivePlan.swift`. Tests: Guide never reaches the poster; Private fails closed on unknown target window; mode resets on provider change; model output cannot change the mode; each `DriveStep` maps to a validated step; card on the target display. Risk: Drive drift; adapter behind a flag for one release.

**L8. MCP desktop tools, tty approval, workflows.** Files: `C/MCP/ZeusControlMCP.swift`, `Sources/zeus-cli/main.swift`, new `C/DesktopCopilot/DesktopWorkflows.swift`. Tests: `desktop_act` cannot clear a review; elicitation cannot approve; tty code single use; workflow `{{input}}` inserted literally. Risk: agent-callable surface; master switch and CLI control flag apply.

**L9. Logprob decider (optional).** Files: new `C/DesktopCopilot/DesktopDecider.swift`, calibration data, the Ollama call. One token over labelled AX options, calibrated softmax; below 0.6 asks. Tests: readout math, illegal symbols masked, low confidence asks, screen text only in the options block. Risk: needs a logprobs-capable server.

**Waves.** A (serial): G2, G10, L0. B (parallel branches, qa commits one PR at a time): L3, L1, L2, L4, L6, merged in that order. C: L5 (after L4), L7 (after L1, L3), L8 (after L7), L9 (after L2, L6). Each lane keeps its feature-map and regressions bindings as a final commit, rebased when it takes the qa slot.

## 4. Decisions for Tony (recommended defaults)

1. Make the Copilot executor the only action engine; Drive becomes an adapter, flagged for one release. Yes.
2. Approval modes: "sensitive actions" (default) and "review everything"; no "never"/yolo. Yes.
3. MCP confirms: elicitation only informs; only the on-screen card or tty code approves. Yes.
4. Local models: L9 uses the user's own Ollama/llama.cpp server; no bundled weights or sherpa-onnx. Yes, last and optional.

## 5. Not copied

Python/Electron brains over a socket; OCR-first targeting; real-cursor HID glides as default; prompt-level confirms; "never"/yolo approval; raw-coordinate "millisecond clicks"; regex-only risk gate; Dexter/VLX/Qwen grounder workers; simulated benchmarks reported as real; `tccutil reset`, ad hoc signing, self-updaters; 8x8 average hash; dispatch from interim transcripts; verbatim phrase tables, prompts and tests (reimplement clean-room or add NOTICES); Codex, MiniCPM and routerlive providers.
