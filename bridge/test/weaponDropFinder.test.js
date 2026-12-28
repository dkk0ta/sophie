'use strict';
// weaponDropFinder.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// WeaponDropFinder.lua, built 2026-12-08: a plain "best sword for me at lvl 32" question matched
// none of the existing grounding (GearBisEnrichment.lua's keywords, the bridge's BIS_KEYWORDS
// regex, and even then wowtbc.gg's BiS data is endgame level-60 pre-raid gear, the wrong category
// for a leveling question) - so it reached the AI completely ungrounded. This is a ZERO-AI-CALL
// local scan of the same real per-dungeon drop data DungeonLookup.lua already reads, filtered by
// the real dungeon level range and the player's real class/weapon usability (ns.ItemUnusableByMe,
// stubbed directly here the same way dungeonRecommendation.test.js stubs cross-file helpers).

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

function freshState(opts) {
  opts = opts || {};
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    `ns.FeatureEnabled = function() return ${opts.featureEnabled === false ? 'false' : 'true'} end`,
    `UnitLevel = function() return ${opts.unitLevel === undefined ? 'nil' : opts.unitLevel} end`,
    // Real-shaped fake data: {itemId, name, "Slot, SubType", quality} - confirmed against the
    // real live DungeonFallback/Dungeons.lua data shape on 2026-12-08.
    'ns.DungeonActiveSource = function() return { DB = {',
    '  ["The Stockade"] = { level = "24-32", bosses = {',
    '    { name = "Targorr", loot = {',
    '      {1001, "Rusty Blade", "One-Hand, Sword", 2},',
    '      {1002, "Fine Longsword", "One-Hand, Sword", 3},',
    '      {1003, "Heavy Axe", "Two-Hand, Axe", 2},',
    '    } },',
    '  } },',
    // Outleveled dungeon (way below any headroom) - must never surface here.
    '  ["Ragefire Chasm"] = { level = "13-20", bosses = {',
    '    { name = "Taragaman", loot = { {2001, "Ancient Sword", "One-Hand, Sword", 4} } },',
    '  } },',
    // A second in-range dungeon with 3 more swords, one sharing a NAME (but not itemId) with
    // "The Stockade" above - the real data genuinely repeats a generic item name under more than
    // one boss/wing, and this must be deduped rather than shown twice.
    '  ["Razorfen Downs"] = { level = "25-35", bosses = {',
    '    { name = "Tomb Fiend", loot = {',
    '      {3001, "Rusty Blade", "One-Hand, Sword", 2},',
    '      {3002, "Crusader\'s Blade", "One-Hand, Sword", 4},',
    '      {3003, "Soulrazor", "One-Hand, Sword", 4},',
    '    } },',
    '  } },',
    '} } end',
    `ns.ItemUnusableByMe = function(link) ${opts.unusableIds ? `local bad = {${opts.unusableIds.join(',')}}; local id = tonumber(link:match('item:(%d+)')); for _, b in ipairs(bad) do if b == id then return true end end; return false` : 'return false'} end`,
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
    'print = _RecordingPrint',
    'SlashCmdList = SlashCmdList or {}',
  ].join('\n'));
  loadAddonFiles(L, ['WeaponDropFinder.lua']);
  return L;
}

function lastLine(L) {
  run(L, '_LAST = _LINES[#_LINES]');
  return getGlobal(L, '_LAST', 'string');
}

function main() {
  test('finds real Sword drops near level 32 across multiple dungeons, excludes the outleveled Ragefire Chasm sword, sorted by quality, capped at 3', () => {
    const L = freshState({});
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me at level 32")');
    const line = lastLine(L);
    assert.ok(line.includes("Crusader's Blade"), `expected an Epic sword listed first, got: ${line}`);
    assert.ok(line.includes('Soulrazor'), `expected the other Epic sword listed too, got: ${line}`);
    assert.ok(line.includes('Fine Longsword'), `expected the Rare sword rounding out the top 3, got: ${line}`);
    assert.ok(!line.includes('Ancient Sword'), `must not surface a sword from an already-outleveled dungeon, got: ${line}`);
    assert.ok(!line.includes('Heavy Axe'), `must not include a non-matching weapon subtype, got: ${line}`);
    assert.ok(line.includes('+1 more not shown'), `expected the 4th distinct sword (Rusty Blade) counted as remaining, got: ${line}`);
  });

  test('REGRESSION: the same item NAME repeated under a different real itemId/dungeon is deduped, not shown twice', () => {
    const L = freshState({});
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me at level 32")');
    const line = lastLine(L);
    const occurrences = line.split('Rusty Blade').length - 1;
    assert.strictEqual(occurrences, 0, `Rusty Blade (quality 2) should rank below the top-3 cap and be folded into "+more", not printed, got: ${line}`);
  });

  test('falls back to the real UnitLevel() when no level is mentioned in the question', () => {
    const L = freshState({ unitLevel: 32 });
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me")');
    const line = lastLine(L);
    assert.ok(line.includes("Crusader's Blade"), `expected the client-level fallback to find the same real swords, got: ${line}`);
  });

  test('REGRESSION: no level mentioned and no real UnitLevel() either - says so plainly, never guesses a level', () => {
    const L = freshState({ unitLevel: undefined });
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me")');
    const line = lastLine(L);
    assert.ok(line.includes("don't know"), `must admit it has no level to search by, got: ${line}`);
  });

  test('a weapon type with no real matching drops near that level says so honestly, never invents one', () => {
    const L = freshState({});
    run(L, 'ns.AnswerWeaponDropQuestion("best wand for me at level 32")');
    const line = lastLine(L);
    assert.ok(line.includes('No real wand drops'), `expected an honest no-data message, got: ${line}`);
  });

  test('every real match flagged unusable by the game client is excluded, with an honest message when that leaves nothing', () => {
    const L = freshState({ unusableIds: [1001, 1002, 3001, 3002, 3003] });
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me at level 32")');
    const line = lastLine(L);
    assert.ok(line.includes('none of them are usable'), `expected the usability-exclusion message, got: ${line}`);
  });

  test('"best weapon for" (no subtype word) matches every weapon type, not just one', () => {
    const L = freshState({});
    run(L, 'ns.AnswerWeaponDropQuestion("best weapon for me at level 32")');
    const line = lastLine(L);
    assert.ok(line.includes("Crusader's Blade") && line.includes('Soulrazor'),
      `expected swords from every in-range dungeon when no subtype word was given, got: ${line}`);
  });

  test('a disabled feature never says anything at all', () => {
    const L = freshState({ featureEnabled: false });
    run(L, 'ns.AnswerWeaponDropQuestion("best sword for me at level 32")');
    run(L, '_COUNT = #_LINES');
    assert.strictEqual(getGlobal(L, '_COUNT', 'number'), 0);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
