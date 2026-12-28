'use strict';
// whereAmIRouting.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the live bug
// reported 2026-12-12 (confirmed via bridge.log): the user asked, via voice dictation, "sophie
// where I am right?" - WHEREAMI's exact ACTIONS pattern is only "where am i" (fixed word order),
// which this phrasing's "where I am" does not contain, so it fell through to a plain, completely
// ungrounded AI ask. The model invented a fake place, "the Ashen Valley, near the Eastern
// Plaguelands" - no such zone exists anywhere in this project's real data. Same "NL pattern too
// narrow" bug class as several earlier fixes this session.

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
    'SlashCmdList = SlashCmdList or {}',
    '_G.__whereAmICalled = false',
    'SlashCmdList.SOPHIEWHEREAMI = function() _G.__whereAmICalled = true end',
    'UIParent = UIParent or {}',
    'CreateFrame = function() return { SetOwner = function() end, SetHyperlink = function() end, '
    + 'ClearLines = function() end, NumLines = function() return 0 end } end',
    'UnitClass = function() return nil, nil end',
    'ns.EnrichQuestQuestion = ns.EnrichQuestQuestion or function(q) return q end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function handled(L, question) {
  run(L, `_G.__whereAmICalled = false
_HANDLED = ns.TryLocalCommand(${JSON.stringify(question)})`);
  return { handled: getGlobal(L, '_HANDLED', 'boolean'), called: getGlobal(L, '__whereAmICalled', 'boolean') };
}

function main() {
  test('REGRESSION (the exact live bug, via voice dictation): "sophie where I am right?" routes to the real location command', () => {
    const L = freshState();
    const result = handled(L, 'sophie where I am right?');
    assert.strictEqual(result.handled, true, 'must be caught locally, never fall through to the AI');
    assert.strictEqual(result.called, true, 'must call the real SOPHIEWHEREAMI, never invent a location');
  });

  test('the original exact phrasing "where am i" still works as before', () => {
    const L = freshState();
    const result = handled(L, 'where am i');
    assert.strictEqual(result.handled, true);
    assert.strictEqual(result.called, true);
  });

  test('"do you know where i am" also routes correctly', () => {
    const L = freshState();
    const result = handled(L, 'do you know where i am');
    assert.strictEqual(result.handled, true);
    assert.strictEqual(result.called, true);
  });

  test('an unrelated question containing neither "where" nor "am i"/"i am" is NOT handled locally', () => {
    const L = freshState();
    const result = handled(L, 'how are you doing today');
    assert.strictEqual(result.handled, false, 'an unrelated question must still fall through to the AI as before');
    assert.strictEqual(result.called, false);
  });

  // REGRESSION (real bug found 2026-12-14, release-hardening code review, before this ever shipped
  // live): the fallback match above had no proximity constraint between "where" and "am i"/"i am" -
  // it fired on ANY sentence containing both words anywhere, for any unrelated reason, silently
  // redirecting an unrelated question to the player's own coordinates instead of ever reaching the
  // AI. Fixed with a <=12-character proximity check between the two matches.
  test('REGRESSION: "I am not sure where the quest giver is" is NOT falsely routed (words far apart, unrelated)', () => {
    const L = freshState();
    const result = handled(L, 'I am not sure where the quest giver is');
    assert.strictEqual(result.handled, false, 'must fall through to the AI, not silently misroute');
    assert.strictEqual(result.called, false);
  });

  test('REGRESSION: "I am ready, where should we raid tonight" is NOT falsely routed', () => {
    const L = freshState();
    const result = handled(L, 'I am ready, where should we raid tonight');
    assert.strictEqual(result.handled, false);
    assert.strictEqual(result.called, false);
  });

  test('the proximity fix does not break the real close-together phrasings', () => {
    const L = freshState();
    assert.strictEqual(handled(L, 'sophie where I am right?').called, true);
    assert.strictEqual(handled(L, 'do you know where i am').called, true);
    assert.strictEqual(handled(L, 'where am i').called, true);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
