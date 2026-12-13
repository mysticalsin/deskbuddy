// deskbuddy-draw.js
//
// Deskbuddy's on-screen drawing language. The model writes a short program
// (say(), arrow(), circle(), ...) and this file turns it into an ordered list
// of spoken "beats", each owning the marks drawn while that line is spoken.
//
// Runs in a bare JavaScriptCore context (no DOM, no network, no host objects)
// and also loads as plain JS in bun for the logic tests. All coordinates are
// screenshot pixels with a top-left origin. The hand-drawn look (wobble,
// overshoot) is generated here with a seeded random generator, so the same
// program always produces the same paths and the Swift side only renders
// polylines, text pills and cards.
//
// Public entry points (all return JSON strings):
//   deskbuddyDraw.run(programSource, options?)
//     success: {"beats":[{"text","marks":[...]}]}
//     failure: {"error":"message","line":n|null}
//   deskbuddyDraw.prepare(programSource) -> {"wrapperSource"} or the failure shape
//   deskbuddyDraw.runPrepared(programFunction, programSource, options?) -> as run()
// The two-step form lets JavaScriptCore hosts evaluate the wrapper with a
// source URL so runtime errors report program lines.
// Execution time is limited by the host (DrawingProgramRunner), not here.

var deskbuddyDraw = (function () {
  "use strict";

  var MAXIMUM_PROGRAM_CHARACTERS = 20000;
  var MAXIMUM_MARK_COUNT = 300;
  var MAXIMUM_BEAT_COUNT = 60;
  var MAXIMUM_TEXT_CHARACTERS = 400;
  var MAXIMUM_COORDINATE_MAGNITUDE = 100000;
  var PROGRAM_SOURCE_URL = "deskbuddy-program.js";

  // Line width of normal ink strokes, in display points (not screenshot px),
  // so marks look equally heavy on every display.
  var INK_LINE_WIDTH_POINTS = 3.5;

  // Every name the model's program can see. Anything else that would normally
  // be global is shadowed with `undefined` (see SHADOWED_GLOBAL_NAMES).
  var DSL_FUNCTION_NAMES = [
    "say", "arrow", "circle", "box", "underline", "highlight", "label",
    "point", "check", "cross", "number", "note", "photo", "screen", "clear"
  ];

  // Host and runtime globals hidden from model code. JavaScriptCore contexts
  // created by DrawingProgramRunner have no network, timers or native bridges
  // in the first place; shadowing these also keeps bun (used for tests) from
  // leaking fetch/require/process into a program.
  var SHADOWED_GLOBAL_NAMES = [
    "globalThis", "self", "window", "global", "Function", "fetch", "require",
    "module", "exports", "process", "Bun", "Deno", "XMLHttpRequest", "WebSocket",
    "EventSource", "Worker", "importScripts", "setTimeout", "setInterval",
    "setImmediate", "clearTimeout", "clearInterval", "queueMicrotask", "console",
    "navigator", "Request", "Response", "Headers", "deskbuddyDraw"
  ];

  // Captured at load time, before any model code runs, because run()
  // temporarily removes these from reach while a program executes.
  var OriginalFunctionConstructor = Function;
  var globalIndirectEval = eval;
  var FUNCTION_PROTOTYPES_WITH_CONSTRUCTORS = collectFunctionPrototypes();

  // ---------------------------------------------------------------------------
  // Seeded randomness

  function hashStringToSeed(text) {
    // FNV-1a, 32 bit.
    var hash = 0x811c9dc5;
    for (var characterIndex = 0; characterIndex < text.length; characterIndex++) {
      hash ^= text.charCodeAt(characterIndex);
      hash = Math.imul(hash, 0x01000193) >>> 0;
    }
    return hash >>> 0;
  }

  function makeSeededRandom(seed) {
    // mulberry32: tiny, fast and good enough for stroke wobble.
    var state = seed >>> 0;
    return function nextRandom() {
      state = (state + 0x6d2b79f5) >>> 0;
      var mixed = state;
      mixed = Math.imul(mixed ^ (mixed >>> 15), mixed | 1);
      mixed ^= mixed + Math.imul(mixed ^ (mixed >>> 7), mixed | 61);
      return ((mixed ^ (mixed >>> 14)) >>> 0) / 4294967296;
    };
  }

  // ---------------------------------------------------------------------------
  // Small helpers

  function roundToTenth(value) {
    return Math.round(value * 10) / 10;
  }

  function roundedPoint(x, y) {
    return [roundToTenth(x), roundToTenth(y)];
  }

  function clampNumber(value, minimum, maximum) {
    return Math.max(minimum, Math.min(maximum, value));
  }

  function requireNumber(functionSignature, argumentName, value) {
    if (typeof value !== "number" || !isFinite(value)) {
      throw new TypeError(functionSignature + ": " + argumentName + " must be a number, got " + describeValue(value));
    }
    if (Math.abs(value) > MAXIMUM_COORDINATE_MAGNITUDE) {
      throw new RangeError(functionSignature + ": " + argumentName + " is out of range (" + value + ")");
    }
    return value;
  }

  function requirePositiveNumber(functionSignature, argumentName, value) {
    requireNumber(functionSignature, argumentName, value);
    if (value <= 0) {
      throw new RangeError(functionSignature + ": " + argumentName + " must be greater than 0, got " + value);
    }
    return value;
  }

  function describeValue(value) {
    if (value === undefined) return "nothing";
    if (value === null) return "null";
    if (typeof value === "string") return "\"" + value.slice(0, 20) + "\"";
    return String(value);
  }

  function cleanText(value) {
    if (value === undefined || value === null) return null;
    var text = String(value).replace(/\s+/g, " ").trim();
    if (text.length === 0) return null;
    if (text.length > MAXIMUM_TEXT_CHARACTERS) text = text.slice(0, MAXIMUM_TEXT_CHARACTERS);
    return text;
  }

  // Options may be an object ({label, tone}) or, leniently, a bare label string.
  function readMarkOptions(functionSignature, options) {
    if (options === undefined || options === null) return { label: null, tone: null };
    if (typeof options === "string" || typeof options === "number") {
      return { label: cleanText(options), tone: null };
    }
    if (typeof options !== "object") {
      throw new TypeError(functionSignature + ": options must be an object like {label: \"...\"}");
    }
    return {
      label: cleanText(options.label),
      tone: typeof options.tone === "string" ? options.tone.slice(0, 24) : null
    };
  }

  function polylineLength(points) {
    var totalLength = 0;
    for (var pointIndex = 1; pointIndex < points.length; pointIndex++) {
      var deltaX = points[pointIndex][0] - points[pointIndex - 1][0];
      var deltaY = points[pointIndex][1] - points[pointIndex - 1][1];
      totalLength += Math.sqrt(deltaX * deltaX + deltaY * deltaY);
    }
    return totalLength;
  }

  // ---------------------------------------------------------------------------
  // Hand-drawn stroke generation (all in screenshot pixels)

  function createStrokeGenerator(nextRandom) {
    function randomBetween(minimum, maximum) {
      return minimum + (maximum - minimum) * nextRandom();
    }

    // A straight-ish marker line: a gentle bow plus two low-frequency
    // wobbles, faded out toward the ends so the line still lands where asked.
    function wobblyLine(startX, startY, endX, endY, wobbleAmplitude, bowFraction) {
      var deltaX = endX - startX;
      var deltaY = endY - startY;
      var lineLength = Math.sqrt(deltaX * deltaX + deltaY * deltaY);
      if (lineLength < 0.5) return [roundedPoint(startX, startY), roundedPoint(endX, endY)];

      var perpendicularX = -deltaY / lineLength;
      var perpendicularY = deltaX / lineLength;
      var segmentCount = clampNumber(Math.ceil(lineLength / 14), 4, 64);
      var amplitude = wobbleAmplitude !== undefined ? wobbleAmplitude : clampNumber(lineLength * 0.012, 0.4, 2.2);
      var bow = (bowFraction !== undefined ? bowFraction : randomBetween(-0.02, 0.02)) * lineLength;
      var firstWavePhase = randomBetween(0, Math.PI * 2);
      var secondWavePhase = randomBetween(0, Math.PI * 2);
      var firstWaveFrequency = randomBetween(1.2, 2.2);
      var secondWaveFrequency = randomBetween(3.0, 4.5);

      var points = [];
      for (var segmentIndex = 0; segmentIndex <= segmentCount; segmentIndex++) {
        var progress = segmentIndex / segmentCount;
        var endFade = Math.sin(Math.PI * progress);
        var wobble = amplitude * endFade * (
          0.65 * Math.sin(progress * Math.PI * firstWaveFrequency + firstWavePhase) +
          0.35 * Math.sin(progress * Math.PI * secondWaveFrequency + secondWavePhase)
        );
        var sideways = bow * endFade + wobble;
        points.push(roundedPoint(
          startX + deltaX * progress + perpendicularX * sideways,
          startY + deltaY * progress + perpendicularY * sideways
        ));
      }
      return points;
    }

    // A loose loop: slightly elliptical, tilted, starting at a random angle
    // and running a little past a full turn like a quick pen circle.
    function looseCircle(centerX, centerY, radius) {
      var startAngle = randomBetween(0, Math.PI * 2);
      var sweepAngle = Math.PI * 2 * randomBetween(1.05, 1.12);
      var horizontalStretch = randomBetween(0.96, 1.06);
      var verticalStretch = randomBetween(0.94, 1.04);
      var tiltAngle = randomBetween(-0.2, 0.2);
      var wobblePhase = randomBetween(0, Math.PI * 2);
      var wobbleAmount = radius * 0.025;
      var stepCount = clampNumber(Math.ceil((radius * sweepAngle) / 9), 28, 110);

      var points = [];
      for (var stepIndex = 0; stepIndex <= stepCount; stepIndex++) {
        var progress = stepIndex / stepCount;
        var angle = startAngle + sweepAngle * progress;
        // Spiral outward a touch so the end overlaps the start instead of closing perfectly.
        var spiralRadius = radius * (0.97 + 0.07 * progress) + wobbleAmount * Math.sin(angle * 3 + wobblePhase);
        var localX = Math.cos(angle) * spiralRadius * horizontalStretch;
        var localY = Math.sin(angle) * spiralRadius * verticalStretch;
        points.push(roundedPoint(
          centerX + localX * Math.cos(tiltAngle) - localY * Math.sin(tiltAngle),
          centerY + localX * Math.sin(tiltAngle) + localY * Math.cos(tiltAngle)
        ));
      }
      return points;
    }

    // A rectangle drawn in one go: each corner nudged a little and the last
    // side overshooting past the starting corner.
    function looseRectangle(rectangleX, rectangleY, rectangleWidth, rectangleHeight) {
      var cornerJitter = clampNumber(Math.min(rectangleWidth, rectangleHeight) * 0.03, 0.6, 3);
      function jitteredCorner(cornerX, cornerY) {
        return [cornerX + randomBetween(-cornerJitter, cornerJitter), cornerY + randomBetween(-cornerJitter, cornerJitter)];
      }
      var topLeft = jitteredCorner(rectangleX, rectangleY);
      var topRight = jitteredCorner(rectangleX + rectangleWidth, rectangleY);
      var bottomRight = jitteredCorner(rectangleX + rectangleWidth, rectangleY + rectangleHeight);
      var bottomLeft = jitteredCorner(rectangleX, rectangleY + rectangleHeight);
      var overshootLength = Math.min(rectangleWidth * 0.12, 14);
      var overshootEnd = [topLeft[0] + overshootLength, topLeft[1] + randomBetween(-cornerJitter, cornerJitter)];

      var corners = [topLeft, topRight, bottomRight, bottomLeft, topLeft, overshootEnd];
      var points = [];
      for (var cornerIndex = 0; cornerIndex < corners.length - 1; cornerIndex++) {
        var side = wobblyLine(corners[cornerIndex][0], corners[cornerIndex][1], corners[cornerIndex + 1][0], corners[cornerIndex + 1][1]);
        if (cornerIndex > 0) side.shift(); // avoid duplicating the shared corner
        points = points.concat(side);
      }
      return points;
    }

    function arrowStrokes(fromX, fromY, toX, toY) {
      var deltaX = toX - fromX;
      var deltaY = toY - fromY;
      var arrowLength = Math.sqrt(deltaX * deltaX + deltaY * deltaY);
      var bowSign = nextRandom() < 0.5 ? -1 : 1;
      var shaft = wobblyLine(fromX, fromY, toX, toY, undefined, bowSign * randomBetween(0.02, 0.05));
      if (arrowLength < 1) return [shaft];

      // Arrowhead direction follows the last bit of the (bowed) shaft.
      var tip = shaft[shaft.length - 1];
      var beforeTip = shaft[Math.max(0, shaft.length - 3)];
      var headDirection = Math.atan2(tip[1] - beforeTip[1], tip[0] - beforeTip[0]);
      var headLength = clampNumber(arrowLength * 0.2, 9, 20);
      var headSpread = randomBetween(0.42, 0.52);

      function headStroke(side) {
        var headAngle = headDirection + Math.PI + side * headSpread;
        var wingEndX = tip[0] + Math.cos(headAngle) * headLength * randomBetween(0.9, 1.08);
        var wingEndY = tip[1] + Math.sin(headAngle) * headLength * randomBetween(0.9, 1.08);
        return wobblyLine(wingEndX, wingEndY, tip[0], tip[1], 0.4, 0);
      }
      return [shaft, headStroke(-1), headStroke(1)];
    }

    function checkStrokes(centerX, centerY) {
      var size = 15;
      var shortLeg = wobblyLine(centerX - size * 0.55, centerY - size * 0.05, centerX - size * 0.12, centerY + size * 0.45, 0.4, 0.02);
      var longLeg = wobblyLine(centerX - size * 0.12, centerY + size * 0.45, centerX + size * 0.7, centerY - size * 0.7, 0.6, -0.03);
      longLeg.shift();
      return [shortLeg.concat(longLeg)];
    }

    function crossStrokes(centerX, centerY) {
      var halfSize = 10;
      return [
        wobblyLine(centerX - halfSize, centerY - halfSize, centerX + halfSize, centerY + halfSize, 0.5),
        wobblyLine(centerX + halfSize, centerY - halfSize, centerX - halfSize, centerY + halfSize, 0.5)
      ];
    }

    return {
      randomBetween: randomBetween,
      wobblyLine: wobblyLine,
      looseCircle: looseCircle,
      looseRectangle: looseRectangle,
      arrowStrokes: arrowStrokes,
      checkStrokes: checkStrokes,
      crossStrokes: crossStrokes
    };
  }

  // ---------------------------------------------------------------------------
  // A drawing session: the DSL functions plus the beats they build

  function createDrawingSession(seed) {
    var nextRandom = makeSeededRandom(seed);
    var strokes = createStrokeGenerator(nextRandom);
    var beats = [];
    var marksBeforeFirstSay = [];
    var currentScreenIndex = null;
    var totalMarkCount = 0;

    function appendMark(mark) {
      totalMarkCount += 1;
      if (totalMarkCount > MAXIMUM_MARK_COUNT) {
        throw new RangeError("too many marks (the limit is " + MAXIMUM_MARK_COUNT + ")");
      }
      mark.screenIndex = currentScreenIndex;
      if (beats.length === 0) {
        marksBeforeFirstSay.push(mark);
      } else {
        beats[beats.length - 1].marks.push(mark);
      }
    }

    function makeMark(kind, fields) {
      return {
        kind: kind,
        strokes: fields.strokes || [],
        anchor: fields.anchor || null,
        frame: fields.frame || null,
        label: fields.label === undefined ? null : fields.label,
        query: fields.query === undefined ? null : fields.query,
        labelPosition: fields.labelPosition || null,
        labelAlignment: fields.labelAlignment || null,
        style: {
          tone: fields.tone || "ink",
          opacity: fields.opacity === undefined ? 1 : fields.opacity,
          lineWidth: fields.lineWidth === undefined ? INK_LINE_WIDTH_POINTS : fields.lineWidth,
          bandHeight: fields.bandHeight === undefined ? null : fields.bandHeight,
          tiltDegrees: fields.tiltDegrees === undefined ? null : fields.tiltDegrees
        },
        screenIndex: null
      };
    }

    // Labels for framed marks sit above the frame, or below it when the
    // frame touches the top of the screenshot.
    function labelPlacementForFrame(frameX, frameY, frameWidth, frameHeight) {
      if (frameY < 40) {
        return { position: roundedPoint(frameX + frameWidth / 2, frameY + frameHeight + 8), alignment: "below" };
      }
      return { position: roundedPoint(frameX + frameWidth / 2, frameY - 8), alignment: "above" };
    }

    var api = {
      say: function say(text) {
        if (beats.length >= MAXIMUM_BEAT_COUNT) {
          throw new RangeError("too many say() lines (the limit is " + MAXIMUM_BEAT_COUNT + ")");
        }
        var beatText = cleanText(text) || "";
        var marksForThisBeat = beats.length === 0 ? marksBeforeFirstSay.splice(0) : [];
        beats.push({ text: beatText, marks: marksForThisBeat });
      },

      arrow: function arrow(fromX, fromY, toX, toY, options) {
        var signature = "arrow(fromX, fromY, toX, toY, {label})";
        requireNumber(signature, "fromX", fromX);
        requireNumber(signature, "fromY", fromY);
        requireNumber(signature, "toX", toX);
        requireNumber(signature, "toY", toY);
        var markOptions = readMarkOptions(signature, options);
        var deltaX = toX - fromX;
        var deltaY = toY - fromY;
        // The label sits at the tail, on the side away from the arrow's direction.
        var labelAlignment;
        if (Math.abs(deltaX) >= Math.abs(deltaY)) {
          labelAlignment = deltaX >= 0 ? "right" : "left";
        } else {
          labelAlignment = deltaY >= 0 ? "above" : "below";
        }
        appendMark(makeMark("arrow", {
          strokes: strokes.arrowStrokes(fromX, fromY, toX, toY),
          anchor: roundedPoint(toX, toY),
          label: markOptions.label,
          labelPosition: markOptions.label ? roundedPoint(fromX, fromY) : null,
          labelAlignment: markOptions.label ? labelAlignment : null,
          tone: markOptions.tone
        }));
      },

      circle: function circle(centerX, centerY, radius, options) {
        var signature = "circle(x, y, radius, {label})";
        requireNumber(signature, "x", centerX);
        requireNumber(signature, "y", centerY);
        requirePositiveNumber(signature, "radius", radius);
        var markOptions = readMarkOptions(signature, options);
        appendMark(makeMark("circle", {
          strokes: [strokes.looseCircle(centerX, centerY, radius)],
          anchor: roundedPoint(centerX, centerY),
          frame: [roundToTenth(centerX - radius), roundToTenth(centerY - radius), roundToTenth(radius * 2), roundToTenth(radius * 2)],
          label: markOptions.label,
          labelPosition: markOptions.label ? roundedPoint(centerX + radius * 0.75 + 8, centerY - radius * 0.75 - 6) : null,
          labelAlignment: markOptions.label ? "left" : null,
          tone: markOptions.tone
        }));
      },

      box: function box(boxX, boxY, boxWidth, boxHeight, options) {
        var signature = "box(x, y, width, height, {label})";
        requireNumber(signature, "x", boxX);
        requireNumber(signature, "y", boxY);
        requirePositiveNumber(signature, "width", boxWidth);
        requirePositiveNumber(signature, "height", boxHeight);
        var markOptions = readMarkOptions(signature, options);
        var placement = labelPlacementForFrame(boxX, boxY, boxWidth, boxHeight);
        appendMark(makeMark("box", {
          strokes: [strokes.looseRectangle(boxX, boxY, boxWidth, boxHeight)],
          anchor: roundedPoint(boxX + boxWidth / 2, boxY + boxHeight / 2),
          frame: [roundToTenth(boxX), roundToTenth(boxY), roundToTenth(boxWidth), roundToTenth(boxHeight)],
          label: markOptions.label,
          labelPosition: markOptions.label ? placement.position : null,
          labelAlignment: markOptions.label ? placement.alignment : null,
          tone: markOptions.tone
        }));
      },

      underline: function underline(startX, endX, lineY, options) {
        var signature = "underline(x1, x2, y)";
        requireNumber(signature, "x1", startX);
        requireNumber(signature, "x2", endX);
        requireNumber(signature, "y", lineY);
        var markOptions = readMarkOptions(signature, options);
        appendMark(makeMark("underline", {
          strokes: [strokes.wobblyLine(startX, lineY, endX, lineY + strokes.randomBetween(-1.5, 1.5), 1.2, strokes.randomBetween(-0.015, 0.015))],
          anchor: roundedPoint((startX + endX) / 2, lineY),
          tone: markOptions.tone
        }));
      },

      highlight: function highlight(highlightX, highlightY, highlightWidth, highlightHeight, options) {
        var signature = "highlight(x, y, width, height)";
        requireNumber(signature, "x", highlightX);
        requireNumber(signature, "y", highlightY);
        requirePositiveNumber(signature, "width", highlightWidth);
        requirePositiveNumber(signature, "height", highlightHeight);
        var markOptions = readMarkOptions(signature, options);
        var placement = labelPlacementForFrame(highlightX, highlightY, highlightWidth, highlightHeight);
        var middleY = highlightY + highlightHeight / 2;
        // One fat translucent marker swipe along the middle of the area.
        appendMark(makeMark("highlight", {
          strokes: [strokes.wobblyLine(highlightX, middleY, highlightX + highlightWidth, middleY, clampNumber(highlightHeight * 0.03, 0.2, 1.2), 0)],
          anchor: roundedPoint(highlightX + highlightWidth / 2, middleY),
          frame: [roundToTenth(highlightX), roundToTenth(highlightY), roundToTenth(highlightWidth), roundToTenth(highlightHeight)],
          label: markOptions.label,
          labelPosition: markOptions.label ? placement.position : null,
          labelAlignment: markOptions.label ? placement.alignment : null,
          tone: markOptions.tone || "marker",
          opacity: 0.38,
          bandHeight: roundToTenth(highlightHeight)
        }));
      },

      label: function label(labelX, labelY, text) {
        var signature = "label(x, y, text)";
        requireNumber(signature, "x", labelX);
        requireNumber(signature, "y", labelY);
        var labelText = cleanText(text);
        if (!labelText) throw new TypeError(signature + ": text must not be empty");
        appendMark(makeMark("label", {
          anchor: roundedPoint(labelX, labelY),
          label: labelText,
          labelPosition: roundedPoint(labelX, labelY),
          labelAlignment: "center"
        }));
      },

      point: function point(pointX, pointY, labelText) {
        var signature = "point(x, y, label)";
        requireNumber(signature, "x", pointX);
        requireNumber(signature, "y", pointY);
        appendMark(makeMark("point", {
          anchor: roundedPoint(pointX, pointY),
          label: cleanText(labelText)
        }));
      },

      check: function check(centerX, centerY) {
        var signature = "check(x, y)";
        requireNumber(signature, "x", centerX);
        requireNumber(signature, "y", centerY);
        appendMark(makeMark("check", {
          strokes: strokes.checkStrokes(centerX, centerY),
          anchor: roundedPoint(centerX, centerY),
          tone: "leaf"
        }));
      },

      cross: function cross(centerX, centerY) {
        var signature = "cross(x, y)";
        requireNumber(signature, "x", centerX);
        requireNumber(signature, "y", centerY);
        appendMark(makeMark("cross", {
          strokes: strokes.crossStrokes(centerX, centerY),
          anchor: roundedPoint(centerX, centerY),
          tone: "red"
        }));
      },

      number: function number(centerX, centerY, stepNumber) {
        var signature = "number(x, y, n)";
        requireNumber(signature, "x", centerX);
        requireNumber(signature, "y", centerY);
        var badgeText = cleanText(stepNumber);
        if (!badgeText) throw new TypeError(signature + ": n must not be empty");
        appendMark(makeMark("number", {
          anchor: roundedPoint(centerX, centerY),
          label: badgeText.slice(0, 3)
        }));
      },

      note: function note(noteX, noteY, text) {
        var signature = "note(x, y, text)";
        requireNumber(signature, "x", noteX);
        requireNumber(signature, "y", noteY);
        var noteText = cleanText(text);
        if (!noteText) throw new TypeError(signature + ": text must not be empty");
        appendMark(makeMark("note", {
          anchor: roundedPoint(noteX, noteY),
          label: noteText,
          tone: "sticky",
          tiltDegrees: roundToTenth(strokes.randomBetween(-3, 3))
        }));
      },

      // A polaroid-style picture: the app looks up `query` and draws the first
      // result inside the frame, with `caption` (optional) written below it.
      photo: function photo(photoX, photoY, photoWidth, photoHeight, query, caption) {
        var signature = "photo(x, y, width, height, query, caption)";
        requireNumber(signature, "x", photoX);
        requireNumber(signature, "y", photoY);
        requirePositiveNumber(signature, "width", photoWidth);
        requirePositiveNumber(signature, "height", photoHeight);
        var searchQuery = cleanText(query);
        if (!searchQuery) throw new TypeError(signature + ": query must not be empty");
        appendMark(makeMark("photo", {
          anchor: roundedPoint(photoX + photoWidth / 2, photoY + photoHeight / 2),
          frame: [roundToTenth(photoX), roundToTenth(photoY), roundToTenth(photoWidth), roundToTenth(photoHeight)],
          label: cleanText(caption),
          query: searchQuery,
          tone: "photo",
          tiltDegrees: roundToTenth(strokes.randomBetween(-3, 3))
        }));
      },

      screen: function screen(screenNumber) {
        if (typeof screenNumber !== "number" || !isFinite(screenNumber) || screenNumber < 1 || Math.floor(screenNumber) !== screenNumber || screenNumber > 16) {
          throw new RangeError("screen(n): n must be a whole screen number starting at 1, got " + describeValue(screenNumber));
        }
        currentScreenIndex = screenNumber - 1;
      },

      clear: function clear() {
        appendMark(makeMark("clear", {}));
      }
    };

    function finishedBeats() {
      if (marksBeforeFirstSay.length > 0) {
        // A program that never called say() still draws: one silent beat.
        beats.push({ text: "", marks: marksBeforeFirstSay.splice(0) });
      }
      return beats;
    }

    return { api: api, finishedBeats: finishedBeats };
  }

  // ---------------------------------------------------------------------------
  // Running model code

  function collectFunctionPrototypes() {
    var prototypes = [Function.prototype];
    var syntaxProbes = [
      "return Object.getPrototypeOf(function* () {});",
      "return Object.getPrototypeOf(async function () {});",
      "return Object.getPrototypeOf(async function* () {});"
    ];
    for (var probeIndex = 0; probeIndex < syntaxProbes.length; probeIndex++) {
      try {
        prototypes.push(new Function(syntaxProbes[probeIndex])());
      } catch (unsupportedSyntaxError) {
        // Older engines: nothing to neutralise for this function flavour.
      }
    }
    return prototypes;
  }

  // Program lines are read from the stack: bun prints "(deskbuddy-program.js:3:4)",
  // JavaScriptCore prints "@deskbuddy-program.js:3:4". The wrapper puts the
  // program's first line on line 1, so no offset is needed.
  function lineFromProgramStack(error) {
    if (!error || typeof error !== "object") return null;
    var stackText = typeof error.stack === "string" ? error.stack : "";
    var stackMatch = /deskbuddy-program\.js:(\d+)/.exec(stackText);
    if (stackMatch) return Math.max(1, parseInt(stackMatch[1], 10));
    if (error.sourceURL === PROGRAM_SOURCE_URL && typeof error.line === "number") {
      return Math.max(1, error.line);
    }
    return null;
  }

  // "use strict" sits on the program's first line so line numbers do not
  // shift; strict mode also keeps `this` undefined inside plain functions.
  function strictProgramBody(programBody) {
    return "\"use strict\"; " + programBody + "\n";
  }

  // Compiles only (never runs). The Function constructor parses the body on
  // its own, so a body that compiles here cannot close the wrapper early.
  function compileProgram(programBody) {
    var parameterNames = DSL_FUNCTION_NAMES.concat(SHADOWED_GLOBAL_NAMES);
    return OriginalFunctionConstructor.apply(null, parameterNames.concat([strictProgramBody(programBody)]));
  }

  // The source of a function expression wrapping the program. Hosts evaluate
  // it with the source URL "deskbuddy-program.js" so runtime errors carry
  // program line numbers (JavaScriptCore reports no positions for code made
  // by eval or the Function constructor).
  function programWrapperSource(programBody) {
    var parameterNames = DSL_FUNCTION_NAMES.concat(SHADOWED_GLOBAL_NAMES);
    return "(function (" + parameterNames.join(", ") + ") { " + strictProgramBody(programBody) + "})";
  }

  // JavaScriptCore does not report a usable line for syntax errors in
  // Function bodies, so find it ourselves: the error sits right after the
  // longest run of whole lines that still compiles.
  function locateSyntaxErrorLine(programSource) {
    var lines = programSource.split("\n");
    var lastCompilingLineCount = 0;
    for (var lineCount = 1; lineCount <= lines.length; lineCount++) {
      try {
        compileProgram(lines.slice(0, lineCount).join("\n"));
        lastCompilingLineCount = lineCount;
      } catch (prefixError) {
        // Incomplete or broken so far; keep extending.
      }
    }
    var errorLineIndex = Math.min(lastCompilingLineCount, lines.length - 1);
    while (errorLineIndex < lines.length - 1 && /^\s*(\/\/.*)?$/.test(lines[errorLineIndex])) {
      errorLineIndex += 1;
    }
    return errorLineIndex + 1;
  }

  // While model code runs, `x.constructor` on any function and the global
  // eval are made unreachable, so a program cannot rebuild a way to the real
  // global object. Restored right after.
  function withEscapeHatchesClosed(work) {
    var savedConstructorDescriptors = [];
    for (var prototypeIndex = 0; prototypeIndex < FUNCTION_PROTOTYPES_WITH_CONSTRUCTORS.length; prototypeIndex++) {
      var functionPrototype = FUNCTION_PROTOTYPES_WITH_CONSTRUCTORS[prototypeIndex];
      savedConstructorDescriptors.push(Object.getOwnPropertyDescriptor(functionPrototype, "constructor"));
      Object.defineProperty(functionPrototype, "constructor", { value: undefined, writable: false, configurable: true });
    }
    var globalObject = (0, eval)("this");
    var savedEvalDescriptor = Object.getOwnPropertyDescriptor(globalObject, "eval");
    Object.defineProperty(globalObject, "eval", { value: undefined, writable: false, configurable: true });
    try {
      return work();
    } finally {
      Object.defineProperty(globalObject, "eval", savedEvalDescriptor);
      for (var restoreIndex = 0; restoreIndex < FUNCTION_PROTOTYPES_WITH_CONSTRUCTORS.length; restoreIndex++) {
        if (savedConstructorDescriptors[restoreIndex]) {
          Object.defineProperty(FUNCTION_PROTOTYPES_WITH_CONSTRUCTORS[restoreIndex], "constructor", savedConstructorDescriptors[restoreIndex]);
        }
      }
    }
  }

  function errorResult(message, line) {
    return JSON.stringify({ error: String(message), line: line === undefined ? null : line });
  }

  function describeError(error) {
    if (error && typeof error === "object" && typeof error.message === "string") {
      return (error.name ? error.name + ": " : "") + error.message;
    }
    return "Error: " + describeValue(error);
  }

  // Step 1 of 2. Checks the program and returns JSON:
  //   {"wrapperSource": "(function (say, ...) { ... })"} or {"error", "line"}.
  function prepare(programSource) {
    if (typeof programSource !== "string") return errorResult("program must be a string", null);
    if (programSource.length > MAXIMUM_PROGRAM_CHARACTERS) {
      return errorResult("program is too long (the limit is " + MAXIMUM_PROGRAM_CHARACTERS + " characters)", null);
    }
    var dynamicImportMatch = /\bimport\s*\(/.exec(programSource);
    if (dynamicImportMatch) {
      return errorResult("SyntaxError: import() is not available in drawing programs", programSource.slice(0, dynamicImportMatch.index).split("\n").length);
    }
    try {
      compileProgram(programSource);
    } catch (syntaxError) {
      return errorResult(describeError(syntaxError), locateSyntaxErrorLine(programSource));
    }
    return JSON.stringify({ wrapperSource: programWrapperSource(programSource) });
  }

  // Step 2 of 2. Runs the function the host built from wrapperSource and
  // returns {"beats": [...]} or {"error", "line"} as JSON. options.seed
  // (number) fixes the wobble; by default it derives from the program text so
  // the same program always draws the same picture.
  function runPrepared(programFunction, programSource, options) {
    if (typeof programFunction !== "function") return errorResult("program did not compile", null);
    var seed = options && typeof options.seed === "number" ? options.seed >>> 0 : hashStringToSeed(String(programSource));
    var session = createDrawingSession(seed);
    var argumentsForProgram = DSL_FUNCTION_NAMES.map(function (functionName) { return session.api[functionName]; });
    for (var shadowIndex = 0; shadowIndex < SHADOWED_GLOBAL_NAMES.length; shadowIndex++) {
      argumentsForProgram.push(undefined);
    }

    try {
      withEscapeHatchesClosed(function () {
        programFunction.apply(undefined, argumentsForProgram);
      });
    } catch (runtimeError) {
      return errorResult(describeError(runtimeError), lineFromProgramStack(runtimeError));
    }

    return JSON.stringify({ beats: session.finishedBeats() });
  }

  // Both steps in one call, building the function with an indirect eval
  // tagged with the program's source URL. Used where the host cannot
  // evaluate scripts with a URL itself (bun tests).
  function run(programSource, options) {
    var preparedJSON = prepare(programSource);
    var prepared = JSON.parse(preparedJSON);
    if (prepared.error !== undefined) return preparedJSON;
    var programFunction = globalIndirectEval(prepared.wrapperSource + "\n//# sourceURL=" + PROGRAM_SOURCE_URL);
    return runPrepared(programFunction, programSource, options);
  }

  return {
    run: run,
    prepare: prepare,
    runPrepared: runPrepared,
    functionNames: DSL_FUNCTION_NAMES.slice(),
    // Exposed for tests only.
    _strokeLength: polylineLength
  };
})();

if (typeof module !== "undefined" && module && module.exports) {
  module.exports = deskbuddyDraw;
}
