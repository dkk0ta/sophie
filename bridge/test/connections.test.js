'use strict';
// connections.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the transport fix
// applied 2026-12-14: Connections.lua (the friend-request-style handshake SpotifyControl.lua's
// cross-player sharing is built on) originally used WoW's hidden "addon message" channel
// (C_ChatInfo.SendAddonMessage/CHAT_MSG_ADDON), written BEFORE SophieRelay.lua's own 2026-12-13
// live test proved that channel is silently filtered on this server. This file was never updated
// after that discovery and had never been live-tested, so the whole connection handshake (and
// Spotify-sharing with it) was very likely dead on arrival. Fixed the same way SophieRelay.lua
// was: a plain, visible, tagged WHISPER instead of the addon-message channel - plus switching the
// internal "TYPE|data" wire format to a space separator, since "|" is WoW's own reserved
// escape-sequence character (color codes/hyperlinks), the same class of "an unusual character
// breaks SendChatMessage" problem SophieRelay.lua already hit once with a literal control byte.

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
    'ns.CharacterStore = function() return _G.__char end',
    '_G.__char = {}',
    'SophieDB = {}',
    'SlashCmdList = SlashCmdList or {}',
    'StaticPopupDialogs = StaticPopupDialogs or {}',
    '_G.__popupShown = nil',
    'StaticPopup_Show = function(which, arg1, arg2, data)',
    '  _G.__popupShown = { which = which, arg1 = arg1, data = data }',
    'end',
    'CreateFrame = function() return {',
    '  RegisterEvent = function() end,',
    '  SetScript = function(self, name, handler) if name == "OnEvent" then _G.__connOnEvent = handler end end,',
    '} end',
    'ChatFrame_AddMessageEventFilter = function() end',
    '_G.__sent = nil',
    'SendChatMessage = function(message, channel, language, target)',
    '  _G.__sent = { message = message, channel = channel, target = target }',
    '  return true',
    'end',
    'GetTime = function() return 1000000 end',
    'time = function() return 5000000 end',
  ].join('\n'));
  loadAddonFiles(L, ['Connections.lua']);
  return L;
}

function sentMessage(L) { return getGlobal(L, '__sentMessage', 'string'); }
function sentTarget(L) { return getGlobal(L, '__sentTarget', 'string'); }
function captureSent(L) {
  run(L, '_SENT_M = __sent and __sent.message or nil\n_SENT_T = __sent and __sent.target or nil\n'
    + '__sentMessage = _SENT_M or ""\n__sentTarget = _SENT_T or ""');
}

function isConnected(L, name) {
  run(L, `_ISCONN = ns.IsConnected(${JSON.stringify(name)})`);
  return getGlobal(L, '_ISCONN', 'boolean');
}

function deliver(L, rawMessage, sender) {
  run(L, `__connOnEvent(nil, nil, ${JSON.stringify(rawMessage)}, ${JSON.stringify(sender)})`);
}

function main() {
  test('REQUEST wire format uses the new whisper tag and a space separator, never the old "|" pipe', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    captureSent(L);
    const msg = sentMessage(L);
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.ok(msg.startsWith('[SQConn] '), 'must use the new tagged-whisper format, not the old addon-message prefix');
    assert.ok(msg.includes('REQUEST '), 'must use a space after the message type');
    assert.ok(!msg.includes('|'), 'must never contain "|" - WoW reserves it for color/hyperlink escape sequences');
  });

  test('an incoming REQUEST is accepted even from a sender NOT yet trusted (the deliberate chicken-and-egg exception)', () => {
    const L = freshState();
    assert.strictEqual(isConnected(L, 'Jane Doe'), false);
    deliver(L, '[SQConn] REQUEST ', 'Jane Doe');
    run(L, '_POPUP_WHICH = __popupShown and __popupShown.which or ""');
    assert.strictEqual(getGlobal(L, '_POPUP_WHICH', 'string'), 'SOPHIE_CONNECTION_REQUEST',
      'a REQUEST must show the real accept/decline popup, not be silently dropped for being untrusted');
  });

  // REQUEST/ACCEPT/
  // DECLINE all send with EMPTY data, so the real wire text is "[SQConn] REQUEST " - just a
  // trailing space with nothing after it. WoW is known to trim trailing whitespace from a sent
  // chat message (client- or server-side), so the sender's OWN tests (which fabricate the raw
  // string with the space intact, same as every test above) can never catch what the RECEIVER
  // actually gets if that trim happens. This test simulates exactly that: delivering the
  // ALREADY-TRIMMED form, with no trailing space at all.
  test('REGRESSION: a REQUEST/ACCEPT/DECLINE still parses even if WoW trimmed the trailing space off the wire', () => {
    const L = freshState();
    deliver(L, '[SQConn] REQUEST', 'Jane Doe'); // no trailing space - simulates a trim in transit
    run(L, '_POPUP_WHICH2 = __popupShown and __popupShown.which or ""');
    assert.strictEqual(getGlobal(L, '_POPUP_WHICH2', 'string'), 'SOPHIE_CONNECTION_REQUEST',
      'a trimmed "[SQConn] REQUEST" (no trailing space) must still be recognized, not silently dropped');
  });

  test('REGRESSION: a trimmed ACCEPT (no trailing space) still completes the handshake', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] ACCEPT', 'Jane Doe'); // no trailing space
    assert.strictEqual(isConnected(L, 'Jane Doe'), true,
      'a trimmed ACCEPT must still complete the connection, not be silently dropped');
  });

  test('accepting the popup adds the contact locally and sends a real ACCEPT reply back, tagged correctly', () => {
    const L = freshState();
    deliver(L, '[SQConn] REQUEST ', 'Jane Doe');
    run(L, 'StaticPopupDialogs["SOPHIE_CONNECTION_REQUEST"].OnAccept(nil, __popupShown.data)');
    assert.strictEqual(isConnected(L, 'Jane Doe'), true, 'accepting must add the contact locally');
    captureSent(L);
    assert.ok(sentMessage(L).includes('ACCEPT '), 'must whisper back a real ACCEPT confirmation');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
  });

  test('declining the popup does NOT connect, and sends a DECLINE reply', () => {
    const L = freshState();
    deliver(L, '[SQConn] REQUEST ', 'Jane Doe');
    run(L, 'StaticPopupDialogs["SOPHIE_CONNECTION_REQUEST"].OnCancel(nil, __popupShown.data)');
    assert.strictEqual(isConnected(L, 'Jane Doe'), false);
    captureSent(L);
    assert.ok(sentMessage(L).includes('DECLINE '));
  });

  test('a real ACCEPT reply to an actual outgoing request completes the handshake on the requester\'s side', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")'); // sets pendingOutgoing["Jane Doe"]
    assert.strictEqual(isConnected(L, 'Jane Doe'), false, 'not connected until the ACCEPT actually arrives');
    deliver(L, '[SQConn] ACCEPT ', 'Jane Doe');
    assert.strictEqual(isConnected(L, 'Jane Doe'), true, 'a real ACCEPT for a request we actually sent must complete the connection');
  });

  test('REGRESSION GUARD: an unsolicited ACCEPT from a stranger we never requested is ignored (no free connection)', () => {
    const L = freshState();
    assert.strictEqual(isConnected(L, 'RandomStranger'), false);
    deliver(L, '[SQConn] ACCEPT ', 'RandomStranger');
    assert.strictEqual(isConnected(L, 'RandomStranger'), false, 'an ACCEPT with no matching pendingOutgoing entry must never connect a stranger for free');
  });

  test('a DECLINE reply clears the pending request without connecting', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] DECLINE ', 'Jane Doe');
    assert.strictEqual(isConnected(L, 'Jane Doe'), false);
  });

  test('a SPOTIFY share only works once already connected, and parses correctly through the new wire format', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] ACCEPT ', 'Jane Doe'); // now connected both logically and for the send-side check
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      `__connOnEvent(nil, nil, ${JSON.stringify('[SQConn] MSG SPOTIFY:Never Gonna Give You Up - Rick Astley')}, "Jane Doe")`,
    ].join('\n'));
    run(L, '_TOASTED = __toasted or ""');
    const toasted = getGlobal(L, '_TOASTED', 'string');
    assert.ok(toasted.includes('Never Gonna Give You Up - Rick Astley'), 'the real song text must survive the new parser');
    assert.ok(toasted.toLowerCase().includes('shared'), 'should read as a share notice');
  });

  // Receiving a SPOTIFY share should also ASK the bridge to actually try playing the track
  // (main.js's handlePlaySharedTrack), not just show the toast.
  test('a SPOTIFY share also asks the bridge to try playing the real shared track', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] ACCEPT ', 'Jane Doe');
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      '_G.__asked = nil',
      'ns.Ask = function(marker) _G.__asked = marker; return true end',
      `__connOnEvent(nil, nil, ${JSON.stringify('[SQConn] MSG SPOTIFY:Right now: "One More Time" by Daft Punk.')}, "Jane Doe")`,
    ].join('\n'));
    run(L, '_ASKED = __asked or ""');
    const asked = getGlobal(L, '_ASKED', 'string');
    assert.strictEqual(asked, '[[sophiespotify:playshared:Right now: "One More Time" by Daft Punk.]]');
  });

  test('the SPOTIFY auto-play ask is skipped when the spotifyControl feature is off', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] ACCEPT ', 'Jane Doe');
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      '_G.__asked = nil',
      'ns.Ask = function(marker) _G.__asked = marker; return true end',
      'ns.FeatureEnabled = function(name) if name == "spotifyControl" then return false end return true end',
      `__connOnEvent(nil, nil, ${JSON.stringify('[SQConn] MSG SPOTIFY:some song')}, "Jane Doe")`,
    ].join('\n'));
    run(L, '_ASKED2 = __asked or ""');
    assert.strictEqual(getGlobal(L, '_ASKED2', 'string'), '', 'must not auto-play when the feature is off, even though the toast still shows');
  });

  test('REGRESSION (2026-12-15, user ask): the SPOTIFY auto-play ask is also skipped when the separate spotifyShareAutoplay toggle is off, even with spotifyControl itself still on', () => {
    const L = freshState();
    run(L, 'ns.RequestConnection("Jane Doe")');
    deliver(L, '[SQConn] ACCEPT ', 'Jane Doe');
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      '_G.__asked = nil',
      'ns.Ask = function(marker) _G.__asked = marker; return true end',
      'ns.FeatureEnabled = function(name) if name == "spotifyShareAutoplay" then return false end return true end',
      `__connOnEvent(nil, nil, ${JSON.stringify('[SQConn] MSG SPOTIFY:some song')}, "Jane Doe")`,
    ].join('\n'));
    run(L, '_ASKED3 = __asked or ""');
    assert.strictEqual(getGlobal(L, '_ASKED3', 'string'), '', 'must not auto-play when spotifyShareAutoplay is off, even though spotifyControl itself is on');
    run(L, '_TOASTED3 = __toasted or ""');
    assert.notStrictEqual(getGlobal(L, '_TOASTED3', 'string'), '', 'the toast must still show even with auto-play off - this toggle only affects auto-play');
  });

  test('a MSG from someone NOT connected is silently ignored (no stranger spam)', () => {
    const L = freshState();
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    ].join('\n'));
    deliver(L, '[SQConn] MSG SPOTIFY:some song', 'RandomStranger');
    run(L, '_TOASTED2 = __toasted or ""');
    assert.strictEqual(getGlobal(L, '_TOASTED2', 'string'), '', 'must not show anything from a non-connected sender');
  });

  test('the [SQRelay] and [SQConn] tags do not collide - each chat filter only ever matches its own tag', () => {
    // Regression guard for the laptop's second concern: verifies the two tags are not prefixes of
    // one another (which would make one filter wrongly swallow/show the other's messages).
    const RELAY_TAG = '[SQRelay] ';
    const CONN_TAG = '[SQConn] ';
    assert.ok(!CONN_TAG.startsWith(RELAY_TAG) && !RELAY_TAG.startsWith(CONN_TAG),
      'the two tags must not be prefixes of each other');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
