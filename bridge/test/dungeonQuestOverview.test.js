'use strict';
// dungeonQuestOverview.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-08 rewrite: DungeonQuestOverview.lua used to ask the live AI to recall a dungeon's real
// quest count/prerequisites from training data ("if you genuinely know..."), the same
// hallucination-bait pattern already fixed in 5+ other files this project. Real quest data
// (faction, note/prerequisite) was found already sitting in the ForeverDungeonJournal data this
// project already reads for loot (DungeonLookup.lua), so this is now a zero-AI-call local lookup -
// these tests drive that real logic (faction filtering, prerequisite counting, "say nothing when
// there's no real data" degrade, once-per-character dedup) against a small fake dungeon table,
// isolated from DungeonLookup.lua's own resolution logic (stubbed directly here, same convention
// dungeonRecommendation.test.js uses for ns.DungeonActiveSource).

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

function freshState(faction) {
  const state = createState();
  state.faction = faction || 'Alliance';
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'CHAR_DB = {}',
    'ns.CharacterStore = function() return CHAR_DB end',
    'IsInInstance = function() return true, "party" end',
    'GetInstanceInfo = function() return CURRENT_INSTANCE_NAME end',
    // Real-shaped fake data: each quest entry mirrors the REAL ForeverDungeonJournal shape
    // (id/name/faction/note), confirmed against the real live data file on 2026-12-08.
    'ns.DungeonFallback = { DB = {',
    '  ["The Stockade"] = { quests = {',
    '    { id = 386, name = "What Comes Around...", faction = "Alliance" },',
    '    { id = 378, name = "The Fury Runs Deep", faction = "Alliance", note = "Requires The Dark Iron War before this quest becomes available." },',
    '    { id = 999, name = "A Horde-Only Quest", faction = "Horde" },',
    '    { id = 500, name = "A Neutral Quest" },', // no faction field = visible to anyone
    '  } },',
    '  ["Empty Quest List"] = { quests = {} },',
    '  ["No Quest Data At All"] = {},',
    '} }',
    'ns.DungeonActiveSource = function() return ns.DungeonFallback end',
    // Exact-match-only stub, same convention dungeonRecommendation.test.js uses - resolution
    // logic itself belongs to DungeonLookup.lua, not this file.
    'ns.ResolveDungeonName = function(source, query) if source.DB[query] then return query end return nil end',
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
    'print = _RecordingPrint',
    'SlashCmdList = SlashCmdList or {}',
  ].join('\n'));
  loadAddonFiles(L, ['DungeonQuestOverview.lua']);
  return L;
}

function announcementCount(L) {
  run(L, '_COUNT = #_LINES');
  return getGlobal(L, '_COUNT', 'number');
}

function lastLine(L) {
  run(L, '_LAST = _LINES[#_LINES]');
  return getGlobal(L, '_LAST', 'string');
}

function main() {
  test('Alliance player entering The Stockade gets the real faction-filtered count (3: 2 Alliance + 1 neutral), with the real prerequisite count', () => {
    const L = freshState('Alliance');
    run(L, 'CURRENT_INSTANCE_NAME = "The Stockade"');
    run(L, 'ns.DungeonQuestOverviewOnEnter("The Stockade")');
    assert.strictEqual(announcementCount(L), 1);
    const line = lastLine(L);
    assert.ok(line.includes('3 real quest'), `expected 3 real quests (2 Alliance + 1 neutral), got: ${line}`);
    assert.ok(line.includes('1 need'), `expected 1 quest flagged with a real prerequisite, got: ${line}`);
  });

  test('Horde player entering the same dungeon correctly excludes the Alliance-only quests and sees no prerequisite', () => {
    const L = freshState('Horde');
    run(L, 'CURRENT_INSTANCE_NAME = "The Stockade"');
    run(L, 'ns.DungeonQuestOverviewOnEnter("The Stockade")');
    const line = lastLine(L);
    assert.ok(line.includes('2 real quest'), `expected 2 real quests (1 Horde + 1 neutral), got: ${line}`);
    assert.ok(!line.includes('need'), `must not claim a prerequisite when none of the Horde-visible quests have one, got: ${line}`);
  });

  test('REGRESSION: a dungeon with no real quest data at all gets NO announcement - never a guess', () => {
    const L = freshState('Alliance');
    run(L, 'CURRENT_INSTANCE_NAME = "No Quest Data At All"');
    run(L, 'ns.DungeonQuestOverviewOnEnter("No Quest Data At All")');
    assert.strictEqual(announcementCount(L), 0, 'must say nothing when there is no real data to ground an answer in');
  });

  test('a dungeon with a real but empty quest list also gets no announcement', () => {
    const L = freshState('Alliance');
    run(L, 'CURRENT_INSTANCE_NAME = "Empty Quest List"');
    run(L, 'ns.DungeonQuestOverviewOnEnter("Empty Quest List")');
    assert.strictEqual(announcementCount(L), 0);
  });

  test('once-per-character dedup: entering the same dungeon a second time never re-announces', () => {
    const L = freshState('Alliance');
    run(L, 'CURRENT_INSTANCE_NAME = "The Stockade"');
    run(L, 'ns.DungeonQuestOverviewOnEnter("The Stockade")');
    run(L, 'ns.DungeonQuestOverviewOnEnter("The Stockade")');
    run(L, 'ns.DungeonQuestOverviewOnEnter("The Stockade")');
    assert.strictEqual(announcementCount(L), 1, 'must announce exactly once ever per dungeon per character');
  });

  test('ns.SummarizeDungeonQuests (the pure lookup) returns the real resolved name, total, and prerequisite count directly', () => {
    const L = freshState('Alliance');
    run(L, '_NAME, _TOTAL, _PREREQ = ns.SummarizeDungeonQuests("The Stockade")');
    assert.strictEqual(getGlobal(L, '_NAME', 'string'), 'The Stockade');
    assert.strictEqual(getGlobal(L, '_TOTAL', 'number'), 3);
    assert.strictEqual(getGlobal(L, '_PREREQ', 'number'), 1);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
