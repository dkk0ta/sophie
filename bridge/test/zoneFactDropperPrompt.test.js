'use strict';
// zoneFactDropperPrompt.test.js -- real Lua-VM regression coverage (luaVm.js/fengari).
// ORIGINAL bug (2026-12-04): asked for a Searing Gorge fact, Sophie falsely hedged on whether
// "Searing Gorge" (a real, well-known standard Classic zone) was even real, then pivoted to
// genuinely real facts (Atal'alarion, Darkwater Bracers - confirmed via WebSearch) about a
// COMPLETELY unrelated zone/dungeon (the Temple of Atal'Hakkar/Sunken Temple, Swamp of Sorrows).
// The 2026-12-04 fix (a `[[sophiethink:1]]` reasoning-mode experiment) was never confirmed to
// actually work. SUPERSEDED 2026-12-07 after this exact prompt caused a 4th live fabrication
// elsewhere in the project (QuestLoreCommentary.lua's Lich King/Felwood bug) proved wording-only
// honesty instructions unreliable for good: this was the single worst-offending prompt
// project-wide ("a hidden detail, anything NOT generic"), now rewritten to invite NO specific fact
// at all - just a generic atmospheric reaction - the same root-cause-removal pattern already
// proven in CompanionReactions.lua/ZoneHistoryRecap.lua/QuestLoreCommentary.lua.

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

function freshState(zone) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.CharacterStore = function() return { zoneFactDropper = {} } end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    // The real file guards its first ask with a FACT_INTERVAL (300s) check against a persisted
    // lastFactAt starting at 0 - time() just needs to be comfortably past that.
    'time = function() return 100000 end',
    'GetTime = function() return 100000 end',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['ZoneFactDropper.lua']);
  return L;
}

function triggerDrop(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (root-cause fix, 2026-12-07): the zone-fact prompt no longer invites ANY specific fact, NPC, or event', () => {
    const L = freshState('Searing Gorge');
    const prompt = triggerDrop(L);
    assert.ok(prompt, 'a real prompt must have been sent');
    assert.ok(prompt.includes('Searing Gorge'));
    assert.ok(!/hidden detail/i.test(prompt), `must no longer invite "a hidden detail", got: ${prompt}`);
    assert.ok(!/notable npc/i.test(prompt), `must no longer invite a specific NPC, got: ${prompt}`);
    assert.ok(/do not state any specific/i.test(prompt), `expected the hardened no-specific-fact instruction, got: ${prompt}`);
  });

  test('the prompt no longer carries the superseded [[sophiethink:1]] experiment marker', () => {
    const L = freshState('Searing Gorge');
    const prompt = triggerDrop(L);
    assert.ok(!prompt.includes('[[sophiethink:1]]'), `experiment marker should be gone now the root cause is removed, got: ${prompt}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
