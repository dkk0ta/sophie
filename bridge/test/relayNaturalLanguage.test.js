'use strict';
// relayNaturalLanguage.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// natural-language relay trigger: without it, a plain sentence like "tell my friend Jane Doe
// hello!" is swallowed as ordinary AI chat instead of actually relaying.
// NaturalLanguageCommand.lua's tryRelaySend lets a plain sentence like "tell Jane Doe hello"
// or "send Bob gg" actually fire ns.RelaySendAnyWithFeedback, matched against the player's own
// trusted-contacts list (ns.RelayMatchTrustedNameStrict) so a name never has to be guessed out of
// free text with no quoting to mark its boundary.
//
// The strict matcher (as opposed to ns.RelayMatchTrustedName, which /sophierelay send uses and
// which falls back to a blind single-word split) is the important real bug this test catches: an
// early draft of this feature used the non-strict matcher, which would have turned "tell me our
// story" into an attempt to whisper a nonexistent player named "me".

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
    'SlashCmdList = SlashCmdList or {}',
    '_G.__whereAmICalled = false',
    '_G.__relayTargetOut = ""',
    '_G.__relayMessageOut = ""',
    'SlashCmdList.SOPHIEWHEREAMI = function() _G.__whereAmICalled = true end',
    'UIParent = UIParent or {}',
    'UnitClass = function() return nil, nil end',
    'ns.EnrichQuestQuestion = ns.EnrichQuestQuestion or function(q) return q end',
    'CreateFrame = function() return {',
    '  RegisterEvent = function() end,',
    '  SetScript = function() end,',
    '  SetOwner = function() end, SetHyperlink = function() end,',
    '  ClearLines = function() end, NumLines = function() return 0 end,',
    '} end',
    'ChatFrame_AddMessageEventFilter = function() end',
    // Every WHISPER/PARTY/RAID send this test cares about lands here - captured as plain strings
    // (never left nil) so getGlobal(..., "string") always has something real to compare against.
    'SendChatMessage = function(message, channel, language, target)',
    '  _G.__relayTargetOut = target or ""',
    '  _G.__relayMessageOut = message or ""',
    '  return true',
    'end',
    'IsInGroup = function() return false end',
    'IsInRaid = function() return false end',
    'GetTime = function() return 1000000 end',
    'time = function() return 5000000 end',
  ].join('\n'));
  loadAddonFiles(L, ['SophieRelay.lua', 'NaturalLanguageCommand.lua']);
  return L;
}

function addTrusted(L, name) {
  run(L, `SlashCmdList.SOPHIERELAY(${JSON.stringify('add ' + name)})`);
}

function resetCapture(L) {
  run(L, '_G.__relayTargetOut = ""\n_G.__relayMessageOut = ""\n_G.__whereAmICalled = false');
}

function handled(L, question) {
  resetCapture(L);
  run(L, `_HANDLED = ns.TryLocalCommand(${JSON.stringify(question)})`);
  return getGlobal(L, '_HANDLED', 'boolean');
}

function sentTarget(L) { return getGlobal(L, '__relayTargetOut', 'string'); }
function sentMessage(L) { return getGlobal(L, '__relayMessageOut', 'string'); }

function main() {
  test('REAL LIVE CASE: "tell my friend Jane Doe Hello!" actually relays to the trusted contact', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    const result = handled(L, 'tell my friend Jane Doe Hello!');
    assert.strictEqual(result, true, 'must be caught locally');
    assert.strictEqual(sentTarget(L), 'Jane Doe', 'must whisper the real two-word trusted name, not a mangled piece of it');
    assert.match(sentMessage(L), /Hello!$/, 'the real message text must survive to the end of the payload');
  });

  test('"send Bob gg" relays a short message to a one-word trusted contact', () => {
    const L = freshState();
    addTrusted(L, 'Bob');
    const result = handled(L, 'send Bob gg');
    assert.strictEqual(result, true);
    assert.strictEqual(sentTarget(L), 'Bob');
    assert.match(sentMessage(L), /gg$/);
  });

  test('REGRESSION GUARD: "tell me our story" is NOT hijacked into relaying to a fake player "me"', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    handled(L, 'tell me our story');
    // Whatever happens to this phrase (falls through to the AI, or some other local action catches
    // it) - a whisper to a guessed, non-trusted "me" must never happen.
    assert.strictEqual(sentTarget(L), '', 'must never whisper a guessed, non-trusted "name"');
  });

  test('mentioning a trusted name with no trigger verb does not relay anything', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    handled(L, 'Jane Doe is a funny name for a spirit guide');
    assert.strictEqual(sentTarget(L), '', 'no verb before the name - must not relay');
  });

  test('a trigger verb with no trusted name anywhere falls through normally (no relay, no crash)', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    assert.doesNotThrow(() => handled(L, 'tell me a joke'));
    assert.strictEqual(sentTarget(L), '');
  });

  test('REGRESSION (laptop code review, 2026-12-14): a lowercase-typed name still matches a trusted contact stored with different casing', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    const result = handled(L, 'tell jane doe hello');
    assert.strictEqual(result, true, 'ordinary lowercase typing must still match the trusted contact');
    assert.strictEqual(sentTarget(L), 'Jane Doe', 'must whisper the REAL stored-case name, not the lowercase typed text');
    assert.match(sentMessage(L), /hello$/);
  });

  test('REGRESSION (laptop code review, 2026-12-14): an earlier false verb match ("essay" containing "say") does not block a real, later verb', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    const result = handled(L, 'after my essay, tell Jane Doe hi');
    assert.strictEqual(result, true, 'the real "tell" later in the sentence must still be found and used');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.match(sentMessage(L), /hi$/);
  });

  test('REGRESSION (laptop code review, 2026-12-14): word-boundary false positives ("sender", "telling", "says") near a trusted name do not misfire', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    // None of these should relay anything - "sender"/"telling"/"says" are not the verbs "send"/
    // "tell"/"say", and none of them is immediately followed by the trusted name with real text.
    handled(L, 'the sender of this message is a mystery, Jane Doe');
    assert.strictEqual(sentTarget(L), '', '"sender" must not be treated as the verb "send"');
    handled(L, 'telling stories about Jane Doe is fun');
    assert.strictEqual(sentTarget(L), '', '"telling" must not be treated as the verb "tell"');
  });

  test('"where am i" still routes correctly after the relay matcher is checked first', () => {
    const L = freshState();
    addTrusted(L, 'Jane Doe');
    const result = handled(L, 'where am i');
    assert.strictEqual(result, true);
    assert.strictEqual(getGlobal(L, '__whereAmICalled', 'boolean'), true);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
