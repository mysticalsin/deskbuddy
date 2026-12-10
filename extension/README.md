# Deskbuddy browser extension

Chrome MV3 extension that lets the Deskbuddy agent drive the browser through the native-messaging host `com.deskbuddy.browser` (see `docs/P4-CONTRACTS.md` §1, §3, §4). Plain ES modules, no bundler, no runtime dependencies. All page access goes through `chrome.debugger` (CDP 1.3); there are no content scripts and no host permissions.

## Load it unpacked

1. Open `chrome://extensions` (or `edge://extensions`, `brave://extensions`), turn on **Developer mode**.
2. **Load unpacked** and pick this `extension/` folder.
3. The welcome page opens on first install. The toolbar dot is grey until the Deskbuddy app is running and has selected this profile, and blue while connected.

The manifest carries a public `key`, so the unpacked dev build always gets the same ID:

```
iilgdkgajlaokimpmhdbpmcfdkggkfin
```

## How the ID connects to the app

The native host only talks to extension IDs listed in `~/Library/Application Support/Deskbuddy/BrowserBridge/extension-ids.txt` (one per line; contract §1). The app's installer writes that file with the dev ID above and the store ID once there is one, and writes `com.deskbuddy.browser.json` into each Chromium browser's `NativeMessagingHosts/` folder with:

```json
"allowed_origins": ["chrome-extension://iilgdkgajlaokimpmhdbpmcfdkggkfin/"]
```

If the ID is missing from either place, the popup shows **setup** ("not set up for this browser yet"): Chrome reports the host as not found or forbidden. To test by hand before the installer exists:

```sh
mkdir -p ~/Library/Application\ Support/Deskbuddy/BrowserBridge
echo iilgdkgajlaokimpmhdbpmcfdkggkfin >> ~/Library/Application\ Support/Deskbuddy/BrowserBridge/extension-ids.txt
```

The private key that matches the manifest `key` is **not** in the repo. It is only needed to pack a `.crx` with the same ID; loading unpacked needs just the public key. If it is lost, generate a new pair (below), replace `key`, and update the ID here, in `extension-ids.txt` and in the app's installer.

```sh
openssl genrsa -out deskbuddy-extension-dev.pem 2048
openssl rsa -in deskbuddy-extension-dev.pem -pubout -outform DER | base64 | tr -d '\n'   # → manifest "key"
openssl rsa -in deskbuddy-extension-dev.pem -pubout -outform DER | openssl dgst -sha256 -binary \
  | xxd -p | tr -d '\n' | head -c 32 | tr '0-9a-f' 'a-p'                                  # → extension ID
```

## Layout

| Path | Purpose |
|---|---|
| `manifest.json` | MV3 manifest (contract §4 permissions, pinned dev `key`). |
| `background.js` | Service worker: wires Chrome events to the bridge and the native connection, popup messages, toolbar state, reconnect alarm. |
| `src/limits.js` | Every time budget, size cap, storage key and name in one place. |
| `src/messages.js` | Error messages returned to the app (the app matches the phrases listed at the top). |
| `src/textRules.js` | URL allowlist, group title / say / colour normalisation, slugs, file names. |
| `src/clock.js` | Clock (real or virtual), timeouts, per-key queues. |
| `src/bridge.js` | `BrowserBridge`: turns, owners, owned/kept/claimed/attached tabs, `execute`, `end`, `stop`, `sweep`, Chrome events, persistence. |
| `src/tabSession.js` | Attach path, the CDP command wrapper (re-checks turn, page and scheme before every call), load / quiet / settle waits, refs, isolated world. |
| `src/snapshot.js` | Accessibility snapshot: node filter, visibility pass, 600-node / 640 KB budget ranked by distance, refs. |
| `src/modelView.js` | The text the model reads: one line per node, and diffs after actions. |
| `src/steps.js` | Batch-able operations: open, click (with dismiss), fill, press, scroll, wait_for, back, upload. |
| `src/batch.js` | Batch validation and runner; single actions run as one-step batches. |
| `src/operations.js` | Other task operations (snapshot, extract, screenshot, coordinates, type, javascript, dialog, download, keep, close, stage_file, page_site, tabs) and the dispatcher. |
| `src/tabPolicy.js` | Tab groups, claims of the user's tabs, other jobs' tabs, keeps, closing, folding, `show`. |
| `src/inputDevices.js` | Mouse/keyboard through `Input.*`, the key allowlist, click-point resolution. |
| `src/presence.js` | Glow, cursor and speech bubble, drawn in the isolated world. |
| `src/downloads.js` | `download`, naming into `~/Downloads/Deskbuddy/<job-slug>/`, page-started downloads. |
| `src/uploads.js` | `stage_file` chunks and `upload` into file inputs or intercepted file choosers. |
| `src/connection.js` | Native port: hello, ready / stop / command, results, connection state, self-update when idle. |
| `src/pageFunctions.js` | Functions that run inside pages (sent as source text; each is self-contained). |
| `popup.html`, `welcome.html`, `ui/` | Popup (status, jobs with Show buttons, Stop, cursor toggle) and welcome page. |
| `icons/`, `tools/make-icons.js` | Blue-dot icons and the script that draws them. |
| `test/` | `bun test` suites with a fake `chrome` and a virtual clock. |

## Tests

```sh
cd extension && ~/.bun/bin/bun test
```

`test/fakeChrome.js` provides a scriptable fake `chrome` (tabs, windows, tab groups, storage, downloads, native ports, and `debugger.sendCommand` answered per CDP method, overridable per test) and a virtual clock, so 8 s load waits and 20 s wait_for limits run instantly. Page functions such as the fill gate run for real against small fake elements.

## Dev notes

- Reload after edits from `chrome://extensions`. The service worker console has `deskbuddyBridge` and `deskbuddyConnection`.
- Icons: `~/.bun/bin/bun tools/make-icons.js` rewrites `icons/`.
- The only network-facing channel is the native port. Popup and welcome page fetch nothing remote (no favicons).
- Error phrases the app classifies (`src/messages.js`): "Stale or unknown reference", "did not respond in time", "ran out of time", "still loading", "is navigating", "Element is not clickable" / "is obscured" / "is not visible" / "is off-screen", "Browser access stopped", "Chrome detached", "tab was closed".
- Behaviour follows `docs/reverse-engineering/EXTENSION.md`; all code, copy and icons here are our own.
