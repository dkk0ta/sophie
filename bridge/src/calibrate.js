'use strict';
// Sophie (Qwen build) - automatic pixel-grid calibration. Original code.
//
// origin/cellPitch were hand-measured once, live,
// for this one machine's exact resolution/UI-scale (see config.js's revision note and
// BASE_STATUS.md) - the single biggest fragility left in the whole transport, since a different
// resolution or UI-scale setting needed the exact same manual, live re-measurement to work at
// all. This replaces that manual step: the addon draws 4 pure-BLUE corner markers
// (/sophie calibrate) - a color `ByteToColor` can never produce for real data (its blue
// channel is always 0, see PixelCodec.lua), so the bridge can find them completely unambiguously
// against a black background, with zero risk of confusing a marker with real message content.
// From the 4 markers' real screen positions, this computes the exact origin and cell pitch
// directly - no hand-measurement, no assumption about UI scale.

// A marker pixel's blue channel must clearly dominate over red/green, with tolerance for capture
// noise/anti-aliasing at a cell's edges - the same kind of tolerance already proven live in
// codec.js's own color-to-byte decoding (+/-5% noise).
const BLUE_THRESHOLD = {
  minBlue: 120,
  maxRedGreen: 90,
};

function isMarkerPixel(px) {
  return px.b >= BLUE_THRESHOLD.minBlue && px.r <= BLUE_THRESHOLD.maxRedGreen && px.g <= BLUE_THRESHOLD.maxRedGreen;
}

// Finds connected blobs of marker pixels in a flat, row-major pixel array (width x height) via a
// simple 4-connected flood fill. Returns an array of { x, y, pixelCount } centroids, in
// region-local (not absolute screen) coordinates.
function findMarkerBlobs(pixels, width, height) {
  const visited = new Uint8Array(width * height);
  const blobs = [];

  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const idx = y * width + x;
      if (visited[idx] || !isMarkerPixel(pixels[idx])) {
        continue;
      }
      const stack = [[x, y]];
      visited[idx] = 1;
      let sumX = 0;
      let sumY = 0;
      let count = 0;
      while (stack.length > 0) {
        const [cx, cy] = stack.pop();
        sumX += cx;
        sumY += cy;
        count += 1;
        const neighbors = [
          [cx + 1, cy],
          [cx - 1, cy],
          [cx, cy + 1],
          [cx, cy - 1],
        ];
        for (const [nx, ny] of neighbors) {
          if (nx < 0 || ny < 0 || nx >= width || ny >= height) {
            continue;
          }
          const nIdx = ny * width + nx;
          if (visited[nIdx] || !isMarkerPixel(pixels[nIdx])) {
            continue;
          }
          visited[nIdx] = 1;
          stack.push([nx, ny]);
        }
      }
      blobs.push({ x: sumX / count, y: sumY / count, pixelCount: count });
    }
  }
  return blobs;
}

// A real corner marker is a full cell, ~49 pixels (7x7) at this machine's measured cell pitch -
// but ordinary screen content near the scanned region can ALSO occasionally match the
// blue-marker color threshold, e.g. a rare-quality (blue-colored) item link's anti-aliased chat
// text in a busy dungeon chat frame, producing small spurious blobs (seen as low as 1-13 pixels)
// alongside the real markers and making an exact-count check fail outright. These noise blobs are
// reliably tiny compared to a real marker (1-13px noise vs 49px real markers) - filtering by a
// minimum size BEFORE the exact-count check discards them without weakening the real detection.
const MIN_SIGNIFICANT_BLOB_PIXELS = 20;

// Given exactly 4 SIGNIFICANT blob centroids (the grid's 4 corner markers, in any order, in
// region-local coordinates) and the grid size, identifies which is which (top-left/top-right/
// bottom-left/bottom-right) and computes the absolute screen origin + cell pitch. `regionX`/
// `regionY` is the captured region's own real-screen offset, added to produce absolute screen
// coordinates. Throws if, after discarding noise-sized blobs, anything other than exactly 4
// remain (ambiguous or failed capture) or the geometry looks degenerate (markers too close
// together to be the real pattern).
function computeCalibration(blobs, gridSize, regionX = 0, regionY = 0) {
  const significant = blobs.filter((b) => b.pixelCount >= MIN_SIGNIFICANT_BLOB_PIXELS);
  if (significant.length !== 4) {
    throw new Error(
      `expected exactly 4 calibration markers, found ${significant.length} after filtering noise (${blobs.length} total blobs before filtering)`
    );
  }

  const sorted = [...significant].sort((a, b) => (Math.abs(a.y - b.y) < 1e-9 ? a.x - b.x : a.y - b.y));
  const topPair = [sorted[0], sorted[1]].sort((a, b) => a.x - b.x);
  const bottomPair = [sorted[2], sorted[3]].sort((a, b) => a.x - b.x);
  const topLeft = topPair[0];
  const topRight = topPair[1];
  const bottomLeft = bottomPair[0];

  const width = topRight.x - topLeft.x;
  const height = bottomLeft.y - topLeft.y;
  if (width < gridSize - 1 || height < gridSize - 1) {
    throw new Error(
      `calibration markers are too close together to be the real pattern (width=${width.toFixed(2)}, height=${height.toFixed(2)}) - capture likely picked up noise, not the real grid`
    );
  }

  const cellPitchX = width / (gridSize - 1);
  const cellPitchY = height / (gridSize - 1);

  return {
    originX: regionX + topLeft.x - cellPitchX / 2,
    originY: regionY + topLeft.y - cellPitchY / 2,
    cellPitch: { x: cellPitchX, y: cellPitchY },
  };
}

// Orchestrates a real calibration attempt: captures the given region, looks for the 4 markers,
// and retries (the player may not have run /sophie calibrate yet, or the pattern may not be
// drawn on this exact poll) until it finds a clean result or runs out of attempts.
// `captureRawRegionFn` is injected (matches this project's established pattern, e.g.
// main.js's saveConfigFn) so this can be unit-tested without a real screen.
async function runCalibration({
  captureRawRegionFn,
  regionX = 0,
  regionY = 0,
  regionWidth = 150,
  regionHeight = 150,
  gridSize = 8,
  attempts = 16,
  delayMs = 500,
} = {}) {
  let lastError = null;
  for (let i = 0; i < attempts; i++) {
    try {
      const pixels = await captureRawRegionFn(regionX, regionY, regionWidth, regionHeight);
      const blobs = findMarkerBlobs(pixels, regionWidth, regionHeight);
      return computeCalibration(blobs, gridSize, regionX, regionY);
    } catch (err) {
      lastError = err;
      if (i < attempts - 1) {
        await new Promise((resolve) => setTimeout(resolve, delayMs));
      }
    }
  }
  throw new Error(`calibration failed after ${attempts} attempts: ${lastError ? lastError.message : 'unknown error'}`);
}

module.exports = {
  isMarkerPixel,
  findMarkerBlobs,
  computeCalibration,
  runCalibration,
  BLUE_THRESHOLD,
  MIN_SIGNIFICANT_BLOB_PIXELS,
};
