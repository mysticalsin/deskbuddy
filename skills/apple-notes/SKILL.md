---
name: apple-notes
description: Use to find, read, create or append to notes in the Apple Notes app on this Mac via osascript.
---

# Apple Notes (local, via AppleScript)

## Permissions
- The first AppleScript call to Notes makes macOS ask the user to let Deskbuddy control Notes (Automation). Tell the user a permission prompt may appear before you run the first command.
- If the user declined, calls fail with error -1743 ("Not authorized to send Apple events"). Tell them to allow it in System Settings → Privacy & Security → Automation, then stop; do not retry in a loop.
- Notes must be able to launch; it may open in the background.

## Passing text safely
Never paste user text into the AppleScript source. Pass it as arguments:
```bash
osascript - "Folder name" "Search text" <<'APPLESCRIPT'
on run argv
  set folderName to item 1 of argv
  set searchText to item 2 of argv
  tell application "Notes"
    return name of every note of folder folderName whose name contains searchText
  end tell
end run
APPLESCRIPT
```
If you are unsure a property or command exists, check the dictionary first: `sdef /System/Applications/Notes.app | grep -i '<term>'`.

## Reading
- Folders: `tell application "Notes" to get name of every folder`. With several accounts (iCloud, On My Mac, Exchange), address `folder "X" of account "iCloud"`.
- Find notes by title: `every note whose name contains "…"`. Searching bodies across many notes is slow; narrow by folder first.
- Content: `plaintext of note id "<id>"` gives text; `body` gives HTML. Prefer working with note ids once found (`id of note …`).
- Locked (password-protected) notes cannot be read; say so.
- Write long exports to `tmp/` or `output/` as Markdown rather than printing them in full.

## Creating and editing
- Create: `make new note at folder "Notes" with properties {name:noteTitle, body:noteHTML}`. The body is HTML: escape `&`, `<`, `>` in user text and use `<h1>`, `<p>`, `<ul><li>`, `<br>` for structure. Keep markup simple; Notes ignores most styling.
- Creating a note the user asked for: go ahead and report its title and folder.
- Appending to an existing note: read its body, then set `body` to old body plus the new HTML. Confirm first if the note was not created in this job.
- Deleting notes, moving notes between folders, or replacing a note's content: ask_user first. Deleted notes go to Recently Deleted, but still ask.
- Attachments and images cannot be added reliably by AppleScript; put files in `output/` and mention them in the note text instead.

## Outputs
- Exports and summaries go in `output/` (Markdown). Notes you create live in Notes; list their titles and folders in report.md.

## Failure handling
- -1743: permission declined (see above).
- -1728 ("Can't get …"): the folder or note name is wrong; list folders/notes and retry once.
- Timeouts on huge libraries: narrow the folder or wrap the call in `with timeout of 120 seconds … end timeout`.
