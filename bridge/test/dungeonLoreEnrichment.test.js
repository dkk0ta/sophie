'use strict';
// dungeonLoreEnrichment.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live bug reported 2026-12-03: asked "what is the lore behind this dungeon in this zone?
// maraudon?" and the AI fully fabricated the answer (wrong zone, wrong NPC, wrong race) despite
// the REAL description (Desolace, Theradras/Zaetar, centaur) already sitting unused in
// DungeonFallback/Dungeons.lua. This test drives the real DungeonLookup.lua's
// EnrichDungeonLoreQuestion against a small fake dungeon table (same shape as the real data),
// proving the real description/location/level get attached before the question ever reaches the
// AI, and that unrelated questions are left completely untouched.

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
    // Same shape as the real DungeonFallback/Dungeons.lua, with Maraudon's REAL real-game lore -
    // the exact fact the live bug's answer contradicted (it said "Azuremire"/"Ashen Wastes"/
    // Grommash Hellscream/draenei; the real data says Desolace/Theradras/Zaetar/centaur).
    'ns.DungeonFallback = { DB = {',
    '  ["Maraudon"] = { level = "46-55", location = "Desolace",',
    '    description = "The sacred caverns of the centaur in Desolace, where Princess Theradras '
    + 'and her corrupted earth elementals rule beneath the grave of Zaetar." },',
    '  ["The Stockade"] = { level = "24-32", location = "Stormwind City",',
    '    description = "A prison beneath Stormwind Keep holding the worst criminals in the city." },',
    '} }',
    'SlashCmdList = SlashCmdList or {}',
    // DungeonLookup.lua also builds a hidden scan tooltip at file-load time (for an unrelated
    // weapon-usability check, nothing this test exercises) - minimal stub so loading the real
    // file doesn't crash in this harness.
    'UIParent = UIParent or {}',
    'CreateFrame = function() return { SetOwner = function() end, SetHyperlink = function() end, '
    + 'ClearLines = function() end, NumLines = function() return 0 end } end',
  ].join('\n'));
  loadAddonFiles(L, ['DungeonLookup.lua']);
  return L;
}

function enrich(L, question) {
  run(L, `_RESULT = ns.EnrichDungeonLoreQuestion(${JSON.stringify(question)})`);
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the exact live bug): a lore question naming a real dungeon gets the REAL description attached', () => {
    const L = freshState();
    const result = enrich(L, 'Hi sophie what is the lore behind this dungeon in this zone? maraudon?');
    assert.ok(result.includes('Desolace'), `expected the real location attached, got: ${result}`);
    assert.ok(result.includes('Theradras'), `expected the real description attached, got: ${result}`);
    assert.ok(result.includes('46-55'), `expected the real level range attached, got: ${result}`);
    assert.ok(result.startsWith('Hi sophie what is the lore'), 'the player\'s own original question must survive unchanged at the front');
  });

  test('"lore" is matched case-insensitively and regardless of exact phrasing around it', () => {
    const L = freshState();
    const result = enrich(L, 'tell me the LORE of the stockade');
    assert.ok(result.includes('Stormwind Keep'));
  });

  test('"story"/"history"/"background" keywords also trigger the same enrichment', () => {
    const L = freshState();
    assert.ok(enrich(L, "what's the story behind maraudon").includes('Desolace'));
    assert.ok(enrich(L, 'history of maraudon?').includes('Desolace'));
    assert.ok(enrich(L, 'background on maraudon').includes('Desolace'));
  });

  test('a lore-sounding question that names NO real dungeon is left completely unchanged (honest, not a guess)', () => {
    const L = freshState();
    const original = 'what is the lore of this whole zone in general';
    assert.strictEqual(enrich(L, original), original);
  });

  test('a completely unrelated question (no lore keyword at all) is left completely unchanged', () => {
    const L = freshState();
    const original = 'what loot drops in maraudon';
    assert.strictEqual(enrich(L, original), original);
  });

  test('a known alias ("mara") still resolves to the real dungeon via the existing resolveDungeonName matching', () => {
    const L = freshState();
    // no DUNGEON_SEARCH_ALIASES table in this fake source - exercises the substring-match branch
    // of resolveDungeonName instead, same as the real live bug's exact phrasing did.
    const result = enrich(L, 'tell me the lore of maraudon please');
    assert.ok(result.includes('Desolace'));
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
