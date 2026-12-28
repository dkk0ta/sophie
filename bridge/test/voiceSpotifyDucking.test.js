'use strict';
// voiceSpotifyDucking.test.js -- voice.js's duckSpotifyIfEnabled/resumeSpotifyIfDucked (2026-12-05,
// user's own request: "pause the music while Sophie speaks," Options checkbox default OFF). Uses
// injected fake getNowPlaying/controlPlayback functions so this never shells out to a real
// PowerShell/Spotify process.

const assert = require('assert');
const { duckSpotifyIfEnabled, resumeSpotifyIfDucked, _resetDuckStateForTests, shouldDuckForReply } = require('../src/voice');

let passed = 0;
async function test(name, fn) {
  _resetDuckStateForTests();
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

function fakeNowPlaying(result) { return async () => result; }
function fakeControlPlayback(calls) { return async (action) => { calls.push(action); return true; }; }

async function main() {
  await test('disabled: never checks now-playing or sends any control at all', async () => {
    let nowPlayingCalled = false;
    const calls = [];
    await duckSpotifyIfEnabled(false, async () => { nowPlayingCalled = true; return { track: 'X' }; }, fakeControlPlayback(calls));
    assert.strictEqual(nowPlayingCalled, false);
    assert.deepStrictEqual(calls, []);
  });

  await test('enabled, nothing really playing: never sends a blind pause key', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying(null), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, []);
  });

  await test('enabled, something genuinely playing: sends exactly one playpause to duck it', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'One More Time', artist: 'Daft Punk' }), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, ['playpause']);
  });

  await test('resume does nothing if nothing was ever ducked', async () => {
    const calls = [];
    await resumeSpotifyIfDucked(fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, []);
  });

  await test('REGRESSION: duck then resume sends exactly one playpause each way, in order', async () => {
    const duckCalls = [];
    const resumeCalls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(duckCalls));
    assert.deepStrictEqual(duckCalls, ['playpause']);
    await resumeSpotifyIfDucked(fakeControlPlayback(resumeCalls));
    assert.deepStrictEqual(resumeCalls, ['playpause']);
  });

  await test('a second duck call while already ducked never sends a second pause (burst-of-replies case)', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, ['playpause']);
  });

  await test('after a resume, ducking again is possible (flag correctly cleared, not stuck)', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    await resumeSpotifyIfDucked(fakeControlPlayback(calls));
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, ['playpause', 'playpause', 'playpause']);
  });

  await test('resume still clears the flag even if the underlying control call throws (never gets stuck true)', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    await resumeSpotifyIfDucked(async () => { throw new Error('boom'); });
    // If the flag were still stuck true, this duck call would be a no-op (see the "already
    // ducked" test above) - the real pause call firing again proves it was really cleared.
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, ['playpause', 'playpause']);
  });

  await test('a getNowPlaying failure degrades honestly - never throws, never leaves the flag stuck true', async () => {
    const calls = [];
    await duckSpotifyIfEnabled(true, async () => { throw new Error('boom'); }, fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, []);
    // Confirm the flag wasn't left true despite the failure - a real duck should still work next time.
    await duckSpotifyIfEnabled(true, fakeNowPlaying({ track: 'X', artist: 'Y' }), fakeControlPlayback(calls));
    assert.deepStrictEqual(calls, ['playpause']);
  });

  // --- shouldDuckForReply (2026-12-05 user request: "not for her random comments") ---

  function sv(flags) {
    return Object.entries(flags).map(([k, v]) => `["${k}"] = ${v},`).join('\n');
  }

  await test('both checkboxes off (default): never ducks, question or not', async () => {
    const text = sv({ duckSpotifyOnVoice: false, duckSpotifyOnlyForQuestions: false });
    assert.strictEqual(shouldDuckForReply(text, false), false);
    assert.strictEqual(shouldDuckForReply(text, true), false);
  });

  await test('main toggle on, sub-option off: ducks for BOTH a real question and an automatic comment (old behavior preserved)', async () => {
    const text = sv({ duckSpotifyOnVoice: true, duckSpotifyOnlyForQuestions: false });
    assert.strictEqual(shouldDuckForReply(text, false), true);
    assert.strictEqual(shouldDuckForReply(text, true), true);
  });

  await test('REGRESSION (the actual user request): main toggle on, sub-option on - ducks for a real question but NOT an automatic comment', async () => {
    const text = sv({ duckSpotifyOnVoice: true, duckSpotifyOnlyForQuestions: true });
    assert.strictEqual(shouldDuckForReply(text, false), true);
    assert.strictEqual(shouldDuckForReply(text, true), false);
  });

  await test('sub-option on but main toggle off: never ducks either way (sub-option alone does nothing)', async () => {
    const text = sv({ duckSpotifyOnVoice: false, duckSpotifyOnlyForQuestions: true });
    assert.strictEqual(shouldDuckForReply(text, false), false);
    assert.strictEqual(shouldDuckForReply(text, true), false);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
