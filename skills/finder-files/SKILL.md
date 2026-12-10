---
name: finder-files
description: Use to find, inspect, organise, rename, compress or tidy files and folders on this Mac (Spotlight search, bulk renames, duplicates, disk usage) with shell tools.
---

# Files and folders on this Mac

## Finding files
- Spotlight (fast, indexed): `mdfind -name "invoice"`, `mdfind -onlyin ~/Documents "kMDItemContentType == 'com.adobe.pdf'"`, `mdfind "kMDItemFSContentChangeDate >= \$time.today(-7)"`, `mdfind "kMDItemUserTags == 'Red'"`. Content search: `mdfind -onlyin ~/Documents "quarterly revenue"`.
- Metadata of one file: `mdls file.pdf` (dates, page count, dimensions, tags, where-froms).
- Exhaustive or unindexed places: `find ~/Downloads -type f -iname '*.zip' -mtime -30`. Avoid `find /` or scanning the whole home folder; pick likely folders.
- Sizes: `du -sh ~/Downloads/*  | sort -h | tail -20`; free space: `df -h ~`.
- File type: `file -b path`; checksums for duplicates: `shasum -a 256` (group by size first, hash only same-size files).
- iCloud Drive lives at `~/Library/Mobile Documents/com~apple~CloudDocs`; cloud folders (OneDrive, Dropbox, Google Drive) under `~/Library/CloudStorage/`. Online-only files may download when read; avoid reading many of them.

## Permissions
- Reading Desktop, Documents, Downloads, iCloud Drive or removable volumes can trigger a macOS prompt asking to let Deskbuddy access that folder. Tell the user a prompt may appear. "Operation not permitted" means access was declined or needs Full Disk Access: tell the user where to allow it (System Settings → Privacy & Security → Files and Folders / Full Disk Access) instead of working around it.
- Never read credential stores, keychains, `.ssh`, `.env` files or browser profiles.

## Changing files (plan, confirm, then act)
1. Work in the workspace when you can: copy inputs into `tmp/` and write results to `output/`.
2. For changes to the user's own files (rename, move, organise into folders, delete), first write the plan to `output/plan.csv` (old path, new path or action) and summarise it (counts and a few examples) with ask_user. Act only after a clear yes.
3. Execute safely:
   - `mv -n` (never overwrite) and `mkdir -p`; check for name collisions first.
   - `cp -p` to keep dates; `ditto src dst` to copy folders with metadata.
   - Deleting: move to the Trash rather than `rm`. If `command -v trash` exists, use it (check `trash -h`); otherwise `osascript -e 'tell application "Finder" to delete POSIX file "/abs/path"'` (needs Finder Automation permission). Never `rm -rf` user files.
4. Verify afterwards (list the destination, count files) and write the executed changes to `output/changes.csv` so the user can undo them.

## Handy operations
- Zip: `ditto -c -k --keepParent "Folder" output/Folder.zip`; unzip: `ditto -x -k archive.zip tmp/unzipped`.
- Images: `sips -Z 1600 in.jpg --out out.jpg` (resize), `sips -s format png in.heic --out out.png`.
- Reveal for the user: `open -R "/abs/path"`; open a folder: `open "/abs/folder"`.
- Tags: reading via `mdls -name kMDItemUserTags`. Writing tags has no built-in command; use the `tag` tool only if `command -v tag` finds it, else tell the user.
- Quarantine/"where from": `xattr -l file` (read only; do not strip quarantine unless the user asks).

## Outputs
- Deliverables (zips, converted files, reports, plans, change logs) go in `output/`. report.md lists what changed and where.

## Failure handling
- "No such file": paths with spaces must be quoted; check with `ls -la` on the parent.
- "Operation not permitted": permission (see above), or a locked file (`ls -lO` shows `uchg`).
- Spotlight returns nothing: the folder may be excluded from indexing; fall back to `find` in that folder.
