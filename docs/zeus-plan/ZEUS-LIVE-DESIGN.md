# Zeus Live: DESIGN.md

Written 2026-12-16 by Fable, before any UI work. Base: Zeus main `0085301f`. Path prefixes: `Z/` is `Sources/Zeus/`, `C/` is `Sources/ZeusCore/`, `T/` is `Tests/`. Every number here is a target until lane L0 measures it.

Tony's direction is "it should feel like Skydive", OpenAI's voice computer control in the ChatGPT Mac app. His decisions are recorded in `ZEUS-COMPILER-PLAN.md`: a live screen and voice stream during a session, public APIs only, ambient offers (on-device, opt-in), and model-written AppleScript (always reviewed). Eager commit (section 2) is on by default, under the Speculation setting.

## 0. Principles

1. **One continuous session.** The user can talk, type, watch and take over at any time.
2. **Show the work without hijacking.** The Zeus cursor shows every step. The real pointer and focus stay with the user unless the HID tier is needed.
3. **Intent is visible before it is real.** Every step is shown as a ghost, then committed.
4. **A timer is never consent.** A sensitive action needs an explicit act from the user.
5. **Visual restraint:**
   - No drop shadows on any overlay. Readability comes from contrast plus a two-tone rim: 1 pt inner dark at 60%, 1 pt outer light at 85%.
   - Panels move by plain drag on their body.
   - Every button has a pointing-hand cursor and a hover state (fill +8%, rim to full opacity, 120 ms press timing).
   - No em dashes in copy.
6. **Zeus never sees its own UI.** All Live surfaces are capture-excluded (`CaptureAlwaysExcludedPanel`).

## 1. Session model

**Start.** Four ways in, all calling `LiveSessionController.start(source:)`:
- the shortcut (default Control+Option+Space, which toggles);
- the wake phrase;
- the menu bar item;
- a click on the notch wing.

**Within 100 ms, and before any socket opens:**
- the notch expands to the Live strip (state dot, "Listening", stop button);
- the Zeus cursor fades in beside the pointer;
- the privacy badge shows "Connecting";
- the start earcon plays.

The badge flips to "Live" only when the first audio or frame byte is sent.

**States.** A pure reducer in `C/Live/LiveSessionState.swift`:

| State | Notch strip | Zeus cursor | Enters on |
|---|---|---|---|
| listening | level bars, live partial transcript | rests by the pointer | start, step end, resume |
| preparing | partial transcript, ghost step chips | ghost glide to the candidate | a stable partial resolves |
| acting | step chip "2 of 4 Rename file" | solid, moving | commit |
| asking | amber dot, "Needs you" | parked on the target, ring held | review or ambiguity |
| paused | "You have control", Resume | hollow, frozen | takeover |
| done | green tick, one-line result, Undo | returns home, fades after 1.5 s | all postconditions pass |
| error | red dot, plain reason, Retry | fades | a failed predicate after the exception call |

`done` returns to `listening`.

**Text in the same session.**
- The strip has a text field, focused with shortcut+T or a click. Typing never ends the session.
- A typed line takes the same path as a final transcript.
- The mic stays open. Takeover detection ignores keys sent to the Zeus field.

**End.**
- Triggers: the stop button, Escape twice within 1 s, the shortcut again, or saying "stop listening".
- The sockets close, the stream stops, and the badge clears.
- "Session ended" shows for 1.2 s.
- After 90 s of silence with no running task, the session ends with a 10 s notice. This only ends the session; it never approves anything.

**Push-to-talk stays as the quick-command mode.**
- Outside a session, it opens no strip and no socket unless the cloud is needed. It uses the same compiler, cursor and confirmation.
- Inside a Live session, holding push-to-talk means "commit at key-up", which is the M1 path.

## 2. Acting while talking

**May start on a stable partial** (transcript key stable for 300 ms, world revision unchanged). None of these touch the world:
- resolver, ranking and safety checks;
- model prewarm, and live-stream context already flowing;
- frame grab;
- ghost marks and chips;
- the ghost cursor glide.

**Eager commit at a clause boundary**, before the utterance ends (Live only). All four conditions must hold:
- the risk class is on the navigation/view allowlist;
- the step has a declared inverse;
- it needs no focus change and no HID;
- the clause has been stable through a pause of at least 180 ms.

Examples: open a menu-indexed view, switch tab, scroll, reveal a folder. `PartialActionGate` stays the commit authority.

The R3 invariant becomes: **zero posted events before a commit point.** A commit point is key-up, end of utterance, or an eager clause boundary on an allowlisted step.

**Must wait for the end of the utterance:**
- typing and setValue;
- clipboard writes;
- app launches;
- file operations;
- any step with no inverse.

**Must wait for explicit confirmation:**
- send, submit, delete and pay;
- every step in "review everything" mode;
- a step whose target changed after its ghost was drawn;
- every model-written AppleScript.

**How a step looks at each stage:**

| Stage | Look |
|---|---|
| Ghost | dashed 1.5 pt outline at 55% opacity, hollow cursor, dashed chip |
| Commit | solid within 80 ms, cursor fills, chip goes solid, click ripple |
| Void (prefix flip, revision change, barge-in) | fades in 120 ms, silent, cursor drifts home, never flashes solid |

## 3. The Zeus cursor

Extend `Z/Overlay/BuddyController.swift`, which already flies bezier arcs with one click-through window per screen and one display link.

**Form.** A 22 pt bolt-arrow in the brand accent with the two-tone rim. In Live, rim brightness replaces the blur glow.

**It always moves, whatever the tier.**
- Menu command: glide to the menu title, then to the item frame (or to the menu bar if the item has not been opened yet).
- AX press: glide to the element.
- File operation: glide to the Finder item, or to the notch chip if it is off screen.
- The real pointer does not move.

**Speeds.**

| Speed | Glide | Does the action wait for the glide? |
|---|---|---|
| Watch | 450 to 900 ms, scaled by distance | yes, plus a 150 ms dwell |
| Default | 140 to 240 ms | no; the action fires on commit and the cursor finishes in 60 ms or less |
| Fastest | 0 to 80 ms teleport, with a 100 ms fading streak | never |

**Motion.**
- **Path:** quadratic bezier bulging 8% of the distance (max 60 pt), from `C/Present/CompanionMotion.swift`. Ease-out cubic, no overshoot. Retargeting keeps position and velocity continuous.
- **Arrival:** one pulse ring growing from 1.0 to 1.6 over 180 ms.
- **Click:** a ripple, a 30% dot growing to 28 pt over 160 ms. A double click shows two ripples 70 ms apart. A right click adds a square corner tick.
- **Typing:** a 2 pt caret bar at the caret rect (`CaretLocator`), its rim brightening per chunk. A secure field shows a lock glyph and no caret.
- **Drag:** a 2 pt trail with a hollow square at the source, fading 200 ms after the drop.
- **Scroll:** two chevrons in the scroll direction.

**Multiple displays.** The cursor lives on the display under the target. It crosses at a shared edge, or fades out and in (80 ms each) between displays that don't touch. The review card opens on the target's display.

**Reduce Motion.** No glide and no ripple. The cursor cross-fades in 100 ms and a static ring shows for 400 ms. Watch keeps its dwell.

**When the real pointer moves.** Only at ladder tier 9 (HID), holding the foreground token:
- the Zeus cursor becomes a ring around the real pointer;
- a 2 pt accent rim surrounds the acted-on display;
- the strip reads "Using your pointer".

With HID off (`PhysicalPointerSettings`, which defaults to off), Zeus asks "This app needs your pointer. Allow for this task?" and never falls back silently.

## 4. Annotations and answers

**Marks.** One vocabulary, rendered by `GuidanceOverlayController` with `DesktopOverlayMarks` types. Marks are click-through except where a control exists.

| Mark | Look |
|---|---|
| Circle or box | 2 pt rim outline, 6 pt corner radius, 4 pt inset on the AX frame |
| Arrow | 2 pt, filled head, never crosses the target's centre |
| Step badge | 18 pt numbered disc: dashed for a ghost, filled when active, a tick for 600 ms when done |
| Label pill | at most 6 words; text over 80 characters goes to the answer card |

Marks clear on the next step, on takeover, or after 7 s.

**Answer card.**
- **Placement.** Beside the target, or else lower right. It never covers the target or the review card. It moves by plain drag (the `ExplanationCardDragView` pattern) and remembers its position per display.
- **Style.** Set in Settings or from the card's "Aa" button: text colour, background colour and opacity (40 to 100%), font (system, rounded, serif, mono, Zeus display), size (S, M, L). Presets: Dark, Light, High contrast.
- **Contrast guard.** Under 4.5:1, the rim goes to full strength and a "Low contrast" hint shows. The user's choice is never overridden.
- **Auto-hide.** 6 s plus 60 ms per character, capped at 30 s after speech ends. Hovering pauses the timer, and Pin disables it. A new answer replaces an unpinned card.
- **Buttons.** Copy, Pin, Close.

## 5. Status

**Primary surface: the notch**, or the drawn notch on displays without one. It already carries sessions, approvals, chips and receipts (`NotchModel`, `PrivateActionReceiptStrip`), and it is peripheral. The Copilot bar remains only as the on-demand text entry. The edge rim is reserved for the HID state.

**Strip, left to right:**
1. State dot.
2. Transcript: the last 8 words of the partial, then Zeus's line.
3. Step chip.
4. Privacy badge.
5. Stop.

Hovering expands it to show the last 3 exchanges and the full plan.

**Thinking.** Shown only when the next step is unknown and a model call has been outstanding for more than 150 ms: three rim segments chase around the state dot and the cursor. If the next step is known, the cursor simply moves.

**Plan steps.**
- Chips appear as the program compiles, dashed.
- Ghost badges show on the first 3 resolvable targets.
- A chip goes solid on commit, ticks when its postcondition passes, and turns amber ("Checking") while an exception call runs.

**Parallel tasks (R6).**
- One chip per task: app icon, 2-word name, step count.
- The foreground task's chip has the accent rim.
- Each chip has a stop button on hover.
- Review cards name their task.

## 6. Interrupt, steer, takeover

**Voice barge-in.** The L5 echo gate (level plus text overlap) ducks TTS within 80 ms and stops it by 150 ms. If a program is running:
- in-flight unreviewed steps finish their atomic step;
- the next step is held as a ghost;
- the utterance becomes a steer (amend, append or stop);
- the strip shows "Got it" and the changed chip.

**Typing to steer** works the same way. The affected chips flash their rim once.

**Takeover.** Triggered by a real mouse move over 6 pt, a click, or a key press that is not tagged as Zeus's own and not aimed at a Zeus panel.
- **What stops:** foreground and HID lanes pause before the next posted event, in 10 ms or less, and held buttons are released.
- **What keeps going:** background lanes on other processes continue. A key press in an app a background lane is editing pauses that lane.
- **What you see:** the cursor goes hollow and freezes, the ghosts stay, the strip reads "You have control" with Resume and Stop, and TTS finishes its sentence.
- **Resuming:** Resume, "continue" or "go on", or shortcut+Return. On resume the world revision is rechecked, and if it changed the steps re-resolve and re-ghost before anything commits. There is never an auto-resume.

**Stop.** Escape twice within 1 s, the shortcut, the stop button, or saying "stop". Escape is consumed globally while a run is active.
- Acknowledgement within 10 ms: the kill flag is set before the next posted event, and the button inverts and the dot greys in the same frame.
- The stop earcon plays, the cursor fades, the ghosts clear, and the strip reads "Stopped. 2 of 4 steps done", with Undo if inverses exist.
- A single Escape cancels an open confirmation, or voids the current ghost.

## 7. Confirmation

One pattern, built on `DesktopActionReviewController`. It covers:
- send, submit, delete and pay;
- steps with no inverse;
- every step in "review everything" mode;
- every model-written AppleScript, which also shows the full source and a plain-words summary.

**Layout.** On the target's display, never covering the target:
- the target in a solid accent box with a held ring, and the cursor parked on it;
- one plain sentence generated in code from the affordance, never from screen text (for example "Send this email to Dana Lee" or "Permanently delete 3 files");
- a "Cannot be undone" tag when that is true;
- a cropped target preview;
- the buttons Allow (primary) and Cancel.

**Inputs.**
- Allow: a click, or Command+Shift+Return.
- Cancel: a click, Escape, or takeover.
- Voice approve: "yes", "go" or "allow". Voice cancel: "no", "cancel" or "stop".

**Voice approval is accepted only if all of these hold:**
- the card has painted;
- Zeus is not speaking;
- the utterance is exactly one of the approve words;
- it starts at least 400 ms after paint;
- it passes the echo gate.

Pay, purchase and credential-adjacent actions never accept voice. They need a key or a click (biometric where `BiometricApproval` is configured).

**No auto-proceed, ever.**
- A thin line depletes over 24 s, labelled "Cancels in 24 s". Empty means cancelled. The strip then says "Not sent. Say 'send it' to try again", and the program pauses.
- No setting, mode or model output turns a timeout into approval. There is no "always allow" for sensitive classes.
- Approvals carrying Zeus's own event tag are refused.
- The card is up within 100 ms, which matches Skydive's pause in feel. Requiring an act exceeds it in safety.

**Undo toast.** After a committed step with an inverse, the receipt strip shows something like "Renamed 3 files" with Undo for 8 s.
- Command+Z works while the strip has focus, and "undo that" works by voice for the whole session.
- Inverses run in reverse order and the result is proved by predicate.
- A step with no inverse never shows Undo.

## 8. Sound and haptics

Six earcons, each 250 ms or less, reusing `SoundCatalog`:

| Moment | Sound |
|---|---|
| start | `listen_start` |
| listening resumed | soft tick |
| acting | none (optional tick per commit in Watch) |
| needs you | rising two-note `request` |
| done | `answer_done` |
| error or stop | `failure` or `StopClassic` |

- **Volume and switch:** 35% by default, with a 0 to 100% slider and one off switch.
- **Muting:** muted on built-in speakers while the mic is hot unless the echo gate is active; respects quiet hours.
- **Haptics:** one alignment tap on "needs you" and on takeover acknowledgement, only when the last input was a trackpad.

## 9. Speed feel

| Moment | Budget p50 / p95 |
|---|---|
| Key or wake to visible acknowledgement | 30 / 50 ms |
| Stable partial to ghost mark | 60 / 150 ms |
| Stable partial to first cursor motion | 80 / 180 ms |
| Commit point to first action, prepared (M1) | 100 / 250 ms |
| Commit point to first action, cloud | 900 / 1500 ms |
| Confirmation to card painted | 60 / 100 ms |
| Takeover or stop acknowledgement | 4 / 10 ms |
| Barge-in to TTS duck | 50 / 80 ms |

**How we hit them:**
1. All acknowledgement is local, before any network call.
2. The cursor leaves toward the best candidate and retargets smoothly.
3. No spinner when the next step is known.
4. Chips stream line by line.
5. Narration trails the action and never gates it.
6. "Done" is shown on the predicate, not on the model's word.
7. In Default and Fastest, animation never delays an action.

## 10. Privacy surface

**The badge always shows one of three states:**

| State | Look | Meaning |
|---|---|---|
| On this Mac | green outline, house glyph | zero network bytes this turn |
| Live | filled accent, glyphs for mic, screen or text-only, provider on hover | shown only while bytes are flowing |
| Paused | grey | nothing is leaving |

The badge is driven by transport counters, never by intent. Clicking it opens the last turn's bytes and frames, and shows whether text state or pixels were sent.

**Private mode** forces "On this Mac" and fails closed.

**Nothing from the screen or audio is stored.** The journal holds roles and predicates only.

**Ambient offers (Tony's decision):**
- on-device only and off until enabled;
- an indicator shows while they are on;
- structural patterns only;
- never under secure input;
- 30-day retention, with one-click wipe;
- offers only, never acts.

## 11. Settings

One "Zeus Live" card:
1. **Cursor speed:** Watch, Default or Fastest.
2. **Start in:** Voice or Text.
3. **Answer card style:** preset, colours, opacity, font, size.
4. **Earcons:** on/off and volume.
5. **Review:** Sensitive actions (default) or Everything. There is no "never".
6. **Speculation:** on (default) or off. Off disables eager commit and speculative calls; ghosts remain.
7. **Live screen and voice stream:** on (default) or text-only.
8. **Ambient offers:** off by default.

Shortcut and wake phrase stay in Voice settings.

## 12. Where it beats Skydive

1. **Instant menu commands.** "Export as PDF" goes through the menu index in 5 to 20 ms, with no frame and no round trip. The cursor still shows where.
2. **Background work.** "Rename those in Finder while I keep writing" runs off-pointer through AX and Apple Events. The pointer and focus never move (M3), and a notch chip tracks the task.
3. **Undo.** Every reversible step has a proved inverse and a spoken "undo that".
4. **Teach once.** You show it once, then fill a slot card; replay takes under 1 s with zero model calls.
5. **On-device turns.** Half of turns never leave the Mac, and the badge proves it.

Also: "done" is a code predicate, and a timeout can never approve.

## 13. Implementation map

**Extend:**
- `Z/Overlay/BuddyController.swift`, `BuddyModel.swift`, `BuddyOverlayView.swift`
- `Z/Overlay/GuidanceOverlayController.swift`, `Z/DesktopCopilot/DesktopOverlayMarks.swift`
- `Z/DesktopCopilot/DesktopActionReviewPanel.swift`
- `Z/Notch/NotchModel.swift`, `NotchView.swift`, `NotchController.swift`, `PrivateActionReceiptStrip.swift`
- `Z/Voice/GeminiLiveSession.swift`, `OpenAILiveSession.swift`, `Z/DesktopCopilot/DesktopLiveSessionProfile.swift`
- `Z/App/VoiceTurnController.swift`
- `Z/Explanation/ExplanationDesktopCard.swift` (drag reuse)
- `Z/DesktopCopilot/DesktopCopilotSettings.swift`, `C/Sound/SoundCatalog.swift`

**New:**
- `C/Live/LiveSessionState.swift`
- `C/Live/LiveCursorMotion.swift`
- `C/Live/LiveCommitPolicy.swift`
- `C/Live/LiveConfirmPolicy.swift`
- `C/Live/AnswerCardStyle.swift`
- `C/Live/LivePrivacyBadge.swift`
- `Z/Live/LiveSessionController.swift`, `LiveAnswerCardPanel.swift`, `LiveStripView.swift`, `GSZeusLiveCard.swift`

**Lanes:**
- **UX1, session shell.** Wave B, after L0; needs L3 for takeover and global Escape. Reducer, strip, start/end, cursor motion driven by today's executor steps, answer card, earcons, settings, and the privacy badge from counters. This ships the Skydive feel on the current engine.
- **UX2, compiler surfaces.** Waves D and E:
  - ghost-then-commit and eager commit (after R3 and L5);
  - plan chips and the undo toast (after R4 and L6);
  - unified confirmation with voice (after L7 and L5);
  - parallel chips (after R6);
  - local badge (after R7).

**Tests** (synthetic data via `SyntheticDesktop` and a fake clock):
- **Reducer:** a table of every state against every event; no path from timeout to approved; takeover reaches paused from every state; no auto-resume.
- **Commit policy:** 200 synthetic partial sequences post zero events outside commit points; eager commit refuses any step that has no inverse or is off the allowlist.
- **Confirm policy:** voice is refused before paint, during TTS, inside a longer utterance, and for the pay class; an own-event tag is refused.
- **Cursor math:** durations per speed; continuity on retarget; Reduce Motion yields zero path samples; Default and Fastest never delay an action.
- **Badge:** Live only if the byte counters are above zero; local only if they are zero.
- **Snapshots** (`Z/App/SnapshotRenderer.swift`): the strip in 7 states, ghost versus solid marks, the confirmation card, answer card presets, the HID rim.
- **Lint:**
  - no shadow modifier in `Z/Live` or the touched overlay views;
  - every Live button has pointer-cursor and hover modifiers.
- **Stop:** zero posted events after the kill flag.

**Acceptance:**
1. Start to strip plus cursor is at most 50 ms at p95.
2. Stop and takeover acknowledgement is at most 10 ms at p95, with zero events after.
3. No approval without an explicit user event, across the whole reducer table.
4. Zero real-pointer moves on non-HID runs.
5. The cursor reaches the target for 100% of committed steps at Watch.
6. Zero shadows, zero em dashes, and every button has the pointer cursor and hover.
7. Voice and text interleave with no reconnect.
8. Undo is offered if and only if an inverse exists.
