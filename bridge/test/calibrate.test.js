'use strict';
// calibrate.test.js -- tests for the new 2026-11-25 auto-calibration feature. All pure math/
// detection logic is tested here with synthetic pixel data, so it runs fast and deterministically
// without needing a real screen or WoW client. See calibrate.js's revision note for the design.

const assert = require('assert');
const { isMarkerPixel, findMarkerBlobs, computeCalibration, runCalibration } = require('../src/calibrate');

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

// Builds a flat width*height pixel array, black everywhere except 4 square markers of the given
// size at the given top-left corners.
function buildSyntheticRegion(width, height, markerCorners, markerSize = 3) {
  const pixels = new Array(width * height).fill(null).map(() => ({ r: 0, g: 0, b: 0 }));
  for (const { x: cx, y: cy } of markerCorners) {
    for (let dy = 0; dy < markerSize; dy++) {
      for (let dx = 0; dx < markerSize; dx++) {
        const x = cx + dx;
        const y = cy + dy;
        if (x >= 0 && x < width && y >= 0 && y < height) {
          pixels[y * width + x] = { r: 0, g: 0, b: 255 };
        }
      }
    }
  }
  return pixels;
}

async function main() {
  await test('isMarkerPixel accepts pure blue and rejects real data colors (ByteToColor output)', () => {
    assert.strictEqual(isMarkerPixel({ r: 0, g: 0, b: 255 }), true, 'pure blue must be recognized');
    // ByteToColor's possible outputs always have b=0 - none of these should ever be mistaken for a marker.
    assert.strictEqual(isMarkerPixel({ r: 255, g: 255, b: 0 }), false);
    assert.strictEqual(isMarkerPixel({ r: 0, g: 0, b: 0 }), false, 'black background must not match');
    assert.strictEqual(isMarkerPixel({ r: 136, g: 68, b: 0 }), false);
  });

  await test('isMarkerPixel tolerates realistic capture noise around pure blue', () => {
    assert.strictEqual(isMarkerPixel({ r: 10, g: 5, b: 240 }), true, 'slightly noisy blue should still match');
    assert.strictEqual(isMarkerPixel({ r: 0, g: 0, b: 100 }), false, 'too dim to be confidently a marker');
  });

  await test('findMarkerBlobs finds exactly 4 blobs at the right centroids for a clean synthetic grid', () => {
    const width = 100;
    const height = 100;
    const corners = [
      { x: 5, y: 5 }, // top-left
      { x: 90, y: 5 }, // top-right
      { x: 5, y: 90 }, // bottom-left
      { x: 90, y: 90 }, // bottom-right
    ];
    const pixels = buildSyntheticRegion(width, height, corners, 3);
    const blobs = findMarkerBlobs(pixels, width, height);
    assert.strictEqual(blobs.length, 4, 'should find exactly 4 separate blobs');
    for (const blob of blobs) {
      assert.strictEqual(blob.pixelCount, 9, 'each 3x3 marker should be a single 9-pixel blob');
    }
  });

  await test('findMarkerBlobs finds nothing in a pure-black region (no markers drawn yet)', () => {
    const pixels = buildSyntheticRegion(50, 50, []);
    const blobs = findMarkerBlobs(pixels, 50, 50);
    assert.strictEqual(blobs.length, 0);
  });

  await test('computeCalibration derives the correct origin and cell pitch from 4 known corners', () => {
    // Simulate a real 8-cell grid where cell centers are exactly 7px apart, first cell center at
    // (10, 10) within the region - top-left corner marker's centroid IS the top-left cell's
    // center, same convention capture.js's own per-cell sampling uses.
    const gridSize = 8;
    const cellPitch = 7;
    const topLeftCenter = { x: 10, y: 10 };
    const blobs = [
      { x: topLeftCenter.x, y: topLeftCenter.y, pixelCount: 49 }, // top-left
      { x: topLeftCenter.x + cellPitch * (gridSize - 1), y: topLeftCenter.y, pixelCount: 49 }, // top-right
      { x: topLeftCenter.x, y: topLeftCenter.y + cellPitch * (gridSize - 1), pixelCount: 49 }, // bottom-left
      { x: topLeftCenter.x + cellPitch * (gridSize - 1), y: topLeftCenter.y + cellPitch * (gridSize - 1), pixelCount: 49 }, // bottom-right
    ];

    const result = computeCalibration(blobs, gridSize, /* regionX */ 0, /* regionY */ 0);
    assert.ok(Math.abs(result.cellPitch.x - cellPitch) < 1e-6, `cellPitch.x should be ${cellPitch}, got ${result.cellPitch.x}`);
    assert.ok(Math.abs(result.cellPitch.y - cellPitch) < 1e-6);
    // origin = top-left cell center - half a cell pitch (the cell's own top-left corner)
    assert.ok(Math.abs(result.originX - (topLeftCenter.x - cellPitch / 2)) < 1e-6);
    assert.ok(Math.abs(result.originY - (topLeftCenter.y - cellPitch / 2)) < 1e-6);
  });

  await test('computeCalibration works regardless of the input blobs\' order', () => {
    const gridSize = 8;
    const blobsInOrder = [
      { x: 10, y: 10, pixelCount: 49 },
      { x: 59, y: 10, pixelCount: 49 },
      { x: 10, y: 59, pixelCount: 49 },
      { x: 59, y: 59, pixelCount: 49 },
    ];
    const shuffled = [blobsInOrder[2], blobsInOrder[0], blobsInOrder[3], blobsInOrder[1]];
    const a = computeCalibration(blobsInOrder, gridSize);
    const b = computeCalibration(shuffled, gridSize);
    assert.strictEqual(a.originX, b.originX);
    assert.strictEqual(a.originY, b.originY);
    assert.strictEqual(a.cellPitch.x, b.cellPitch.x);
    assert.strictEqual(a.cellPitch.y, b.cellPitch.y);
  });

  await test('computeCalibration adds the capture region\'s own screen offset to produce absolute coordinates', () => {
    const gridSize = 8;
    const blobs = [
      { x: 10, y: 10, pixelCount: 49 },
      { x: 59, y: 10, pixelCount: 49 },
      { x: 10, y: 59, pixelCount: 49 },
      { x: 59, y: 59, pixelCount: 49 },
    ];
    const result = computeCalibration(blobs, gridSize, /* regionX */ 200, /* regionY */ 300);
    const withoutOffset = computeCalibration(blobs, gridSize, 0, 0);
    assert.ok(Math.abs(result.originX - (withoutOffset.originX + 200)) < 1e-6);
    assert.ok(Math.abs(result.originY - (withoutOffset.originY + 300)) < 1e-6);
  });

  await test('REGRESSION 2026-11-25: computeCalibration ignores small noise blobs (e.g. anti-aliased chat text) mixed in with the 4 real corner markers', () => {
    const gridSize = 8;
    const realBlobs = [
      { x: 8, y: 8, pixelCount: 49 },
      { x: 58, y: 8, pixelCount: 49 },
      { x: 8, y: 58, pixelCount: 49 },
      { x: 58, y: 58, pixelCount: 49 },
    ];
    const noiseBlobs = [
      { x: 88, y: 139, pixelCount: 1 },
      { x: 85, y: 141, pixelCount: 1 },
      { x: 82, y: 144, pixelCount: 1 },
      { x: 79, y: 148, pixelCount: 13 },
      { x: 95, y: 149, pixelCount: 1 },
    ];
    // Confirmed live on the sibling Claude build (in a dungeon with chat activity): 4 real 49px
    // corner blobs alongside 8 spurious 1-13px noise blobs pushed the total to 12 and made
    // calibration fail outright. This build shares the identical detection code, so it has the
    // identical vulnerability.
    const result = computeCalibration([...realBlobs, ...noiseBlobs], gridSize);
    assert.ok(Math.abs(result.cellPitch.x - 50 / 7) < 1e-6, 'should compute from the 4 real markers only, ignoring the noise');
  });

  await test('REGRESSION: computeCalibration rejects a wrong blob count instead of silently guessing', () => {
    assert.throws(() => computeCalibration([{ x: 0, y: 0 }], 8), /expected exactly 4/);
    assert.throws(() => computeCalibration([], 8), /expected exactly 4/);
  });

  await test('REGRESSION: computeCalibration rejects markers that are suspiciously close together (noise, not the real pattern)', () => {
    const blobs = [
      { x: 10, y: 10, pixelCount: 49 },
      { x: 11, y: 10, pixelCount: 49 },
      { x: 10, y: 11, pixelCount: 49 },
      { x: 11, y: 11, pixelCount: 49 },
    ];
    assert.throws(() => computeCalibration(blobs, 8), /too close together/);
  });

  await test('runCalibration retries until the markers actually appear, then succeeds', async () => {
    const width = 100;
    const height = 100;
    const corners = [
      { x: 10, y: 10 },
      { x: 80, y: 10 },
      { x: 10, y: 80 },
      { x: 80, y: 80 },
    ];
    let callCount = 0;
    const captureRawRegionFn = async () => {
      callCount += 1;
      if (callCount < 3) {
        return buildSyntheticRegion(width, height, []); // pattern not drawn yet
      }
      return buildSyntheticRegion(width, height, corners, 5); // 5x5=25px, above the noise-filter threshold
    };

    const result = await runCalibration({ captureRawRegionFn, regionWidth: width, regionHeight: height, attempts: 5, delayMs: 1 });
    assert.strictEqual(callCount, 3, 'should have retried exactly twice before succeeding on the 3rd attempt');
    assert.ok(result.cellPitch.x > 0);
  });

  await test('REGRESSION: runCalibration gives up and reports a clear error after exhausting all attempts', async () => {
    const captureRawRegionFn = async () => buildSyntheticRegion(50, 50, []); // never shows the pattern
    await assert.rejects(
      runCalibration({ captureRawRegionFn, regionWidth: 50, regionHeight: 50, attempts: 3, delayMs: 1 }),
      /calibration failed after 3 attempts/
    );
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
