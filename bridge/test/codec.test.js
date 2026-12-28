'use strict';
// Round-trip + edge-case tests for src/codec.js, run with plain `node test/codec.test.js`.
// No WoW client needed - this proves the wire protocol's math is self-consistent before
// a single line of it ever runs inside the game.

const assert = require('assert');
const { decodeFrame, createAssembler, colorToByte, crc16 } = require('../src/codec');
const { encodeMessageToFrames, frameToCells, buildFrame } = require('./luaEncoderMirror');

let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

test('colorToByte inverts the byte->color mapping exactly for all 256 byte values', () => {
  for (let byte = 0; byte <= 255; byte++) {
    const rLevel = Math.floor(byte / 16) % 16;
    const gLevel = byte % 16;
    const r = rLevel * 17;
    const g = gLevel * 17;
    assert.strictEqual(colorToByte(r, g, 0), byte, `byte ${byte}`);
  }
});

test('colorToByte tolerates +/-5% capture noise without ambiguity', () => {
  for (let byte = 0; byte <= 255; byte += 7) {
    const rLevel = Math.floor(byte / 16) % 16;
    const gLevel = byte % 16;
    const r = Math.max(0, Math.min(255, rLevel * 17 + 5));
    const g = Math.max(0, Math.min(255, gLevel * 17 - 5));
    assert.strictEqual(colorToByte(r, g, 0), byte, `byte ${byte} with noise`);
  }
});

test('decodeFrame rejects a frame with wrong magic', () => {
  const frame = buildFrame(1, 0, 1, [72, 73]); // "HI"
  frame[0] = 0x00; // corrupt magic
  // checksum now stale on purpose - but magic check should fail first regardless
  const cells = frameToCells(frame);
  const result = decodeFrame(cells);
  assert.strictEqual(result.ok, false);
  assert.strictEqual(result.reason, 'bad-magic');
});

test('decodeFrame rejects a frame with a corrupted checksum', () => {
  const frame = buildFrame(1, 0, 1, [72, 73]);
  const cells = frameToCells(frame);
  cells[10] = { r: 255, g: 255, b: 0 }; // flip a payload cell after checksum was computed
  const result = decodeFrame(cells);
  assert.strictEqual(result.ok, false);
  assert.strictEqual(result.reason, 'checksum-mismatch');
});

test('decodeFrame catches a 0x00<->0xFF single-byte flip (the exact Fletcher-16 blind spot this protocol switched off of)', () => {
  const frame = buildFrame(1, 0, 1, [72, 73]);
  const cells = frameToCells(frame);
  assert.strictEqual(cells[10].r, 0, 'sanity check: this padding cell starts at byte 0');
  cells[10] = { r: 255, g: 0, b: 0 }; // 0x00 -> 0xFF on exactly one channel, nothing else touched
  const result = decodeFrame(cells);
  assert.strictEqual(result.ok, false);
  assert.strictEqual(result.reason, 'checksum-mismatch');
});

test('decodeFrame accepts a valid single-chunk frame and extracts exact payload bytes', () => {
  const frame = buildFrame(5, 0, 1, [72, 101, 108, 108, 111]); // "Hello"
  const cells = frameToCells(frame);
  const result = decodeFrame(cells);
  assert.strictEqual(result.ok, true);
  assert.strictEqual(result.sequence, 5);
  assert.deepStrictEqual(result.payload, [72, 101, 108, 108, 111]);
});

test('end-to-end: short ASCII message round-trips through chunk -> frame -> cells -> decode -> assemble', () => {
  const message = 'Where is the nearest flight master?';
  const frames = encodeMessageToFrames(1, message);
  assert.strictEqual(frames.length, 1, 'short message should fit in one frame');

  const assembler = createAssembler();
  let result = null;
  for (const frame of frames) {
    const decoded = decodeFrame(frameToCells(frame));
    result = assembler.feed(decoded) || result;
  }
  assert.strictEqual(result, message);
});

test('end-to-end: message long enough to require multiple frames reassembles in order', () => {
  const message =
    'I need real talk: should I keep grinding this dungeon for the trinket, or go farm the ' +
    'auction house instead? Give me the honest tradeoff, not just encouragement.';
  const frames = encodeMessageToFrames(2, message);
  assert.ok(frames.length > 1, 'message should require more than one frame');

  const assembler = createAssembler();
  let result = null;
  // feed frames in a realistic, non-sequential polling order (bridge polls fast, chunks cycle)
  const shuffled = [frames[1], frames[0], frames[1], ...frames.slice(2), frames[0]];
  for (const frame of shuffled) {
    const decoded = decodeFrame(frameToCells(frame));
    const assembled = assembler.feed(decoded);
    if (assembled) result = assembled;
  }
  assert.strictEqual(result, message);
});

test('end-to-end: UTF-8 multi-byte characters survive chunk boundaries intact', () => {
  // Deliberately long enough, with multi-byte chars placed to likely straddle a 57-byte boundary.
  const message = 'Zönstädte café résumé ☠️ naïve façade 日本語のテスト、絵文字も含む 🎮🗡️🛡️ '.repeat(3);
  const frames = encodeMessageToFrames(3, message);
  assert.ok(frames.length > 1);

  const assembler = createAssembler();
  let result = null;
  for (const frame of frames) {
    const decoded = decodeFrame(frameToCells(frame));
    const assembled = assembler.feed(decoded);
    if (assembled) result = assembled;
  }
  assert.strictEqual(result, message);
});

test('assembler ignores a repeated (already-handled) sequence number', () => {
  const message = 'ping';
  const frames = encodeMessageToFrames(9, message);
  const assembler = createAssembler();
  let firstResult = null;
  for (const frame of frames) {
    firstResult = assembler.feed(decodeFrame(frameToCells(frame))) || firstResult;
  }
  assert.strictEqual(firstResult, message);

  // Same sequence re-sent (e.g. bridge polled during the addon's natural redraw loop) must not
  // re-trigger a second "message ready" - this is what stops a static idle grid from re-firing.
  let secondResult = null;
  for (const frame of frames) {
    secondResult = assembler.feed(decodeFrame(frameToCells(frame))) || secondResult;
  }
  assert.strictEqual(secondResult, null);
});

test('assembler treats frameTotal=0 (idle frame) as a no-op, never', () => {
  const idleFrame = buildFrame(0, 0, 0, []);
  const assembler = createAssembler();
  const result = assembler.feed(decodeFrame(frameToCells(idleFrame)));
  assert.strictEqual(result, null);
});

test('crc16 is deterministic and sensitive to single-byte changes, including 0x00<->0xFF', () => {
  const a = [1, 2, 3, 4, 5];
  const b = [1, 2, 3, 4, 6];
  assert.strictEqual(crc16(a, 5), crc16(a, 5));
  assert.notStrictEqual(crc16(a, 5), crc16(b, 5));

  const c = [1, 2, 0, 4, 5];
  const d = [1, 2, 255, 4, 5];
  assert.notStrictEqual(crc16(c, 5), crc16(d, 5), 'the exact aliasing Fletcher-16 missed');
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
