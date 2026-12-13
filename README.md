# deskbuddy (working name)

A voice-first AI companion for macOS. It sees your screen, talks back, draws on screen in sync with its speech, dictates into any app, and runs background agent jobs across your apps and browser.

It is built on [farzaa/clicky](https://github.com/farzaa/clicky) (MIT, upstream commit `e71105ce091d`) and extended clean-room. The target behaviour comes from a static analysis of HeyClicky 1.1.7, documented in [`docs/reverse-engineering/`](docs/reverse-engineering/).

## Status
| Phase | Scope | State |
|---|---|---|
| P0 | Base import, rebrand, own worker (token auth), vendor IDs removed | built, tested |
| P1 | Notch UI + OpenAI Realtime voice | built, tested |
| P2 | Dictation + on-screen drawing engine | built, tested |
| P3 | Auth + background agent harness | built, tested |
| P4 | Integrations (Composio, MCP) + browser extension | built, tested |
| P5 | Settings, onboarding, billing, routines, memory, updates, 18-language L10n | built, tested |

"Built, tested" means the app compiles and every logic, worker, harness and extension suite passes. Running it end to end still needs your signing team and the API keys and accounts listed in the master plan.

See [`docs/reverse-engineering/MASTER_PLAN.md`](docs/reverse-engineering/MASTER_PLAN.md).

## Clean-room rules
- Upstream MIT code is reused with attribution (see `NOTICE.md`).
- None of the analysed product's prompts, copy, sounds, voices, videos, icons, extension code or harness code is copied. Specs describe behaviour only.
- The project uses its own backend (`worker/`) and its own keys. It never calls the analysed product's services.

## Quickstart (local)
1. **Keys in the Keychain**, one generic password per key name under one service (default `deskbuddy`):
   ```bash
   security add-generic-password -U -s deskbuddy -a ANTHROPIC_API_KEY -w
   ```
   Required: `ANTHROPIC_API_KEY`. Optional, each unlocks a feature: `ELEVENLABS_API_KEY` (spoken replies), `ASSEMBLYAI_API_KEY` (streaming transcription, else Apple Speech), `OPENAI_API_KEY` (realtime voice), `COMPOSIO_API_KEY`, `SUPABASE_JWT_SECRET`, `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`. Check with `zsh scripts/dev-local.sh --check`.
2. **Agent harness and browser host** (once, and after harness changes):
   ```bash
   bash scripts/build-harness.sh --install && bash scripts/build-browser-host.sh --install
   ```
3. **Worker**: `zsh scripts/dev-local.sh` (set `DESKBUDDY_KEYCHAIN_SERVICE` if your keys live under another service). It creates a local app token in the Keychain, writes `worker/.dev.vars` only while the worker runs, points the app at `http://localhost:8787`, and starts `wrangler dev`.
4. **App**: `open leanring-buddy.xcodeproj`, scheme `leanring-buddy`. Without an Apple Developer team, set Signing → Team to None ("Sign to Run Locally"). Cmd+R, grant Microphone, Screen Recording and Accessibility, then hold **Ctrl+Option** and ask about your screen.

Deploying the worker instead: `cd worker && npx wrangler secret put <NAME>` for each key, `npx wrangler deploy`, then `defaults write com.deskbuddy.app WorkerBaseURL <url>` and `WorkerAppToken <token>`.

## Layout (current)
- `leanring-buddy/`: Swift app (project and scheme names kept from upstream)
- `worker/`: Cloudflare Worker proxy (`APP_TOKEN`-protected)
- `docs/reverse-engineering/`: specs and plan
