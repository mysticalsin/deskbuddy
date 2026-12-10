// Draws the toolbar and store icons: a blue dot with a soft ring (on) and a
// grey dot (off). Dev-only; the extension loads the PNGs it writes.
// Run: cd extension && ~/.bun/bin/bun tools/make-icons.js

import { deflateSync } from 'node:zlib';
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const iconsFolder = join(dirname(fileURLToPath(import.meta.url)), '..', 'icons');

const CRC_TABLE = Array.from({ length: 256 }, (unused, tableIndex) => {
  let crc = tableIndex;
  for (let bit = 0; bit < 8; bit += 1) crc = crc & 1 ? 0xedb88320 ^ (crc >>> 1) : crc >>> 1;
  return crc >>> 0;
});

function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const typeAndData = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32BE(crc32(typeAndData));
  return Buffer.concat([length, typeAndData, checksum]);
}

function encodePng(size, rgbaPixels) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(size, 0);
  header.writeUInt32BE(size, 4);
  header[8] = 8; // bit depth
  header[9] = 6; // RGBA
  const rows = [];
  for (let row = 0; row < size; row += 1) {
    rows.push(Buffer.from([0]));
    rows.push(rgbaPixels.subarray(row * size * 4, (row + 1) * size * 4));
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    pngChunk('IHDR', header),
    pngChunk('IDAT', deflateSync(Buffer.concat(rows))),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

// Coverage of a pixel by a disc, 4×4 supersampled for smooth edges.
function discCoverage(pixelX, pixelY, centre, radius) {
  let covered = 0;
  for (let sampleY = 0; sampleY < 4; sampleY += 1) {
    for (let sampleX = 0; sampleX < 4; sampleX += 1) {
      const deltaX = pixelX + (sampleX + 0.5) / 4 - centre;
      const deltaY = pixelY + (sampleY + 0.5) / 4 - centre;
      if (deltaX * deltaX + deltaY * deltaY <= radius * radius) covered += 1;
    }
  }
  return covered / 16;
}

function drawDot(size, [red, green, blue], withRing) {
  const pixels = Buffer.alloc(size * size * 4);
  const centre = size / 2;
  const dotRadius = size * 0.3;
  const ringOuter = size * 0.47;
  const ringInner = size * 0.39;
  for (let pixelY = 0; pixelY < size; pixelY += 1) {
    for (let pixelX = 0; pixelX < size; pixelX += 1) {
      const dotAlpha = discCoverage(pixelX, pixelY, centre, dotRadius);
      const ringAlpha = withRing ? Math.max(0, discCoverage(pixelX, pixelY, centre, ringOuter) - discCoverage(pixelX, pixelY, centre, ringInner)) * 0.35 : 0;
      const alpha = Math.min(1, dotAlpha + ringAlpha * (1 - dotAlpha));
      const offset = (pixelY * size + pixelX) * 4;
      pixels[offset] = red;
      pixels[offset + 1] = green;
      pixels[offset + 2] = blue;
      pixels[offset + 3] = Math.round(alpha * 255);
    }
  }
  return encodePng(size, pixels);
}

const DESKBUDDY_BLUE = [0x33, 0x80, 0xff];
const OFF_GREY = [0x9a, 0xa1, 0xad];

for (const size of [16, 32, 48, 128]) {
  writeFileSync(join(iconsFolder, `icon-${size}.png`), drawDot(size, DESKBUDDY_BLUE, true));
}
for (const size of [16, 32]) {
  writeFileSync(join(iconsFolder, `icon-off-${size}.png`), drawDot(size, OFF_GREY, false));
}
console.log(`Icons written to ${iconsFolder}`);
