'use strict';
// lootRollAdvisorUpgradeFact.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live self-contradiction found 2026-12-11: a real loot-roll reply said "Need. You're a priest,
// and this gear is weak. Don't waste your roll on trash." - a "Need" verdict paired with reasoning
// that argues for Pass, because askRollAdvice() never gave the model any real comparison against
// the player's currently-equipped gear in that slot. It judged "is this weak" from nothing. Same
// root-cause family as the 2026-12-03 armor/weapon hard-constraint fix (ungrounded judgment calls
// produce contradictions) - the fix here is the SAME philosophy already proven in this project
// (LootAdvisor.lua's possibleUpgrade giving the bag watcher real ilvl-vs-equipped data): give the
// model a real FACT (ilvl vs. currently equipped ilvl in that slot) instead of asking it to guess
// "is this good gear" unaided.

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

// equippedLevel: what ns.EquippedLevelForEquipLoc should report for the roll item's slot (or null
// to simulate "no matching slot / helper unavailable").
function freshState(opts) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
    'GetLootRollItemInfo = function(rollId)',
    `  return nil, "Ironweave Boots", 1, ${opts.quality}, false, ${opts.canNeed !== false}, ${opts.canGreed !== false}, ${opts.canDisenchant !== false}`,
    'end',
    'GetLootRollItemLink = function() return "item:12345" end',
    'UnitClass = function() return "Priest", "PRIEST" end',
    'IsInInstance = function() return false end',
    'GetItemStats = function() return {} end',
    'ns.FormatItemStats = function() return nil end',
    `ns.GetItemInfo = function(link) return "Ironweave Boots", link, ${opts.quality}, ${opts.itemLevel}, 1, "Armor", "Cloth", 1, "INVTYPE_FEET", "icon", 100 end`,
    'ns.PlayerArmorType = function() return "Cloth" end', // matches - never triggers armorNote
    'ns.ItemUnusableByMe = function() return false end', // usable - never triggers weaponNote
    opts.equippedLevel === null
      ? 'ns.EquippedLevelForEquipLoc = nil'
      : `ns.EquippedLevelForEquipLoc = function(equipLoc) return ${opts.equippedLevel} end`,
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

test('REGRESSION (live self-contradiction 2026-12-11): a genuinely lower-ilvl item states the real "not an upgrade" fact in the prompt', () => {
  const L = freshState({ quality: 3, itemLevel: 20, equippedLevel: 45 });
  const prompt = fireRoll(L);
  assert.ok(/ilvl 20.*NOT higher than your currently equipped ilvl 45/.test(prompt),
    `expected a real "not an upgrade" fact in the prompt, got: ${prompt}`);
});

test('a genuinely higher-ilvl item states the real "is an upgrade" fact in the prompt', () => {
  const L = freshState({ quality: 3, itemLevel: 60, equippedLevel: 45 });
  const prompt = fireRoll(L);
  assert.ok(/ilvl 60.*higher than your currently equipped ilvl 45.*real upgrade/.test(prompt),
    `expected a real "is an upgrade" fact in the prompt, got: ${prompt}`);
});

test('an empty matching slot states the real "slot is empty" fact, not a false "not an upgrade" claim', () => {
  const L = freshState({ quality: 3, itemLevel: 20, equippedLevel: 0 });
  const prompt = fireRoll(L);
  assert.ok(/matching equip slot for this item type is currently empty/.test(prompt),
    `expected the empty-slot fact, got: ${prompt}`);
  assert.ok(!/NOT higher/.test(prompt), `must not also claim "not an upgrade" when the slot is simply empty, got: ${prompt}`);
});

test('when EquippedLevelForEquipLoc is unavailable, the prompt is built with no upgrade fact rather than crashing', () => {
  const L = freshState({ quality: 3, itemLevel: 20, equippedLevel: null });
  const prompt = fireRoll(L);
  assert.ok(typeof prompt === 'string' && prompt.length > 0, `expected a prompt to still be built, got: ${prompt}`);
  assert.ok(!/FACT:.*ilvl/.test(prompt), `expected no upgrade fact when the helper is unavailable, got: ${prompt}`);
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
}
process.exit(process.exitCode || 0);
