'use strict';
// raidLootLookup.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the content
// update (2026-12-12) that added Barrow Deeps and Hyjal Summit and gave Onyxia's Lair its first
// real loot table. DungeonFallback/Raids.lua (FDJ.RAID_DB) is a new, deliberately SEPARATE table
// from FDJ.DB (5-man dungeons) - this proves DungeonLookup.lua's new raid fallback answers both
// single-boss and whole-raid loot questions from it, that an ordinary 5-man question is
// completely unaffected, and that a raid with no real source data for a boss says so honestly
// instead of inventing loot. Raids.lua itself was re-ported again 2026-12-28 against a live
// addon data update; see that file's own header for what changed.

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
    // A small ordinary 5-man table, same shape DungeonLookup.lua already expects, to prove the
    // new raid branch never interferes with this existing path.
    'ns.DungeonFallback = { DB = {',
    '  ["Maraudon"] = { level = "46-55", bosses = { { name = "Celebras the Cursed", loot = {',
    '    {1, "Fake Maraudon Item", "Trinket", 4},',
    '  } } } },',
    '} }',
    'SlashCmdList = SlashCmdList or {}',
    'UIParent = UIParent or {}',
    'CreateFrame = function() return { SetOwner = function() end, SetHyperlink = function() end, '
    + 'ClearLines = function() end, NumLines = function() return 0 end } end',
    'UnitClass = function() return nil, nil end',
  ].join('\n'));
  // The real Raids.lua, loaded straight from the addon folder - proves the real ported data
  // parses and resolves correctly, not just a hand-written fake.
  loadAddonFiles(L, [require('path').join('DungeonFallback', 'Raids.lua'), 'DungeonLookup.lua']);
  return L;
}

// AnswerDungeonLoot is called with just the NAME fragment, same as real live use -
// NaturalLanguageCommand.lua's "what drops off"/"loot in" triggers already strip the trigger
// phrase before handing the remainder here (see NaturalLanguageCommand.lua line ~287); it never
// receives the whole original question.
function ask(L, name) {
  run(L, `_SAID = nil
ns.ShowToast = function(_, message) _SAID = message end
ns.AnswerDungeonLoot(${JSON.stringify(name)})`);
  return getGlobal(L, '_SAID', 'string');
}

function main() {
  test('a real Barrow Deeps boss by name gets its real loot, tagged as offline raid data', () => {
    const L = freshState();
    const said = ask(L, 'Chillhowl');
    assert.ok(said.includes("Eskhandar's Pelt"), `expected real Chillhowl loot, got: ${said}`);
    assert.ok(said.includes('offline raid data'), `expected the offline-raid tag, got: ${said}`);
  });

  test('a real Hyjal Summit boss by name gets its real loot', () => {
    const L = freshState();
    const said = ask(L, 'Gharalis the Abyssal');
    assert.ok(said.includes('Abysswalker Greathammer'), said);
  });

  test('Onyxia gets its real loot', () => {
    const L = freshState();
    assert.ok(ask(L, 'onyxia').includes("Vis'kag the Bloodletter"));
  });

  test('a whole-raid query lists real boss names, not loot, and tags offline raid data', () => {
    const L = freshState();
    const said = ask(L, 'hyjal summit');
    assert.ok(said.includes('Bandalar'), said);
    assert.ok(said.includes('Nythus the Dreambound'), said);
    assert.ok(said.includes('offline raid data'), said);
    assert.ok(!said.includes('Trash Drops'), 'the internal "Trash Drops" divider must never be listed as a real boss name');
  });

  test('raid aliases ("hyjal", "onyxia lair") still resolve the whole-raid query', () => {
    const L = freshState();
    assert.ok(ask(L, 'hyjal').includes('Bandalar'));
    assert.ok(ask(L, "onyxia lair").includes('Onyxia'));
  });

  test('HONESTY: a boss with genuinely no loot data yet says so, never invents an item', () => {
    // The 2026-12-28 re-port (see Raids.lua's own header) closed the real gap this test used to
    // exercise - "Sonya Darkhallow" (and the other two Barrow Deeps bosses once marked TBD) now
    // has real loot in the live data, same as every other boss. The honesty path itself still
    // needs coverage, so this injects a synthetic still-TBD boss onto the real, already-loaded
    // raid table rather than asserting against a gap that no longer exists.
    const L = freshState();
    run(L, 'table.insert(ns.DungeonFallback.RAID_DB["Barrow Deeps"].bosses, '
      + '{ name = "Totally New TBD Boss", loot = {} })');
    const said = ask(L, 'Totally New TBD Boss');
    assert.ok(said.includes('no listed loot'), `must say honestly there's no data, got: ${said}`);
  });

  test('an ordinary 5-man dungeon/boss question is completely unaffected by the new raid table', () => {
    const L = freshState();
    const said = ask(L, 'celebras the cursed');
    assert.ok(said.includes('Fake Maraudon Item'), said);
    assert.ok(!said.includes('offline raid data'), 'a real 5-man answer must never carry the raid tag');
  });

  test('a genuinely unrecognized name still gets the honest "don\'t recognize" answer, not a crash', () => {
    const L = freshState();
    const said = ask(L, 'the tooth fairy');
    assert.ok(said.includes("recognize"), said);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
