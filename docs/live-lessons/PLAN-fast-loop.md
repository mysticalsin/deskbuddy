# Plan: a fast, trustworthy loop to great live lessons

Status: proposal, 2026-12-13. Nothing in here is built yet.

## The outcome

You ask "how does X work". Within about 2 s Deskbuddy starts talking, and an object that looks like a real thing, with its inside visible, builds on your screen while the voice explains it. Every change we make to get there is checked in seconds, not hours.

## Measured bottlenecks (2026-12-13)

| Loop | Measured | Root cause |
|---|---|---|
| App build, one file changed | 5 s (a build with no changes: 1 s) | Not a bottleneck |
| Install a build | Every install loses all macOS permissions; you re-grant them by hand | The app is signed ad hoc, so each build has a new code hash, and macOS ties the grants to that hash |
| See a lesson look change | About 10 min: build, install, re-grant, open, screenshot, read | The lesson is a web page, but the only way to view it is inside the installed app |
| Full logic tests | 53 s, serial, on 10 cores | One suite at a time; nothing cached; `local-mcp` alone takes 15 s |
| One builder round | 15 to 25 min | It pays every cost above, plus a long context |
| Voice | Never heard | Output volume is 0 and the ElevenLabs key is a placeholder |

## Go or Rust: where they help and where they don't

| Candidate | Verdict | Why |
|---|---|---|
| Rewrite the app, worker, harness or tests in Go or Rust | No | None of the bottlenecks is CPU-bound code. They are waits: permissions, manual viewing, serial runs. A rewrite adds weeks and fixes none of them. |
| Test runner in Go or Rust (parallel, with a cache) | No | About 30 lines of zsh (`xargs -P` plus a content-hash cache) does the same, with no new toolchain. |
| Geometry booleans for cutaways | **Yes, native code compiled to WASM** | Cutting a housing open on every beat is the one CPU-heavy step. manifold-3d is C++ compiled to WASM (Apache-2.0, 0.84 MB) and robust on dense meshes; three-bvh-csg is pure JS. Pick by measurement: if three-bvh-csg takes more than 50 ms per cutaway, switch to manifold. A Rust crate compiled to WASM would add nothing over manifold. |
| Model checking (Rust `stateright`) | No | Our state machines are Swift. Re-modelling them in Rust would duplicate the logic and drift from it. An exhaustive explorer of about 60 lines in the Swift suites checks the real code. |
| Dev stand-in worker in Go (single binary) | Later, only if someone else needs it | Bun runs it today. A Go binary helps only for sharing it with people who don't have Bun. |

## Phases, in order of impact

### Phase 1: the 10-second loop (today)

1. **Stable signing identity.** This needs your yes: it adds one self-signed certificate to your login Keychain, used only to sign Deskbuddy builds on this Mac. The grants then key on the certificate, not the code hash, so they survive rebuilds.
   - Check: install twice in a row; the launch log shows all permissions true both times, with no re-grant.
2. **`tools/lesson-preview`.** Runs the real lesson page from the worktree in a headless WKWebView (the same sandbox as the app), fed by the stand-in worker's Claude CLI stream or a saved fixture. It renders N topics in parallel and writes a contact sheet. The builder's existing throwaway harness becomes this committed tool.
   - Check: edit `lesson-live.js`, and 3 topic snapshots come back in 20 s or less, with no app build.
3. **Commit the stand-in worker** as `tools/dev-worker/`, Bun, Claude CLI bridge, no secrets. Then the loop works in any session, not just this one.
   - Check: `bun tools/dev-worker/main.ts` answers `/chat` from a screenshot in about 2 s.
4. **Parallel, cached tests.** `run.sh` runs the suites in parallel and skips a suite whose sources hash hasn't changed. `--all` forces every suite.
   - Check: a cold full run takes 20 s or less; after a one-file change, 5 s or less; identical results to the serial run.
5. **Write the loop down** in AGENTS.md ("Dev loop") and the memory notes, so later sessions start fast.

### Phase 2: lessons that look real (in progress, sped up by Phase 1)

6. **The scene-code rebuild** (builder, now): the model streams JS with `say()`, written against a helper library (lathe, extrude, tube, the parts library, cutaways, motion, flow) in Visualize's locked look. Statements run as they arrive.
7. **Objective "inside visible" gate.** The preview renders an ID pass and measures how many on-screen pixels belong to interior parts versus housings. Any topic below the threshold fails, so "you can't see inside" becomes a number instead of an opinion.
   - Check: refrigerator, car engine and heart each have at least 25% of their visible object pixels on interior parts, corners with alpha 0, and no statement errors past the first beat.
8. **Cutaway engine choice by measurement** (three-bvh-csg versus manifold WASM), per the table above.
   - Check: each cutaway takes 50 ms or less on the three topics.
9. **On your screen:** install, record the 3 topics live with the voice, and drag with the handle.

### Phase 3: trust (bugs can't come back)

10. **Bugs into properties.** One property test per known fixed bug (about 12 from this project). Swift: a tiny seeded generator helper, no dependency. TypeScript: fast-check (MIT), which needs your yes to download.
    - Check: each test fails with its fix reverted and passes with it restored.
11. **Invariants checked exhaustively** for every pure state machine: the narration plan, realtime turn-taking, the takeover consent gate, the double-tap detector, the shortcut matcher, the job reducer, the focus filter and the browser bridge queues. Exploring every reachable state of a finite machine proves an invariant outright.
    - Check: each invariant either holds, with the state count reported, or is committed as a failing test with its counterexample.

### Phase 4: lean

12. **Dead code out.** Periphery (Swift) and knip (TypeScript) both need your yes to download.
    - Check: zero unused declarations outside a short allow-list, every suite and the build pass, and lines removed are reported. Known so far: `IntegrationsWindowManager`, `ElementLocationDetector` and `CompanionResponseOverlay` are referenced only by themselves.
13. **Your decision: drop whole duplicate paths?** The biggest is the second voice engine (Realtime, about 2,100 lines plus its wiring everywhere, without drawing, pictures or lessons); there are also three transcription providers. This is the only route to removing tens of percent of the code. It's a product call, not a cleanup.

## What I need from you

1. A yes for the local signing certificate (Phase 1, step 1).
2. A yes to download three dev tools: Periphery (Homebrew), knip (through `bunx`) and fast-check (bun dev dependency).
3. Your volume up once when I record Phase 2, so the voice is tested.
4. Later: whether to drop the Realtime engine or keep both engines.
