# Live Lessons 3D quality plan (R8): diagnosis, renderer decision, build plan

## Headline

The renderer is not the cause. The blind jet pair shows the same rig as the reference (ACES 1.06, key 1.85, clay palette) and it still reads cheaper. The gap is geometry, materials, missing occlusion and detail density. **Decision: stay on three.js r187 WebGL2 in WKWebView (option A) and upgrade the kit.** A Metal or wgpu swap alone would reproduce the same lathed spheres with the same flat shading.

All line numbers refer to `/Users/tony/dev/deskbuddy/.claude/worktrees/agent-a9c130886c23c2163/leanring-buddy/Lessons/lesson-live.js`.

## 1. Diagnosis, ranked by visual impact

1. **Organs are primitives, not sculpted forms.**
   - The heart (`define("heart")`, line 3235) is four scaled lathed sphere shells (`openShell(sphereShellProfile)`) with flat "blood" discs and three constant-radius sweeps. It has no septum, apex, wall thickness variation or vessel roots.
   - The lungs recipe (line 3795) is 2-3 ellipsoids with box-subtracted fissures.
   - The diaphragm ellipsoid (line 3829) reads as a floor disc, which also breaks the "no floor" rule visually.
2. **Sculpt resolution is too low, and the slice stair-steps.**
   - `SCULPT_MAX_SAMPLES = 24000` (line 758) is about a 29-cell cube per organ.
   - `slice` is a box subtract with `blend: 0` (line 948). Surface nets cannot represent that sharp crease, which gives the jagged kidney and lung rims in the sheet.
   - UVs are all zero (line 979) and there is no noise, so the surface is perfectly smooth.
3. **One material model for everything.**
   - `makeMaterial` (line 378) always builds `MeshStandardMaterial`. `organic` is roughness 0.62 with one flat colour (line 365).
   - `artery`, `vein`, `hot` and `cold` carry emissive (lines 361-369), which flattens shading into "plastic toy".
   - There is no clearcoat (wet tissue), no sheen, no subsurface approximation and no colour variation.
4. **No occlusion of any kind.** The reference gets depth from shadow maps and a contact plane. We removed those (correctly, Tony's call) and replaced them with nothing. Cutaway interiors, blade roots and vessel junctions have no contact darkening.
5. **Lighting is too flat for form.** Hemisphere 0.68, environment 0.72 and fill 0.75 against key 1.85 (lines 3907-3916) give a low key-to-fill ratio. `RoomEnvironment` has no soft-box shapes, so curved wet surfaces get no readable highlight.
6. **Detail density and framing.**
   - The reference nacelle is three tapered segments at 84-88 radial segments, with two strut sets (5 and 4) and a tail-cone plug (`engineA.js` line 305).
   - Ours is a near-plain cylinder with fewer stages, filling about 55% of the frame against about 80%.
   - Our plume is streak sprites; the reference plume is volumetric.
7. **Inconsistent linework.** `addEdges` skips sculpts (line 596), so machines are outlined and organs are not.
8. **Tone mapping.** ACES shifts saturated reds toward orange and clips the pale shell into the background. This is minor next to items 1-4.

**Heart flow streaks (open bug), likely cause.** I have not reproduced this; it is a reading of the code.
- `flow()` (line 3613) adds streaks to the scene root in world space, on a model-guessed polyline.
- The path is clamped only to the whole-scene bounding box plus 12% (`clampPathToBounds`), not to a vessel.
- The heart then pulses and scales underneath it, and `frustumCulled = false`.
- Fix: parent flows to the part and follow stored vessel centrelines (`flow(part, "aorta")`).

## 2. Renderer decision

| Option | Verdict |
|---|---|
| **A. three.js WebGL2, upgraded** | **Chosen.** Physical materials, a custom environment, AO and an outline pass are all available in r187. It keeps the streaming JS authoring, CSG cutaways, labels, shaders and the test harness. |
| A2. WebGPU in WKWebView | Rejected. The deployment target is macOS 14.2, and WebGPU in WKWebView only shipped with macOS 26. It could be an opt-in later. |
| B. Native Metal or Rust wgpu stage | Rejected for now. It means 4-6 weeks re-implementing flames, airflow, cutaway caps, picking and labels, for no visual gain until items 1-4 are fixed. Revisit only if A misses the frame budget. |
| C. Path-traced stills | Rejected. The panel is a rotatable transparent hologram with no shadows, so a still breaks interaction. |

I kept the offline idea from C in one form: hero recipes authored and tuned by us in the kit, not by the LLM, with AO baked at build time.

Two cautions:
- **Assets.** I did not verify any CC0 anatomy mesh source. The well-known sets I am aware of are share-alike, which does not fit an MIT repo. The plan therefore uses hand-authored SDF recipes, and nothing third-party is needed.
- **Frame budget.** Current p95 is about 17 ms against a 20 ms cap. AO is therefore primarily baked per vertex (zero frame cost). Screen-space GTAO is a measured go/no-go, not an assumption.

## 3. Organic modelling: extend `sculpt` into `organ`

Keep the existing SDF and surface-nets pipeline (lines 763-1022) and add the following.

- **Resolution.** Raise the budget to about 200k samples and 60k triangles per organ. Build in a time-sliced job (same pattern as `createCutawayJob`, line 1221) or a Blob-URL worker.
- **Shell op.** `wall: t` turns a blob into a hollow chamber (`abs(d) - t`), so a sliced heart shows real wall thickness.
- **Field noise.** Add 3-octave value noise to the distance before meshing, for lumps and lobes.
- **Exact slice.** Mesh the unsliced field, render with a clipping plane, and add a cap mesh from marching squares of the field on that plane at twice the resolution. This removes the stair-steps.
- **Baked vertex AO.** Use 5-tap SDF AO along the normal for sculpts. Use three-mesh-bvh ray AO (already bundled, 16 rays per vertex, time-sliced) for hard parts against static neighbours.
- **Vertex colour variation.** Low-frequency noise of ±6% lightness and ±4 degrees hue, darker in concavities.

Builder API for the model:

```js
organ({ blobs:[{shape:"ellipsoid"|"capsule"|"sphere", at, radii|from,to,radius, wall, op:"add"|"subtract", smooth, name}],
        smooth:0.25, noise:{amp:0.03, freq:2.5, octaves:3}, slice:{axis:"z", at:0.5},
        material:"tissue", detail:1, at, rot })
vessel(path, radii, {kind:"artery"|"vein", branches:[...]})   // tapered, smooth-unioned roots, stores centreline
flow(part, "anchorOrVesselName", medium)                       // parented, follows the centreline
```

Material presets use `MeshPhysicalMaterial`, with no emissive and no transmission (transmission costs an extra pass):

| Preset | Colour | Roughness | Extras |
|---|---|---|---|
| tissue | 0xc9655c | 0.42 | clearcoat 0.6 / 0.25, sheen 0.4 (0xffb0a0), wrap-diffuse and red terminator tint via `onBeforeCompile` |
| muscle | 0x9e3a35 | 0.5 | clearcoat 0.35, directional striation normal |
| artery / vein | 0xc8323a / 0x3b5aa8 | 0.35 | clearcoat 0.7 |
| bone | 0xe8e0cc | 0.7 | sheen 0.2, pore noise |
| cartilage | 0xdfe6ea | 0.3 | clearcoat 1, opacity 0.9 |
| fat | 0xe9c46a | 0.45 | clearcoat 0.4, lumpy noise |
| metalBrushed | 0xb8bcc2 | 0.35 | metalness 1, anisotropy 0.6 |
| metalPainted | role colour | 0.4 | clearcoat 1 / 0.1 |
| glass | 0xdce8ff | 0.05 | fresnel-driven opacity 0.12 to 0.6 |
| plastic | role colour | 0.45 | clearcoat 0.3 |

- **Micro detail.** A triplanar procedural normal perturbation in the shader, driven by object position. This needs no textures or UVs.
- **Environment.** Replace `RoomEnvironment` with a generated soft-box scene: three emissive rectangles (key, strip, top) through PMREM. Drop the hemisphere to about 0.25.
- **Tone mapping.** Switch to `NeutralToneMapping`, which is already in the bundle.

Performance budget:
- Organ build: 150 ms or less of wall time, with no single frame over 33 ms.
- AO bake: 200 ms or less per beat, sliced.
- Scene: 600k triangles or fewer (existing cap).
- Frame: p95 20 ms or less at 900x700 @2x.

## 4. Quality bar

Automated checks on harness captures (2x, fixed pose, background #f5f4ef):

| Check | Pass |
|---|---|
| Silhouette smoothness | On the alpha contour sampled every 8 px, no turn over 12 degrees outside declared creases, and zero axis-aligned stair runs of 6 px or more |
| Specular breakup | Organ pixels with luma over 0.85 are 0.5-6% of the organ, in 5 or more separate blobs |
| Contact darkening | A 12 px band at part contacts is 12-30% darker than the parts' lit mean |
| Colour variation | Lab standard deviation of 4 dE or more inside one organ's lit area (measure the current value first as baseline) |
| Shading range | Luma p95/p5 of 2.2 or more per material |
| Framing | `solidFill` of 0.6 or more |
| Jet density | Nacelle segment, strut and stage counts at or above the values in `engineA.js` line 305 |
| Performance | p95 20 ms or less, build budgets as in section 3 |

Blind protocol:
- **Jet.** Three poses, ours against the Visualize reference with its shadow and floor cropped or disabled. Same crop, random left/right, labels stripped. Judges are Tony plus two fresh-context vision judges, asked "which is the product reference?" plus a 1-5 score on form, material, depth and detail. Pass when ours is picked in 40% or more of trials and no criterion mean is below 4.
- **Heart and lungs.** No Visualize reference exists. Tony picks 2-3 target images per organ up front, kept in the scratchpad and not committed. Same scoring. Pass at a mean of 4 or more, with Tony's explicit "organs look real".

## 5. Build plan for the executor

Files:
- Kit: `lesson-live.js`, `three.min.js` (bundle rebuild), `LiveLessonAuthor.swift`.
- Tests: `/Users/tony/dev/deskbuddy/tools/logic-tests/lessons-scene/test.ts` and `lessons-js/test.ts`.
- Captures: `/Users/tony/dev/deskbuddy/tools/lesson-preview/run.sh` (needs the window server, so run it outside the sandbox).

**Milestone 1: jet, heart and lungs, shown to Tony before any rollout**

0. **Baseline.** Capture jet, heart and lungs at three fixed poses and record frame statistics. Write the section 4 metrics as functions in `lessons-scene/test.ts`. They should fail today; that is the evidence.
1. **Bundle.** Confirm `MeshPhysicalMaterial` and `NeutralToneMapping` are exported, and add `WebGLRenderTarget` and `DepthTexture`. My grep of `three.min.js` found those names, but the builder reports the render target is not exported. Update `THIRD_PARTY_NOTICES.md`. Test: `lessons-js` loads and a physical material compiles.
2. **Look.** Add the soft-box environment, the new light ratios and Neutral tone mapping (lines 3878-3916). Evidence: before and after jet captures, plus the shading-range metric.
3. **Materials.** Add the preset table in `makeMaterial`, remove emissive from vessels, add the triplanar normal and wrap-diffuse patches, and extend `warmUpShaders`. Test: every preset compiles with no `onShaderError`.
4. **Sculpt v2.** Raise the budgets, add the time-sliced build, shell op, field noise, exact slice with cap, and vertex colour variation. Tests: triangle and time budgets in `sculptLog`, and the silhouette metric on a sliced ellipsoid.
5. **Baked AO.** SDF AO for sculpts and BVH AO for hard parts, multiplied into vertex colour. Test: the contact-darkening metric on a two-sphere fixture.
6. **Heart recipe.** Rebuild as one `organ` of about 30 blobs: two thick-walled ventricles with a septum and apex, two atria with appendages, aortic arch with three branches, pulmonary trunk, both venae cavae, and coronary vessels as thin smooth-unioned capsules. Parent flows to centrelines. Test: no flow marker further than one vessel radius from its centreline over a full pulse cycle.
7. **Lungs recipe.** Lobes with fissures as smooth subtracts, a hilum, cartilage-ring trachea, a 4-generation tapered bronchial tree via `vessel`, and a thin diaphragm sheet in the muscle preset that cannot read as a floor.
8. **Jet density.** Tapered three-segment nacelle with lip, both strut sets, tail-cone plug, stage counts from `engineA.js`, volumetric plume, and framing at 0.6 or more.
9. **Optional GTAO and depth-outline pass.** Half-resolution, MSAA target, premultiplied alpha preserved. Keep it only if p95 stays at 20 ms or less.
10. **Evidence pack.** A before and after sheet, the blind pairs, the metric table and frame statistics. **Stop and show Tony.**

**Milestone 2, after approval**

11. Update the recipe cards and the `organ`, `vessel` and material documentation in `LiveLessonAuthor.swift` (lines 85, 181-211).
12. Migrate kidney and the remaining topics, re-run the 8-topic sheet, and add the metrics to the `tools/logic-tests` run.

## Decision for Tony

AO is contact darkening in crevices, not a cast, ground or contact-plane shadow. I planned it as allowed, but it sits close to the "no shadows of any kind" rule. Show step 5 as an A/B at the Milestone 1 review and let Tony rule. Without it, cutaway interiors will stay flat.

### Critical Files for Implementation
- /Users/tony/dev/deskbuddy/.claude/worktrees/agent-a9c130886c23c2163/leanring-buddy/Lessons/lesson-live.js
- /Users/tony/dev/deskbuddy/.claude/worktrees/agent-a9c130886c23c2163/leanring-buddy/Lessons/three.min.js
- /Users/tony/dev/deskbuddy/.claude/worktrees/agent-a9c130886c23c2163/leanring-buddy/Lessons/LiveLessonAuthor.swift
- /Users/tony/dev/deskbuddy/tools/logic-tests/lessons-scene/test.ts
- /private/tmp/claude-501/s/430862650803/scratchpad/vis/engineA.js
