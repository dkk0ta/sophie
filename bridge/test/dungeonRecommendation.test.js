'use strict';
// dungeonRecommendation.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live bug reported 2026-12-01: asking "what dungeon should I do" got an ungrounded free-text AI
// answer that recommended The Stockade (really level 24-32) to a level-48 character. Root cause:
// bridge/src/wowtbc/ground.js only grounds a question when a SPECIFIC dungeon name is already
// present in it - there was no local, level-aware answer path at all. This test drives the real
// DungeonRecommendation.lua against a small fake dungeon table (same shape as the real
// DungeonFallback/Dungeons.lua) with a stubbed UnitLevel, proving the fix actually excludes a
// level-mismatched dungeon and recommends the right one(s).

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

function freshState(playerLevel) {
  const state = createState();
  state.level = playerLevel;
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    // Minimal fake dungeon table, same shape as the real DungeonFallback/Dungeons.lua: top-level
    // DB[name].level is always an "A-B" string. Deliberately includes the EXACT live-reported
    // mismatch - The Stockade really is level 24-32, not a match for a level-48 player.
    'ns.DungeonFallback = { DB = {',
    '  ["The Stockade"] = { level = "24-32", location = "Stormwind City" },',
    '  ["Blackrock Depths"] = { level = "48-58", location = "Blackrock Mountain" },',
    '  ["Scholomance"] = { level = "55-60", location = "Western Plaguelands" },',
    '} }',
    'ns.DungeonActiveSource = function() return ns.DungeonFallback end',
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
    'SlashCmdList = SlashCmdList or {}',
  ].join('\n'));
  loadAddonFiles(L, ['DungeonRecommendation.lua']);
  return L;
}

function lastLine(L) {
  run(L, '_LAST_LINE = _LINES[#_LINES]');
  return getGlobal(L, '_LAST_LINE', 'string');
}

function main() {
  test('REGRESSION (the exact live bug): a level-48 character is NEVER recommended The Stockade (level 24-32), and real matching dungeons are suggested instead', () => {
    const L = freshState(48);
    run(L, 'print = _RecordingPrint'); // say() falls back to plain print() when ns.ShowToast isn't defined
    run(L, 'ns.RecommendDungeonForLevel()');
    const line = lastLine(L);
    assert.ok(!line.includes('Stockade'), `must never recommend The Stockade to a level 48 character, got: ${line}`);
    assert.ok(line.includes('Blackrock Depths'), `expected the real level-48-54-matching dungeon, got: ${line}`);
  });

  test('a level-25 character correctly gets The Stockade recommended (it really is a level-24-32 match)', () => {
    const L = freshState(25);
    run(L, 'print = _RecordingPrint');
    run(L, 'ns.RecommendDungeonForLevel()');
    const line = lastLine(L);
    assert.ok(line.includes('Stockade'), `expected The Stockade for a real level-25 match, got: ${line}`);
    assert.ok(line.includes('24-32'), `expected the real level range quoted, got: ${line}`);
    assert.ok(!line.includes('Scholomance'), `must not recommend a level-55-60 dungeon to a level-25 character, got: ${line}`);
  });

  test('a level with no matching dungeon in the data gives an honest "nothing on record" answer, never a guess', () => {
    const L = freshState(1); // below every entry's range in this small fake table
    run(L, 'print = _RecordingPrint');
    run(L, 'ns.RecommendDungeonForLevel()');
    const line = lastLine(L);
    assert.ok(line.toLowerCase().includes("don't have a real dungeon on record"), `expected an honest no-match message, got: ${line}`);
  });

  test('multiple real matches at the same level are all listed, sorted by their starting level', () => {
    const L = freshState(56); // matches both Blackrock Depths (48-58) and Scholomance (55-60)
    run(L, 'print = _RecordingPrint');
    run(L, 'ns.RecommendDungeonForLevel()');
    const line = lastLine(L);
    assert.ok(line.includes('Blackrock Depths'));
    assert.ok(line.includes('Scholomance'));
    assert.ok(line.indexOf('Blackrock Depths') < line.indexOf('Scholomance'), 'expected the lower-starting-level dungeon listed first');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
