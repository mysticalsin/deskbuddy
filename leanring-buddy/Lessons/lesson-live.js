// lesson-live.js
//
// The generic runtime for live lessons (L2). The model streams "beats"; the
// app validates them and calls window.__live.addBeat(beat) for each. Nothing
// happens on screen until the narrator reaches that beat: the app calls
// window.__studio.seekStep(k) about 120 ms before the voice starts, and the
// beat's ops run then (so the picture is synced to the words).
//
// It exposes the same small surface as Visualize's director, so the app's
// bridge script, narrator and hologram script treat it like any other lesson:
//   window.__studio = { steps, currentStep, variant, pause(), seekStep(k) }
//   canvas#studio-canvas.__studioStage = { scene, camera, renderer, controls }
// and renders part labels with the same DOM the director uses (.sd-callouts,
// .sd-callout-chip, #sd-callout-svg with line/halo/dot per label), so
// lesson-hologram.js styles and reveals them. The page never touches the network.
//
// Ops (validated by the app before they get here, see LessonBeatValidator):
//   part{id, shape, size, position, rotation, color, parent?}
//   label{partId, text}   flow{from, to}   highlight{partId}
//   camera{position, target}   photo{query}  (photo is handled by the app)

(function () {
  "use strict";
  var THREE = window.THREE;
  var canvas = document.getElementById("studio-canvas");
  var labelLayer = document.querySelector(".sd-callouts");
  var labelSvg = document.getElementById("sd-callout-svg");

  // ---- Scene ---------------------------------------------------------------

  var renderer = new THREE.WebGLRenderer({ canvas: canvas, antialias: true, alpha: true, premultipliedAlpha: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.setClearColor(0x000000, 0);

  var scene = new THREE.Scene(); // background stays null: the desktop shows through
  var camera = new THREE.PerspectiveCamera(40, 1, 0.1, 200);
  camera.position.set(0, 1.5, 9);

  var controls = new THREE.OrbitControls(camera, canvas);
  controls.target.set(0, 0.4, 0);
  controls.enableDamping = true;
  controls.dampingFactor = 0.12;
  controls.enablePan = true;    // right-drag
  controls.enableZoom = true;   // scroll
  controls.enableRotate = true; // left-drag
  controls.update();

  scene.add(new THREE.HemisphereLight(0xffffff, 0x556677, 0.95));
  scene.add(new THREE.AmbientLight(0xffffff, 0.35));
  var keyLight = new THREE.DirectionalLight(0xffffff, 1.1);
  keyLight.position.set(4, 6, 5);
  scene.add(keyLight);

  canvas.__studioStage = { scene: scene, camera: camera, renderer: renderer, controls: controls };

  // ---- State ---------------------------------------------------------------

  var beats = [];
  var partsById = {};
  var labels = [];          // {target, text, chip, line, halo, dot}
  var flows = [];           // {fromId, toId, group, dots, head, line}
  var tweens = [];          // {startTime, duration, update(progress)}
  var cameraTween = null;

  var studio = {
    steps: [],
    currentStep: -1,
    variant: null,
    pause: function () {},
    seekStep: seekStep
  };
  window.__studio = studio;

  window.__live = {
    addBeat: addBeat,
    partCount: function () { return Object.keys(partsById).length; },
    labelCount: function () { return labels.length; },
    // For tests and the harness: where a part's label anchor is on screen right now.
    screenPositionOfPart: function (partId) {
      var part = partsById[partId];
      return part ? projectToScreen(part) : null;
    }
  };

  function addBeat(beat) {
    if (!beat || typeof beat.say !== "string") { return; }
    var index = beats.length;
    beats.push(beat);
    var callouts = [];
    (beat.ops || []).forEach(function (operation) {
      if (operation.op === "label") { callouts.push({ target: operation.partId, label: operation.text }); }
    });
    studio.steps.push({ step: index, title: "", narration: beat.say, callouts: callouts });
  }

  // ---- Applying a beat --------------------------------------------------------

  function seekStep(stepIndex) {
    var beat = beats[stepIndex];
    if (!beat) { return; }
    studio.currentStep = stepIndex;
    clearLabels();
    clearFlows();
    var operations = beat.ops || [];
    // Parts first, so labels and flows in the same beat can refer to them.
    operations.forEach(function (operation) { if (operation.op === "part") { addPart(operation); } });
    operations.forEach(function (operation) {
      if (operation.op === "label") { addLabel(operation); }
      else if (operation.op === "flow") { addFlow(operation); }
      else if (operation.op === "highlight") { highlightPart(operation.partId); }
      else if (operation.op === "camera") { moveCamera(operation); }
    });
  }

  function addPart(spec) {
    if (partsById[spec.id]) { return; } // replayed beat: the part is already there
    var size = spec.size;
    var geometry;
    var doubleSided = false;
    switch (spec.shape) {
      case "box": geometry = new THREE.BoxGeometry(size[0], size[1], size[2]); break;
      case "cylinder": geometry = new THREE.CylinderGeometry(size[0], size[0], size[1], 40); break;
      case "cone": geometry = new THREE.ConeGeometry(size[0], size[1], 40); break;
      case "sphere": geometry = new THREE.SphereGeometry(size[0], 32, 20); break;
      case "torus": geometry = new THREE.TorusGeometry(size[0], size[1], 16, 64); break;
      case "tube": geometry = new THREE.CylinderGeometry(size[0], size[0], size[1], 40, 1, true); doubleSided = true; break;
      default: return;
    }
    var material = new THREE.MeshStandardMaterial({
      color: new THREE.Color(spec.color || "#9fd8ff"),
      metalness: 0.15,
      roughness: 0.45,
      emissive: new THREE.Color(0x000000),
      side: doubleSided ? THREE.DoubleSide : 0
    });
    var mesh = new THREE.Mesh(geometry, material);
    mesh.position.set(spec.position[0], spec.position[1], spec.position[2]);
    mesh.rotation.set(spec.rotation[0], spec.rotation[1], spec.rotation[2]);
    var parent = spec.parent && partsById[spec.parent];
    (parent || scene).add(mesh);
    partsById[spec.id] = mesh;

    // Grow in so a new part is noticed rather than popping into place.
    mesh.scale.setScalar(0.01);
    startTween(450, function (progress) { mesh.scale.setScalar(0.01 + 0.99 * easeOut(progress)); });
  }

  function highlightPart(partId) {
    var mesh = partsById[partId];
    if (!mesh) { return; }
    startTween(1100, function (progress) {
      var pulse = Math.sin(progress * Math.PI);
      mesh.material.emissive.setRGB(0.55 * pulse, 0.5 * pulse, 0.15 * pulse);
    });
  }

  function moveCamera(spec) {
    cameraTween = {
      startTime: performance.now(), duration: 900,
      fromPosition: camera.position.clone(), toPosition: new THREE.Vector3(spec.position[0], spec.position[1], spec.position[2]),
      fromTarget: controls.target.clone(), toTarget: new THREE.Vector3(spec.target[0], spec.target[1], spec.target[2])
    };
  }
  controls.addEventListener("start", function () { cameraTween = null; }); // the user took over

  // ---- Labels (same DOM as the director's callouts) -------------------------------

  var SVG_NAMESPACE = "http://www.w3.org/2000/svg";

  function addLabel(spec) {
    var part = partsById[spec.partId];
    if (!part) { return; }
    var chip = document.createElement("div");
    chip.className = "sd-callout-chip";
    chip.setAttribute("data-target", spec.partId);
    chip.setAttribute("data-visible", "false");
    chip.textContent = spec.text;
    labelLayer.appendChild(chip);

    var line = document.createElementNS(SVG_NAMESPACE, "path");
    line.setAttribute("class", "sd-callout-line");
    var halo = document.createElementNS(SVG_NAMESPACE, "circle");
    halo.setAttribute("class", "sd-callout-halo");
    halo.setAttribute("r", "5.5");
    var dot = document.createElementNS(SVG_NAMESPACE, "circle");
    dot.setAttribute("class", "sd-callout-dot");
    dot.setAttribute("r", "3");
    [line, halo, dot].forEach(function (node) { node.style.display = "none"; labelSvg.appendChild(node); });
    labels.push({ target: spec.partId, part: part, chip: chip, line: line, halo: halo, dot: dot });
  }

  function clearLabels() {
    labels.forEach(function (label) { label.chip.remove(); });
    labels = [];
    while (labelSvg.firstChild) { labelSvg.removeChild(labelSvg.firstChild); }
  }

  var scratchVector = null;
  function projectToScreen(mesh) {
    scratchVector = scratchVector || new THREE.Vector3();
    mesh.getWorldPosition(scratchVector);
    scratchVector.project(camera);
    var width = canvas.clientWidth || window.innerWidth;
    var height = canvas.clientHeight || window.innerHeight;
    return {
      x: (scratchVector.x * 0.5 + 0.5) * width,
      y: (-scratchVector.y * 0.5 + 0.5) * height,
      inFront: scratchVector.z > -1 && scratchVector.z < 1
    };
  }

  // Chip beside its part, leader line from the part to the chip's nearest edge,
  // like the director: recomputed every frame, so labels follow the part when
  // the object rotates or moves.
  function layoutLabels() {
    var viewportWidth = window.innerWidth;
    var viewportHeight = window.innerHeight;
    var margin = 12;
    var placedBoxes = [];
    labels.forEach(function (label) {
      var anchor = projectToScreen(label.part);
      var onScreen = anchor.inFront && anchor.x > -30 && anchor.x < viewportWidth + 30 && anchor.y > -30 && anchor.y < viewportHeight + 30;
      if (!onScreen) {
        label.chip.setAttribute("data-visible", "false");
        [label.line, label.halo, label.dot].forEach(function (node) { node.style.display = "none"; });
        return;
      }
      var width = label.chip.offsetWidth || 90;
      var height = label.chip.offsetHeight || 28;
      var placeLeft = anchor.x < viewportWidth * 0.5;
      var boxX = placeLeft ? anchor.x - 54 - width : anchor.x + 54;
      var boxY = anchor.y + (anchor.y < viewportHeight * 0.44 ? -44 : 36) - height / 2;
      boxX = Math.max(margin, Math.min(viewportWidth - width - margin, boxX));
      boxY = Math.max(margin, Math.min(viewportHeight - height - margin, boxY));
      // Two labels must not sit on each other: nudge down until clear.
      placedBoxes.forEach(function (other) {
        var overlapsX = boxX < other.x + other.width + 8 && boxX + width + 8 > other.x;
        var overlapsY = boxY < other.y + other.height + 8 && boxY + height + 8 > other.y;
        if (overlapsX && overlapsY) { boxY = Math.min(viewportHeight - height - margin, other.y + other.height + 8); }
      });
      placedBoxes.push({ x: boxX, y: boxY, width: width, height: height });

      label.chip.style.transform = "translate3d(" + boxX.toFixed(1) + "px," + boxY.toFixed(1) + "px,0)";
      label.chip.setAttribute("data-visible", "true");

      var edgeX = boxX + width / 2, edgeY = boxY + height / 2, elbowX = edgeX;
      if (anchor.x < boxX) { edgeX = boxX; elbowX = Math.max(anchor.x, boxX - 12); }
      else if (anchor.x > boxX + width) { edgeX = boxX + width; elbowX = Math.min(anchor.x, boxX + width + 12); }
      else { edgeY = anchor.y < boxY ? boxY : boxY + height; elbowX = edgeX; }
      label.line.setAttribute("d", "M" + anchor.x.toFixed(1) + "," + anchor.y.toFixed(1) + " L" + elbowX.toFixed(1) + "," + edgeY.toFixed(1) + " L" + edgeX.toFixed(1) + "," + edgeY.toFixed(1));
      label.halo.setAttribute("cx", anchor.x.toFixed(1)); label.halo.setAttribute("cy", anchor.y.toFixed(1));
      label.dot.setAttribute("cx", anchor.x.toFixed(1)); label.dot.setAttribute("cy", anchor.y.toFixed(1));
      [label.line, label.halo, label.dot].forEach(function (node) { node.style.display = ""; });
    });
  }

  // ---- Flow arrows: dots travelling from one part to another ---------------------

  var yAxis = null, flowDirection = null, flowFrom = null, flowTo = null;

  function addFlow(spec) {
    var fromPart = partsById[spec.from], toPart = partsById[spec.to];
    if (!fromPart || !toPart) { return; }
    var material = new THREE.MeshBasicMaterial({ color: new THREE.Color("#4fd1ff") });
    var group = new THREE.Group();
    var head = new THREE.Mesh(new THREE.ConeGeometry(0.12, 0.34, 20), material);
    group.add(head);
    var dots = [];
    for (var dotIndex = 0; dotIndex < 5; dotIndex += 1) {
      var dot = new THREE.Mesh(new THREE.SphereGeometry(0.075, 12, 8), material);
      group.add(dot);
      dots.push(dot);
    }
    scene.add(group);
    flows.push({ fromPart: fromPart, toPart: toPart, group: group, head: head, dots: dots, material: material });
  }

  function clearFlows() {
    flows.forEach(function (flow) {
      scene.remove(flow.group);
      flow.group.traverse(function (node) { if (node.geometry) { node.geometry.dispose(); } });
      flow.material.dispose();
    });
    flows = [];
  }

  function updateFlows(nowMilliseconds) {
    if (!flows.length) { return; }
    yAxis = yAxis || new THREE.Vector3(0, 1, 0);
    flowDirection = flowDirection || new THREE.Vector3();
    flowFrom = flowFrom || new THREE.Vector3();
    flowTo = flowTo || new THREE.Vector3();
    flows.forEach(function (flow) {
      flow.fromPart.getWorldPosition(flowFrom);
      flow.toPart.getWorldPosition(flowTo);
      flowDirection.subVectors(flowTo, flowFrom);
      var length = flowDirection.length();
      if (length < 0.001) { return; }
      flowDirection.divideScalar(length);
      flow.head.quaternion.setFromUnitVectors(yAxis, flowDirection);
      flow.head.position.copy(flowTo).addScaledVector(flowDirection, -0.2);
      flow.dots.forEach(function (dot, dotIndex) {
        var progress = ((nowMilliseconds / 1700) + dotIndex / flow.dots.length) % 1;
        dot.position.copy(flowFrom).addScaledVector(flowDirection, progress * Math.max(0, length - 0.35));
      });
    });
  }

  // ---- Tweens and the frame loop -------------------------------------------------

  function easeOut(progress) { return 1 - Math.pow(1 - progress, 3); }
  function easeInOut(progress) { return progress < 0.5 ? 4 * progress * progress * progress : 1 - Math.pow(-2 * progress + 2, 3) / 2; }

  function startTween(durationMilliseconds, update) {
    tweens.push({ startTime: performance.now(), duration: durationMilliseconds, update: update });
  }

  function resizeIfNeeded() {
    var width = canvas.clientWidth, height = canvas.clientHeight;
    if (!width || !height) { return; }
    var needsResize = canvas.width !== Math.round(width * renderer.getPixelRatio()) || canvas.height !== Math.round(height * renderer.getPixelRatio());
    if (needsResize) {
      renderer.setSize(width, height, false);
      camera.aspect = width / height;
      camera.updateProjectionMatrix();
    }
  }

  function frame(nowMilliseconds) {
    resizeIfNeeded();

    tweens = tweens.filter(function (tween) {
      var progress = Math.min(1, (nowMilliseconds - tween.startTime) / tween.duration);
      tween.update(progress);
      return progress < 1;
    });
    if (cameraTween) {
      var progress = easeInOut(Math.min(1, (nowMilliseconds - cameraTween.startTime) / cameraTween.duration));
      camera.position.lerpVectors(cameraTween.fromPosition, cameraTween.toPosition, progress);
      controls.target.lerpVectors(cameraTween.fromTarget, cameraTween.toTarget, progress);
      if (progress >= 1) { cameraTween = null; }
    }
    controls.update();
    updateFlows(nowMilliseconds);
    renderer.render(scene, camera);
    layoutLabels();
    requestAnimationFrame(frame);
  }
  requestAnimationFrame(frame);
})();
