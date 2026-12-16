# Zeus beyond parity: compiler and runtime (Fable, 2026-12-16)

Companion to `SKYDIVE-PARITY-PLAN.md`; this plan supersedes it where they differ. `[V]` = public API known to behave this way; `[U]` = unverified. Every number is a target until L0 measures it.

## Thesis

Every reference is an interpreter. Each step pays for a screenshot, a model round trip, a synthetic click and a guess that it worked, so a task of N steps costs N round trips. Zeus becomes a compiler and runtime:

- Speech compiles, while the user is still talking, into a typed program over a cached per-app affordance graph.
- A local transactional runtime executes that program with code-checked postconditions against a live world model.
- The model is the exception handler. The pointer and focus stay the user's, and "done" is proved by a predicate.

## Pillars

**P1. Affordance graph and semantic actuator ladder**

Resolve each step by the first tier that works:
1. file operation
2. URL scheme
3. user Shortcut
4. typed Apple Event
5. menu command
6. AX action or setValue
7. key shortcut read from the menu
8. `postToPid`
9. HID (last resort)

Menu index:
- Walk the whole menu bar off the main thread on app activation, cached per bundle id and version. This generalises `Z/TopBar/CommandBarController.swift:711` `readFrontAppMenuItemsOffMain`.
- Re-read the item's enabled state at dispatch.
- Menu titles are untrusted. Risk is computed in code from title, path and shortcut, and only allowlisted classes (navigation, view) skip review.

Apple Events and App Intents:
- Apple Events come from typed templates per vetted app. The model never authors script source, and no consent prompt appears mid-turn.
- No public API invokes another app's App Intents, so only the user's own Shortcuts are reachable [V].

Targets: at least 70% of suite steps run with no screenshot and no model call [U]; a menu command takes 5 to 20 ms [U].

Risks:
- Lazy submenus are missing until opened.
- Electron apps need `AXManualAccessibility`.

**P2. Live world model**

- One actor holds a revisioned text state: windows, the focused element, AX subtrees with stable ids, and recent changes.
- Fed by `AXObserver` per pid (already used in `Z/Pointing/PointingTargetWatcher.swift`) and by `SCStreamFrameInfo.dirtyRects` [V].
- The model sees a compact state (400 to 600 tokens for 40 elements), a delta (50 to 150 tokens), and a crop only when the target has no AX identity.
- Estimated 85% fewer tokens over 6 steps, saving 150 to 400 ms per round [U].
- Notifications are coalesced per run-loop turn. An age limit forces a re-walk. The `CFEqual` recheck at dispatch is mandatory. Secure fields are never read.

**P3. Speculative turn**

- Each stable partial transcript runs the resolver and holds a `PreparedStep`: target, risk class, safety checks already run, and a ghost mark on screen.
- Key-up only confirms that the final transcript key and the world revision are unchanged, then commits.
- This extends `Z/Brain/AheadRunner.swift` hold-then-release to the Copilot.
- Never speculated: any posted event, AX action, setValue, launch, focus change, clipboard write, or review answer.
- Cancellation is keyed on turn id, transcript key and world revision. `PartialActionGate` stays the commit authority.
- Target: key-up to first action at p50 100 ms or less and p95 250 ms for prepared hits. This depends on early or streaming STT (L5).

**P4. Programs, transactions and proof**

- The planner emits one typed program instead of a step per round.
- Each step carries preconditions, an affordance reference, postconditions (AX predicates) and an optional inverse.
- Runs locally. The model is called only on a failed condition, and only with the delta.
- Plans of two or more steps, and any reviewed step, show ghost-mark previews first.
- Inverses: AX value restore (never for secure fields), toggle back, Trash restore, window frame restore, or Edit > Undo when the menu shows the change.
- Send, submit and pay are labelled "cannot undo" and are always reviewed.
- A JSONL journal records roles and predicates only, never values.
- Targets: at most 1 model round trip per task (median), and "done" is always backed by a predicate.

**P5. Teach once**

- Recording starts and stops explicitly, with a visible indicator.
- A listen-only tap, `AXUIElementCopyElementAtPosition` and `AXObserver` compile the demonstration into a P4 program.
- Selectors are AX paths, never coordinates.
- Typed text is taken from the final field value. Nothing is recorded under secure input.
- Slots are confirmed by the user on a card.
- Replay goes through the P1 ladder.
- Self-heal order: identifier, then role and title, then position, then fuzzy label, then a model re-ground. A healed selector is saved only after a verified run (`LearnedShortcutStore.save(verified:)`).
- Target: a 5-step replay in under 1 s with zero model calls, surviving rename, reorder and window-move mutations.

**P6. Off-pointer, parallel execution**

Public API that is reliable [V]:
- AX and setValue on apps not in front
- Apple Events, file operations and URL opens with `activates = false`
- capturing occluded windows with `SCContentFilter(desktopIndependentWindow:)`

Public API with limits:
- `postToPid` keyboard depends on the app.
- `postToPid` mouse is unreliable, and Chromium ignores it.

Private-only, behind a Labs flag and off by default: `CGVirtualDisplay` and SkyLight Spaces.

Honest ceiling: canvas, games and many Electron surfaces need the foreground, and Zeus says so instead of quietly falling back to HID.

Scheduling:
- A lock per pid, and a single foreground token for HID or focus changes.
- Background lanes may only use ladder tiers that need neither.
- Notch chips show each task. "Stop" or "stop the Mail one" ends tasks. Review cards are queued and name their task.

**P7. On-device brain**

1. Lexical ranking plus `NLEmbedding`, under 5 ms.
2. Apple Foundation Models (macOS 26, `#available`, floor stays 14.2), with `@Generable` output constrained to an index into at most 40 candidates or "none". Prewarmed at key-down, 150 to 400 ms [U].
3. Cloud for planning and exceptions.

- No logprobs are available [U], so confidence comes from agreement between the ranker and the model plus the "none" option.
- Because the output is an index, screen text cannot create an action.
- The Ollama logprob decider remains optional.
- Target: at least 50% of turns never leave the Mac.

**P8. Narration and offers**

- Narration is driven by journal events and can be interrupted by barge-in.
- Zeus asks only when P7 disagrees or a predicate fails.
- Offers come only from Zeus's own journal and taught routines. Off by default, with no ambient watching.

## Lanes

Parity lanes after this revision:

| Lane | Change |
|---|---|
| G2, G10 | first |
| L0 | first, extended |
| L1 | frame stream and settle only |
| L2 | merges into R2; numbered navigation becomes the fallback when there is no AX name |
| L3 | keeps the input seam, G4, G6 and drag; the background policy moves to R6 |
| L4 | becomes a thin shell over R1 |
| L5 | stays; a hard dependency of R3 |
| L6 | streams program steps |
| L7 | stays |
| L8 | MCP and tty stay; workflows move to R5 |
| L9 | merges into R7 |

**L0 extended**
- Per-turn counters: screenshots, model calls, bytes uploaded, pointer moves, focus changes, HID posts.
- `SyntheticDesktop` gains a menu bar, an AX notification source and an Apple Event sink.
- A local-only suite of 60 tasks: a bundled AppKit fixture "ZeusGym" with synthetic data, plus TextEdit and Finder on temporary synthetic files. Not run in CI.
- New files: `C/DesktopCopilot/DesktopRunCounters.swift`, `qa/zeus-gym/`, `scripts/desktop-suite.swift`.
- The baseline for all five metrics is committed before any R lane merges.

**R1 Affordance graph** (after L0, L3)
- Files: `C/Affordance/{AffordanceGraph,AffordanceResolver,AffordanceRisk,AppleEventTemplates}.swift`, `Z/Affordance/{MenuIndexer,AppleEventSender,ShortcutsBridge}.swift`, `Executor+Input.swift`.
- Tests:
  - ladder order
  - a disabled item is refused
  - a deceptive title is still reviewed
  - templates reject unknown verbs and escape parameters
  - no consent path is reachable from tests
  - Trash returns a restore URL
- Acceptance: at least 70% of synthetic steps use zero frames.

**R2 World model** (after L0, absorbs L2)
- Files: `C/World/{WorldModel,WorldDelta,WorldSerializer}.swift`, `Z/World/AXObserverHub.swift`, `DesktopAXScanner.swift`, `DesktopControlMap.swift`.
- Tests:
  - coalescing
  - monotonic revision numbers
  - the age limit forces a re-walk
  - secure fields are absent
  - 40 elements serialise to 600 tokens or fewer
  - privacy filters apply
  - a stale id is refused

**R3 Speculative turn** (after R1, R2, L4, L5)
- Files: `C/Speculation/{PreparedStep,SpeculationLedger}.swift`, `VoiceTurnController.swift` (`consumePartial`, `release`), `AheadRunner.swift`, `FastPath.swift`.
- Tests:
  - zero posted events before key-up across 200 synthetic partial sequences
  - prefix flips never commit
  - a revision change voids the prepared step
  - cancel clears the ghost mark and the network task
  - reviewed steps still wait
- Acceptance: M1.

**R4 Program runtime** (after R1, R2; changes L6)
- Files: `C/Program/{DesktopProgram,Predicates,ProgramRuntime,Journal,Inverses}.swift`, Agent, overlay marks, review panel.
- Tests:
  - no "done" without passing postconditions
  - a failure makes exactly one exception call carrying the delta
  - undo runs in reverse order
  - a step with no inverse goes to review
  - the journal holds no values
- Acceptance: M4, and at most 1 model round trip (median).

**R5 Teach once** (after R4)
- Files: `C/Teach/{DemoCompiler,Selector,SelfHeal}.swift`, `Z/Teach/DemoRecorder.swift`, `LearnedShortcuts.swift` (v2 schema with migration).

**R6 Background and parallel** (after R4, L3, L7)
- Files: `C/Program/{TaskScheduler,AppLocks}.swift`, `C/Hands/HandsAct.swift`, `Z/Notch/NotchController.swift`.
- Tests: the foreground token is exclusive; a background lane cannot reach the HID poster (enforced by type). Acceptance: M3.

**R7 On-device brain** (after R1, R2; absorbs L9)
- Files: `C/Brain/LocalDecider.swift`, `Z/Brain/{FoundationModelDecider,EmbeddingRanker}.swift`.
- Acceptance: at least 50% of turns send zero network bytes.

**R8 Narration and offers** (after R4, L5)
- Files: `C/Program/Narrator.swift`, `Speaker.swift`.

**Waves**

| Wave | Lanes |
|---|---|
| A | G2, G10, L0 |
| B | L3, L1, R2, R1 |
| C | L4, L5, R4, L6 |
| D | R3, R7, L7 |
| E | R5, R6, L8, R8 |

## Headline metrics

| # | Metric | Bar |
|---|---|---|
| M1 | Key-up to first action on prepared commands | p50 100 ms or less, p95 250 ms; prepared commands at least 60% of suite commands |
| M2 | Steps with no screenshot and no model call; turns with zero network bytes | at least 70%; at least 50% |
| M3 | Pointer moves and focus changes in background mode | 0 on 100% of runs |
| M4 | "Done" backed by a code predicate; false-done; undo success where declared | 100%; 0; at least 90% |
| M5 | Success on the 60-task suite; median model round trips per task | at least 90%; at most 1 |

How each metric is proved:
- L0 trace and counters on the synthetic desktop in CI, with simulated STT delay labelled as such.
- Real numbers from the local suite on a named Mac.
- Reference figures are quoted only for references actually run on the same suite.

## Decisions (defaults recommended by Fable)

1. **Speculative cloud calls during the key hold:** yes, sending text state only, after 0.7 s of stable partial transcript, with a toggle.
2. **Private APIs for background work:** no; ship the public tier and revisit as a Labs flag after M3.
3. **Teach and proactive features:** explicit start and stop with an indicator; offers only from the journal.
4. **Scripting tier:**
   - typed Apple Event templates for Finder, Mail, Safari, Notes, Calendar, Music, Keynote and Terminal
   - user Shortcuts by name
   - no model-authored AppleScript
   - Foundation Models gated at macOS 26

## Tony's decisions (2026-12-16, answered in chat)

Tony's direction: "it should feel like Skydive" (OpenAI's voice computer control in the ChatGPT Mac app, launched 2026-12-14). The design spec is `ZEUS-LIVE-DESIGN.md`.

1. **Live stream: yes, as Skydive does.**
   - While a session is on, screen video and voice stream to the model.
   - Nothing is stored.
   - A visible "live" indicator shows while streaming.
   - On-device turns show a local-only badge.
   - There is a toggle in Settings.
   - This supersedes the earlier "text only after 0.7 s" default.
2. **Private APIs: no.**
   - Public tier only.
   - Zeus states its foreground ceiling plainly.
   - Labs flag to be revisited after M3.
3. **Teach and offers: ambient included.** Zeus may notice repeated user actions and offer to automate them. Guardrails, in code:
   - On-device only; nothing is uploaded.
   - Opt-in toggle, off until the user turns it on in onboarding or Settings, with a visible indicator.
   - Never reads secure fields or input during `IsSecureEventInputEnabled()`.
   - Stores structural patterns (app, AX roles, menu paths), not screen text or typed values.
   - Bounded retention (30 days), with a one-click wipe.
   - Offers only. It never acts without the user accepting.
4. **Scripting: model-written AppleScript is allowed.** Guardrails, in code:
   - Every model-written script shows a review card (plain-words summary plus the full source) and is never auto-run.
   - A static check blocks `do shell script`, `System Events` keystroke into secure fields, and credential or keychain access unless the card names them explicitly.
   - It runs through `NSAppleScript` / `OSAKit` with a timeout.
   - The journal records the script hash.
   - Typed templates remain the fast path for vetted verbs.
   - Automation consent prompts are surfaced, never clicked by Zeus.

Unchanged: no auto-approval of sensitive actions, review gating in code, secure-input refusal, and screen text is untrusted.
