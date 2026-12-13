// Injected by the lesson-preview harness (not part of the app). Measures a lesson page from the
// outside, using only what the page already exposes (canvas.__studioStage, scene children tagged
// userData.kind). Reads: frame times (requestAnimationFrame deltas), whether the object fits the
// panel, floating parts, triangles, and the time of every CSG operation.
(function () {
  "use strict";
  var frames = [];
  var recording = true;
  var skipFrames = 0;
  var lastTimestamp = null;
  var stableFrames = 0;
  var lastCameraKey = "";
  var cutawayMilliseconds = [];
  var callbackMilliseconds = [];

  // Time what the page's own animation callbacks cost per frame (JavaScript plus GL command submission).
  var nativeRequestAnimationFrame = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = function (callback) {
    return nativeRequestAnimationFrame(function (timestamp) {
      var started = performance.now();
      callback(timestamp);
      if (recording && skipFrames === 0) { callbackMilliseconds.push(performance.now() - started); }
    });
  };

  function stage() { var canvas = document.getElementById("studio-canvas"); return canvas && canvas.__studioStage; }
  function parts() {
    var current = stage();
    if (!current) { return []; }
    return current.scene.children.filter(function (child) { return child.userData && child.userData.kind; });
  }
  function meshesOf(part) {
    var meshes = [];
    part.traverse(function (node) { if (node.isMesh && !(node.userData && node.userData.isEdges)) { meshes.push(node); } });
    return meshes;
  }
  function boxOf(part) {
    var THREE = window.THREE;
    var box = new THREE.Box3();
    part.updateMatrixWorld(true);
    meshesOf(part).forEach(function (mesh) {
      if (!mesh.geometry.boundingBox) { mesh.geometry.computeBoundingBox(); }
      box.union(mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrixWorld));
    });
    return box;
  }

  function onFrame(timestamp) {
    if (lastTimestamp !== null) {
      var delta = timestamp - lastTimestamp;
      if (skipFrames > 0) { skipFrames -= 1; }
      else if (recording) { frames.push(delta); }
    }
    lastTimestamp = timestamp;
    var current = stage();
    if (current) {
      var p = current.camera.position, t = current.controls.target;
      var key = [p.x, p.y, p.z, t.x, t.y, t.z].map(function (value) { return value.toFixed(4); }).join(",");
      stableFrames = key === lastCameraKey ? stableFrames + 1 : 0;
      lastCameraKey = key;
    }
    requestAnimationFrame(onFrame);
  }
  requestAnimationFrame(onFrame);

  // Time every CSG operation (the page builds cutaways with three-bvh-csg's Evaluator).
  function wrapEvaluator() {
    var THREE = window.THREE;
    if (!THREE || !THREE.Evaluator || THREE.Evaluator.prototype.__timed) { return; }
    var original = THREE.Evaluator.prototype.evaluate;
    THREE.Evaluator.prototype.evaluate = function () {
      var started = performance.now();
      var result = original.apply(this, arguments);
      cutawayMilliseconds.push(Math.round((performance.now() - started) * 100) / 100);
      return result;
    };
    THREE.Evaluator.prototype.__timed = true;
  }
  document.addEventListener("DOMContentLoaded", wrapEvaluator);
  window.addEventListener("load", wrapEvaluator);

  function percentile(sorted, fraction) { return sorted.length ? sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * fraction))] : 0; }

  window.__metrics = {
    stableFrames: function () { return stableFrames; },
    // Stop counting frames while the harness takes a snapshot (it stalls the page) and skip the frames that follow it.
    pause: function () { recording = false; },
    resume: function () { recording = true; skipFrames = 3; },
    frameStatistics: function () {
      var sorted = frames.slice().sort(function (a, b) { return a - b; });
      var histogram = {};
      sorted.forEach(function (delta) { var bucket = Math.round(delta); histogram[bucket] = (histogram[bucket] || 0) + 1; });
      var smoothed = [];
      for (var start = 0; start + 4 <= frames.length; start += 1) { smoothed.push((frames[start] + frames[start + 1] + frames[start + 2] + frames[start + 3]) / 4); }
      smoothed.sort(function (a, b) { return a - b; });
      var mean = sorted.length ? sorted.reduce(function (sum, delta) { return sum + delta; }, 0) / sorted.length : 0;
      return { count: sorted.length, p95Smoothed: percentile(smoothed, 0.95), p50: percentile(sorted, 0.5), p95: percentile(sorted, 0.95), max: sorted.length ? sorted[sorted.length - 1] : 0, mean: mean, histogram: histogram };
    },
    callbackStatistics: function () {
      var sorted = callbackMilliseconds.slice().sort(function (a, b) { return a - b; });
      var mean = sorted.length ? sorted.reduce(function (sum, value) { return sum + value; }, 0) / sorted.length : 0;
      return { mean: mean, p95: percentile(sorted, 0.95), max: sorted.length ? sorted[sorted.length - 1] : 0 };
    },
    cutawayMilliseconds: function () { return cutawayMilliseconds.slice(); },
    // Normalized (-1..1) screen box of every part's mesh bounds, and whether it sits inside the central 90%.
    fit: function () {
      var THREE = window.THREE, current = stage();
      var camera = current.camera;
      camera.updateMatrixWorld(true);
      var minX = 9, maxX = -9, minY = 9, maxY = -9;
      parts().forEach(function (part) {
        part.updateMatrixWorld(true);
        meshesOf(part).forEach(function (mesh) {
          if (!mesh.geometry.boundingBox) { mesh.geometry.computeBoundingBox(); }
          var b = mesh.geometry.boundingBox;
          [b.min.x, b.max.x].forEach(function (x) { [b.min.y, b.max.y].forEach(function (y) { [b.min.z, b.max.z].forEach(function (z) {
            var p = new THREE.Vector3(x, y, z).applyMatrix4(mesh.matrixWorld).project(camera);
            minX = Math.min(minX, p.x); maxX = Math.max(maxX, p.x); minY = Math.min(minY, p.y); maxY = Math.max(maxY, p.y);
          }); }); });
        });
      });
      var fits = minX >= -0.9 && maxX <= 0.9 && minY >= -0.9 && maxY <= 0.9;
      return { minX: minX, maxX: maxX, minY: minY, maxY: maxY, fits: fits };
    },
    // Parts whose bounding box is more than 2% of the scene radius from every other part's box.
    floating: function () {
      var THREE = window.THREE;
      var list = parts().map(function (part) { return { part: part, box: boxOf(part) }; }).filter(function (entry) { return !entry.box.isEmpty(); });
      if (list.length < 2) { return []; }
      var all = new THREE.Box3();
      list.forEach(function (entry) { all.union(entry.box); });
      var tolerance = 0.02 * (all.getSize(new THREE.Vector3()).length() / 2);
      function gap(a, b) {
        var dx = Math.max(0, a.min.x - b.max.x, b.min.x - a.max.x), dy = Math.max(0, a.min.y - b.max.y, b.min.y - a.max.y), dz = Math.max(0, a.min.z - b.max.z, b.min.z - a.max.z);
        return Math.sqrt(dx * dx + dy * dy + dz * dz);
      }
      var floating = [];
      list.forEach(function (entry, index) {
        var nearest = Infinity;
        list.forEach(function (other, otherIndex) { if (otherIndex !== index) { nearest = Math.min(nearest, gap(entry.box, other.box)); } });
        if (nearest > tolerance) { floating.push(entry.part.userData.kind + "#" + index); }
      });
      return floating;
    },
    triangles: function () {
      var total = 0;
      parts().forEach(function (part) { meshesOf(part).forEach(function (mesh) { total += (mesh.geometry.index ? mesh.geometry.index.count : mesh.geometry.attributes.position.count) / 3; }); });
      return Math.round(total);
    }
  };
})();
