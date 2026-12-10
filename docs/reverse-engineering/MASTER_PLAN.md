# Clone Master Plan: HeyClicky-equivalent macOS companion

Specs (clean-room inputs; builders work ONLY from these, never from hc_work/harness or the vendor prompts):
- `REBUILD-SPEC.md`: topology, protocols, backend contract
- `SETTINGS_AUDIO_LLM.md`: 14 settings pages, audio routing, per-feature model map, permissions flow
- `VISUALS.md`: overlays and window levels, the model-to-visual protocol, the drawing API, takeover
- `EXTENSION.md`: 27 browser ops, CDP mapping, refs, safety, tab groups
- `OSS_GAP.md`: the MIT base (farzaa/clicky), the gap matrix, module layout

Corrections after verification: the OSS project's team is `6D7X9GGZAW`, not the vendor's `2UDAY4J48G`. The type tag is `[TYPE:x,y…]`. The 24 kHz realtime rate is derived, not seen as a literal.

## Ground rules
1. Base is farzaa/clicky (MIT); keep its LICENSE and attribution.
2. Rewrite from scratch: prompts, persona, copy, translations, sounds, voices, videos, icons, name, extension code, harness code.
3. Delete `ff.mp3` and `eshop.mp3` (third-party music). Replace every vendor identifier: team ID, PostHog key, FormSpark, Mux, Sparkle feed and key, ElevenLabs voice.
4. Own backend only: never call api.heyclicky.com and never use their embedded keys.
5. Every phase ends with a real build, a demo, and passing acceptance tests. No phase is "done" on diff review alone.

## Architecture
```
app/        Swift 6 / SwiftUI, local SPM package (≈27 modules: Core, Notch, Voice, Dictation, Draw, Overlay,
            Agents, Browser, Integrations, Auth, Billing, Settings, Onboarding, Proactive, L10n, …)
harness/    Bun + TS agent runner (H1 contract: /turn /steer /cancel /events, MCP client, tools, compaction)
worker/     Cloudflare Worker: LLM proxy + metering, realtime token mint, Composio session, Stripe, crons
extension/  MV3: native port, CDP ops (AX snapshot refs, Input.*, screenshots), tab groups, safety gates
host/       Swift native-messaging host (4-byte framing ⇄ app local MCP /mcp)
skills/     our own SKILL.md set (integrations, browser, deploy…)
```

## Phases
| Phase | Scope | Demo / acceptance |
|---|---|---|
| **P0** Base & rebrand | Import OSS, rename, strip vendor IDs and music, own worker (/chat /tts /transcribe-token) behind an auth key, sign with your team | App builds and launches; Ctrl+Option voice turn works end to end; points at an element with `[POINT]` |
| **P1** Notch + Realtime voice | NSPanel notch (level 26), notch chat (double-tap Ctrl), OpenAI Realtime WS (24 kHz PCM16), PTT + always-on with barge-in gate, response queueing, voice picker, muted-Mac clipboard fallback | Talk to it hands-free and interrupt mid-reply; typed chat in the notch; the voice changes when you pick another |
| **P2** Dictation + visuals | Double-tap dictation into any field (AX/paste, secure-input guard, cleanup), JavaScriptCore drawing engine with our own pieces API, speech-paced strokes, cursor overlay (1000), canvas (999), cards (25), tags `[POINT] [HIGHLIGHT] [SHAPE] [TARGET] [TYPE:] [IMAGES]`, multi-display mapping, scroll follower, clear rules | Ask "explain this chart": it speaks while drawing arrows and labels in sync, and the drawing clears on Esc or a screen change |
| **P3** Auth + agents | Supabase auth with a deep-link callback and Keychain; Bun harness (tools, exec scripting, update_plan, ask_user, compaction, job folders, restart); app-side jobs UI (edge shelf, ink note); takeover with consent + Esc | "Make me a one-page PDF summary of my Downloads invoices" runs as a background job and the result lands in output/ |
| **P4** Integrations + browser | Composio MCP, custom MCP connectors (Keychain secrets), app local MCP server, native host, our MV3 extension implementing the EXTENSION.md protocol, our own skills | Agent drafts a Gmail reply; agent fills a web form in a signed-in site, stopping at submit |
| **P5** Product | Settings (all 14 pages), onboarding + permission guide, billing/paywall (Stripe), routines/crons, proactive/morning suggestions, memory, 18-language L10n, Sparkle, analytics | Fresh-install walkthrough to the first successful task; parity checklist against SETTINGS_AUDIO_LLM.md |

## Needed from the owner
- Repo location + product name
- Apple Developer team ID (signing, notarization)
- API keys/accounts: OpenAI (Realtime + Responses), Anthropic, Cloudflare, Supabase, Composio; optional Stripe, Gemini, ElevenLabs, PostHog/Sentry
- Optional: run the original under mitmproxy once to capture request schemas (recipe in handoff)
