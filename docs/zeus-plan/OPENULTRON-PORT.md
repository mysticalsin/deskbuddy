# OpenUltron to Zeus port plan

Source: OpenUltron (github.com/codeWithNitish01/OpenUltron), commit 997ff41, Apache 2.0, a derivative of OpenJarvis. Reviewed read-only on 2026-12-17. Zeus base: origin/main 4d32142c.

OpenUltron is a Windows 10/11 Python app that pairs a voice assistant with Pilot, which drives the PC by voice. Most of its features already exist in Zeus or are being built in a lane. This plan covers the real gaps only.

## Already in Zeus

| OpenUltron | Zeus |
|---|---|
| Offline wake word, offline STT | `Voice/WakeWordListener.swift`, `Dictation/SpeechEngines.swift` (FluidAudio, WhisperKit, Apple Speech) |
| TTS, metallic voice | `Voice/UltronVoiceEffect.swift`, Kokoro, ElevenLabs |
| Instant commands | `Intent/InstantTable.swift`, `FastIntent.swift` |
| Text-first UI reading | `DesktopAXScanner.swift`, `DesktopControlMap.swift` |
| Risky-action confirmation | G2 review floor, `Policy/PolicyEngine.swift` |
| Owner lock | `BiometricApproval/` (Touch ID) |
| Scheduler, morning brief, operators | `Routines.swift`, `RoutineLaunchd.swift`, `Proactive.swift`, `ZeusWatch.swift` |
| Calendar read | EventKit in `FastActions.swift`, `TodayController.swift` |
| Memory | `UserMemory.swift`, `SecondBrain/`, `AssistantMemoryGate.swift` |
| Recipes | `Learn/LearnedShortcuts.swift` (R5 extends) |
| Traces, evals, bench | `FlightRecorder.swift`, `SilentEvalHarness.swift`, L0 bench |
| MCP, browser control | `ZeusControlMCP.swift`, `BrowserAgent/` |
| Model routing, local fallback | `ModelRouter.swift`, `Brain/` |

## Being built in a lane

| OpenUltron | Lane |
|---|---|
| Pilot cursor and pill | UX1 |
| Esc twice and mouse-move stop, password-field refusal | L3 |
| Numbered controls | R2 |
| Menu, app open, AppleScript | R1 |
| Echo rejection and barge-in | L5 (planned) |
| Act on each streamed line | L6 (planned) |
| "Done" only once seen on screen | R4 (planned) |

## Port lanes

### U1. Voice ID (L)

**Goal:** wake and spoken approvals respond only to the enrolled owner.

**Approach:**
- FluidAudio's bundled WeSpeaker Core ML embedder turns AVAudioEngine pre-roll into an embedding.
- The embedding is compared by cosine against the mean of three enrolment clips.

**Files:**
- `ZeusCore/VoiceID/{VoicePrint,VoiceIDPolicy,SpeechSeconds,VoiceEnrollmentPlan}.swift`
- `Zeus/VoiceID/{VoiceEmbedder,VoicePrintVault,VoiceEnrollmentView,GSVoiceIDCard}.swift`
- A hook in `WakeWordController.swift`.
- A verdict input on `SpokenApprovalCapture.swift`.

**Rules:**
- The voiceprint stays on device, at file mode 0600, with one-click delete.
- Voice ID is a filter, never authorisation.
- Wake fails open.
- A spoken "yes" fails closed to the review card when the speaker is unjudged or mismatched.

**Tests:**
- synthetic embeddings at the threshold boundary;
- under 0.8 s of speech returns "unjudged";
- the enrolment mean is unit length;
- forget wipes the vault;
- a broken model never deafens wake.

### U2. Egress scrub and untrusted envelope (S)

**Goal:** no key, OTP, card number or labelled password reaches a cloud model through tool results, AX text or memory.

**Files:**
- `ZeusCore/Security/{EgressScrubber,SecretPatterns,UntrustedEnvelope}.swift`
- Luhn reused from `Wiki/SensitiveInfoScanner.swift`.
- Call sites in `Brain/Providers`.

**Rules:**
- Scrub before logging too.
- Show the count of hidden items, never their values.

**Tests:**
- fake keys in documented example formats;
- Luhn pass and fail;
- an OTP near "verification code";
- idempotence;
- ordinary numbers left unchanged.

### U3. Timed reminders, timers, mail read and draft (M)

**Approach:**
- Reminders: EventKit `EKReminder` with an alarm.
- Timers: UserNotifications.
- Mail: Mail.app through R1's fixed templates, read and draft only.

**Rules:**
- Sending is always a review card.
- Mail bodies pass through U2's envelope.
- Mail waits for R1; reminders can start now.

**Tests:**
- a fake-clock parse table: "at 7", "in 20 minutes", "tomorrow", and a past time rolling forward;
- drafts never reach a send verb.

### U4. Local look and tagged-crop fallback (M)

**Goal:**
- Outside Live sessions, answer "what's on my screen" on device (Vision OCR plus AX text, then the user's Ollama vision model).
- Send one window crop only when the target has no AX name.

**Approach:**
- Tags are drawn at the top-left corner of each control.
- The model returns a number, not pixels.

**Rules:**
- A named target makes zero crops.
- Secure fields are refused.
- Crops are never stored.
- The byte counter matches the badge.

**Depends on:** R2, L1, U2.

### U5. Session hygiene (S)

**Goal:** Live disarms after five quiet minutes, and only one run is allowed at a time. There is no auto-resume.

**Depends on:** UX1 merged.

## Licensing

- **Translated logic carries attribution.** Apache 2.0 permits translating pure logic: speech-seconds gating, scrub patterns, the reminder time parser, the tagging rule. Those files carry a change notice, with an entry in `NOTICES.md` and `Resources/NOTICES.txt` that names OpenUltron 997ff41 and OpenJarvis.
- **Reimplemented from the idea:** prompts, phrase tables and UI art.
- **Not taken:** the CC BY 3.0 head scan and Edge TTS.
- **Speaker model:** WeSpeaker ResNet34 (VoxCeleb, CC BY 4.0), through FluidAudio, downloaded on request.

## Not ported

- **Windows-only:** UIA, SendInput, the Tauri/React front end, and the PyO3 crates.
- **Telemetry that phones home:** PostHog, Supabase and update pings.
- **Outside the product, and unsafe in a public app:**
  - the crypto miner (`mining/`);
  - the bug-bounty scanner;
  - the self-modifying coder (`self_dev.py`).
- **Message senders and remote control:**
  - 30 chat channels and Telegram, which send messages on the user's behalf;
  - the phone link and a2a, a remote control surface guarded by one static key.
- **Weaker than Zeus's existing checks:**
  - the regex-only risk gate (Zeus has G2 plus L3);
  - LLM fact extraction from every turn, which conflicts with `AssistantMemoryGate`.
- **Fail-open Voice ID for approvals:** OpenUltron accepts unjudged speech for approvals; Zeus falls back to the review card instead.

## Order

Only 2 Swift builds may run at once.
1. U2 and U1 now. Their tests come first; they build when a slot frees.
2. U3 reminders next; mail after R1 merges.
3. U4 after R2 and L1 merge.
4. U5 after UX1 merges.

## Top gaps

1. Voice ID (U1).
2. Egress secret scrub (U2).
3. Timed reminders and mail read and draft (U3).
