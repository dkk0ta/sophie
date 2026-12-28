'use strict';
// moodVoiceSpeed.test.js -- 2026-12-03 feature: Kokoro's npm wrapper exposes only `voice` and
// `speed` (no real pitch/prosody/emotion control), so as a free prosody proxy, each of the 12
// moods the LLM already tags every reply with (see main.js's extractMoodTag) now nudges
// voice.js's `speed` by a small offset instead of always using the flat neutral 1.0. Covers
// moodToSpeed in isolation (no real Kokoro model needed) and extractMoodTag's own matching
// (shared regex shape with stripMoodTag, which already has full coverage in moodTagStrip.test.js
// - this file only proves the mood VALUE itself survives extraction, since stripMoodTag discards
// it).

const assert = require('assert');
const { moodToSpeed, MOOD_SPEED_OFFSETS } = require('../src/voice');
const { extractMoodTag, MOODS } = (() => {
  const main = require('../src/main');
  const { MOODS } = require('../src/llm/qwenClient');
  return { extractMoodTag: main.extractMoodTag, MOODS };
})();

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

function main() {
  test('every one of the 12 real moods has a defined speed offset', () => {
    for (const mood of MOODS) {
      assert.ok(
        Object.prototype.hasOwnProperty.call(MOOD_SPEED_OFFSETS, mood),
        `mood "${mood}" has no speed offset defined`
      );
    }
  });

  test('no offset exceeds the deliberate 0.20 cap (speed 0.80-1.20 - tested territory, not a blind guess)', () => {
    for (const offset of Object.values(MOOD_SPEED_OFFSETS)) {
      assert.ok(Math.abs(offset) <= 0.2, `offset ${offset} exceeds the deliberate 0.2 cap`);
    }
  });

  test('moodToSpeed applies the offset on top of the neutral 1.0 base', () => {
    assert.strictEqual(moodToSpeed('shocked'), 1.0 + MOOD_SPEED_OFFSETS.shocked);
    assert.strictEqual(moodToSpeed('sleepy'), 1.0 + MOOD_SPEED_OFFSETS.sleepy);
  });

  test('moodToSpeed is case-insensitive (moods arrive lowercase from extractMoodTag, but defensive anyway)', () => {
    assert.strictEqual(moodToSpeed('Happy'), 1.0 + MOOD_SPEED_OFFSETS.happy);
  });

  test('moodToSpeed falls back to neutral 1.0 for an unrecognized mood, null, or undefined', () => {
    assert.strictEqual(moodToSpeed('ecstatic'), 1.0);
    assert.strictEqual(moodToSpeed(null), 1.0);
    assert.strictEqual(moodToSpeed(undefined), 1.0);
  });

  test('extractMoodTag returns the real mood from the bracketed "[[mood]]" form', () => {
    assert.strictEqual(extractMoodTag('[[confused]] Submarines are underwater ships.'), 'confused');
  });

  test('extractMoodTag returns the real mood from the older "[[mood:X]]" form', () => {
    assert.strictEqual(extractMoodTag('[[mood:happy]] Great drop!'), 'happy');
  });

  test('extractMoodTag returns the real mood from the bare-word-on-its-own-line fallback', () => {
    assert.strictEqual(
      extractMoodTag('confused  \nSubmarines are underwater ships used for military or exploration purposes.'),
      'confused'
    );
  });

  test('extractMoodTag returns null when there is no mood tag at all (echo mode, failed-LLM placeholder)', () => {
    assert.strictEqual(extractMoodTag("I couldn't reach my local model just now - is it running?"), null);
  });

  test('extractMoodTag returns null for an unrecognized bare word (same false-positive guard as stripMoodTag)', () => {
    assert.strictEqual(extractMoodTag('Greetings\nWelcome back to Azeroth.'), null);
  });

  test('extractMoodTag + moodToSpeed round-trip: a real tagged reply ends up with its mood\'s real offset, not the neutral default', () => {
    const mood = extractMoodTag('[[angry]] That vendor ripped you off.');
    assert.strictEqual(mood, 'angry');
    assert.strictEqual(moodToSpeed(mood), 1.0 + MOOD_SPEED_OFFSETS.angry);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
