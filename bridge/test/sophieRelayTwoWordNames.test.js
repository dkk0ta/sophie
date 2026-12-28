'use strict';
// sophieRelayTwoWordNames.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// SophieRelay.lua, covering several live-tested bug classes and the envelope protocol other
// feature files now build on:
// 1. (2026-12-12) WoW: Forever character names can be TWO WORDS (a first name + a surname -
//    confirmed live, user successfully /w-ed a real online character using both words).
//    SophieRelay.lua's "send" command used to assume the target name was always exactly one word
//    (`rest:match("^(%S+)%s+(.*)$")`), so "send Jane Doe hello" was split into name="Sophie",
//    message="Test hello" - mangling a real, already-trusted contact's name. Fixed by matching the
//    longest already-trusted name as a whole-word prefix of the remainder before falling back to
//    the old single-word split.
// 2. (2026-12-13) the ENTIRE transport was rewritten after a live two-player test proved WoW:
//    Forever's addon-message channel (C_ChatInfo.SendAddonMessage/CHAT_MSG_ADDON) never delivers
//    this addon's own custom prefix between two different real clients, on WHISPER or PARTY, while
//    well-known third-party addon prefixes (Zygor Guides, LayerSwap) worked fine over the same
//    channels on the same clients - consistent with a server-side prefix allowlist, not a
//    client-side bug. Rewritten onto a real, plain, already-confirmed-working whisper
//    (SendChatMessage + CHAT_MSG_WHISPER), tagged with a short recognizable prefix, plus a
//    PARTY/RAID fallback for the laptop's Free Trial account (which can't whisper non-friends).
// 3. (2026-12-13) generalized into shared infra: ns.RelaySend/ns.RelaySendParty/
//    ns.RelayRegisterHandler/ns.RelayRegisterCommand let other feature files (e.g. an AH-watchlist
//    sharing feature) send/receive their own structured messages over this same transport, tagged
//    with a message type instead of always being plain chat text.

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
    'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
    'SophieDB = {}',
    // Captures the frame's OnEvent handler into a global so a test can fire it directly, as if a
    // real CHAT_MSG_WHISPER/PARTY/RAID event had just arrived.
    'CreateFrame = function() return {',
    '  RegisterEvent = function() end,',
    '  SetScript = function(self, name, handler) if name == "OnEvent" then _G.__relayOnEvent = handler end end,',
    '} end',
    'ChatFrame_AddMessageEventFilter = function() end',
    'SendChatMessage = function(message, channel, language, target)',
    '  _G.__relaySent = { message = message, channel = channel, target = target }',
    '  return true',
    'end',
    'IsInGroup = function() return true end',
    'IsInRaid = function() return false end',
    'GetTime = function() return 1000000 end', // far past any SEND_COOLDOWN from the file's lastSentAt=0
    'time = function() return 5000000 end',
  ].join('\n'));
  loadAddonFiles(L, ['SophieRelay.lua']);
  return L;
}

// Builds the real wire payload the file's own CHAT_MSG_* handler expects: "[SQRelay]" .. msgType ..
// TYPE_SEP .. data - mirrors RELAY_TAG/TYPE_SEP inside the file exactly, so a drift between this
// test and the real constants would show up as every "incoming" test failing, not silently pass.
// For JS-side assertions against the string ns.RelaySend actually hands SendChatMessage.
//
// TYPE_SEP is a plain space, not "\31" (the ASCII unit separator): WoW's own SendChatMessage
// rejects that with a real client-side error ("Chat message must be UTF-8 text") even though a
// lone byte < 0x80 is technically valid UTF-8 - the client disallows non-printable control bytes
// in chat text. Every msgType this project defines is a single space-free identifier, so
// splitting on the FIRST space after the tag is unambiguous, and a space is always valid,
// printable chat text.
function envelope(msgType, data) {
  return `[SQRelay] ${msgType} ${data}`;
}

// Now that TYPE_SEP is a plain space, the Lua expression is just a normal JSON-stringified literal -
// no more string.char() workaround needed (that was only ever required for the old \31 byte, which
// JSON.stringify escaped as "\u001f", invalid Lua string-escape syntax).
function luaEnvelopeExpr(msgType, data) {
  return JSON.stringify(`[SQRelay] ${msgType} ${data}`);
}

function relay(L, input) {
  run(L, `_G.__relaySent = nil
SlashCmdList.SOPHIERELAY(${JSON.stringify(input)})`);
}

function sentTarget(L) {
  run(L, '_RELAY_TARGET = __relaySent and __relaySent.target or nil');
  return getGlobal(L, '_RELAY_TARGET', 'string');
}

function sentRawMessage(L) {
  run(L, '_RELAY_RAW = __relaySent and __relaySent.message or nil');
  return getGlobal(L, '_RELAY_RAW', 'string');
}

function main() {
  test('REGRESSION (the exact live bug): sending to a trusted TWO-WORD name keeps the full name intact', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    relay(L, 'send Jane Doe hello from the desktop!');
    assert.strictEqual(sentTarget(L), 'Jane Doe', 'the full two-word name must be sent, not just the first word');
    assert.strictEqual(sentRawMessage(L), envelope('CHAT', 'hello from the desktop!'));
  });

  test('a trusted ONE-WORD name still works exactly as before (no regression for simple names)', () => {
    const L = freshState();
    relay(L, 'add Thrall');
    relay(L, 'send Thrall hi there');
    assert.strictEqual(sentTarget(L), 'Thrall');
    assert.strictEqual(sentRawMessage(L), envelope('CHAT', 'hi there'));
  });

  test('a NEVER-TRUSTED name falls back to the old single-word split (honest failure path unchanged)', () => {
    const L = freshState();
    relay(L, 'send NotARealName123 test');
    assert.strictEqual(sentTarget(L), 'NotARealName123');
    assert.strictEqual(sentRawMessage(L), envelope('CHAT', 'test'));
  });

  test('the longer trusted name is preferred when a shorter trusted name is also a prefix of it', () => {
    const L = freshState();
    relay(L, 'add Sophie');
    relay(L, 'add Jane Doe');
    relay(L, 'send Jane Doe hey');
    assert.strictEqual(sentTarget(L), 'Jane Doe', 'must not stop at the shorter "Sophie" match when "Jane Doe" is also trusted');
    assert.strictEqual(sentRawMessage(L), envelope('CHAT', 'hey'));
  });

  test('a two-word trusted name with no message after it is not matched (requires a real message, same as before)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    relay(L, 'send Jane Doe');
    assert.strictEqual(getGlobal(L, '__relaySent', 'string'), undefined, 'no message means nothing should be sent at all');
  });

  test('REGRESSION: /sophierelaydebug is actually registered as a real slash command', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function() return true end',
      'GetTime = function() return 1000000 end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    // The SLASH_ variable's NAME must match its SlashCmdList handler key (SOPHIERELAYDEBUG,
    // not SOPHIERELAYDEBUG) - that's the actual pairing WoW's own slash-command registration
    // keys off, independent of the registered command TEXT (checked separately below). Corrected
    // 2026-12-15: the 2026-12-14 "/sophieqwen -> /sophie" rename pass stripped "QWEN" from this
    // variable's NAME (not just its string value) without also renaming the SlashCmdList handler
    // key to match, which silently broke the real in-game command - caught only by live-testing
    // in WoW itself, not by this test (which had been "fixed" to check the same broken pairing).
    assert.strictEqual(getGlobal(L, 'SLASH_SOPHIERELAYDEBUG1', 'string'), '/sophierelaydebug',
      'the slash command must actually be registered, not just have a SlashCmdList handler with no way to invoke it');
  });

  test('REGRESSION: an incoming relay from a sender name NOT (exactly) on the trusted list now says so plainly instead of silently doing nothing', () => {
    const L = freshState();
    relay(L, 'add Jane Doe'); // trusted list has the real contact, but not the mismatched variant below
    run(L, [
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      // simulate a real CHAT_MSG_WHISPER event from a sender whose name differs only in case from
      // the trusted entry (Lua table keys are case-sensitive, and a realm-suffix strip - the
      // existing short-name fallback - does not fix a case mismatch) - fire the handler the file
      // itself registered
      `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('CHAT', 'hi')}, "jane doe")`,
    ].join('\n'));
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    const joined = getGlobal(L, '__printedJoined', 'string');
    assert.ok(joined.includes('jane doe'), 'must show the real raw sender name so a mismatch is visible, not silent');
    assert.ok(joined.toLowerCase().includes('not'), 'must plainly say the sender is not trusted, not just stay silent');
  });

  test('a trusted sender (exact match) still gets the normal relay message shown, not the not-trusted notice', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('CHAT', 'hi there')}, "Jane Doe")`,
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), "Jane Doe's Sophie: hi there");
  });

  test('NEW (2026-12-13): /sophierelay sendparty broadcasts over PARTY when grouped (not solo, not raid)', () => {
    const L = freshState();
    relay(L, 'sendparty hello group');
    const channel = (() => { run(L, '_RELAY_CHANNEL = __relaySent and __relaySent.channel or nil'); return getGlobal(L, '_RELAY_CHANNEL', 'string'); })();
    assert.strictEqual(channel, 'PARTY');
    assert.strictEqual(sentRawMessage(L), envelope('CHAT', 'hello group'));
    assert.strictEqual(sentTarget(L), undefined, 'a party broadcast has no single target name, unlike send');
  });

  test('NEW (2026-12-13): sendparty uses RAID instead of PARTY when actually in a raid', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function(message, channel) _G.__relaySent = { message = message, channel = channel } return true end',
      'IsInGroup = function() return true end',
      'IsInRaid = function() return true end',
      'GetTime = function() return 1000000 end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    relay(L, 'sendparty hello raid');
    run(L, '_RELAY_CHANNEL = __relaySent and __relaySent.channel or nil');
    assert.strictEqual(getGlobal(L, '_RELAY_CHANNEL', 'string'), 'RAID');
  });

  test('NEW (2026-12-13): sendparty refuses to send at all when not grouped (honest failure, not a silent no-op)', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function(message, channel) _G.__relaySent = { message = message, channel = channel } return true end',
      'IsInGroup = function() return false end',
      'GetTime = function() return 1000000 end',
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    relay(L, 'sendparty hello nobody');
    assert.strictEqual(getGlobal(L, '__relaySent', 'string'), undefined, 'must not send anything when not grouped');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    assert.ok(getGlobal(L, '__printedJoined', 'string').toLowerCase().includes('not in a group'));
  });

  test('NEW (2026-12-13): a relay received over PARTY chat still goes through the same trusted-sender check as whisper', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('CHAT', 'hi from party')}, "Jane Doe")`,
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), "Jane Doe's Sophie: hi from party");
  });

  test('REGRESSION: a plain whisper with no relay tag is ignored entirely (not mistaken for a relay)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      '__relayOnEvent(nil, nil, "hey what are you up to", "Jane Doe")',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), undefined, 'an ordinary whisper must never be treated as a relay');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    assert.strictEqual(getGlobal(L, '__printedJoined', 'string'), '', 'an ordinary whisper must produce no relay-related output at all');
  });

  test('NEW (2026-12-13): ns.RelaySend/ns.RelayRegisterHandler let another feature send/receive its own structured message type', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__gotSender, _G.__gotData = nil, nil',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function(sender, data) __gotSender, __gotData = sender, data end)',
      '_G.__sendOk = ns.RelaySend("Jane Doe", "AHWATCH_FOUND", "Essence of Water|12g 0s 0c")',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__sendOk', 'boolean'), true, 'ns.RelaySend must report success when SendChatMessage itself did not error');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('AHWATCH_FOUND', 'Essence of Water|12g 0s 0c'));
    // Now simulate that exact payload arriving on the OTHER client, as the real CHAT_MSG_WHISPER
    // event would deliver it, and confirm the registered handler (not the built-in CHAT one) fires.
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g 0s 0c')}, "Jane Doe")`);
    assert.strictEqual(getGlobal(L, '__gotSender', 'string'), 'Jane Doe');
    assert.strictEqual(getGlobal(L, '__gotData', 'string'), 'Essence of Water|12g 0s 0c');
  });

  test('NEW (2026-12-13): a structured message from an UNTRUSTED sender still gets the same honest not-trusted notice, not silently dispatched', () => {
    const L = freshState();
    run(L, [
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__gotData = nil',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function(sender, data) __gotData = data end)',
      `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Random Stranger")`,
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__gotData', 'string'), undefined, 'an untrusted sender\'s structured message must never reach the handler');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    assert.ok(getGlobal(L, '__printedJoined', 'string').toLowerCase().includes('not'));
  });

  test('NEW (2026-12-13): ns.RelayRegisterCommand adds a new /sophierelay verb without a new slash command', () => {
    const L = freshState();
    run(L, [
      '_G.__gotRest = nil',
      'ns.RelayRegisterCommand("watchah", function(rest) __gotRest = rest end)',
    ].join('\n'));
    relay(L, 'watchah Jane Doe Essence of Water');
    assert.strictEqual(getGlobal(L, '__gotRest', 'string'), 'Jane Doe Essence of Water');
  });

  test('NEW (2026-12-13): ns.RelayMatchTrustedName matches a trusted TWO-WORD name as one unit (reused by AH-watch style features)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__name, _G.__rest = ns.RelayMatchTrustedName("Jane Doe Essence of Water")',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__name', 'string'), 'Jane Doe');
    assert.strictEqual(getGlobal(L, '__rest', 'string'), 'Essence of Water');
  });

  test('NEW (2026-12-13): ns.RelayTrustedNames/ns.RelayIsTrusted expose the same trust list other features need', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__names = table.concat(ns.RelayTrustedNames(), ",")',
      '_G.__isTrusted = ns.RelayIsTrusted("Jane Doe")',
      '_G.__isNotTrusted = ns.RelayIsTrusted("Random Stranger")',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__names', 'string'), 'Jane Doe');
    assert.strictEqual(getGlobal(L, '__isTrusted', 'boolean'), true);
    assert.strictEqual(getGlobal(L, '__isNotTrusted', 'boolean'), false);
  });

  test('NEW (2026-12-13): ns.RelaySendAny sends over BOTH whisper and party/raid when grouped - a blocked whisper (e.g. a Free Trial account) reports no detectable local error, so trying-then-falling-back can never actually recover', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      '_G.__sent = {}',
      'SendChatMessage = function(message, channel, language, target)',
      '  table.insert(_G.__sent, { message = message, channel = channel, target = target })',
      '  return true',
      'end',
      'IsInGroup = function() return true end',
      'IsInRaid = function() return false end',
      'GetTime = function() return 1000000 end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    run(L, '_G.__ok = ns.RelaySendAny("Jane Doe", "AHWATCH_REQ", "Essence of Water")');
    assert.strictEqual(getGlobal(L, '__ok', 'boolean'), true);
    run(L, [
      '_WHISPER, _PARTY = nil, nil',
      'for _, sent in ipairs(__sent) do',
      '  if sent.channel == "WHISPER" then _WHISPER = sent end',
      '  if sent.channel == "PARTY" then _PARTY = sent end',
      'end',
      '_WHISPER_TARGET = _WHISPER and _WHISPER.target or nil',
      '_WHISPER_MSG = _WHISPER and _WHISPER.message or nil',
      '_PARTY_MSG = _PARTY and _PARTY.message or nil',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_WHISPER_TARGET', 'string'), 'Jane Doe');
    assert.strictEqual(getGlobal(L, '_WHISPER_MSG', 'string'), envelope('AHWATCH_REQ', 'Essence of Water'));
    assert.strictEqual(getGlobal(L, '_PARTY_MSG', 'string'), envelope('AHWATCH_REQ', 'Essence of Water'), 'must ALSO reach the group, not just attempt the whisper');
  });

  test('REGRESSION (live bug, 2026-12-13): when ns.RelaySendAny genuinely fails (both channels), it returns a real reason STRING, not a bare boolean printed as the literal text "false"', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      // simulate SendChatMessage itself erroring on every call (e.g. chat not ready yet) so BOTH
      // the whisper and the party pcall come back false - this is the exact shape that used to
      // print "false" straight to the player instead of an actionable message.
      'SendChatMessage = function() error("chat system not ready") end',
      'IsInGroup = function() return true end',
      'IsInRaid = function() return false end',
      'GetTime = function() return 1000000 end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    run(L, '_G.__ok, _G.__reason = ns.RelaySendAny("Jane Doe", "AHWATCH_REQ", "Essence of Water")');
    assert.strictEqual(getGlobal(L, '__ok', 'boolean'), false);
    const reason = getGlobal(L, '__reason', 'string');
    assert.strictEqual(typeof reason, 'string', 'the reason must be a real string, never a bare boolean');
    assert.notStrictEqual(reason, 'false', 'must never surface the literal text "false" to the player');
    assert.ok(reason.toLowerCase().includes('fail'), 'should actually explain what went wrong');
  });

  test('NEW (2026-12-13, spotted during laptop deploy review): a trusted sender\'s message with an UNRECOGNIZED type says so plainly instead of vanishing with no trace', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
      // an older v3/v4-build sender's untyped message, or any genuinely unknown type
      `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('SOMETHING_UNKNOWN', 'hello')}, "Jane Doe")`,
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), undefined, 'an unrecognized type must not be shown as if it were a normal CHAT message');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    const joined = getGlobal(L, '__printedJoined', 'string');
    assert.ok(joined.includes('Jane Doe'), 'must show the real sender, same honesty as the not-trusted case');
    assert.ok(joined.toLowerCase().includes('unrecognized'), 'must say plainly that the type was not recognized, not stay silent');
  });

  test('REGRESSION (live bug, 2026-12-13): ns.RelaySendAny\'s own party/raid broadcast echoing back to the sender is ignored, not shown as "not trusted" (you are never on your own trusted list)', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function(self, name, handler) if name == "OnEvent" then _G.__relayOnEvent = handler end end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function() return true end',
      'UnitName = function() return "Alex Testrealm" end', // the player's OWN name
      'GetTime = function() return 1000000 end',
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    // WoW fires CHAT_MSG_PARTY for the sender's OWN message too - simulate exactly that: the local
    // player's own name shows up as "sender" on an incoming event, as a party broadcast echoes back.
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Mining Pick')}, "Alex Testrealm")`);
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), undefined, 'a self-echo must never be shown as a normal relay');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    const joined = getGlobal(L, '__printedJoined', 'string');
    assert.strictEqual(joined, '', 'a self-echo must be silently ignored, not shown as "not trusted" (confusing - you can never be on your own trusted list)');
  });

  test('REGRESSION (live bug, 2026-12-13, 2nd round): a self-echo is still caught by GUID even when UnitName/UnitFullName truncate a two-word name to its first word only (reproduced live on a Free Trial account - "Jane Doe" reported back as just "Sophie")', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function(self, name, handler) if name == "OnEvent" then _G.__relayOnEvent = handler end end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function() return true end',
      // Simulates the real live bug: this account's name APIs truncate "Jane Doe" to "Sophie".
      'UnitName = function() return "Sophie" end',
      'UnitFullName = function() return "Sophie" end',
      'UnitGUID = function() return "Player-1-00000SOPHIE" end',
      'GetTime = function() return 1000000 end',
      '_G.__printed = {}',
      'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    // The real two-word sender name "Jane Doe" comes through as usual, but now with the matching
    // GUID as the event's 12th arg (positions 5-11 are the unused languageName/channelName/etc.).
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Mining Pick')}, "Jane Doe", nil, nil, nil, nil, nil, nil, nil, nil, "Player-1-00000SOPHIE")`);
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), undefined, 'a self-echo must never be shown as a normal relay, even when the name check alone would miss it');
    run(L, '__printedJoined = table.concat(__printed, " | ")');
    assert.strictEqual(getGlobal(L, '__printedJoined', 'string'), '', 'GUID match must suppress this even though UnitName/UnitFullName are truncated and would not match "Jane Doe"');
  });

  test('a relay from a DIFFERENT player sharing a GUID-less event still dispatches normally when trusted (self-check via GUID does not over-match when no guid is sent)', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function(self, name, handler) if name == "OnEvent" then _G.__relayOnEvent = handler end end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function() return true end',
      'UnitName = function() return "Sophie" end',
      'UnitFullName = function() return "Sophie" end',
      'UnitGUID = function() return "Player-1-00000SOPHIE" end',
      'GetTime = function() return 1000000 end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    run(L, 'SlashCmdList.SOPHIERELAY("add Jane Doe")');
    // A genuinely different player, different GUID, no realm suffix - must still dispatch normally.
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('CHAT', 'hi')}, "Jane Doe", nil, nil, nil, nil, nil, nil, nil, nil, "Player-1-DIFFERENTGUID")`);
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), "Jane Doe's Sophie: hi", 'a real trusted sender with a different GUID must still dispatch normally');
  });

  test('a relay from a DIFFERENT player with the same short name as nobody in particular still dispatches normally (self-check does not over-match)', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function(self, name, handler) if name == "OnEvent" then _G.__relayOnEvent = handler end end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      'SendChatMessage = function() return true end',
      'UnitName = function() return "Alex Testrealm" end',
      'GetTime = function() return 1000000 end',
      '_G.__toasted = nil',
      'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    run(L, 'SlashCmdList.SOPHIERELAY("add Jane Doe")');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('CHAT', 'hi')}, "Jane Doe")`);
    assert.strictEqual(getGlobal(L, '__toasted', 'string'), "Jane Doe's Sophie: hi", 'a real trusted sender must still dispatch normally');
  });

  test('NEW (2026-12-13): the SAME (sender, msgType, data) arriving twice within a few seconds (e.g. whisper + party both landing from ns.RelaySendAny) is only dispatched ONCE', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__calls = 0',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function() __calls = __calls + 1 end)',
    ].join('\n'));
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`); // whisper arrives
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`); // party arrives moments later
    run(L, '_CALLS = __calls');
    assert.strictEqual(getGlobal(L, '_CALLS', 'number'), 1, 'the duplicate delivery must be swallowed, not handled twice');
  });

  test('REGRESSION (live bug, 2026-12-13): the dedupe also catches a duplicate whose sender name differs only by a "-Realm" suffix (whisper vs. party can report the sender differently)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__calls = 0',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function() __calls = __calls + 1 end)',
    ].join('\n'));
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe-SomeRealm")`); // whisper, with realm suffix
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`); // party, without
    run(L, '_CALLS = __calls');
    assert.strictEqual(getGlobal(L, '_CALLS', 'number'), 1, 'must recognize these as the same duplicate delivery despite the sender-name formatting difference');
  });

  test('NEW (2026-12-13): a DIFFERENT message right after is still dispatched (dedupe is per-message, not a blanket cooldown)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__calls = 0',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function() __calls = __calls + 1 end)',
    ].join('\n'));
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`);
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Linen Cloth|1g')}, "Jane Doe")`); // different data
    run(L, '_CALLS = __calls');
    assert.strictEqual(getGlobal(L, '_CALLS', 'number'), 2, 'a genuinely different message must not be swallowed by the dedupe window');
  });

  test('NEW (2026-12-13): the SAME message arriving again AFTER the dedupe window has passed is dispatched again (not a permanent one-shot)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, [
      '_G.__calls = 0',
      'ns.RelayRegisterHandler("AHWATCH_FOUND", function() __calls = __calls + 1 end)',
    ].join('\n'));
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`);
    run(L, 'time = function() return 5000000 + 10 end'); // well past the 5s dedupe window
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water|12g')}, "Jane Doe")`);
    run(L, '_CALLS = __calls');
    assert.strictEqual(getGlobal(L, '_CALLS', 'number'), 2, 'a real second notification later must not be swallowed forever');
  });

  test('NEW (2026-12-13): ns.RelaySendAny sends whisper-only when not grouped (no spurious party broadcast)', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
      'SophieDB = {}',
      'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
      'ChatFrame_AddMessageEventFilter = function() end',
      '_G.__sent = {}',
      'SendChatMessage = function(message, channel, language, target)',
      '  table.insert(_G.__sent, { message = message, channel = channel, target = target })',
      '  return true',
      'end',
      'IsInGroup = function() return false end',
      'GetTime = function() return 1000000 end',
    ].join('\n'));
    loadAddonFiles(L, ['SophieRelay.lua']);
    run(L, 'ns.RelaySendAny("Jane Doe", "AHWATCH_REQ", "Essence of Water")');
    run(L, '_COUNT = #__sent');
    assert.strictEqual(getGlobal(L, '_COUNT', 'number'), 1, 'must not broadcast to a group that does not exist');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
