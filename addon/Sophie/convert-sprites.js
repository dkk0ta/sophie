'use strict';
// Converts hand-made 48x48 expression PNGs (sprite_src_new/<mood>.png) into
// CompanionSpriteDataNew.lua - the same data shape CompanionSprite.lua already renders from: a
// GRID size, a PALETTE of flat colors, and RECTS (horizontally run-length-encoded rows). Never
// loads PNGs directly as WoW textures (see CompanionSprite.lua's own header for why).
//
// Run with: node convert-sprites.js
// Requires `sharp` - not a dependency of this addon folder itself, borrowed from the sibling
// bridge's node_modules since this script never ships to players, only its generated .lua output
// does.

const fs = require('fs');
const path = require('path');
const sharp = require(path.join(__dirname, '..', '..', 'bridge', 'node_modules', 'sharp'));

const GRID_W = 123, GRID_H = 80; // Square padding shrinks the face, and a tighter crop clips the
// source art's own built-in outline into looking like a box border - so this does NOT crop/pad
// the PNGs at all, just resizes the whole raw 432x281 source canvas down as-is. 123x80 is that
// exact aspect (432:281 ~= 123:80), so this is a plain uniform downscale, nothing cropped or
// padded.
const ALPHA_THRESHOLD = 32; // pixels less opaque than this are treated as transparent (skipped)
// The original 12 hand-made pixel-art moods (CompanionSpriteDataOld.lua) only ever had ~60-90
// flat colors and ~530-550 rects per expression - genuine pixel art, drawn in flat blocks. The
// new art set is a downscaled continuous-tone/anti-aliased image, which without quantization
// produces ~750-1350 near-per-pixel colors and ~950-1950 rects per expression, looking noisy/
// speckled compared to the old set, since nearly every pixel becomes its own tiny flat-colored
// rect with no smoothing. Rounding each color channel to the nearest multiple of this value
// merges visually-identical anti-aliased edge pixels back into the same run, which both shrinks
// the data and reads as cleaner pixel art. Chosen by comparing rendered previews at several
// values - 24 cuts color/rect counts roughly in half with no visible loss of detail; stepping
// further (32+) starts introducing visible banding on gradients.
const COLOR_QUANTIZE_STEP = 24;
const SRC_DIR = path.join(__dirname, 'sprite_src_new');
const OUT_PATH = path.join(__dirname, 'CompanionSpriteDataNew.lua');
// This 12-expression art set uses a completely different mood vocabulary than the original art
// set (e.g. adds "confused" as its own sprite, which the model often wants to express). Must
// stay in exact sync by hand with qwenClient.js's MOODS array - same convention this project
// already uses for the original 12-word list.
const MOOD_ORDER = ['unimpressed', 'happy', 'pouty', 'smug', 'questioning', 'shocked', 'angry',
  'laughing', 'sleepy', 'bored', 'skeptical', 'confused'];

function quantizeChannel(byte) {
  const bucketed = Math.min(255, Math.round(byte / COLOR_QUANTIZE_STEP) * COLOR_QUANTIZE_STEP);
  return Math.round((bucketed / 255) * 10000) / 10000;
}

async function convertOne(moodName) {
  const pngPath = path.join(SRC_DIR, `${moodName}.png`);
  const { data, info } = await sharp(pngPath).raw().ensureAlpha().toBuffer({ resolveWithObject: true });
  if (info.width !== GRID_W || info.height !== GRID_H) {
    throw new Error(`${moodName}.png is ${info.width}x${info.height}, expected ${GRID_W}x${GRID_H}`);
  }

  const paletteKeyByColor = new Map(); // "r,g,b" (quantized) -> "cN"
  const paletteLines = [];
  let nextIndex = 0;

  function keyFor(r, g, b) {
    const colorKey = `${r},${g},${b}`;
    let key = paletteKeyByColor.get(colorKey);
    if (key) return key;
    key = `c${nextIndex}`;
    nextIndex += 1;
    paletteKeyByColor.set(colorKey, key);
    paletteLines.push(`    ["${key}"] = { ${r.toFixed(4)}, ${g.toFixed(4)}, ${b.toFixed(4)} },`);
    return key;
  }

  const rectLines = [];
  for (let y = 0; y < GRID_H; y++) {
    let runStartX = null;
    let runKey = null;
    for (let x = 0; x <= GRID_W; x++) {
      let pixelKey = null;
      if (x < GRID_W) {
        const idx = (y * GRID_W + x) * 4;
        const alpha = data[idx + 3];
        if (alpha >= ALPHA_THRESHOLD) {
          const r = quantizeChannel(data[idx]);
          const g = quantizeChannel(data[idx + 1]);
          const b = quantizeChannel(data[idx + 2]);
          pixelKey = keyFor(r, g, b);
        }
      }
      if (pixelKey !== runKey) {
        if (runKey !== null) {
          rectLines.push(`    { ${runStartX}, ${y}, ${x - runStartX}, "${runKey}" },`);
        }
        runStartX = x;
        runKey = pixelKey;
      }
    }
  }

  return [
    `ns.SPRITE_DATA_NEW.${moodName} = {`,
    `  gridW = ${GRID_W},`,
    `  gridH = ${GRID_H},`,
    '  palette = {',
    ...paletteLines,
    '  },',
    '  rects = {',
    ...rectLines,
    '  },',
    '}',
  ].join('\n');
}

async function main() {
  const blocks = [];
  for (const mood of MOOD_ORDER) {
    process.stdout.write(`converting ${mood}.png... `);
    blocks.push(await convertOne(mood));
    console.log('done');
  }

  const header = [
    '-- AUTO-GENERATED by convert-sprites.js from the user-provided expression PNGs - do not',
    '-- hand-edit; regenerate from the source images instead if the art changes.',
    'local _, ns = ...',
    '',
    'ns.SPRITE_DATA_NEW = {}',
  ].join('\n');

  fs.writeFileSync(OUT_PATH, `${header}\n${blocks.join('\n')}\n`, 'utf8');
  console.log(`wrote ${OUT_PATH}`);
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
