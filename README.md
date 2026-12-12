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

## Quickstart
1. **Worker**
   ```bash
   cd worker && npm install
   cp .dev.vars.example .dev.vars   # fill in APP_TOKEN (openssl rand -hex 32) + API keys
   npx wrangler dev                 # or: wrangler secret put … && npx wrangler deploy
   bun test                         # auth + routing tests
   ```
2. **App**
   ```bash
   defaults write com.deskbuddy.app WorkerBaseURL http://localhost:8787   # or your deployed worker URL
   defaults write com.deskbuddy.app WorkerAppToken <same APP_TOKEN>
   open leanring-buddy.xcodeproj    # set your signing team, then Cmd+R
   ```
3. Hold **Ctrl+Option**, ask about your screen, and release.

## Layout (current)
- `leanring-buddy/`: Swift app (project and scheme names kept from upstream)
- `worker/`: Cloudflare Worker proxy (`APP_TOKEN`-protected)
- `docs/reverse-engineering/`: specs and plan
