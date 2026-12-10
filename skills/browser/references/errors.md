# deskbuddy__browser errors and what to do

Results that fail are tool errors whose text starts with a readable message. When the app recognises the message it adds a `code`.

| code | What it means | What to do |
|---|---|---|
| `stale_ref` | The ref is unknown or from an earlier page load. | Take a new `snapshot` and use the new refs. Never reuse refs after a navigation. |
| `page_loading` | The page was still loading or navigating. | `wait_for` text or a URL fragment you expect, then retry once. |
| `not_clickable` | The element is hidden, off-screen, covered or disabled. | If covered by a banner or modal, retry `click` with `dismiss:true`. If disabled, a required field is probably empty: snapshot and look. Otherwise `scroll`, or `screenshot` then `click_at`. |
| `read_timeout` | A read did not finish in time (often a sleeping background tab). Nothing changed. | Retry once; if it repeats, `screenshot` or `extract` instead, or reopen the URL. |
| `action_timeout` | An action ran out of time. It may or may not have happened. | Snapshot and check the page state before repeating, especially for anything that adds, submits or pays. |
| `access_stopped` | Browser access for this turn ended (user pressed Stop, the app stopped, or a timeout). | Do not retry this turn. Finish what you can without the browser and explain in the report. |
| `chrome_detached` | Chrome detached the debugger (the user dismissed the debugging bar, or another extension's frame got in the way). | Retry once. If it repeats, ask the user whether to continue. |
| `tab_closed` | The tab is gone. | Call `tabs`; reopen the URL if you still need it. |
| `not_connected` | The extension is not installed, not running, or another Chrome profile is selected. | Tell the user to install the Deskbuddy extension and open it once (or pick the profile in Deskbuddy's browser settings). Do not keep retrying. |

Messages without a code:
- "A page dialog is open…": answer it with `dialog` (accept only if safe).
- "Enter passwords, verification codes and payment details yourself.": ask the user to type it in the browser; keep the tab with `why:"waiting"`, then `wait_for`.
- "No option matches. Options: …": pick one of the listed options exactly.
- "Take a screenshot of this page first…": `click_at`/`hover_at`/`drag_at` need a fresh screenshot.
- "Take a snapshot of this page before pressing a key.": Enter, Backspace and Delete need a snapshot of the current page first.
- "This tab belongs to another running job…": leave it alone; open your own tab.
- "Private browsing is not supported.": incognito tabs cannot be used.
- "Only HTTP(S) pages…": no file:, chrome:, or URLs with embedded credentials.
- "batch needs 1 to 20 steps." / "a batch step can be …": fix the batch shape; nothing ran.
- Upload: "The page is no longer on <site>…" (re-check the page, retry), "This file field takes one file.", "No file chooser opened…" (use a different ref: the input or its label).

General rule: after any failure, look (snapshot or screenshot) before acting again. Two identical failures in a row mean change approach or ask the user.
