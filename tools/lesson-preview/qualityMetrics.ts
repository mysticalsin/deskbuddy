// Image-quality metrics for the R8 quality bar (docs/live-lessons QUALITY-PLAN-R8.md section 4), computed on harness
// captures (tools/lesson-preview/run.sh --poses writes <slug>-pose1..3.png at 2x with a transparent background).
// Pure functions over RGBA pixels: no browser, no GPU. The PNG reader handles the 8-bit RGB/RGBA files the harness writes.

import { inflateSync } from "node:zlib";

export interface Picture { width: number; height: number; data: Uint8Array } // RGBA, row-major, straight alpha

export function decodePng(file: Uint8Array): Picture {
  const view = new DataView(file.buffer, file.byteOffset, file.byteLength);
  let offset = 8, width = 0, height = 0, colourType = 0, bitDepth = 0;
  const compressed: Uint8Array[] = [];
  while (offset < file.length) {
    const length = view.getUint32(offset);
    const kind = String.fromCharCode(...file.subarray(offset + 4, offset + 8));
    const body = file.subarray(offset + 8, offset + 8 + length);
    if (kind === "IHDR") {
      width = view.getUint32(offset + 8); height = view.getUint32(offset + 12);
      bitDepth = body[8]; colourType = body[9];
      if (body[12] !== 0) throw new Error("interlaced PNG not supported");
    } else if (kind === "IDAT") compressed.push(body);
    else if (kind === "IEND") break;
    offset += 12 + length;
  }
  if (bitDepth !== 8 || (colourType !== 6 && colourType !== 2)) throw new Error(`unsupported PNG (depth ${bitDepth}, type ${colourType})`);
  const channels = colourType === 6 ? 4 : 3, stride = width * channels;
  const raw = inflateSync(Buffer.concat(compressed));
  const pixels = new Uint8Array(width * height * 4);
  const previous = new Uint8Array(stride), current = new Uint8Array(stride);
  for (let row = 0; row < height; row += 1) {
    const filter = raw[row * (stride + 1)];
    const line = raw.subarray(row * (stride + 1) + 1, (row + 1) * (stride + 1));
    for (let index = 0; index < stride; index += 1) {
      const left = index >= channels ? current[index - channels] : 0, up = previous[index], upLeft = index >= channels ? previous[index - channels] : 0;
      let predictor = 0;
      if (filter === 1) predictor = left; else if (filter === 2) predictor = up; else if (filter === 3) predictor = (left + up) >> 1;
      else if (filter === 4) { const estimate = left + up - upLeft, dl = Math.abs(estimate - left), du = Math.abs(estimate - up), dul = Math.abs(estimate - upLeft); predictor = dl <= du && dl <= dul ? left : du <= dul ? up : upLeft; }
      current[index] = (line[index] + predictor) & 255;
    }
    for (let column = 0; column < width; column += 1) {
      const target = (row * width + column) * 4, source = column * channels;
      pixels[target] = current[source]; pixels[target + 1] = current[source + 1]; pixels[target + 2] = current[source + 2];
      pixels[target + 3] = channels === 4 ? current[source + 3] : 255;
    }
    previous.set(current);
  }
  return { width, height, data: pixels };
}

const OBJECT_ALPHA = 128;
function lumaAt(picture: Picture, pixelIndex: number): number {
  const base = pixelIndex * 4;
  return (0.2126 * picture.data[base] + 0.7152 * picture.data[base + 1] + 0.0722 * picture.data[base + 2]) / 255;
}
function isObject(picture: Picture, pixelIndex: number): boolean { return picture.data[pixelIndex * 4 + 3] >= OBJECT_ALPHA; }

// Largest 8-connected component of the object mask (the organ itself, not a floating inset or a label chip).
export function largestObjectComponent(picture: Picture): Uint8Array {
  const { width, height } = picture, total = width * height;
  const label = new Int32Array(total);
  let best = 0, bestSize = 0, next = 0;
  const stack: number[] = [];
  for (let start = 0; start < total; start += 1) {
    if (label[start] || !isObject(picture, start)) continue;
    next += 1; label[start] = next; stack.length = 0; stack.push(start);
    let size = 0;
    while (stack.length) {
      const here = stack.pop()!; size += 1;
      const x = here % width, y = (here - x) / width;
      for (let dy = -1; dy <= 1; dy += 1) for (let dx = -1; dx <= 1; dx += 1) {
        const nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= width || ny >= height) continue;
        const neighbour = ny * width + nx;
        if (!label[neighbour] && isObject(picture, neighbour)) { label[neighbour] = next; stack.push(neighbour); }
      }
    }
    if (size > bestSize) { bestSize = size; best = next; }
  }
  const mask = new Uint8Array(total);
  for (let index = 0; index < total; index += 1) if (label[index] === best) mask[index] = 1;
  return mask;
}

// Moore-neighbour trace of the outer boundary of a mask, as an ordered list of pixel coordinates.
export function traceContour(mask: Uint8Array, width: number, height: number): [number, number][] {
  const at = (x: number, y: number) => (x >= 0 && y >= 0 && x < width && y < height && mask[y * width + x] === 1);
  let startX = -1, startY = -1;
  search: for (let y = 0; y < height; y += 1) for (let x = 0; x < width; x += 1) if (at(x, y)) { startX = x; startY = y; break search; }
  if (startX < 0) return [];
  const ring: [number, number][] = [[-1, 0], [-1, -1], [0, -1], [1, -1], [1, 0], [1, 1], [0, 1], [-1, 1]]; // clockwise from west
  const contour: [number, number][] = [[startX, startY]];
  let x = startX, y = startY, backtrack = 0; // we arrived from the west (background)
  for (let guard = 0; guard < width * height * 2; guard += 1) {
    let found = false;
    for (let step = 1; step <= 8; step += 1) {
      const direction = (backtrack + step) % 8, nx = x + ring[direction][0], ny = y + ring[direction][1];
      if (at(nx, ny)) {
        const previousDirection = (backtrack + step - 1 + 8) % 8;
        x = nx; y = ny; found = true;
        // The new backtrack points from the new pixel at the last background pixel examined.
        const lastBackground: [number, number] = [x - ring[direction][0] + ring[previousDirection][0], y - ring[direction][1] + ring[previousDirection][1]];
        const dxb = lastBackground[0] - x, dyb = lastBackground[1] - y;
        backtrack = ring.findIndex((pair) => pair[0] === dxb && pair[1] === dyb);
        if (backtrack < 0) backtrack = 0;
        break;
      }
    }
    if (!found) break;
    if (x === startX && y === startY) break;
    contour.push([x, y]);
  }
  return contour;
}

export interface SilhouetteReport { turnsOver12Degrees: number; staircaseRuns: number; contourLength: number }

// Sample the smoothed contour every 8 px and count turns over 12 degrees; count axis-aligned runs of 6 px or more that
// are chained to a perpendicular step of 3 px or more (a stair, not the 1 px steps of a smooth raster edge).
export function silhouetteSmoothness(picture: Picture, options: { sampleEvery?: number; turnLimitDegrees?: number } = {}): SilhouetteReport {
  const sampleEvery = options.sampleEvery ?? 8, turnLimit = options.turnLimitDegrees ?? 12;
  const mask = largestObjectComponent(picture);
  const contour = traceContour(mask, picture.width, picture.height);
  if (contour.length < 40) return { turnsOver12Degrees: 0, staircaseRuns: 0, contourLength: contour.length };
  // Smooth with a box filter so one-pixel raster noise does not read as a turn.
  const window = 5, smoothed: [number, number][] = contour.map((_, index) => {
    let sumX = 0, sumY = 0;
    for (let offset = -window; offset <= window; offset += 1) { const point = contour[(index + offset + contour.length) % contour.length]; sumX += point[0]; sumY += point[1]; }
    return [sumX / (2 * window + 1), sumY / (2 * window + 1)];
  });
  const samples: [number, number][] = [];
  for (let index = 0; index < smoothed.length; index += sampleEvery) samples.push(smoothed[index]);
  let turns = 0;
  for (let index = 0; index < samples.length; index += 1) {
    const before = samples[(index - 1 + samples.length) % samples.length], here = samples[index], after = samples[(index + 1) % samples.length];
    const headingIn = Math.atan2(here[1] - before[1], here[0] - before[0]), headingOut = Math.atan2(after[1] - here[1], after[0] - here[0]);
    let difference = Math.abs(headingOut - headingIn);
    if (difference > Math.PI) difference = 2 * Math.PI - difference;
    if (difference * 180 / Math.PI > turnLimit) turns += 1;
  }
  // Runs of identical axis-aligned moves along the raw contour.
  const runs: { axis: "h" | "v" | "d"; length: number }[] = [];
  for (let index = 1; index < contour.length; index += 1) {
    const dx = contour[index][0] - contour[index - 1][0], dy = contour[index][1] - contour[index - 1][1];
    const axis = dy === 0 ? "h" : dx === 0 ? "v" : "d";
    const last = runs[runs.length - 1];
    if (last && last.axis === axis && axis !== "d") last.length += 1; else runs.push({ axis, length: 1 });
  }
  let stairs = 0;
  for (let index = 0; index + 1 < runs.length; index += 1) {
    const a = runs[index], b = runs[index + 1];
    if (a.axis !== "d" && b.axis !== "d" && a.axis !== b.axis && Math.max(a.length, b.length) >= 6 && Math.min(a.length, b.length) >= 3) stairs += 1;
  }
  return { turnsOver12Degrees: turns, staircaseRuns: stairs, contourLength: contour.length };
}

export interface SpecularReport { share: number; blobs: number }

// Share of organ pixels brighter than 0.85 luma, and how many separate blobs they form (4-connected, 6 px or more).
export function specularBreakup(picture: Picture): SpecularReport {
  const mask = largestObjectComponent(picture), { width, height } = picture;
  let organPixels = 0, bright = 0;
  const hot = new Uint8Array(width * height);
  for (let index = 0; index < mask.length; index += 1) {
    if (!mask[index]) continue;
    organPixels += 1;
    if (lumaAt(picture, index) > 0.85) { hot[index] = 1; bright += 1; }
  }
  let blobs = 0;
  const stack: number[] = [];
  for (let start = 0; start < hot.length; start += 1) {
    if (hot[start] !== 1) continue;
    let size = 0; stack.length = 0; stack.push(start); hot[start] = 2;
    while (stack.length) {
      const here = stack.pop()!; size += 1;
      const x = here % width;
      for (const neighbour of [x > 0 ? here - 1 : -1, x < width - 1 ? here + 1 : -1, here - width, here + width]) {
        if (neighbour >= 0 && neighbour < hot.length && hot[neighbour] === 1) { hot[neighbour] = 2; stack.push(neighbour); }
      }
    }
    if (size >= 6) blobs += 1;
  }
  return { share: organPixels ? bright / organPixels : 0, blobs };
}

// Luma percentiles over the organ, and their ratio p95 / p5.
export function shadingRange(picture: Picture): { p5: number; p95: number; ratio: number } {
  const mask = largestObjectComponent(picture), lumas: number[] = [];
  for (let index = 0; index < mask.length; index += 1) if (mask[index]) lumas.push(lumaAt(picture, index));
  lumas.sort((a, b) => a - b);
  const p5 = lumas[Math.floor(lumas.length * 0.05)] ?? 0, p95 = lumas[Math.floor(lumas.length * 0.95)] ?? 0;
  return { p5, p95, ratio: p5 > 0 ? p95 / p5 : Infinity };
}

function srgbToLab(red: number, green: number, blue: number): [number, number, number] {
  const linear = (value: number) => { const v = value / 255; return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; };
  const r = linear(red), g = linear(green), b = linear(blue);
  const x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047, y = 0.2126 * r + 0.7152 * g + 0.0722 * b, z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883;
  const f = (t: number) => (t > 0.008856 ? Math.cbrt(t) : 7.787 * t + 16 / 116);
  return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))];
}

// Standard deviation (in Lab, dE units) over the lit half of the organ, highlights excluded.
export function colourVariation(picture: Picture): number {
  const mask = largestObjectComponent(picture), entries: { index: number; luma: number }[] = [];
  for (let index = 0; index < mask.length; index += 1) if (mask[index] && picture.data[index * 4 + 3] >= 250) entries.push({ index, luma: lumaAt(picture, index) });
  if (entries.length < 100) return 0;
  const sorted = entries.map((entry) => entry.luma).sort((a, b) => a - b), median = sorted[sorted.length >> 1];
  const lit = entries.filter((entry) => entry.luma >= median && entry.luma <= 0.9);
  if (lit.length < 50) return 0;
  const labs = lit.map((entry) => srgbToLab(picture.data[entry.index * 4], picture.data[entry.index * 4 + 1], picture.data[entry.index * 4 + 2]));
  const mean = [0, 1, 2].map((channel) => labs.reduce((sum, lab) => sum + lab[channel], 0) / labs.length);
  const variance = labs.reduce((sum, lab) => sum + (lab[0] - mean[0]) ** 2 + (lab[1] - mean[1]) ** 2 + (lab[2] - mean[2]) ** 2, 0) / labs.length;
  return Math.sqrt(variance);
}

// How much darker a 12 px band around the given contact points is than the lit mean of the object (0.2 = 20% darker).
export function contactDarkening(picture: Picture, contactPoints: [number, number][], bandPixels = 12): number {
  const { width, height } = picture, lumas: number[] = [];
  for (let index = 0; index < width * height; index += 1) if (isObject(picture, index)) lumas.push(lumaAt(picture, index));
  if (!lumas.length || !contactPoints.length) return 0;
  const sorted = lumas.slice().sort((a, b) => a - b), median = sorted[sorted.length >> 1];
  const lit = lumas.filter((value) => value >= median);
  const litMean = lit.reduce((sum, value) => sum + value, 0) / lit.length;
  let bandSum = 0, bandCount = 0;
  for (const [cx, cy] of contactPoints) {
    for (let y = Math.max(0, Math.floor(cy - bandPixels)); y <= Math.min(height - 1, Math.ceil(cy + bandPixels)); y += 1) {
      for (let x = Math.max(0, Math.floor(cx - bandPixels)); x <= Math.min(width - 1, Math.ceil(cx + bandPixels)); x += 1) {
        if ((x - cx) ** 2 + (y - cy) ** 2 > bandPixels ** 2) continue;
        const index = y * width + x;
        if (isObject(picture, index)) { bandSum += lumaAt(picture, index); bandCount += 1; }
      }
    }
  }
  if (!bandCount) return 0;
  return 1 - (bandSum / bandCount) / litMean;
}

export interface QualityReport { silhouette: SilhouetteReport; specular: SpecularReport; shading: { p5: number; p95: number; ratio: number }; colourSd: number }

export function measureCapture(picture: Picture): QualityReport {
  return { silhouette: silhouetteSmoothness(picture), specular: specularBreakup(picture), shading: shadingRange(picture), colourSd: colourVariation(picture) };
}

// The section 4 pass rules, as human-readable failures (empty list = pass).
export function qualityFailures(report: QualityReport): string[] {
  const failures: string[] = [];
  if (report.silhouette.turnsOver12Degrees > 0) failures.push(`silhouette: ${report.silhouette.turnsOver12Degrees} turns over 12 degrees`);
  if (report.silhouette.staircaseRuns > 0) failures.push(`silhouette: ${report.silhouette.staircaseRuns} stair runs of 6 px or more`);
  if (report.specular.share < 0.005 || report.specular.share > 0.06) failures.push(`specular: ${(report.specular.share * 100).toFixed(2)}% bright pixels, want 0.5 to 6%`);
  if (report.specular.blobs < 5) failures.push(`specular: ${report.specular.blobs} blobs, want 5 or more`);
  if (report.shading.ratio < 2.2) failures.push(`shading: p95/p5 luma ${report.shading.ratio.toFixed(2)}, want 2.2 or more`);
  if (report.colourSd < 4) failures.push(`colour: Lab SD ${report.colourSd.toFixed(2)} dE, want 4 or more`);
  return failures;
}
