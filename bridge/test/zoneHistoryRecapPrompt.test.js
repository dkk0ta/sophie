'use strict';
// zoneHistoryRecapPrompt.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live hallucination reported 2026-12-04: a Badlands recap naming the real quests "Find Agmond"
// and "Solution to Doom" (verified: a dwarf-prospector-killed-by-troggs quest and an Uldaman
// tablet-delivery quest - neither involves tauren or the Shadow Council at all) came back as
// "you cleared the path for the tauren to reclaim their land and stopped the spread of the
// Shadow Council's corruption" - fully fabricated. Root cause: the old prompt handed the model
// bare quest TITLES with no real content, then said "grounded in those real quests - not invented
// lore" - an instruction an 8B local model cannot actually follow with nothing real to ground on.
// This drives the real ZoneHistoryRecap.lua end to end (seeded quest history -> the real
// C_Timer.NewTicker callback -> the real prompt handed to ns.EnqueueAutomaticAsk) and asserts the
// NEW prompt explicitly forbids inventing specific plot details, rather than just asking nicely.

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles } = require('./luaVm');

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

function freshState(zone, quests) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) return fn() end',
    'ns.LastReplyAt = nil',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    // Seed the per-character store directly with already-recorded zone history, the same shape
    // QUEST_TURNED_IN would have built up over real play - this test exercises checkZone's own
    // prompt-building, not the event-capture half of this file.
    `local db = { zoneHistory = { ["${zone}"] = { quests = {${quests.map((q) => JSON.stringify(q)).join(', ')}} } } }`,
    'ns.CharacterStore = function() return db end',
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    'GetTime = function() return 9999 end',
    // Capture the real ticker callback C_Timer.NewTicker registers at file-load time, instead of
    // the harness's own default no-op stub, so this test can invoke the real checkZone on demand.
    'C_Timer.NewTicker = function(_, fn) _G.__capturedTick = fn; return {} end',
    // QUEST_TURNED_IN frame registration at file-load time - not exercised by this test (which
    // seeds history directly), just needs to not crash.
    'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end',
  ].join('\n'));
  loadAddonFiles(L, ['ZoneHistoryRecap.lua']);
  run(L, '__capturedTick()');
  run(L, '_RESULT = __capturedPrompt');
  const { getGlobal } = require('./luaVm');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the exact live bug): the new prompt explicitly forbids inventing plot specifics, not just "ground it, don\'t invent lore"', () => {
    const prompt = freshState('Badlands', ['Find Agmond', 'Solution to Doom']);
    assert.ok(prompt, 'a real prompt must have been sent');
    assert.ok(prompt.includes('Find Agmond'), 'the real quest names must still be present');
    assert.ok(prompt.includes('Solution to Doom'));
    assert.ok(prompt.toLowerCase().includes('do not invent any specific plot detail'),
      `expected an explicit anti-fabrication instruction, got: ${prompt}`);
    assert.ok(prompt.toLowerCase().includes('named villains, factions'),
      `expected the instruction to name the exact failure categories (villains/factions/outcomes), got: ${prompt}`);
    assert.ok(!prompt.includes('grounded in those real quests - not invented lore'),
      'the OLD, insufficient phrasing (an instruction the model cannot actually follow with no real content) must be gone');
  });

  test('the prompt still honestly flags that only titles are known, not full objectives/story', () => {
    const prompt = freshState('Desolace', ['Corruption of Earth and Seed']);
    assert.ok(prompt.toLowerCase().includes('only have their names') || prompt.toLowerCase().includes('only have their'),
      `expected the prompt to admit it only has quest names, got: ${prompt}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
