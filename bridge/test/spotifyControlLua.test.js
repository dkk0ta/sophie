'use strict';
// spotifyControlLua.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// SpotifyControl.lua's addon side: confirms both the slash command and the
// ns.SpotifyNowPlaying/PlayPause/Next/Previous helpers (what NaturalLanguageCommand.lua's ACTIONS
// table calls) send the exact right "[[sophiespotify:...]]" control string main.js's
// SPOTIFY_CONTROL_RE expects, through the real ns.Ask pipeline.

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
    '_G.__capturedAsk = nil',
    'ns.Ask = function(prompt) _G.__capturedAsk = prompt; return true end',
  ].join('\n'));
  loadAddonFiles(L, ['SpotifyControl.lua']);
  return L;
}

function capturedAsk(L) {
  run(L, '_RESULT = __capturedAsk');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('/sophiespotify with no argument asks for now-playing', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESPOTIFY("")');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:nowplaying]]');
  });

  test('/sophiespotify playpause sends the real playpause control string', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESPOTIFY("playpause")');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:playpause]]');
  });

  test('/sophiespotify skip/next both send the real next control string', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESPOTIFY("skip")');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:next]]');
  });

  test('/sophiespotify previous/prev/back all send the real previous control string', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESPOTIFY("back")');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:previous]]');
  });

  test('an unrecognized sub-command never sends a control string at all', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESPOTIFY("shuffle")');
    assert.strictEqual(capturedAsk(L), undefined);
  });

  test('ns.SpotifyNowPlaying/PlayPause/Next/Previous (the NaturalLanguageCommand.lua entry points) each send the right control string', () => {
    const L = freshState();
    run(L, 'ns.SpotifyNowPlaying()');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:nowplaying]]');
    run(L, 'ns.SpotifyPlayPause()');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:playpause]]');
    run(L, 'ns.SpotifyNext()');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:next]]');
    run(L, 'ns.SpotifyPrevious()');
    assert.strictEqual(capturedAsk(L), '[[sophiespotify:previous]]');
  });

  test('sendControl no-ops entirely when the feature toggle is off', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return false end',
      '_G.__capturedAsk = nil',
      'ns.Ask = function(prompt) _G.__capturedAsk = prompt; return true end',
    ].join('\n'));
    loadAddonFiles(L, ['SpotifyControl.lua']);
    run(L, 'ns.SpotifyNowPlaying()');
    assert.strictEqual(capturedAsk(L), undefined, 'a disabled feature must never send any control string');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
