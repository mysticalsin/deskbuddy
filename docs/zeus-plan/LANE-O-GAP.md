# LANE-O-GAP: audit of Zeus-native 508345ac (#1256) against PLAN.md Lane O

Author: Fable (advisor), read-only audit of Zeus `508345ac` and OpenSky `b8a5347`. Saved by the coordinator.
`ZN` = Zeus-native, `OS` = OpenSky.

## 1. Verdict

The merged port is a faithful translation of OpenSky's pure logic and its model-step safety path, but it does not meet the plan's safety rules or gate rules. Present and correct: validator, control map, patch thresholds (84 / 0.3% / 320), AX scanner, single-use AXPress with no pointer retry, repeat block, pointer tolerances. Model-proposed clicks, typing, unsafe chords, record and copy always pass through an "Allow once" card that never reads `drive.autonomy`. Three things break the plan's rules:
- There is no master switch. The feature is on for every chat message, voice turn and live session, and live desktop tools default to on.
- Typed, bar and `zeus desktop` CLI commands skip review entirely, which OpenSky does not allow.
- The review card's keyboard approval is observed but not consumed, so the approving keystroke also lands in the target app.

Numbered navigation is absent because the port pinned `bb309e4`, nine commits before `cb0ef2c`. Tests cover the pure helpers well, but almost none of the named safety behaviours at executor level.

Recommendation: keep Tony's code and layout, drop O1 to O8, and run the hardening packages G1 to G11 below, starting with default-off and the review floor.

## 2. Capability ledger (PLAN 2.4)

| # | Item | Status | Zeus evidence | Risk |
|---|---|---|---|---|
| 1 | One `desktop` tool, 14 actions, max 8 steps, 0 to 1000 coordinates | done | `ZeusCore/DesktopCopilot/DesktopAction.swift:23-37, 319-397, 528-570` | Low |
| 2 | Local commands, phrase tables (67 rows, same as OpenSky) | done, review deviation | `DesktopLocalCommands.swift:189-412` | High: see S2 |
| 3 | Review card: crop, exact text, Allow once, 24 s timeout | partial | `DesktopActionReviewPanel.swift:54-214` | High: see S3; primary display only; no panel tests |
| 4 | Approval bound to pixel patch and AX identity; AXPress; no second click | partial | `DesktopCopilotExecutor.swift:451-472, 590-593, 913-939` | Medium: S7, S8 |
| 5 | No-visible-change detection, batch abort, repeat block | done, weakly tested | `DesktopControlMap.swift:434-478` | Medium: S10 |
| 6 | Takeover tolerances; Esc stops | partial | `DesktopInputGuard.swift:6-83`; Esc local only, `DesktopCopilotBarPanel.swift:271-281` | High: S5 |
| 7 | AX control map, privacy filters, hints off by default | done | `DesktopAXScanner.swift`, `DesktopControlMap.swift:94-185` | Low; no AX seam for tests |
| 8 | Numbered navigation | missing | none | Feature gap (pin `bb309e4`) |
| 9 | Local "point to X", label only | done | `DesktopCopilotExecutor.swift:280-340` | Medium: S9 |
| 10 | Overlay marks: label, box, line, badges | partial | `DesktopOverlayMarks.swift` | Badges missing with item 8 |
| 11 | Screenshot, region copy, record 1 to 15 s | done, defects | `DesktopCopilotExecutor.swift:493-512, 773-841` | Medium: S2, S13 |
| 12 | Providers | partial | `DesktopInputGuard.swift:249-281` | Missing Codex, MiniCPM, routerlive; Gemini resumption unused |
| 13 | Key rules | partial | `DesktopInputGuard.swift:284-322` | Medium: S11 |
| 14 | Custom instructions, language, tolerance | done | `DesktopCopilotSettings.swift:29-63` | Low; not in settings catalog |
| 15 | Conversation follow-up routing | done | `DesktopLocalCommands.swift:468-500` | Low |
| Z | Voice replies, multi-display, notch | partial | primary display only, `DesktopCopilotExecutor.swift:134-139` | Second display fails |

Test spec: 24 tests (18 portable, 6 app). Missing Swift equivalents: 15 `control-guard` cases (about 3 partial), 10 `numbers`, 7 `mac-controls`, 3 of 5 `input-guard`; realtime/gemini only protocol JSON; gateway/local providers about 2 of 38.

## 3. Safety findings, most severe first

- **S1. No master switch; on by default.**
  - No enabled flag exists, and `enableLiveDesktopTools` defaults to true (`DesktopCopilotSettings.swift:134`).
  - Every chat message (`ChatModel.swift:415-447`) and every voice turn (`VoiceTurnController.swift:1447-1450`) is checked.
  - Every Gemini Live and OpenAI Realtime session with screen sight gets the desktop tool, and frames go out faster: 4 s to 1 s, and 5 s to 1.5 s.
- **S2. Typed, bar and CLI commands skip review.**
  - `DesktopCopilotAgent.swift:116-120` sets `runLocalOnly = !fromVoice || ...`. OpenSky still reviews any step where `needsReview` is true.
  - `zeus desktop "type ..."`, `"press primary+q"`, `"click"` or `"record 15"` run with no card when CLI control is on.
- **S3. Keyboard approval is observed, not consumed.** `DesktopActionReviewPanel.swift:173-175` uses a global monitor, so Cmd+Shift+Return also reaches the target app. There is no paint gating (`:67-70`) and no own-event rejection.
- **S4. Synthetic events are untagged; no lease against Drive.** `DesktopCopilotExecutor.swift:973-1037` posts without `eventSourceUserData`. A Copilot chord can trigger Zeus tiling or cancel Drive.
- **S5. Esc stops a run only when the bar is key.** `DesktopCopilotBarPanel.swift:271-281` uses a local monitor. Keyboard takeover is a 45 ms poll. Live sessions never arm the monitor.
- **S6. Secure-input refusal covers only `AXSecureTextField`.** `DesktopCopilotExecutor.swift:621-630` has no `IsSecureEventInputEnabled()` check and does not cover `press`.
- **S7. No patch recheck at the raw click.** After the approval-time check, the pointer moves and the bar parks before the click. AX identity is rechecked only when a control matched.
- **S8. Non-click compare is downscaled.** It runs at 480 px wide (`:932-938`), so it is about nine times less sensitive.
- **S9. The pointing regex captures chat messages.** `ChatModel.swift:418` sends "Highlight the three biggest risks..." to the Copilot.
- **S10. Guard state survives the end of a run.** Only `cancel()` resets it.
- **S11. Provider boundary gaps.**
  - `URLSession.shared` follows redirects, so a screenshot body can be re-sent.
  - LM Studio accepts any HTTPS host.
  - API keys are read from environment variables, and the `/usr/bin/open` child inherits them.
  - Gateway model ids are free text with no ModelCap check.
- **S12. Keyboard steps started from the bar likely land in the bar itself.** It stays key (`DesktopCopilotBarPanel.swift:68`). Inferred, not run.
- **S13. Smaller defects.**
  - Recording timestamps are wrong.
  - `DesktopEarlySpeechGate` has no caller.
  - The card and bar always use the primary display.
- **S14. Gate rules.**
  - No fail-first evidence: implementation and tests arrived in one squash commit.
  - Only 5 of 18 portable tests are bound in the feature map.
  - No `trusted-native-fixture` obligation and no `qa/regressions.json` entry.
  - No `docs/OPENSKY-INTEGRATION.md`.
  - `Resources/NOTICES.txt`, the file that ships in the bundle, has no OpenSky notice.
  - The gateway app test can scan the real frontmost window on a trusted Mac.

## 4. Revised Lane O (replaces O1 to O8)

Every package commits failing tests first, then the fix, then a final "gate bindings and wiring" commit.

- **G1. Master switch, default off.** Serial, first.
  - Adds `desktopCopilot.enabled` (default false) and sets live tools to default false.
  - Guards the agent, chat, voice, CLI and both live sessions.
  - Chat pointing works only via `/desktop` or the bar.
- **G2. Review floor for every entry point.** Each step is reviewed unless `needsReview` is false, CLI included. A Trusted autonomy test, plus a guard reset at run end.
- **G3. Review card hardening.** Parallel with G2.
  - Consumed Carbon hotkey, only while painted.
  - Fake clock for the 24 s timeout, single use, own-event rejection.
  - Panel tests.
- **G4. Input seam.**
  - Tags every event with `DriveInputAttribution.eventTag`.
  - Recording poster for tests.
  - `IsSecureEventInputEnabled()` check for `type` and `press`.
  - Refuses while Drive runs.
- **G5. Click-time recheck.** Patch plus AX recheck right before the raw click; full-resolution non-click compare; the bar resigns key before keyboard steps.
- **G6. Takeover monitor and global Esc.** Event-based monitor that ignores own-tagged events; consumed global Esc while busy.
- **G7. AX seam and guard spec tests.** The 7 `mac-controls` cases and the 15 `control-guard` cases, driven through the executor with fakes.
- **G8. Numbered navigation.** Port of `numbers.js` with its 10 test cases.
- **G9. Provider boundary.**
  - Session that rejects redirects.
  - LM Studio loopback only.
  - No API keys from the environment; stripped environment for child processes.
  - ModelCap per decision U-B.
- **G10. Gate, notices, integration doc.**
  - `docs/OPENSKY-INTEGRATION.md` and `Resources/NOTICES.txt`.
  - Feature-map bindings, plus a trusted journey obligation.
  - Regression entries, settings catalog, and a user-run journey script.
- **G11. Small parity fixes.** Recording clock, dead speech gate, Gemini resumption, multi-display.

Order: G1, then G2 with G3 and G10, then G4, then G5, G6, G7 and G9, then G8, then G11.

Overlap with Lane L is limited:
- G1 touches `ChatModel.swift` and `VoiceTurnController.swift`, so merge it before L2's wiring commit.
- Shared qa files take one open PR at a time.

## 5. Decisions for Tony

| # | Decision | Fable's recommendation |
|---|---|---|
| U-A | Typed, bar and CLI commands that click, type, press unsafe keys, record or copy: show the review card? | Yes, for all three. No skip toggle. The CLI is callable by agents. |
| U-B | Desktop Copilot and live desktop tools off until switched on; gateway model ids pass ModelCap? | Off by default for both. Enforce ModelCap on the Zeus brain; refuse known above-Sonnet gateway ids. |
| U-C | Scope of "whole OpenSky" still missing. | Port numbered navigation and the `0e9eb61` env hardening, pinned at `cb0ef2c`. Drop Codex, MiniCPM and routerlive explicitly. Multi-display goes in G11. |
