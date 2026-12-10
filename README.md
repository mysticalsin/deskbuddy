# deskbuddy (working name)

A voice-first AI companion for macOS. It sees your screen, talks back, draws on screen in sync with its speech, dictates into any app, and runs background agent jobs across your apps and browser.

It is built on [farzaa/clicky](https://github.com/farzaa/clicky) (MIT, upstream commit `e71105ce091d`) and extended clean-room. The target behaviour comes from a static analysis of HeyClicky 1.1.7, documented in [`docs/reverse-engineering/`](docs/reverse-engineering/).

## Status
| Phase | Scope | State |
|---|---|---|
| P0 | Base import, rebrand, own worker, signing | in progress |
| P1 | Notch UI + OpenAI Realtime voice | todo |
| P2 | Dictation + on-screen drawing engine | todo |
| P3 | Auth + background agent harness | todo |
| P4 | Integrations (Composio, MCP) + browser extension | todo |
| P5 | Settings, onboarding, billing, routines, L10n, updates | todo |

See [`docs/reverse-engineering/MASTER_PLAN.md`](docs/reverse-engineering/MASTER_PLAN.md).

## Clean-room rules
- Upstream MIT code is reused with attribution (see `NOTICE.md`).
- None of the analysed product's prompts, copy, sounds, voices, videos, icons, extension code or harness code is copied. Specs describe behaviour only.
- The project uses its own backend (`worker/`) and its own keys. It never calls the analysed product's services.

## Layout (current)
- `leanring-buddy/`: upstream Swift app (renamed in P0)
- `worker/`: Cloudflare Worker proxy
- `docs/reverse-engineering/`: specs and plan
