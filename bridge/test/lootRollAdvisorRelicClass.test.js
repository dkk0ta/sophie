'use strict';
// lootRollAdvisorRelicClass.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live hallucination found 2026-12-11: "The Libram of Divinity is a good item for a Priest" - a
// Libram is a Paladin-only relic, so a Priest CANNOT equip it at all. ns.ItemUnusableByMe's
// tooltip scan should catch this in theory, but a relic that just dropped is often not cached
// client-side yet, so the tooltip's "Classes: Paladin" line hasn't rendered and the scan silently
// reports the item as usable. subType from GetItemInfo is available immediately (no caching
// involved), so this checks the small, fixed set of relic subtypes (Libram/Idol/Totem/Sigil)
// directly against the player's class, same hard-constraint path as the armor/weapon fixes.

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
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
    'GetLootRollItemInfo = function(rollId)',
    '  return nil, "Libram of Divinity", 1, 3, false, true, true, true',
    'end',
    'GetLootRollItemLink = function() return "item:12345" end',
    `UnitClass = function() return "${opts.className}", "${opts.classToken}" end`,
    'IsInInstance = function() return false end',
    'GetItemStats = function() return {} end',
    'ns.FormatItemStats = function() return nil end',
    `ns.GetItemInfo = function(link) return "Libram of Divinity", link, 3, 30, 1, "Armor", "${opts.subType}", 1, "INVTYPE_RELIC", "icon", 100 end`,
    'ns.PlayerArmorType = function() return nil end', // relics have no armor-type field - never triggers the armor check
    'ns.ItemUnusableByMe = function() return false end', // simulates the tooltip not being cached yet - scan finds nothing
    'ns.EquippedLevelForEquipLoc = function() return nil end',
    '_G.__onEvent = nil',
    'CreateFrame = function() return {',
    '  RegisterEvent = function() end,',
    '  SetScript = function(_, _, fn) _G.__onEvent = fn end,',
    '} end',
  ].join('\n'));
  loadAddonFiles(L, ['LootRollAdvisor.lua']);
  return L;
}

function fireRoll(L) {
  run(L, '__onEvent(nil, "START_LOOT_ROLL", 1)');
  return getGlobal(L, '__capturedPrompt', 'string');
}

test('REGRESSION (live hallucination 2026-12-11): a Libram with a Priest states the real class-restriction fact, not silence', () => {
  const L = freshState({ className: 'Priest', classToken: 'PRIEST', subType: 'Libram' });
  const prompt = fireRoll(L);
  assert.ok(/Libram.*only Paladins can use relics of this type.*CANNOT equip it at all/.test(prompt),
    `expected a real relic class-restriction fact in the prompt, got: ${prompt}`);
});

test('REGRESSION: the hard constraint forces Pass/Disenchant (never Need) when the relic restriction fires', () => {
  const L = freshState({ className: 'Priest', classToken: 'PRIEST', subType: 'Libram' });
  const prompt = fireRoll(L);
  assert.ok(/MUST recommend Pass or Disenchant, NEVER Need/.test(prompt),
    `expected the hard "never Need" constraint to be wired in via the relic note, got: ${prompt}`);
});

test('a Libram with an actual Paladin states no restriction (real match, not a false positive)', () => {
  const L = freshState({ className: 'Paladin', classToken: 'PALADIN', subType: 'Libram' });
  const prompt = fireRoll(L);
  assert.ok(!/CANNOT equip it at all/.test(prompt),
    `must not flag a Libram as unusable for an actual Paladin, got: ${prompt}`);
});

test('an Idol (Druid relic) with a non-Druid states the real class-restriction fact', () => {
  const L = freshState({ className: 'Shaman', classToken: 'SHAMAN', subType: 'Idol' });
  const prompt = fireRoll(L);
  assert.ok(/Idol.*only Druids can use relics of this type/.test(prompt),
    `expected the Idol/Druid fact, got: ${prompt}`);
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
}
process.exit(process.exitCode || 0);
