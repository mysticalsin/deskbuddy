---
name: spotify
description: Use to control the Spotify desktop app on this Mac (play, pause, skip, volume, shuffle, play a specific track/album/playlist, what is playing) via AppleScript.
---

# Spotify (desktop app, via AppleScript)

## Before you start
- Check the app is installed: `mdfind "kMDItemCFBundleIdentifier == 'com.spotify.client'"`. If nothing is found, tell the user Spotify is not installed and stop.
- Check whether it is running: `osascript -e 'application "Spotify" is running'`. Commands to a closed app launch it; that is fine when the user asked to play something.
- First use triggers a macOS prompt to let Deskbuddy control Spotify. Error -1743 means it was declined: tell the user to allow it in System Settings → Privacy & Security → Automation.
- Check the scripting dictionary when unsure: `sdef /Applications/Spotify.app | grep -iE '<term>'`.

## Playback commands
```bash
osascript -e 'tell application "Spotify" to playpause'
osascript -e 'tell application "Spotify" to play'
osascript -e 'tell application "Spotify" to pause'
osascript -e 'tell application "Spotify" to next track'
osascript -e 'tell application "Spotify" to previous track'
osascript -e 'tell application "Spotify" to set sound volume to 40'      # 0-100
osascript -e 'tell application "Spotify" to set shuffling to true'
osascript -e 'tell application "Spotify" to set repeating to false'
osascript -e 'tell application "Spotify" to set player position to 0'   # seconds
```

## What is playing
```bash
osascript -e 'tell application "Spotify" to return (name of current track) & " | " & (artist of current track) & " | " & (album of current track) & " | " & (player state as text)'
```
`spotify url of current track` gives the track's URI for sharing or replaying.

## Playing something specific
- AppleScript cannot search. Get a Spotify URI or link first:
  - The user gave a link like `https://open.spotify.com/track/<id>`: convert to `spotify:track:<id>` (same for `album`, `playlist`, `artist`).
  - Otherwise find it: use the `browser` skill on open.spotify.com search, or `fetch_url` on a web search, and read the `open.spotify.com/...` link. Confirm with the user if the match is uncertain (cover versions, live versions).
- Play it, passing the URI as an argument:
  ```bash
  osascript - "spotify:track:<id>" <<'APPLESCRIPT'
  on run argv
    tell application "Spotify" to play track (item 1 of argv)
  end run
  APPLESCRIPT
  ```
  Album and playlist URIs also work with `play track`.
- To just show search results to the user: `open "spotify:search:<url-encoded query>"` opens the app's search view.

## Limits and confirmation
- Playback control needs no confirmation when the user asked for it. Avoid loud volume jumps: ask before setting volume above the current level by a lot.
- Liking songs, editing or creating playlists, following artists and queue management are not in the AppleScript dictionary; tell the user, or use the browser skill on the web player only if they ask (changes to their library: confirm first).
- Never touch account, payment or subscription pages.

## Outputs and failures
- Nothing goes in `output/` unless the user wants a list (for example `output/playlist.md` with track names and links).
- "Can't get current track": nothing is loaded; play something first.
- A URI that does nothing: it may be wrong or region-blocked; verify the link in the browser and report.
