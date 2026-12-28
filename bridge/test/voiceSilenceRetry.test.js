'use strict';
// voiceSilenceRetry.test.js -- real behavioral coverage for the 2026-12-03 silent-audio bug found
// while benchmarking Kokoro's `speed` parameter (see voice.js's own header note on
// generateChunkWithSilenceRetry). Confirmed live/isolated: Kokoro can synthesize a chunk as
// genuine audio-shaped output that is entirely zero-amplitude - real silence, not an error,
// nothing throws - deterministically for certain text+speed combinations, well within the normal
// 220-char chunk budget. A tiny speed nudge (+-0.01 to 0.03) reliably escaped every reproduced
// case. No real kokoro-js model needed here - `generateChunkWithSilenceRetry` takes a `tts` object
// with a mockable `.generate()`, exactly like `synthesizeFull` already did before this fix.

const assert = require('assert');
const { isEffectivelySilent, generateChunkWithSilenceRetry } = require('../src/voice');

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

async function asyncTest(name, fn) {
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

function silentAudio(length = 1000) {
  return new Float32Array(length); // all zeros by default
}

function realAudio(length = 1000, amplitude = 0.6) {
  const a = new Float32Array(length);
  for (let i = 0; i < length; i++) a[i] = amplitude;
  return a;
}

// Fake tts - records every (text, {voice, speed}) call it receives, and returns whatever the
// scripted sequence says for that call index, so tests can simulate "silent once, then real" etc.
function fakeTts(resultsBySpeedCall) {
  const calls = [];
  return {
    calls,
    generate: async (text, opts) => {
      calls.push({ text, ...opts });
      const audio = resultsBySpeedCall[calls.length - 1];
      if (audio === undefined) throw new Error(`fakeTts: no scripted result for call #${calls.length}`);
      return { audio, sampling_rate: 24000 };
    },
  };
}

function main() {
  test('isEffectivelySilent: an all-zero buffer is silent', () => {
    assert.strictEqual(isEffectivelySilent(silentAudio()), true);
  });

  test('isEffectivelySilent: real speech-amplitude audio is not silent', () => {
    assert.strictEqual(isEffectivelySilent(realAudio()), false);
  });

  test('isEffectivelySilent: tiny noise-floor amplitude is still treated as silent (below threshold)', () => {
    const a = new Float32Array(1000).fill(0.001);
    assert.strictEqual(isEffectivelySilent(a), true);
  });

  return (async () => {
    await asyncTest('REGRESSION (the actual live bug): a chunk that comes back silent at the original speed is retried at a nudged speed and returns real audio', async () => {
      const tts = fakeTts([silentAudio(), realAudio()]);
      const result = await generateChunkWithSilenceRetry(tts, 'some reply text', 'af_bella', 1.0);
      assert.strictEqual(isEffectivelySilent(result.audio), false, 'should have returned the real audio from the retry');
      assert.strictEqual(tts.calls.length, 2, 'should have retried exactly once');
      assert.strictEqual(tts.calls[0].speed, 1.0, 'first attempt uses the caller\'s own requested speed unchanged');
      assert.notStrictEqual(tts.calls[1].speed, 1.0, 'the retry must use a NUDGED speed, not the same one that just failed');
    });

    await asyncTest('a chunk that is NOT silent on the first attempt is never retried at all', async () => {
      const tts = fakeTts([realAudio()]);
      const result = await generateChunkWithSilenceRetry(tts, 'some reply text', 'af_bella', 1.0);
      assert.strictEqual(isEffectivelySilent(result.audio), false);
      assert.strictEqual(tts.calls.length, 1, 'no retry should have been attempted - the first result was already real audio');
    });

    await asyncTest('if the FIRST nudge is also silent, a second nudge is tried', async () => {
      const tts = fakeTts([silentAudio(), silentAudio(), realAudio()]);
      const result = await generateChunkWithSilenceRetry(tts, 'some reply text', 'af_bella', 1.0);
      assert.strictEqual(isEffectivelySilent(result.audio), false);
      assert.strictEqual(tts.calls.length, 3);
      // every attempted speed must be distinct - retrying at the SAME speed that already failed
      // would just reproduce the exact same deterministic silence (confirmed live: 4 repeat
      // attempts at one fixed speed were identically silent every time).
      const speeds = tts.calls.map((c) => c.speed);
      assert.strictEqual(new Set(speeds).size, speeds.length, 'every retry must use a different speed than every earlier attempt');
    });

    await asyncTest('ACCEPTED TRADE-OFF: if EVERY retry is still silent, the reply is played anyway (silently) rather than dropped or retried forever', async () => {
      const allSilent = [silentAudio(), silentAudio(), silentAudio(), silentAudio()];
      const tts = fakeTts(allSilent);
      const result = await generateChunkWithSilenceRetry(tts, 'some reply text', 'af_bella', 1.0);
      assert.strictEqual(isEffectivelySilent(result.audio), true, 'honestly still silent - not papered over with fake audio');
      assert.strictEqual(tts.calls.length, allSilent.length, 'must stop after the fixed retry ladder, never loop forever');
    });

    await asyncTest('the voice passed through is never altered by the retry logic, only the speed', async () => {
      const tts = fakeTts([silentAudio(), realAudio()]);
      await generateChunkWithSilenceRetry(tts, 'some reply text', 'am_adam', 1.0);
      assert.strictEqual(tts.calls[0].voice, 'am_adam');
      assert.strictEqual(tts.calls[1].voice, 'am_adam');
    });

    console.log(`\n${passed} test(s) passed.`);
    if (process.exitCode) {
      console.error('\nSOME TESTS FAILED.');
    }
    process.exit(process.exitCode || 0);
  })();
}

main();
