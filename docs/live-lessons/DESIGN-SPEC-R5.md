# Live Lessons design spec, round 5 (Fable)

Diagnosis: the gap to Visualize Engine A is mostly composition plus three global look gaps (camera, shadows, flow beads). Palette and the flame, plume and air shaders already match. All "ours" line numbers refer to `leanring-buddy/Lessons/lesson-live.js` at 81126a4. Visualize values come from `scratchpad/vis/engineA.js` (`wu` studio, `Xg` turbofan, `Eu` base mount).

## 1. Look gaps (exact values)

**Camera**
- Projection, ours: `PerspectiveCamera(40)`, lines 3360-3364, and `fitCamera` 1311.
- Projection, Visualize: `OrthographicCamera` with `frustumSize 6.4` and zoom 1.02.
- View direction, ours: position `(2.5, 3, 9)`, target `(0, 0.4, 0)`, which is the exhaust side. That hides the spinner.
- View direction, Visualize: hero position `[-4.2, 3.35, 10.6]`, target `[0.05, -0.28, 0]`. That is azimuth -21.8 deg, elevation 17.6 deg, upstream side.

**Framing**
- Visualize `getSubjectBounds` skips air volumes, flow ribbons and plumes. The engine fills about 63% of width.
- Ours: `frameBounds()` (line 3151) unions everything. The solid engine fills about 57% of width and 40% of height, and `fillFraction` is inflated by the flow volumes.

**Lights** (Visualize vs ours, lines 3375-3381)

| Light | Visualize | Ours |
|---|---|---|
| Key | `0xFFF6EA`, 1.85, at (7.5, 11.5, 8.5), casts shadow | 1.5 at (4, 6, 5), no shadow |
| Fill | `0xDCE8FF`, 0.75, at (-9, 5.5, 6) | 0.4 at (-5, 2, 3) |
| Rim | `0xFFF2E2`, 0.52, at (-4, 7.5, -10.5) | 0.7 at (-2, 4, -5) |
| Hemisphere | `0xF8F7F2` / `0xC8C5BC`, 0.68 | 0.32 |
| Environment | intensity 0.72, sigma 0.03 | 0.62, sigma 0.04 |
| Tone mapping | ACES 1.06 | same |

**Shadows and depth**
- Shadows: Visualize uses `PCFSoftShadowMap` with map 2048, bias -0.0004, normalBias 0.02, shadow camera +/-8.5, near 1, far 36. Every solid casts and receives. Ours has none.
- Ambient occlusion: Visualize runs a GTAO pass (blend 0.54, radius 0.3, distanceExponent 1.4, thickness 0.9, 16 samples). Ours has none.

**Ground** (Visualize `baseMount`)
- `ShadowMaterial` plane `0x1A1C20` at opacity 0.04.
- Contact blob 9.34 x 6.02, colour `0x181A1F`, uOpacity 0.2, alpha `exp(-r^2*3.8)*smoothstep(1,0.15,r)`.
- Ring of radius 4.15, `0x2D3036`, opacity 0.09.
- The object floats 0.4 above.
- Ours: a 256 px canvas gradient (lines 3385-3399, `placeContactShadow` 3556). It bands, is the wrong size, and sits detached from the object.

**Tones**
- The clay hex values match.
- Usage differs. In Visualize the shaft, hubs and spinner are graphite `0x4B4E54` (r 0.42-0.56, m 0.22-0.35), and the core casing runs clayMid, then clayDark, then graphite.
- Ours: the shaft main is `metal` `0x9B9991` (line 2106) and there is no core casing.
- Result: core vs shell contrast is about 2.5:1 for us, about 7.4:1 for Visualize.
- There is no artery red: `organic 0xD8665C` reads as salmon.

**Edges**
- `0x2D3036` at 0.22. Crease angles: 18 deg default, 26 deg shells, 24 deg blades, 20 deg shaft.
- On `sculpt` meshes, edges draw jagged scribbles.

**Air, flame and plume**
- Air: fbm 4 octaves in Visualize, 3 in ours. The bypass annulus is rInner 0.96, rOuter 1.56. Blue washes the whole window because nothing dark sits behind it.
- Flame wobble: 0.018 / 0.014 in Visualize; ours is 0.05 / 0.04.
- Plume: Visualize starts it at x0 1.32 inside the nozzle (rStart 0.52, rEnd 0.28, length 2.85, machDiamonds 4.5) and adds 44 instanced sparks scaled (3.8, 0.38, 0.38), coloured `0xFFF1C2`, `0xFF5E14`, `0xDC2626`, opacity 0.68. Ours starts detached, with no sparks.

**Flow markers**
- Visualize has none.
- Ours (`createFlow` 1587) uses opaque spheres, a guide line and a cone. These make the exhaust "balls", the teal blood dots and the fridge beads.

**Labels**
- Visualize: white pill, regular weight, hairline dark leader, orange dot with a white ring, anchored on the visible surface.
- Ours: 600 weight, white leader, anchored at the part origin.

## 2. Per-topic composition

**Jet**
- Add a core casing: 4 tapering segments from clayMid to a graphite nozzle, plus a graphite tailcone at x 2.05 (length 1.24, r 0.28).
- Nacelle: 3 segments with wall 0.18, clayLight then clayMid, plus 5 and 4 struts.
- 4 compressor rows (hub 0.26 to 0.37, tip 0.74 to 0.63) and 2 turbine rows.
- Graphite shaft.
- Attach the plume.
- Fix the camera side.

**Lungs**
- Right lung with 3 lobes; left lung with 2 lobes and a cardiac notch; fissure grooves.
- Trachea with 8 cartilage rings and a 3-generation bronchial tree, seen through a front slice.
- Diaphragm as a thin dome that flattens in phase with breathing.
- Alveoli inset with 7 sacs and red and blue capillaries.
- Air drawn as an airflow volume, not beads.

**Heart**
- One sculpted body, apex down-left, tilted 30 deg, frontal slice at 0.45.
- Left ventricle wall about twice the right; a septum; 4 valve flaps.
- Aorta arch (red) over the pulmonary trunk (blue), with SVC, IVC and pulmonary veins blended in.
- Red and blue streaks for blood. Ventricles squeeze while the atria move in counter-phase.

**Fridge**
- Cabinet 2.2 x 4.4 x 1.8 with an open front, 2 shelves and a freezer divider.
- Evaporator on the upper back wall.
- Machine bay inside the footprint at the bottom rear, holding the compressor dome.
- Condenser flat on the back panel.
- Expansion valve, and a closed loop on the back plane that changes colour with state.

**Car engine**
- Crank and rods graphite, pistons clayDark.
- Remove the tailpipe and candle flames. Use an in-cylinder flash, hot airflow in the exhaust and cold airflow at the intake.

**Toaster**
- Slim body with 2 slots and 2 bread slices.
- Glowing nichrome on mica cards, carriage with lever and spring, latch magnet, timer board, cord.

**Kidney**
- Sliced bean showing the cortex band, 6 to 8 darker pyramids and a gold pelvis leading into the ureter.
- Red artery and blue vein branching at the hilum.
- Nephron inset.

**Coffee maker**
- C-shaped body, rear glass reservoir, heater tube in the base, riser, showerhead, cone filter with grounds.
- Carafe on a hot plate, with a drip stream.

## 3. Structure

The work goes in 3 layers.

1. **Global look in the runtime.** It is deterministic, costs no prompt characters, and lifts every topic, including unseen ones.
2. **Deterministic recipes for common topics.** `engine()` already proves this: it is our best scene.
3. **Prompt does routing only.**

The prompt budget is solved by topic-matched recipe cards. `LiveLessonAuthor.userPrompt(forTopic:)` matches the topic against a keyword table and appends one card of under 500 characters: signature, stage names, anchors, and "reveal one stage per beat". That lets us delete the 1,100-character jet example and the `heart` line from the system prompt.

Recipes stream: `const e = turbofan({show:["nacelle","fan"]})`, then `reveal(e,"compressor")` per beat. Every stage is a label anchor.

For the long tail, three archetype composers: `axialMachine({stages})`, `organ({lobes,vessels,slice,inset})`, `appliance({body,bay,loop})`.

## 4. Ranked work list

1. **Ortho camera.**
   - Direction (-0.355, 0.303, 0.885). Frame on solids only, skipping airflow, jetPlume, flame and flows. Fit target 0.80.
   - Re-check `FACING_ANGLE_BY_AXIS` so cuts face this camera.
   - Accept: new `solidFill` metric with the limiting axis at 0.74-0.84 and the other axis at 0.45 or more on every beat; `objectFitsPanel` true.
2. **Visualize light rig and shadows.**
   - `PCFSoftShadowMap` from the key light, map 1024, bias -0.0004, normalBias 0.02. All opaque meshes cast and receive.
   - Set `shadowMap.autoUpdate=false`; refresh on part change and every 2nd frame while moving.
   - Accept: jet p95 at most 20 ms. The inner casing wall under the fan is at least 15% darker than the lit outer wall.
3. **Base mount** replacing the blob.
   - Shadow catcher plus the contact shader, 0.4 below the lowest solid, sized 1.1 x the footprint. Catcher at about 0.16 on the transparent panel.
   - Accept: centre alpha 0.10-0.30; `cornerAlpha` all 0; no step above 2/255 between neighbouring shadow pixels.
4. **Flow markers become streaks.**
   - Instanced spheres scaled (3.8, 0.38, 0.38) along the tangent, opacity 0.68, with no line and no cone.
   - New media `blood_red` `0xEF4444` and `blood_blue` `0x2563EB`.
   - Skip flows that lie inside an airflow or plume. Add 44 sparks to `jetPlume`.
   - Accept: `flowSphereMarkers == 0`; jet draw calls do not rise.
5. **`turbofan()` recipe** using the `Xg` numbers.
   - Add `tone`/`hubTone` to `bladeRing`; `shaft` main becomes dark. Merge blades per row.
   - Accept: shaft or spinner vs lit nacelle contrast at least 5:1; dark pixels (luminance below 0.2) at 8-18% of opaque pixels; p95 at most 20 ms.
6. **Recipe-card routing and `reveal()`.**
   - Remove the jet example and update the drift test.
   - Accept: across 5 live runs per recipe topic, the recipe is used 5 of 5 times; system prompt at most 13,000 characters.
7. **Sculpt finish.**
   - No `EdgesGeometry` on sculpt meshes, a darker tissue cap, and roles `artery` `0xEF4444` and `vein` `0x2563EB`.
   - Accept: 0 sculpt edge segments; sculpt time at most 30 ms.
8. **`lungs()` recipe and a rebuilt `heart()`**, with insets and synced motion.
   - First find why sculpt topics run at p50 33 ms against 17 ms for the jet.
   - Accept: p50 at most 20 ms; 0 floating parts; at least 2 motion parts; 4 chamber anchors visible on the last heart beat.
9. **`fridge()` recipe, then `toaster()` and `coffeeMaker()`**, on a shared `appliance` base with a machine bay and a closed-loop router.
   - Accept: 0 escaping parts; the compressor sits inside the cabinet's x and z extent; the loop closes within 0.05.
10. **Labels.**
    - Anchor at the first camera-ray hit on the part. Chip weight 500. Leader 1 px `0x2D3036` at 0.55 on a white underlay. Dot `#E05A1E` with a white ring.
    - Add all new metrics to `tools/lesson-preview`, alongside item 1.
    - Accept: every label dot sits on its own part.

## Final judgement

- Render the last beat and the Visualize reference at the same size on `0xF6F5F0`, with no UI or labels, and randomise left and right.
- Jet: blind judges pick ours, or call it a tie, in at least 4 of 9 judgements.
- The other 7 topics: judges score "same studio made this" from 1 to 5. Pass at a mean of 4 or more with no topic below 3.
