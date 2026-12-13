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
- Vendored file: `leanring-buddy/Lessons/three.min.js`. npm `three@0.187.0` ships no
  `three.module.min.js` (its module build is split over `three.module.js` and
  `three.core.js`, and ES module imports do not load from `file://` in a web view), so
  the classes `lesson-live.js` uses, plus `OrbitControls`, were bundled and minified into
  one classic script that sets `window.THREE`:

  ```
  # entry.js imports WebGLRenderer, Scene, PerspectiveCamera, Group, Mesh, the box,
  # cylinder, sphere, cone and torus geometries, MeshStandardMaterial, MeshBasicMaterial,
  # the three light classes, Vector3, Color, Euler, DoubleSide from three/build/three.module.js
  # and OrbitControls from three/examples/jsm/controls/OrbitControls.js, then sets window.THREE.
  bun build entry.js --minify --format=iife --target=browser --outfile=three.min.js
  ```

The three.js license text:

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
