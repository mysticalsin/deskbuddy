# Third-party notices

## Visualize (lesson runtime and sample lessons)

- Project: Visualize by Aaryan
- Repository: https://github.com/Aaryan1524/Visualize
- Pinned commit: 3f2a18f54fc928a9a3f51983cf61a6bbefd2f9da
- License: MIT
- Vendored files: `leanring-buddy/Lessons/Samples/turbofan-studio.html` and
  `leanring-buddy/Lessons/Samples/lru-studio.html`, copied unmodified from the
  repository's `dist/` folder at the pinned commit. Each file bundles the Visualize
  lesson runtime (which in turn bundles three.js, MIT).
- Ported code: `leanring-buddy/Lessons/lesson-live.js` contains code adapted from
  Visualize's Engine A kit (`src/engines/spatial/rotors.ts`, `combustor.ts`, `plume.ts`,
  `air.ts`, `materials.ts`, `mechanics.ts`): the cutaway-cylinder idea (a revolved wall
  with an open sector and flat cut faces, here generalised to any wall profile as
  `openShell`), the twisted NACA-style airfoil blade, the combustor flame shader, the
  jet plume shader with shock diamonds, the layered airflow shader, the clay palette,
  the contour-line settings and the soft contact shadow. Names, parameters and
  structure were rewritten for the lesson library; the same MIT license applies.

The license text below applies to those files.

```
MIT License

Copyright (c) 2026 Aaryan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## three.js (live lesson runtime)

- Project: three.js
- Repository: https://github.com/mrdoob/three.js
- Version: 0.187.0 (npm `three`, r187)
- License: MIT, Copyright © 2010-2026 three.js authors
- Vendored file: `leanring-buddy/Lessons/three.min.js` (799 KB, three.js plus the two libraries below; it also carries `RoomEnvironment` + `PMREMGenerator`, which build the studio light in code with no image file, and, since the R8 quality round, `NeutralToneMapping`, `WebGLRenderTarget`, `DepthTexture`, `DataTexture`, `MeshBVH` and half-float types; 803 KB). npm `three@0.187.0` ships no
  `three.module.min.js` (its module build is split over `three.module.js` and
  `three.core.js`, and ES module imports do not load from `file://` in a web view), so
  the classes `lesson-live.js` uses, plus `OrbitControls`, were bundled and minified into
  one classic script that sets `window.THREE`:

  ```
  # entry.js imports the classes lesson-live.js uses (renderer, scene, camera, lights,
  # the box, cylinder, sphere, cone, torus, lathe, extrude, tube, capsule and ring geometries,
  # EdgesGeometry, LineSegments, CatmullRomCurve3, standard, basic and shader materials, BufferAttribute, Matrix3, maths classes)
  # from three/build/three.module.js, OrbitControls from three/examples/jsm/controls/OrbitControls.js,
  # and Evaluator, Brush and the operation constants from three-bvh-csg, then sets window.THREE.
  bun build entry.js --minify --format=iife --target=browser --outfile=raw.js
  # full-line // comments (which carry URLs) are stripped, then the licence banner is prepended
  ```

### three-bvh-csg (boolean cutaways in the live lesson runtime)

- Project: three-bvh-csg, https://github.com/gkjohnson/three-bvh-csg
- Version: 0.0.19 (npm `three-bvh-csg`)
- License: MIT, Copyright (c) 2022 Garrett Johnson
- Bundled into `leanring-buddy/Lessons/three.min.js` (see above); used by `cutaway()` and `subtract()`.

### three-mesh-bvh (dependency of three-bvh-csg)

- Project: three-mesh-bvh, https://github.com/gkjohnson/three-mesh-bvh
- Version: 0.10.1 (npm `three-mesh-bvh`)
- License: MIT, Copyright (c) 2018 Garrett Johnson
- Bundled into `leanring-buddy/Lessons/three.min.js` (see above).

The MIT license text of both libraries is the same as the three.js text below, with their
own copyright lines above. The three.js license text:

```
The MIT License

Copyright © 2010-2026 three.js authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
