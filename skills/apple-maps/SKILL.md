---
name: apple-maps
description: Use to open places, searches or directions in Apple Maps on this Mac, or to produce shareable Apple Maps links, using maps:// and maps.apple.com URLs.
---

# Apple Maps (URL scheme)

Apple Maps is driven by URLs: `maps://?…` opens the Maps app; `https://maps.apple.com/?…` is the same query as a shareable link (it opens Maps on Apple devices and a web page elsewhere). No permission prompt is needed to open a URL.

## Building URLs
Always URL-encode values. Use python3 when available:
```bash
python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "Blue Bottle Coffee, Oakland"
```

Common parameters:
| Parameter | Meaning | Example |
|---|---|---|
| `q` | search text or place name | `q=pharmacy` |
| `near` | area to search near | `near=Soho%20London` |
| `sll` | lat,long to search near | `sll=51.5072,-0.1276` |
| `ll` | lat,long to centre on | `ll=48.8584,2.2945` |
| `address` | a full address to show | `address=1%20Main%20St%2C%20Springfield` |
| `saddr` | start of directions (omit for current location) | `saddr=Home` |
| `daddr` | destination of directions | `daddr=JFK%20Airport` |
| `dirflg` | `d` driving, `w` walking, `r` transit | `dirflg=w` |
| `t` | map type: `m` standard, `k` satellite, `h` hybrid | `t=k` |
| `z` | zoom level (roughly 2 to 21) | `z=15` |

Examples:
```bash
open "maps://?q=coffee&near=Shoreditch%20London"
open "maps://?daddr=Gare%20de%20Lyon%20Paris&dirflg=r"
open "maps://?saddr=Brooklyn%20Bridge&daddr=Central%20Park&dirflg=w"
```

## Doing the task well
- Opening Maps changes what is on the user's screen; do it when the user asked to "show" or "open" something. If they only want a link, produce the `https://maps.apple.com/?…` URL without opening anything.
- Several stops: Maps URLs take one destination. Produce one link per leg in order, or a list of links.
- Travel times and distances are not returned by the URL scheme. If the user needs numbers, say that Maps shows them once opened, or look them up on the web and say where they came from. Do not invent durations.
- Private addresses (home, contacts) are personal data: only use them when the user provided them for this task.
- Ambiguous places ("the office", "Springfield"): ask_user or include city/country in `q`/`daddr`.

## Outputs
- For itineraries or lists of places, write `output/places.md` with each place's name, address (if known) and its `https://maps.apple.com/?…` link. Mention it in report.md.

## Failure handling
- `open` failing with an error about no application: Maps is missing or the URL is malformed; check the encoding (spaces must be `%20`, commas `%2C`).
- Maps opens but shows the wrong place: add the city/country or use `ll` coordinates.
