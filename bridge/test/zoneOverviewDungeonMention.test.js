'use strict';
// zoneOverviewDungeonMention.test.js -- real Lua-VM regression coverage (luaVm.js/fengari).
// LIVE BUG (reported 2026-12-07): entering Dustwallow Marsh, Sophie said "Are you heading for the
// Shadowfang Keep dungeon?" - Shadowfang Keep is actually in Silverpine Forest, not Dustwallow
// Marsh. Root cause: ZoneOverview.lua's prompt invited the model to "mention... any dungeons in
// or near it ONLY if you have been given real data for them below" - but zoneData.js (the only
// grounding source wired into this path, via ground.js's ZONE_OVERVIEW_KEYWORDS/getZoneInfo) has
// NO dungeon-association data for any zone at all, so that invitation could never be satisfied by
// real data and the model guessed a plausible-sounding one instead. Fixed via root-cause removal
// (same pattern as ZoneFactDropper.lua/QuestLoreCommentary.lua): the dungeon mention is removed
// from the prompt entirely rather than reworded, since this project has no real zone-to-dungeon
// grounding source at all.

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
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.CharacterStore = function() return { zoneOverview = { seenZones = {} } } end',
    'ns.SafeCall = function(_, fn) return fn() end',
    'ns.LastReplyAt = nil',
    'ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS = 0',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    'GetTime = function() return 9999 end',
    'C_Timer.NewTicker = function(_, fn) _G.__capturedTick = fn; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['ZoneOverview.lua']);
  run(L, '__capturedTick()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (root-cause fix, 2026-12-07): the zone-overview prompt no longer invites a dungeon mention', () => {
    const prompt = freshState('Dustwallow Marsh');
    assert.ok(prompt, 'a real prompt must have been sent');
    assert.ok(prompt.includes('Dustwallow Marsh'));
    assert.ok(!/mention.*dungeons? in or near/i.test(prompt), `must no longer invite naming a dungeon, got: ${prompt}`);
    assert.ok(/nearby dungeon/i.test(prompt), `expected the explicit "do not state... nearby dungeon" instruction, got: ${prompt}`);
  });

  test('the prompt still asks for the real grounded level range', () => {
    const prompt = freshState('Dustwallow Marsh');
    assert.ok(/level range/i.test(prompt), `level-range mention should be kept (it is real grounded data), got: ${prompt}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
