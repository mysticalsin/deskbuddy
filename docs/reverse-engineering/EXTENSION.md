# HeyClicky Chrome extension v0.6.6: behaviour and protocol spec (clean-room)

Source: `/tmp/claude-501/hc_ext/src/` (static reading only; the extension was never loaded).
Citations: `bg` = background.js, `core` = core.mjs, `pop` = popup.js, `wel` = welcome.js, `mark` = mark.js, `bub` = bubble.js, `SK` = clicky-browser SKILL.md and its references. `app` = strings pulled from the HeyClicky app binary (`c/app_strings.txt`), `host` = strings from `Helpers/ClickyBrowserHost` (`c/host_strings.txt`).

Tags: **[O]** observed at file:line. **[I]** inferred (reasoning given).

This document describes behaviour, data shapes and algorithms. It does not copy the vendor's code. Error texts appear only as short prefixes, because the app sorts errors by matching substrings, so a compatible clone has to keep those prefixes.

---

## 0. Component map

```
 agent tool call ("browser" tool, operation=...)
        │
 HeyClicky.app (Swift, ClickyBrowserBridge)  ── local HTTP on 127.0.0.1:<port> ──┐
                                                                                   │  browser_poll / browser_reply
 ClickyBrowserHost (native messaging host, stdio, 4-byte LE length + JSON) ───────┘
        │  chrome.runtime.connectNative('com.heyclicky.browser')
 background.js (MV3 module service worker)
        │  BrowserBridge (core.mjs) + ModelView (core.mjs)
 chrome.debugger (CDP 1.3) / tabs / tabGroups / windows / downloads / storage / alarms
```

- [O] The native host name is `com.heyclicky.browser` (bg:58; app string).
- [O] manifest.json has no `content_scripts`, no `scripting` permission and no `host_permissions`. All page access goes through `chrome.debugger`. The only code that runs in pages is string-built functions sent through `Runtime.evaluate` / `Runtime.callFunctionOn` (core:1456-1841).
- [I] The host is a thin relay. Its strings include `Library/Application Support/Clicky/BrowserBridge`, `ClickyBrowserExtensionID.txt`, `chrome-extension://`, `http://127.0.0.1:`, `application/json`, `structuredContent`, `browser_poll`, `heyclicky://settings/browser`, an NSURLSession data task, a dispatch semaphore and NSTask launching. So it reads the app's port and token (the app writes `connection.json` there), long-polls the app with an MCP-style `browser_poll`, posts extension replies with `browser_reply`, and runs `open heyclicky://…` for `openApp`. It checks that the caller's origin is the extension ID stored in `ClickyBrowserExtensionID.txt` (or the `…DevelopmentID.txt` one).
- [O] app strings: the native-messaging manifest is written to `NativeMessagingHosts/` with `allowed_origins`, description "HeyClicky browser connection", path `Contents/Helpers/ClickyBrowserHost`. The Chrome Web Store ID is `bphdnlcghkpiaoiplkhfofpfboddahce`. Browsers the app recognises: Chrome (Stable, Beta, Dev, Canary), Edge, Brave, Arc, Vivaldi and Chromium.

---

## 1. Architecture

### 1.1 Service worker lifecycle
- [O] The manifest declares `background.service_worker = background.js` with `type: module`, and `minimum_chrome_version` 120.
- [O] Startup order (bg:4-6): the `runtime.onMessage` listener is registered first. Every other listener is set up inside a `guard(label, fn)` that catches exceptions and adds `"label: message"` to `startupProblems`, which the popup shows (bg:5, pop:203-205).
- [O] It builds one `BrowserBridge(chrome, uuid, {store})` (bg:14-26) and one `ModelView` (bg:44), and exposes both as `globalThis.heyclickyBridge` / `heyclickyModelView` "for the service worker's console and the Chrome for Testing fixtures" (bg:40-45).
- [O] `bridge.restore()` runs at once. `connect()` awaits it before opening the port (bg:39, 54).
- **Keepalive.** [O] The comment at bg:219-220 says the open native-messaging port keeps the worker alive for as long as Chrome is open. There is no ping loop. [O] An alarm named `reconnect` with `periodInMinutes: 0.5` (bg:240-243) calls `connect()` (a no-op while a port exists) and `applyUpdateWhenIdle()` on every tick. Its job is to reconnect and wake the worker; it is not a keepalive in itself. [I] 30 s is Chrome's minimum alarm period from v120.
- [O] `connect()` is also called by `runtime.onStartup`, by `runtime.onInstalled` (which also opens `welcome.html` when `reason === 'install'`), at the top level when the worker starts, and on `{type:'connect'}` from the popup or welcome page (bg:168, 244-252; pop:251; wel:45).
- **Self-update** [O] (bg:218-239). Chrome normally applies an update only when the extension is idle, and the open port means it never is. `runtime.onUpdateAvailable` sets `updateWaiting`. `applyUpdateWhenIdle()` runs after every command, stop, alarm tick and result. When no Clicky is working (`inFlight === 0`, and either no tasks or the app is unreachable), it saves `bridge.savedState()` with a timestamp to `storage.local.clickyTabsAcrossUpdate`, checks once more, then calls `chrome.runtime.reload()`. `execute` and `stop` are wrapped to count `inFlight` (bg:30-38).

### 1.2 Native port, handshake and reconnect
- [O] `connect()` (bg:50-84):
  1. It returns at once if a port exists or a connect is already running.
  2. `profileId`: it reads `storage.local.profileId`, uses `crypto.randomUUID()` if there is none, and always writes the value back (bg:55-57). The ID belongs to one Chrome profile (storage.local is per profile) and persists until the extension is uninstalled.
  3. `chrome.runtime.connectNative('com.heyclicky.browser')`.
  4. It posts `{type:'hello', protocol:1, profileId}` (bg:81).
- [O] On `onDisconnect` (bg:59-63), `lastError` becomes `runtime.lastError.message`, or "Open HeyClicky to reconnect." if Chrome gave none. If this is still the current port, it is cleared, every flag is reset, and `bridge.stop("the connection to the HeyClicky app dropped (…)")` runs with handOver=false, so tabs are left as they are. Nothing reconnects straight away. The next alarm tick (≤30 s), or opening the popup or welcome page, reconnects.
- [O] Host-message handling is in §7.
- [O] Connection state (bg:87-94) gives one word, used by the popup, the welcome page and the toolbar icon:
  - `working`: the host said `selected:true` and `bridge.tasks.size > 0`.
  - `connected`: `selected:true` with no tasks.
  - `profile`: a port exists and `app` is reachable, but this profile is not the selected one.
  - `offline`: a port exists and the host has spoken, but the app is unreachable. Also used with no port when `lastError` is set.
  - `setup`: `lastError` matches /not found|forbidden/i (the host is not installed, or this origin is not allowed).
  - `checking`: connecting, or no information yet.
- [O] Toolbar (bg:96-117): while `working`/`connected` it shows the normal icon; otherwise the `-off` icon. The badge is blue `#2f7bff` showing `' '` (a dot) only while `working`. The title changes with the state.

### 1.3 Persistence
| Key | Area | Contents | Ref |
|---|---|---|---|
| `profileId` | local | UUID | bg:55-57 [O] |
| `cursorOverlay` | local | bool, default true (popup toggle) | bg:211-217, pop:247-249 [O] |
| `clickyTabs` | session | `{owned:[[tabId,owner]], homes:[[owner,{groupId?,windowId}]], kept:[[tabId,{owner,why}]]}` | bg:14-26, core:277-293 [O] |
| `clickyTabsAcrossUpdate` | local | `{state: clickyTabs-shape, at: ms}`; used once, ignored if older than 10 min | bg:12-24, 232 [O] |

[O] `persist()` runs after `end`, `sweep`, `keep`, after any `open`/`close` (core:562), and when an owned tab is closed (core:407). `restore()` merges state without overwriting entries that are already loaded (core:285-293).
[O] Kept only in memory: running tasks, claims, attached tab state (refs, epoch), dialogs, stages, downloads, labels, says and colours.

---

## 2. Command table

### 2.1 Envelope
- [O] Host → extension: `{type:'command', id, task, operation, owner?, groupTitle?, cursorColor?, say?, tabId?, …op params}`. The whole message object goes to `bridge.execute()` (bg:76). `type` and `id` pass through and are ignored.
- [O] Extension → host: `{type:'result', id, result}` on success, or `{type:'result', id, error:"<string>"}` on failure (bg:76-77). There are no numeric error codes; every error is a plain message.
- [O] Before it is sent, every result goes through `ModelView.forModel(result, request)` (§3.4).
- [O] The extension removes the internal fields `inBatch`, `afterSteps` and `deadline` from incoming requests, so the host can never set them (core:541-542).
- [O] Turn metadata applied on every task-scoped call (core:549-560):
  - `owner` (string): the Clicky or thread that owns the tabs; the `task` is mapped to it.
  - `groupTitle`: normalised to collapsed whitespace and at most 32 chars, ending in "…" when cut. The default is "HeyClicky" (core:39-43).
  - `cursorColor`: must be `#rrggbb`.
  - `say`: the progress line, whitespace collapsed, at most 160 chars.
- [O] The first task-scoped call of a new `task` adds it to `tasks` and **clears every keep held by that owner** (core:550-555).
- [I] A task ID has the form `<owner>/<turn>`: `sweep` works out the owner as the part before the last `/` (core:215). The app's `owner` is its thread ID.
- [O] Every result object can also carry `downloads: [DownloadReport]` for downloads the page started that belong to this task (core:486-498, 561).
- [O] The host's per-call timeouts, from the comment at core:9-11, are 25 s by default, 45 s for `batch`/`wait_for` and 60 s for `download`. The extension's own limits (core:12) are: load 8 s, saving 3 s, batch 30 s, single action 20 s, batch reserve 3 s, 20 batch steps, wait 10 s by default and 20 s at most, observe 12 s, locate 1.5 s, download 45 s, file chooser 4 s, cursor glide 240 ms.

### 2.2 Shared preconditions inside the extension
- [O] **Stopped tasks**: once a task has ended or been stopped, every later call fails with "Browser access stopped for this turn: <reason>. …" (core:434). `assert(task)` runs again after nearly every await.
- [O] **`tab()` attach path** (core:513-539), used by every page operation except open/close/dialog/download-by-URL:
  1. `webURL(pendingUrl ?? url)` must be http(s) with no username or password in the URL.
  2. Incognito tabs are refused with "Private browsing is not supported."
  3. A tab held by another running Clicky is refused (§4.6).
  4. It waits for the page to load, up to 8 s or the deadline. If the page is still loading it fails with "The page is still loading. …".
  5. `chrome.debugger.attach({tabId}, '1.3')`. If the error text contains `chrome-extension://`, it is rewritten into the message about another extension's frame (a password-manager pop-up).
  6. Creates per-tab state `{task, epoch: uuid, refs: Map, refIds: Map}`, then sends `Page.enable`.
  7. `wake()`: `Page.setWebLifecycleState {state:'active'}`, `Network.enable {maxPostDataSize:0}` (once per state), and `Emulation.setFocusEmulationEnabled {enabled:true}` (core:1035-1044). All three are best effort.
- [O] **Commander** (core:994-1005): a wrapper around `debugger.sendCommand`. Before each CDP call it re-checks that the task is not stopped, that the tab state is still the same object, that the epoch has not changed (for input calls), and that the tab has no `pendingUrl`. If there is one, it fails with "The page is navigating. …", and it re-validates the URL scheme.
- [O] **Presence**: on every page operation except `screenshot`, and only when no dialog is open, `present()` redraws the glow, cursor and bubble (core:825-827; §5.4).
- [O] **Dialog block**: if a JS dialog is open in the tab, every operation except `snapshot` and `dialog` fails with "A page dialog is open (<type>: "<msg>"). Answer it with operation dialog …" (core:820, 829, 430-433).
- [O] **Settle** (after actions, core:1074-1091): wait 150 ms; wait for the page to load (8 s at most); wait until the DOM is quiet (no mutations for 250 ms, giving up after 1 s, or 1.5 s if the page navigated); wait for loading again. The settle object holds:
  - `navigated:true, url` if the epoch changed
  - `loading:true`
  - `dialog:{type,message}`
  - `pending:"The page was still saving…"` if a non-GET XHR/fetch that started within 3 s of the action's input had not finished within 3 s (core:438-458)
- [O] **Quiet probe** (core:1058-1071, 1534-1543): a MutationObserver is installed once per document under a `Symbol.for('heyclicky.quiet')` key on `window`. It reports `{idle ms, ready: readyState==='complete'}`. The extension polls it with its own timer, because page timers in background tabs are throttled.
- [O] **withinLimit** (core:1048-1052): reads race against an extension-side timer. On expiry they fail with "The page did not respond in time (it may be a sleeping background tab). Nothing was changed; …".

### 2.3 App-level operations (no task needed)

| op | params | behaviour | result | ref |
|---|---|---|---|---|
| `sweep` | `running: string[]` (task IDs) | Ends every task the extension holds that is not in `running` (reason "the HeyClicky app restarted", no tidy). Then, for every owner with no running turn, closes its unkept tabs and folds its group. | `{swept:true, closed:[tabId]}` | core:212-225, 544 [O] |
| `show` | `owner`, `url?` | Brings forward the Clicky's tab for the app's "Open page" button. It tries, in order: kept-"waiting" tabs (newest first), kept-"result" tabs, owned tabs (newest first), claimed tabs, then a non-incognito tab whose URL equals `url` or keeps every part of it (same origin and path; the hash if one was given; every query pair). It never opens a tab. | `{shown:bool, tabId?}` | core:229-262, 545 [O] |
| `end` | `task`, `tidy:bool` | Ends the turn (§4.8). `tidy:true` means a normal end; `tidy:false` means the app gave up after a timeout. | `{ended:true, closed:[tabId]}` | core:547 [O] |

A request with no `task` string for any other operation fails with "Missing app-issued turn identity." (core:546) [O].

### 2.4 Task operations

The CDP column lists only the main CDP calls. Every page operation also goes through attach, `Page.enable` and wake (§2.2), and through presence, which uses `Page.getFrameTree`, `Page.createIsolatedWorld` and `Runtime.evaluate`.

| op | params | implementation | result | errors (message prefix) | ref |
|---|---|---|---|---|---|
| `tabs` | – | `tabs.query({})`. Keeps non-incognito http(s) tabs only, and marks the user's current tab. Stops at 500 items or about 650 KB of JSON. | `{tabs:[{id,title,url,current?}], truncated}` | – | core:569-581 [O] |
| `open` (new tab) | `url` | Run as a one-step batch with no tabId, so it goes to `openNew` (§4.5): an unfocused tab in the owner's group or work window. Waits for load (8 s at most), records the tab as owned, then takes a closing snapshot. | `{tabId,url,title,loading?, snapshot | snapshotError}` | "Only HTTP(S) pages without URL credentials…", "Chrome opened the window without a tab result…" | core:584-594, 624-645, 750-754 [O] |
| `open` (navigate) | `tabId, url` | Only for a tab this owner opened or claimed. `tabs.update({url})` (not CDP `Page.navigate`), then `invalidate`, then wait for load. | same | "Only a tab this Clicky opened or is working in can be navigated…" | core:787-796 [O] |
| `snapshot` | `tabId, query?, interactive?` | §3. `Accessibility.getFullAXTree`, `Page.getLayoutMetrics`, `DOM.getContentQuads` (in parallel, 1.5 s cap), and an overlay probe through `Runtime.evaluate`. Reading a background tab does not claim it. | the snapshot object (§3.2) | "Page changed during observation…", "The page is still loading…" | core:828, 1092-1183 [O] |
| `extract` | `tabId` | Runs an extract script in the **isolated world** "HeyClicky" through `Runtime.evaluate({contextId})`. It picks the main content (`main`/`[role=main]` if that holds at least 25% of the body's text; otherwise the body without nav, header, footer and aside), turns it into markdown-ish text (headings as `#`, list items as `- `/`1. `, links as `[t](href)` for http(s) only, `[image: alt]`) and turns HTML and ARIA tables into CSV. Skips hidden elements, form controls, scripts and the cursor element. Limits: 40 000 chars, 20 tables, 200 rows per table, 60 000 table chars. Makes no refs. | `{url,title,text,tables?:[{caption?,rows,csv,truncated?}],truncated,note}` | "The page could not be read as text…" | core:843, 1430-1440, 1769-1841 [O] |
| `screenshot` | `tabId` (`save` is handled by the app) | Hides the presence overlay, then reads the CSS viewport size with `Runtime.evaluate`. `Page.captureScreenshot {format:'jpeg', quality:45, captureBeyondViewport:false}`. Scales the image down to CSS pixels with OffscreenCanvas (JPEG quality 0.6), so screenshot pixels equal `click_at` coordinates. Records `screenshotEpoch`, then shows the overlay again. | `{imageUrl:"data:image/jpeg;base64,…", width?, height?, url}` | "Screenshot exceeds the transport limit. Use snapshot." (over 750 000 base64 chars) | core:830-841, 1238-1249, 15-26 [O]. [I] the app saves the file when `save:true`. |
| `click` | `tabId, ref, dismiss?` | Resolves the ref, then `DOM.resolveNode {backendNodeId}`. A click-target function runs through `Runtime.callFunctionOn`: it scrolls the element to the centre and hit-tests the centres of its client rects with `elementFromPoint` (falling back to the element's `<label>` for hidden checkboxes and radios). It returns `{x,y}`, `{obscured:{role,name}}` or `{error}`. With `dismiss:true`, an obscured click is retried once after pressing Escape, then once after clicking a close/decline/accept button found in the covering layer, chosen in this order: close, then no-thanks, then reject/necessary-only, then accept/OK. The click itself is `Input.dispatchMouseEvent` mouseMoved, mousePressed, mouseReleased (left, clickCount 1). Then settle. | `{done:true, dismissed?, navigated?, url?, loading?, dialog?, pending?, snapshot}` | "Stale or unknown reference. Take a new snapshot.", "The page changed after an earlier step…" (in a batch), "Element disappeared…", "Element is obscured by <role "name">. Retry the click with dismiss:true…", "…which has no close or decline button…", "Element is still obscured by…", "Element is not visible…", "Element is off-screen: …", "Element is outside the visible page…", "The tab has no visible area…", "Element is not clickable.", "Element action failed…" | core:933-991, 1456-1511 [O] |
| `fill` | `tabId, ref, text` (≤20 000) | Moves the cursor to the field, then a fill function runs in the main world through `callFunctionOn`. It refuses password, OTP and card fields (§4.1). For a `<select>`, it matches the option text or value exactly (case-insensitive), then by prefix, and fires input and change events. For input/textarea, it calls the native `value` setter from the prototype, then focus, input and change, and checks that the value stuck. For contenteditable, it selects the editing host's contents, then `Input.insertText` (or Backspace for empty text), then a check; on a second failure it falls back to `document.execCommand('insertText'|'delete')`. Waits for DOM quiet (200 ms, 600 ms cap). | `{done:true, snapshot}` | "Fill requires text of at most 20,000 characters.", "Field is unavailable.", "Enter passwords, verification codes and payment details yourself.", "No option matches. Options: …" (first 25), "Unsupported input type.", "Element is not an editable field.", "The page did not retain the entered text…", "The editor did not take the text…" | core:938, 953-967, 1545-1580 [O] |
| `press` | `tabId, key` | Allowed keys: Enter, Tab, Escape, the four arrows, Backspace, Delete, PageDown, PageUp, Home, End. Enter, Backspace and Delete need a snapshot of this epoch first. `Input.dispatchKeyEvent` keyDown then keyUp with `windowsVirtualKeyCode`. Then settle. | `{done:true, …settle, snapshot}` | "Unsupported key.", "Take a snapshot of this page before pressing a key." | core:33-34, 850-857, 1018-1022 [O] |
| `scroll` | `tabId, direction: up|down` | Cursor to (200,200), then `Input.dispatchMouseEvent mouseWheel` at (200,200) with deltaY ±550, then DOM quiet (200/800 ms). | `{done:true, snapshot}` | "Scroll direction must be up or down." | core:858-864 [O] |
| `wait_for` | `tabId, text?, url?, gone?, timeout?` (seconds) | Polls every 250 ms. The page must not be loading. `url` is a substring test on `tab.url`. `text` is a case-insensitive substring of `document.body.innerText` (main world, `Runtime.evaluate`). `gone` inverts both. Limit: min(timeout or 10 s, 20 s, deadline). Does not claim a background tab. | `{found|gone:true, waitedMs, url, snapshot}` | "wait_for needs text or url.", "Waited N s, but … did not appear / is still there. The page is at <url>…" | core:842, 1209-1237 [O] |
| `back` | `tabId` | `chrome.tabs.goBack`, then `invalidate`, then settle. | `{tabId, …settle, snapshot}` | "There is no earlier page in this tab." | core:844-849 [O] |
| `upload` | `tabId, ref, stageId?, site?, paths?` | §6.2 | `{done:true, uploaded:[names], …settle, snapshot}` | §6.2 | core:1376-1425 [O] |
| `batch` | `tabId?, steps[1..20]` | §2.5 | `{steps:[…], error?, snapshot | snapshotError}` | "batch needs 1 to 20 steps.", "Step N: a batch step can be …. Nothing ran.", "Step N: steps run in the batch's tab…", "Step N: only the first step can open a new tab…", "batch needs a tabId, or an open step first." | core:738-783 [O] |
| `dialog` | `tabId, accept:bool, text?` | Only for a dialog in a tab this task is attached to. `Page.handleJavaScriptDialog {accept, promptText?}` (`promptText` only for a `prompt`), then settle, then a fresh snapshot. | `{done:true, …settle, snapshot | snapshotError}` | "No page dialog is open in this tab.", "dialog needs accept: true or false." | core:595-600, 808-819 [O] |
| `click_at` | `tabId, x, y` | Needs a screenshot of the current epoch (`screenshotEpoch === epoch`). Mouse click at (x,y), then settle. | `{done:true, …settle, snapshot}` | "click_at needs x and y…", "Take a screenshot of this page first…" | core:867-874 [O] |
| `hover_at` | `tabId, x, y` | Same precondition. `mouseMoved` with button none, then DOM quiet. | `{done:true, note}` | as above | core:878-888 [O] |
| `drag_at` | `tabId, x, y, toX, toY` | Same precondition. mouseMoved, mousePressed (buttons 1), 12 interpolated mouseMoved events 16 ms apart, mouseReleased, then settle. | `{done:true, …settle, snapshot}` | "drag_at needs toX and toY…" | core:889-902 [O] |
| `type` | `tabId, text` (1..20 000) | A main-world `Runtime.evaluate` reads the deep `activeElement` (through shadow roots). Refuses a password field, and refuses when nothing editable has focus. Then `Input.insertText`, then DOM quiet. | `{done:true, snapshot}` | "type needs text…", "The focused field is a password field…", "Nothing editable has focus…" | core:27, 904-913 [O] |
| `javascript` | `tabId, code` (≤20 000) | `Runtime.evaluate` of `(async()=>{ code })()` with `awaitPromise`, `returnByValue`, `userGesture:true`, in the **main world**, capped at 15 s. Returns the value as JSON, cut to 20 000 chars. Then settle. | `{result:"<json>", …settle}` | "javascript needs code…", "The code threw: <desc ≤1500>" | core:917-930 [O] |
| `download` | `url` (no tabId) **or** `tabId, url` **or** `tabId, ref` | §6.1. With a ref, a link-URL function reads the nearest `a[href]`, `currentSrc` or `src`. | `{downloaded:bool, …DownloadReport, note?}` | §6.1 | core:566, 807, 947-950, 1295-1319 [O] |
| `keep` | `tabId, why: "result"|"waiting"` | §4.7 | `{kept:true, tabId, why}` or `{kept:true, tabId, note}` | "keep needs why: …", "Only a tab you opened can be kept." | core:265-274, 583 [O] |
| `close` | `tabId` | Only for tabs this owner opened. Detaches the debugger first (so the close is not taken as the user cancelling), clears the tab's ownership, keep and dialog, then `tabs.remove`. Does not claim. | `{closed:true, tabId}` | "Only a tab this Clicky opened can be closed." | core:797-806 [O] |
| `stage_file` | `stageId, fileIndex(0..9), name, mimeType, size, lastModified, index, total, data(base64)` | §6.2 | `{stored:index+1}` | "Bad file chunk.", "This upload is too large or arrived out of order." | core:1328-1338 [O] |
| `page_site` | `tabId?` (defaults to the task's last tab) | The hostname of `pendingUrl || url` if it is http(s). | `{site: string|null}` | – | core:1340-1345 [O] |
| anything else | – | – | – | "Unsupported browser operation.", "A tabId from tabs/open is required." | core:585, 931 [O] |

App-only operations, which never reach the extension: `status`, `upload_approval`, and the `save` handling for screenshots ([O] SK files.md, app strings; [I] they are handled in the Swift bridge).

[O] The app's error classifier keys appear as strings: `stale_ref`, `action_timeout`, `read_timeout`, `page_loading`, `not_clickable`, `access_stopped`, `chrome_detached`, `tab_closed`, each beside the lowercase phrase it matches, such as "stale or unknown reference", "did not respond in time", "still loading", "is navigating". [I] A compatible extension has to keep those phrases.

### 2.5 Batch semantics
- [O] Allowed step operations: `open, click, fill, press, scroll, wait_for, back, upload` (core:13).
- [O] Validation happens before anything runs:
  - 1 to 20 steps.
  - Every step's `operation` must be in the list.
  - A step's `tabId`, if given, must equal the batch's.
  - `open` may only be the first step when there is no tabId.
- [O] Budget: 30 s for a real batch, 20 s for a single action. A single action is run as a one-step batch, and its result is flattened to `{...step, snapshot}` (core:589-594).
- [O] With no tabId, step 1 must be `open`. `openNew` runs before the tab queue is taken.
- [O] The extension claims the tab before step 1, unless every step is a "look" (§4.6).
- [O] Each step gets the deadline minus a 3 s reserve. If less than 3 s is left before a step, the batch stops with "The batch ran out of time before step N."
- [O] The batch stops at the first error, at a step that leaves the page `loading`, or at a step that opens a `dialog`. Its `error` reads "<Step N (op)> failed: <msg>" plus a "Step(s) …-… did not run." suffix.
- [O] It always ends with one snapshot, which gets the rest of the budget plus at least 1.5 s. On failure the result has `snapshotError` instead.
- [O] Inside a batch, steps after the first that use a ref that a navigation retired get "The page changed after an earlier step, so this reference no longer applies." (core:934-936).

### 2.6 Concurrency
- [O] `queued(key, work)` is a per-key promise chain (core:608-613). The keys are a tab ID (every op in a tab runs one at a time), `group:<owner>` (making or finding a group), and `'window'` (making a fallback window).
- [O] `input()` races each input event against a dialog opening, because `Input.*` calls never return while a JS dialog blocks the page (core:1008-1017).

---

## 3. Snapshot and ref system

### 3.1 Collection
[O] core:1109-1183:
1. `wake`, then DOM quiet (250 ms, 1.5 s cap), then `Accessibility.getFullAXTree` (12 s cap). If the epoch changed meanwhile, it throws "Page changed during observation…". `snapshot()` retries once after waiting for load if the error mentions navigating or a changed page (core:1097-1105).
2. It sets `observedEpoch` (this is what allows Enter, Backspace and Delete).
3. Node filter:
   - Skip `ignored` nodes.
   - Skip the roles InlineTextBox, LineBreak and ListMarker.
   - Skip **unnamed** containers: generic, none, presentation, GenericContainer, group, Section, paragraph, StaticText, LayoutTable, LayoutTableRow, LayoutTableCell, div.
   - Skip StaticText whose name equals its parent's name.
   - With `query`: keep a node only if its name contains the query (case-insensitive) or its role equals it. The query is trimmed, lowercased and capped at 200 chars.
   - With `interactive`: keep only actionable roles plus RootWebArea, heading, dialog, alertdialog and alert. [O] A comment says this is not offered to agents yet.
4. Node item: `{role, name (≤1200 chars)}` plus listed states (focused, checked, selected, expanded, disabled, required). False values are dropped. **No `value` is collected**, so field contents never come back.
5. Budget: at most 600 nodes and 640 000 bytes of JSON. Size is measured with a placeholder ref, `e000000`.
6. Visibility pass (`locate`): `Page.getLayoutMetrics.cssLayoutViewport`, then `DOM.getContentQuads` for each backend node (actionable nodes first; up to 600, or 1500 when over budget). The pass computes a `hidden` flag (area under 4 px², or entirely left of or above the page) and a distance from the viewport. **Actionable controls that are hidden are dropped**, except labelled form roles (checkbox, radio, switch, textbox, searchbox, combobox, slider, spinbutton, listbox, option), whose label can stand in. The number dropped goes in the note.
7. Over budget: each node is ranked (the root first, then on screen, then within one viewport height, then farther, then unknown). A node with no box takes its nearest placed ancestor's distance, looking up to 6 levels. The list is cut to fit and `nearFirst` is set.
8. Overlay probe (main world): it hit-tests 5 viewport points. Where a modal dialog, or a fixed layer covering at least 25% of the viewport, sits on top, it reports up to 3 entries as `blocking: ["role \"name\""]`.

Actionable roles [O core:1453]: button, link, textbox, searchbox, combobox, checkbox, radio, switch, menuitem, menuitemcheckbox, menuitemradio, tab, option, slider, spinbutton, treeitem, listbox, PopUpButton, ToggleButton.

### 3.2 Raw snapshot object (extension-internal)
`{url, title, nodes:[{role, name, <state>:value…, ref?}], truncated, blocking?, dialog?, note}` [O core:1182]. The `note` always starts with an "untrusted content / refs valid until navigation / main frame only / no field values" sentence, plus whichever apply: a query note, an interactive note, a near-first note, an unseen-count note. With a JS dialog open, the snapshot is `{url,title,dialog,nodes:[],truncated:false,note}` (core:1093-1096).

### 3.3 Refs
- [O] Format: `e<N>`. N comes from **one counter for the whole bridge** (`refCounter`), shared by all tabs, so a ref string is never reused while the worker lives (core:1163-1170).
- [O] Each tab state keeps `refIds: backendDOMNodeId → ref`, so the same DOM node keeps the same ref across snapshots in one document, and `refs: ref → {backendNodeId, epoch}`.
- [O] An action looks the ref up and needs `target.epoch === state.epoch`, then calls `DOM.resolveNode {backendNodeId}`. A missing object gives "Element disappeared…" (core:933-940).
- **Invalidation** [O]. `invalidate(tabId)` sets a new UUID epoch, moves the current ref keys into `navigatedRefs` (for the clearer batch error), clears `refs` and `refIds`, and resets `observedEpoch` (core:405). It is called on:
  - CDP `Page.frameNavigated` when the frame has **no parentId** (main frame only, so ad iframes don't count; bg:188)
  - `Page.navigatedWithinDocument` for the main frame, so SPA pushState and hash changes also retire refs (bg:189)
  - `tabs.onUpdated` with a changed `url` or `status:'loading'` (bg:199)
  - `open` in place (core:793) and `back` (core:846)
- [O] On debugger detach or tab close, the whole tab state is dropped (core:407-423). [I] After a worker restart the counter starts at 0 again, but the attached-tab state is also lost, so stale refs from before still fail as "unknown".

### 3.4 Text format the model sees (ModelView)
[O] core:63-111, applied in bg:76:
- One line per node: `<role>[: <name>][ (<state>)| (<state>=<value>)…][ [eN]]`. `StaticText` is shown as `text`. Whitespace in the name is collapsed. A state whose value is `true`/`"true"` is shown as just `(state)`; any other value as `(state=value)`. Example shape: `button: Save (disabled) [e12]`.
- A top-level snapshot result becomes `{url,title,truncated,blocking?,note, elements:"line\nline…"}`.
- A **query or interactive** snapshot is partial: it is returned in full and **not** stored as the diff base.
- After an action (`result.snapshot`, or `steps[i].snapshot` in a batch), the lines are compared with the last lines the model saw **for that tab at the same URL**. If at least 50% of the lines are unchanged and added plus removed is at most max(40, 30% of lines):
  - with no change: `{url,title,truncated,…, unchanged:true, note}`
  - otherwise: `{…, added:[lines], removed:[lines], note:"Only what changed … (K other elements as before, refs unchanged)."}`
  - Otherwise the full `elements` is returned. Every full render replaces the stored base for that tab.

---

## 4. Safety gates and tab policy

### 4.1 Sensitive fields
- [O] `fill` refuses `type=password`, and any field whose `autocomplete` contains `one-time-code`, `cc-number` or `cc-csc`, with "Enter passwords, verification codes and payment details yourself." (core:1547). Fill also refuses input types other than text, search, email, url, tel, number or empty (core:1557), so date, checkbox, file and similar inputs cannot be filled.
- [O] `type` refuses only when the focused element is a password field (core:27, 907).
- [O] A gap: `type`, `click_at` and `javascript` do **not** check OTP or card autocomplete. `javascript` runs anything in the main world with `userGesture:true`. The only stated controls are the skill text ("Passwords, codes and payment details are the user's to type") and the app's description.
- [O] Snapshots and extract never return form values (core:1130-1134, 1772).

### 4.2 URL scheme allowlist
- [O] `webURL()` accepts only `http:`/`https:` URLs with no embedded credentials (core:2-8). It is enforced on:
  - `open` targets
  - the current and pending URL before attach (core:516, 524)
  - every pending URL seen while waiting for load (core:506), so redirects to privileged schemes fail at once
  - every CDP call (core:999-1000)
  - download URLs (core:1298)
  - `show` (core:240)
- [O] `tabs` lists only http(s) tabs (core:572).

### 4.3 Incognito
- [O] Attaching to an incognito tab fails with "Private browsing is not supported." (core:517). Incognito tabs are left out of `tabs` and `show`. Incognito windows are never used as a work window, and claimed tabs in them are never grouped (core:348, 665, 682).
- [I] The manifest has no `incognito` key, so the extension sees incognito only if the user allows it there.

### 4.4 Upload approval
- [O] The extension side (core:1376-1383): an upload by `stageId` takes the staged files, which are deleted after one use. Files staged by a different task are refused. If the app sends `site`, the tab's current hostname must still equal it, or the upload fails with "The page is no longer on <site>, so the file wasn't added. …".
- [I]/[O-app] The app side: `page_site` gives the hostname for the approval card. `upload_approval` is answered by the app once per turn. The app checks paths before staging and refuses private places (strings include `.netrc`, `.git-credentials`, `.npmrc`, `.pypirc`, `.pgpass`, `/Library/Keychains/`, browser profiles, app settings), files over 100 MB, and non-regular files.

### 4.5 Where tabs open (tab groups)
[O] core:618-733:
- **Group title**: the app's `groupTitle` (for example "🛒 Weekly groceries"), cut to 32 chars, default "HeyClicky". **Colour**: always `blue`.
- **One group per owner**, tracked in `homes[owner] = {groupId, windowId}`.
- `openNew`: the owner's `group:<owner>` lock is taken, then `openInGroup`.
  - If the owner's group exists: expand it, retitle it to this turn's label, and create the tab with `active:false` in the group's window, just after the group's last member, then add it to the group.
  - Otherwise pick a **work window**, in this order: a window already holding any Clicky's group, then the user's current normal non-incognito window, then a window a Clicky opened earlier, then any normal window. Insert the tab right after the user's current tab, or after the user's own group if that tab is in one. Create a group, set its title and colour, and store it in `homes`.
  - No usable window: under the `'window'` lock, check once more, then `windows.create({url, focused:false, type:'normal'})`. The home becomes `{windowId}`.
- [O] `retryingTabEdit` retries up to 4 times, 200 ms apart, when Chrome says "Tabs cannot be edited right now" (the user is dragging a tab).
- [O] The new tab becomes `ownedTabs[tabId] = owner` and `lastTab[task]`.

### 4.6 Using the user's tabs (claims) and other Clickys' tabs
- [O] `holder()`: a tab is held by another **running** Clicky if that Clicky owns it, has claimed it, or is attached to it. Using it fails with "This tab belongs to another running Clicky ("<label>"). …" (core:303-320). A Clicky that is not running holds nothing.
- [O] `hold(task, tabId, looks)`: when a task uses a tab it did not open, it **claims** it, unless the operation only looks (`snapshot`, `extract`, `screenshot`, `wait_for`, `download`) **and** the tab is not the user's current tab (core:325-337).
- [O] A claim (core:342-370) records `{task, owner, into, groupId (original or -1), windowId, look:{title,color}, index?}` and moves the tab into the owner's group, joining it if it is in the same window and creating one otherwise. Pinned tabs, non-normal windows and incognito windows are held but not moved.
- [O] At the turn's end, `release` (core:374-395) puts the tab back into its original group, re-creating that group with its saved title and colour if it vanished, or ungroups it, and returns it to its old index. Nothing is restored if the user moved the tab meanwhile.
- [O] Navigating with `open {tabId}` works only on owned or claimed tabs. `close` works only on owned tabs (core:791, 799).

### 4.7 Keep semantics
- [O] `keep(task, tabId, why)`. `why` must be `result` or `waiting`. Only tabs this owner **opened** can be kept. Keeping a claimed user tab returns `{kept:true, note:"This is the user's own tab: it always stays open."}` (core:265-274).
- [O] Keeps belong to the owner and are persisted. At the **first call of each new turn** that uses Chrome, every keep that owner holds is cleared, so a keep lasts one turn and must be renewed (core:550-555).
- [O] `show` prefers kept-"waiting" tabs, then kept-"result" tabs (core:231-232).

### 4.8 End of turn, stop and disconnect
[O] `end(task, tidy, reason, handOver)` (core:164-192):
- Always: mark the task stopped (later calls fail with the reason) and drop its labels, says, colours, claims, download watches and stages. For each attached tab, remove the cursor element (main-world `Runtime.evaluate`, unless a dialog is open) and `debugger.detach`, which also ends focus emulation.
- `handOver` (the user pressed Stop in the popup, the host sent `stop`, or Chrome reported `canceled_by_user` on detach): every tab the owner opened is disowned and its keep dropped, so **the tabs become the user's and nothing closes them**.
- `tidy` (the app's `end` with `tidy:true`):
  - If this turn used Chrome, close the owner's **unkept** opened tabs. Never close the tab the user is looking at, or one the user dragged out of the group; those are disowned instead (core:195-207).
  - Release every claimed tab.
  - **Fold** (collapse) the owner's group and any group a claim used, unless the user's active tab is in it (core:397-403).
- Neither flag (timeouts, an app disconnect, host `ready` saying this profile is not selected or the app stopped answering): only the detach. A later turn's tidy, or the app's `sweep` after reconnecting, cleans up.

[O] Debugger detach handling (core:413-423):
- `canceled_by_user` (the user dismissed Chrome's debugging bar): end with handOver.
- `target_closed` while the tab still exists (another extension's frame, or a page swap): drop only the attachment, so the next call reattaches. On the third drop for that tab, end the task.
- Any other reason: end without handOver.

---

## 5. UI

### 5.1 Popup (popup.html / popup.js)
- [O] Layout: a header with the animated mark (`createMark`, 24 px) and a status pill, a live line, a "Jobs working in Chrome" card list, a diagnostics line and action buttons. The footer has a toggle, **"Show HeyClicky's cursor"** (`storage.local.cursorOverlay`), and a Privacy link (popup.html:11-29; pop:247-249).
- [O] It sends `{type:'connect'}` when it opens, then `{type:'status'}` every second with a 1.5 s timeout (pop:211-253).
- [O] States (pop:6-16):

  | State | Pill | Line | Button |
  |---|---|---|---|
  | checking | – | "Looking for HeyClicky…" (breathing text) | – |
  | stalled | – | appears after 2 status messages go unanswered | **Restart** (`runtime.reload`); a diagnostics dump of the SW registration, file fetch status and `import('./core.mjs')` (pop:226-244) |
  | setup | – | – | Open HeyClicky |
  | offline | – | – | Open HeyClicky (setup and offline also show a "Get it free" link) |
  | profile | Paused | points to **Settings → Integrations → Chrome** in the app | Open HeyClicky settings |
  | connected | – | "Ready…" | – |
  | working | "Working" / "N working" | – | **Stop the job(s)** |

- [O] **Profile selection is not done in the extension.** It only reports `profile` (another profile is selected) and opens the app. The app picks the profile (app strings: `clicky.browserConnection.profile.v1`, `preferred_browser`, `Local State`, `info_cache`).
- [O] Working cards (pop:66-114): at most 3 Clickys, each showing:
  - its name (the group label)
  - its `doing` line (the last `say`) with a glyph chosen by keywords (search, read, write, file, click, look)
  - up to 3 tab rows (favicon if https, title, a "Show" button that sends `focusTab`), plus "+N more"

  The data comes from `workingClickys()`, which collects tabs from attached, claimed and owned tabs, with up to 4 tabs per Clicky (bg:122-151).
- [O] Stop sends `{type:'stop'}` to the background, which runs `bridge.stop('the user pressed Stop in the extension', handOver=true)` and then posts `{type:'stop'}` to the native port. The popup then shows "Stopped. HeyClicky won't use Chrome again until you ask it to." for 4 s (pop:184-192; bg:176-181).
- [O] `openApp`: if the host has spoken, it posts `{type:'openApp'}` on the port. Otherwise it navigates the active http(s) tab, or a new tab, to `heyclicky://settings/browser` (bg:153-160).

### 5.2 Welcome page (welcome.html / welcome.js)
- [O] Opened once, on install (bg:248). Three steps (welcome.html:19-47):
  1. "Added to Chrome", always done.
  2. **Connect**: polls `status` every second and shows checking, setup, offline, profile, connected or working, with an "Open HeyClicky" button and a "Get HeyClicky" link when action is needed (wel:17-33, 44).
  3. **Pin**: reads `chrome.action.getUserSettings().isOnToolbar` and shows "Pinned" once the user has pinned it (wel:35-41).
- [O] An example conversation follows, drawn with `bubble.js` chat bubbles and a small `mark.js` speaker icon. The browser name says Edge or Brave when the page runs in those (wel:11-15).
- [O] The fine print says passwords, codes and card numbers are handed back to the user, and that cancelling Chrome's debugging bar stops the job (welcome.html:55).

### 5.3 mark.js and bubble.js
- [O] **Neither is injected into web pages.** They are ES modules imported only by popup.js and welcome.js (pop:1; wel:1-2), and there is no `content_scripts` in the manifest.
  - `mark.js`: an SVG of the "⌃⌥" brand mark with a blink, and a "working" timeline that morphs it into bouncing dots, a heartbeat line, a flipping triangle cursor, then (with a count) a stroked digit count. It honours reduced motion (mark:1-184).
  - `bubble.js`: chat-bubble SVG outlines with a curled tail. Grey for HeyClicky; a blue gradient, mirrored, for the user (bub:1-51).

### 5.4 What is injected into pages (from core.mjs)
- [O] **Presence overlay** (core:1581-1716), drawn by `Runtime.evaluate` in a CDP **isolated world named "HeyClicky"** (`Page.createIsolatedWorld`, made once per epoch; core:1283-1292), so page scripts cannot read or drive it:
  - A `<heyclicky-cursor>` custom element, fixed, size 0×0, z-index max, `pointer-events:none`, `aria-hidden`, with a **closed** shadow root.
  - A **glow around the window edge**: a turning conic gradient tinted with the user's `cursorColor` (default `#3380FF`), with a masked thin ring and a soft blurred band.
  - A **grey triangle cursor** (16 px, tilted −35°) that glides over 240 ms (ease-out) to the point of action, with a ripple on click.
  - A **grey speech bubble** next to it, showing the `say` line (or a default such as "reading the page", "clicking around", "typing"; core:30-32). Words appear one at a time, with longer pauses after punctuation, followed by three pulsing dots. A line already shown appears whole at once.
  - Reduced motion and hidden tabs turn the animation off.
- [O] Glow only: when the popup toggle is off, `bridge.cursor=false`, so the triangle and bubble are hidden and pointer moves are skipped (core:1256, 1680).
- [O] The overlay is hidden for screenshots and shown again afterwards (core:830-840, 1718-1719). It is removed at the end of the turn (core:178, 1720).
- [O] Other page-side helpers (main world unless stated): the quiet probe, the overlay probe, the click, fill, dismiss and point targets, the text-present check, the link-URL and file-target checks. The upload staging helpers and extract run in the isolated world.
- [O] The extension never shows "HeyClicky is working" in pages beyond this overlay. Chrome itself shows its "started debugging this browser" bar while attached (welcome.html:55).

---

## 6. Downloads and uploads

### 6.1 Downloads
- [O] Explicit `download` (core:1295-1319):
  1. Needs `chrome.downloads`. The URL must be http(s); otherwise it fails with "Only http(s) links can be downloaded. Click the element instead…".
  2. Records `naming[url] = {slug: slugify(groupLabel), at}`. Naming entries expire after 120 s.
  3. `downloads.download({url, conflictAction:'uniquify', saveAs:false})`. A failure gives "Chrome could not start the download: …". The ID is added to `ownDownloads`.
  4. Polls every 250 ms. On `complete` it returns `{downloaded:true, …report}`. On `interrupted` it fails with "The download failed (<error>)." If the item vanishes it fails with "The download disappeared…".
  5. If the download is held for danger, or the time runs out (45 s, or the deadline), it returns `{downloaded:false, …report, note}` and watches the download for later results.
- [O] File name (bg:202-208; core:467-472): `downloads.onDeterminingFilename` calls `determineFilename`. Only URLs in `naming` (matched on url or finalUrl) are renamed, to `HeyClicky/<slug>/<sanitised basename ≤120>`, with `uniquify`, so they land under `~/Downloads/HeyClicky/<task-slug>/`. Every other download keeps Chrome's choice. `slugify` normalises with NFKD, strips diacritics, lowercases, joins runs of non-alphanumerics with `-`, caps at 48 chars, and falls back to "task" (core:45-49).
- [O] Downloads a page starts (core:437, 459-464): every click, key, dialog answer, input or JS call records `lastInput = {task, at}`. `downloads.onCreated` gives a download that is not the extension's own and not being named to that task if `lastInput` is under 10 s old. Watched downloads are added as `downloads:[…]` to the task's next results. A finished one is reported once; one still running is reported up to 3 times (core:486-498). These are **not** renamed into the HeyClicky folder.
- [O] DownloadReport (core:474-483): `{downloadId, state, path?, bytes, totalBytes?, mime?, url, error?, note?}`. The note appears when `danger` is a held danger type (core:58), meaning only the user can keep the file.

### 6.2 Uploads
- [O] **Staged bytes** (current app; core:1326-1338, 1346-1369):
  1. The app sends `stage_file` chunks: `stageId` (any string), `fileIndex` 0..9, file metadata, and `index`/`total` chunk numbers starting at 0. `data` is base64. Chunks must arrive in order, and `total` must stay the same.
  2. The total base64 for one stage is capped at 140 MiB of chars, which allows for 100 MB of files. The stage is bound to the task.
  3. The file name is sanitised: path removed, `:*?"<>|` and control characters replaced, leading dots stripped, at most 120 chars.
  4. Then `upload {tabId, ref, stageId, site?}`, alone or as a batch step.
- [O] Finding the target (core:1386-1423; a file-target function):
  - `input`: the ref is a file input. The cursor moves there, then the files are set.
  - `inner`: the ref is a label, or a container with exactly one file input. A file-input-of function finds it.
  - `chooser`: anything else. Click-target to get a point, `Page.setInterceptFileChooserDialog {enabled:true}`, click, wait up to 4 s for the `Page.fileChooserOpened` event (bg:192) carrying `backendNodeId` and `mode`, then disable interception. The user never sees a file dialog.
  - A single-file field given more than one file fails with "This file field takes one file."
- [O] Giving the files (core:1351-1369):
  1. `DOM.resolveNode {backendNodeId, executionContextId: isolatedWorld}`.
  2. A stage-chunk function, called once per chunk, decodes the base64 into Blob parts held in a global of the isolated world.
  3. A give-files function builds a `DataTransfer` of `File`s (name, type, lastModified), sets `input.files`, and fires `input` (composed) and `change`.
  4. The sizes are checked against the declared `size`. A mismatch gives "The upload failed: the page didn't get the whole file."

  This avoids `DOM.setFileInputFiles`, which a store install cannot use (no file-URL access).
- [O] **Legacy paths** (older apps): `paths` is 1..10 absolute POSIX or Windows paths, sent through `DOM.setFileInputFiles`. Refusal is rewritten as "Chrome refused to give the file to the page. Update HeyClicky, or ask the user to add this file themselves." (core:1322-1325, 1391-1394).
- [O] Result: `{done:true, uploaded:[file names], …settle}`.
- Errors [O]:
  - "The upload failed: its files didn't arrive. Try again."
  - "The page is no longer on <site>…"
  - "This is not a file field…"
  - "No file chooser opened…"
  - "The upload failed: HeyClicky couldn't reach this page."
  - "The upload failed: a file didn't arrive whole."
  - "The upload failed: the page wouldn't take the file."

---

## 7. Protocol spec (both ends)

### 7.1 Transport
- Chrome native messaging: each message is a 4-byte uint32 length in native byte order (little-endian on macOS arm64/x86_64) followed by UTF-8 JSON. Under Chrome's platform rule, a message from the host to the extension can be at most 1 MB, and a message from the extension to the host at most 64 MiB. [I: Chrome's documented limits, not visible in this code]
- Results travel extension → host, so the 64 MiB limit applies to them. The extension still caps its result payloads [O core:1246, 1140, 577, 928]:
  - a 750 000-char screenshot cap
  - 640 KB / 600 snapshot nodes
  - 650 KB / 500 tabs
  - a 20 000-char JavaScript result
  - extract limits

  [I] These caps protect the app's context and transport, not Chrome's limits.
- Commands travel host → extension, so each one, and each `stage_file` chunk in particular, has to stay under 1 MB. [I] That is why uploads are chunked.
- The host executable is registered as `com.heyclicky.browser`, with `allowed_origins: ["chrome-extension://<id>/"]` [O app strings; I: exact JSON layout].

### 7.2 Extension → host
| Message | When | Ref |
|---|---|---|
| `{"type":"hello","protocol":1,"profileId":"<uuid>"}` | right after `connectNative` | bg:81 [O] |
| `{"type":"result","id":<cmd id>,"result":<object>}` | a command succeeded (result passed through ModelView) | bg:76 [O] |
| `{"type":"result","id":<cmd id>,"error":"<message>"}` | a command threw | bg:77 [O] |
| `{"type":"stop"}` | the user pressed Stop in the popup (sent after the local stop finishes) | bg:179 [O] |
| `{"type":"openApp"}` | the popup or welcome page asked to open the app while the host is live | bg:156 [O] |

[O] A result is posted only if the port that delivered the command is still the current port (bg:76-77).

### 7.3 Host → extension
| Message | Extension behaviour | Ref |
|---|---|---|
| `{"type":"ready","selected":bool,"app":bool?}` | `connected = selected===true`. `appReachable = app ?? connected` (older hosts send only `selected`). If it was connected and `selected` is now false, `bridge.stop(...)` runs with no handOver; the reason is "app stopped answering" if `app===false`, else "no longer the selected profile". The host may send this many times (a state push). | bg:65-73 [O] |
| `{"type":"stop"}` | `bridge.stop('the HeyClicky app stopped browser access', handOver=true)` | bg:74 [O] |
| `{"type":"command","id":<any>,"task":"<owner>/<turn>","operation":"…", …}` | `bridge.execute`, then one `result` | bg:75-79 [O] |
| anything else | ignored | bg:75 [O] |

[I] `id` is the app's correlation token (string or number). The extension echoes it back without reading it.

### 7.4 Command fields (host → extension)
- Always on task commands: `task` (string, required), `operation`.
- Optional on any task command: `owner`, `groupTitle`, `cursorColor` (`#rrggbb`), `say` (progress line).
- Per operation: see the §2.4 table. Field names: `tabId` (int), `url`, `ref` (`eN`), `text`, `key`, `direction`, `query`, `interactive`, `dismiss`, `gone`, `timeout` (seconds), `accept`, `x`, `y`, `toX`, `toY`, `code`, `why`, `steps` (array of `{operation, …}` without tabId), `paths`, `stageId`, `site`, `fileIndex`, `name`, `mimeType`, `size`, `lastModified`, `index`, `total`, `data`, `running` (sweep), `tidy` (end).
- [O] The extension silently drops `inBatch`, `afterSteps` and `deadline`.

### 7.5 State machine (reimplementation checklist)
1. **Host start**: Chrome launches the host on `connectNative`. The host reads `hello`, looks up the app (its `connection.json`), and sends `ready{selected, app}` (selected means this `profileId` is the one chosen in the app). It sends `ready` again whenever the selection or the app's reachability changes. [I]
2. **App connects or restarts**: the app should send `command{operation:'sweep', running:[live task IDs]}` so the extension ends orphaned turns and tidies idle owners. [O core:208-225; I: when the app sends it]
3. **Turn**: commands carry `task` and `owner`. The first command of a task clears that owner's keeps. The turn ends with `command{operation:'end', task, tidy:true}`, or `tidy:false` after an action timed out.
4. **User Stop in Chrome**: the extension stops locally with handOver and sends `stop` to the host. [I] The app treats the turn as stopped ("Browser access stopped. An in-flight action may already have completed; inspect before retrying." [O app strings]).
5. **App Stop**: the host sends `stop`, and the extension hands over.
6. **Disconnect**: the port closes and the extension runs `bridge.stop` without handOver. It reconnects on the next 30 s alarm, or when the popup or welcome page opens.
7. **Upload**: `page_site` (for the approval card), then n × `stage_file`, then `upload{stageId, site}` (or a batch step carrying them).
8. **Show page** (app UI): `command{operation:'show', owner, url}`, with no task.

### 7.6 Minimal message examples (shapes, not captured traffic)
```
→ {"type":"hello","protocol":1,"profileId":"6f1c…"}
← {"type":"ready","selected":true,"app":true}
← {"type":"command","id":"c1","task":"thr42/t7","owner":"thr42","groupTitle":"Weekly groceries","cursorColor":"#3380FF","say":"Opening the store","operation":"open","url":"https://shop.example/"}
→ {"type":"result","id":"c1","result":{"tabId":812,"url":"https://shop.example/","title":"Shop","snapshot":{"url":"…","title":"…","truncated":false,"note":"…","elements":"RootWebArea: Shop [e1]\nsearchbox: Search [e2]\nbutton: Go [e3]"}}}
← {"type":"command","id":"c2","task":"thr42/t7","operation":"batch","tabId":812,"steps":[{"operation":"fill","ref":"e2","text":"milk"},{"operation":"press","key":"Enter"},{"operation":"wait_for","text":"results"}]}
→ {"type":"result","id":"c2","result":{"steps":[{"operation":"fill","done":true},{"operation":"press","done":true,"navigated":true,"url":"…"},{"operation":"wait_for","found":true,"waitedMs":420,"url":"…"}],"snapshot":{…full elements, new refs…}}}
← {"type":"command","id":"c3","task":"thr42/t7","operation":"keep","tabId":812,"why":"result"}
← {"type":"command","id":"c4","task":"thr42/t7","operation":"end","tidy":true}
→ {"type":"result","id":"c4","result":{"ended":true,"closed":[]}}
```

---

## 8. Popup/welcome ↔ background messages (internal)
[O bg:162-182] The sender must be this extension and its URL must be under `chrome-extension://<self>/`.
- `{type:'status'}` → `{state, connected, lastError, active, clickys:[{name, doing, tabs:[{id,title,url,favIconUrl}]}], startupProblems}`
- `{type:'connect'}` → `{ok:true}`
- `{type:'openApp'}` → `{ok:true}`
- `{type:'focusTab', tabId}` → activates the tab and focuses its window, then `{ok:true}`
- `{type:'stop'}` → local stop with handOver, posts `stop` to the host, then `{ok:true}`

## 9. Open questions / not determinable from the extension alone
- How the host authenticates to the app (the token in `connection.json`?), and the exact `browser_poll`/`browser_reply` JSON. Only names were seen in the binaries. [I]
- Whether the app ever sends `interactive:true`. The core comment says not yet (core:1107). [O]
- How the app maps `ready.selected` across several Chrome profiles: it holds a selected profile ID (`clicky.browserConnection.profile.v1`). [I]
