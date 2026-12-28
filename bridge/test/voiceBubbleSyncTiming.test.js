'use strict';
// voiceBubbleSyncTiming.test.js -- real fix for the long-standing voice/bubble sync complaint
// (~2s off, reported 2026-11-28, still unresolved). Root cause found 2026-12-01: main.js used to
// timestamp "question received" only once the WHOLE multi-chunk question had finished assembling
// from the pixel channel - for a longer question, that's several real seconds AFTER the player
// actually sent it (Lua's SendMessage() call, which is also when the in-game text bubble's own
// fixed delivery-delay timer starts counting, completely unaffected by question length). Fixed:
// codec.js's assembler now exposes lastMessageFirstFrameSeenAt() - the moment the FIRST pixel
// frame of a message arrived, only ~150ms (one poll interval) after the player actually sent it,
// regardless of how long the full message took to transmit.

const assert = require('assert');
const { decodeFrame, createAssembler } = require('../src/codec');
const { encodeMessageToFrames, frameToCells } = require('./luaEncoderMirror');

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

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function main() {
  test('lastMessageFirstFrameSeenAt() returns null before any message has ever completed', () => {
    const assembler = createAssembler();
    assert.strictEqual(assembler.lastMessageFirstFrameSeenAt(), null);
  });

  await test('REGRESSION: for a single-frame message, the timestamp is captured at feed() time, not materially later', async () => {
    const assembler = createAssembler();
    const [frame] = encodeMessageToFrames(1, 'short question');
    const before = Date.now();
    const result = assembler.feed(decodeFrame(frameToCells(frame)));
    assert.strictEqual(result, 'short question');
    const seenAt = assembler.lastMessageFirstFrameSeenAt();
    assert.ok(seenAt >= before && seenAt <= Date.now() + 50, 'timestamp should be essentially "now", not drifted');
  });

  await test('REGRESSION (the actual bug): for a multi-frame message, the timestamp reflects when the FIRST frame arrived, not when the LAST one did - even with a real delay between them', async () => {
    const assembler = createAssembler();
    const message =
      'I need real talk: should I keep grinding this dungeon for the trinket, or go farm the ' +
      'auction house instead? Give me the honest tradeoff, not just encouragement.';
    const frames = encodeMessageToFrames(3, message);
    assert.ok(frames.length > 1, 'message should require more than one frame to prove this');

    const firstFrameArrivesAt = Date.now();
    assembler.feed(decodeFrame(frameToCells(frames[0])));

    // Simulates a REAL multi-second gap between the first and last chunk arriving, same as a
    // long question actually transmitting over several capture-poll cycles in the real client.
    await sleep(120);

    let result = null;
    for (const frame of frames.slice(1)) {
      const assembled = assembler.feed(decodeFrame(frameToCells(frame)));
      if (assembled) result = assembled;
    }
    assert.strictEqual(result, message);

    const seenAt = assembler.lastMessageFirstFrameSeenAt();
    const gap = Date.now() - firstFrameArrivesAt;
    assert.ok(
      Math.abs(seenAt - firstFrameArrivesAt) < 50,
      `timestamp must reflect the FIRST frame's arrival (~${firstFrameArrivesAt}), not the last one's (~${firstFrameArrivesAt + gap}) - got ${seenAt}`,
    );
  });

  await test('starting a NEW message sequence resets the timestamp to that new message\'s own first frame, not the previous message\'s', async () => {
    const assembler = createAssembler();
    const [firstMsgFrame] = encodeMessageToFrames(10, 'first message');
    assembler.feed(decodeFrame(frameToCells(firstMsgFrame)));
    const firstSeenAt = assembler.lastMessageFirstFrameSeenAt();

    await sleep(60);

    const [secondMsgFrame] = encodeMessageToFrames(11, 'second message');
    assembler.feed(decodeFrame(frameToCells(secondMsgFrame)));
    const secondSeenAt = assembler.lastMessageFirstFrameSeenAt();

    assert.ok(secondSeenAt > firstSeenAt, 'the second message\'s timestamp must be its own, later one, not a stale copy of the first');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
