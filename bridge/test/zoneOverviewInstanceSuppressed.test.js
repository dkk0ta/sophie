'use strict';
// zoneOverviewInstanceSuppressed.test.js -- real Lua-VM regression coverage (luaVm.js/fengari).
// LIVE BUG (user screenshot, 2026-12-12): entering the raid Hyjal Summit for the first time fired
// ZoneOverview.lua's ordinary AI zone-overview ask (GetZoneText() returns the instance's own name
// while inside it, same as any open-world zone) - the model invented a boss, "the Earthshatterer",
// that does not exist in this raid's real roster, despite the prompt explicitly forbidding "any
// specific NPC name... even one you think you recognize." Same wording-can't-win failure mode
// already fixed in DungeonBossBriefing.lua (2026-12-09): the fix here is the same root-cause
// removal, not a reworded instruction - a dungeon/raid zone is never sent through the free-lore AI
// ask at all anymore.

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

function freshState(zone, inInstance, instanceType) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.CharacterStore = function() return __store end',
    '__store = { zoneOverview = { seenZones = {} } }',
    'ns.SafeCall = function(_, fn) return fn() end',
    'ns.LastReplyAt = nil',
    'ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS = 0',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    `IsInInstance = function() return ${inInstance}, ${instanceType === undefined ? 'nil' : JSON.stringify(instanceType)} end`,
    'GetTime = function() return 9999 end',
    'C_Timer.NewTicker = function(_, fn) _G.__capturedTick = fn; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['ZoneOverview.lua']);
  run(L, '__capturedTick()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function seenZone(L_unused) { /* placeholder, not used */ }

function main() {
  test('REGRESSION (the exact live bug): entering a raid (Hyjal Summit) sends NO AI ask at all', () => {
    const prompt = freshState('Hyjal Summit', true, 'raid');
    assert.strictEqual(prompt, undefined, `must never call the AI for an instance zone, got a prompt: ${prompt}`);
  });

  test('a 5-man dungeon (party instance) also gets no AI ask', () => {
    const prompt = freshState('Scholomance', true, 'party');
    assert.strictEqual(prompt, undefined, `must never call the AI for a party instance, got: ${prompt}`);
  });

  test('an ordinary open-world zone is completely unaffected - still gets its real AI ask', () => {
    const prompt = freshState('Ashenvale', false, undefined);
    assert.ok(prompt, 'an open-world zone must still get the real zone-overview ask');
    assert.ok(prompt.includes('Ashenvale'));
  });

  test('the instance zone is still marked seen locally, so it is a true no-op, not a stuck retry loop', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      '__store = { zoneOverview = { seenZones = {} } }',
      'ns.CharacterStore = function() return __store end',
      'ns.SafeCall = function(_, fn) return fn() end',
      'ns.LastReplyAt = nil',
      'ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS = 0',
      'ns.EnqueueAutomaticAsk = function() error("must never be called for an instance zone") end',
      'GetZoneText = function() return "Hyjal Summit" end',
      'IsInInstance = function() return true, "raid" end',
      'GetTime = function() return 9999 end',
      'C_Timer.NewTicker = function(_, fn) _G.__capturedTick = fn; return {} end',
    ].join('\n'));
    loadAddonFiles(L, ['ZoneOverview.lua']);
    run(L, '__capturedTick()');
    run(L, '_SEEN = __store.zoneOverview.seenZones["Hyjal Summit"] == true');
    assert.strictEqual(getGlobal(L, '_SEEN', 'boolean'), true, 'the instance zone should be marked seen so this stays a true no-op');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
