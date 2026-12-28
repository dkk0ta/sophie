'use strict';
// companionReactionsPrompt.test.js -- real Lua-VM regression coverage (luaVm.js/fengali) for the
// live hallucination reported 2026-12-04: asked for one "SPECIFIC" fact about a first-sighted
// creature and told to "skip generic descriptions," Sophie invented an entirely fabricated
// crafting reagent/recipe ("Shadowsilk Poacher... drops Blackmouth Oil... for crafting potions
// like the Minor Spellblasting Potion" - none of this is real).
//
// SUPERSEDED 2026-12-06: the "only if CERTAIN" mitigation below (certainty-gate, later also real
// chain-of-thought reasoning) was caught fabricating a specific fact a SECOND and THIRD time live
// (Twilight Fire Guard, then Scorpid Dunestalker) - three strikes against trusting the model to
// self-police a specific-fact claim from pure recall, no matter the wording. The real fix
// (npcLoreDataWiring.test.js covers it) removed the specific-fact solicitation from this ask
// ENTIRELY: a curated, WebSearch-verified table now supplies real facts with zero AI involvement,
// and the AI ask itself no longer offers any fact to invent in the first place. This file is kept
// only as the historical record of the first (insufficient) mitigation; its assertions below are
// updated to match the CURRENT prompt rather than deleted.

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

function freshState(creatureName) {
  const state = createState();
  state.name = creatureName; // UnitName stub (luaVm.js) ignores its argument, always returns this
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    // A single already-"seen-session" store so this sighting is treated as genuinely new (not the
    // very first scan ever, which the real file deliberately skips asking about).
    'local DB = { companionReactions = { haveSeenAnyCreature = true, seenCreatureIds = {}, '
      + 'rarePings = {}, newCreaturesThisSession = 0 } }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    'GetTime = function() return 1000 end',
    'GetZoneText = function() return "Searing Gorge" end',
    'UnitExists = function(u) return u == "nameplate1" end',
    'UnitIsPlayer = function() return false end',
    'UnitGUID = function() return "Creature-0-1234-5678-90-54321-abcdef" end',
    'strsplit = function(sep, str)',
    '  local out = {}',
    '  for token in string.gmatch(str, "[^" .. sep .. "]+") do out[#out + 1] = token end',
    '  return out[1], out[2], out[3], out[4], out[5], out[6]',
    'end',
    // Captures the real periodic-scan callback this file registers at load time, instead of
    // letting the harness default (a no-op) swallow it - same technique zoneHistoryRecapPrompt
    // .test.js already uses for its own ticker-driven file.
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    // 2026-12-08: resetSessionCountersIfFreshLogin() now waits for PLAYER_ENTERING_WORLD (real bug
    // fix - see CompanionReactions.lua's own header on that function) instead of running at bare
    // file-load time, so loading the file now calls CreateFrame() once; this test doesn't exercise
    // that reset path at all (DB above is pre-seeded directly), so a minimal no-op stub is enough.
    'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end, UnregisterEvent = function() end } end',
  ].join('\n'));
  loadAddonFiles(L, ['CompanionReactions.lua']);
  return L;
}

function triggerScan(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the exact live bug, now fixed at the root): the first-sighting prompt forbids any reagent/drop/faction/lore detail outright, never just gated on "certainty"', () => {
    const L = freshState('Shadowsilk Poacher');
    const prompt = triggerScan(L);
    assert.ok(prompt, 'a real prompt must have been sent for a genuinely new creature');
    assert.ok(prompt.includes('Shadowsilk Poacher'));
    assert.ok(prompt.toLowerCase().includes('do not mention any specific fact'), `expected an unconditional no-facts instruction, got: ${prompt}`);
  });

  test('REGRESSION: the prompt no longer demands, offers, or gates a specific fact on certainty - there is nothing left to invent', () => {
    const L = freshState('Shadowsilk Poacher');
    const prompt = triggerScan(L);
    assert.ok(!/skip generic descriptions/i.test(prompt), 'must no longer forbid the one honest fallback that needs no invented fact');
    assert.ok(!/certain/i.test(prompt), 'must no longer gate a fact-claim on self-reported certainty - that gate already failed twice live');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
