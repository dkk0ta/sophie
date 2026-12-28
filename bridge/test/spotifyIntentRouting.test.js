'use strict';
// spotifyIntentRouting.test.js -- real behavioral coverage (fengari Lua VM harness, see luaVm.js)
// for the Spotify intent fallback in NaturalLanguageCommand.lua. Covers a real gap: phrases like
// "what is Spotify currently playing" and "Spotify what is playing right now" don't contain any
// of SPOTIFY_NOWPLAYING's exact ACTIONS patterns (all built around a fixed "what's playing"
// phrase), so without this fallback they fall through to the plain AI ask, which can hallucinate
// an in-game-lore refusal instead of answering.

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles, getGlobal } = require('./luaVm');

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

function freshState() {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    '_CALLS = {}',
    'ns.SpotifyNowPlaying = function() table.insert(_CALLS, "nowplaying") end',
    'ns.SpotifyPlayPause = function() table.insert(_CALLS, "playpause") end',
    'ns.SpotifyNext = function() table.insert(_CALLS, "next") end',
    'ns.SpotifyPrevious = function() table.insert(_CALLS, "previous") end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function routeAndGetCalls(L, text) {
  run(L, '_CALLS = {}');
  run(L, `ns.TryLocalCommand(${JSON.stringify(text)})`);
  run(L, '_RESULT = table.concat(_CALLS, ",")');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the actual live bug): "what is Spotify currently playing" now routes to now-playing', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'what is Spotify currently playing'), 'nowplaying');
  });

  test('REGRESSION (the actual live bug): "Spotify what is playing right now" also routes to now-playing', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'Spotify what is playing right now'), 'nowplaying');
  });

  test('"pause spotify" routes to play/pause, not now-playing', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'pause spotify'), 'playpause');
  });

  test('"can you skip this on spotify" routes to next', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'can you skip this on spotify'), 'next');
  });

  test('"go back to the previous song on spotify" routes to previous', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'go back to the previous song on spotify'), 'previous');
  });

  test('a question that never mentions spotify at all is not affected by this fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'what should I do next'), '');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
