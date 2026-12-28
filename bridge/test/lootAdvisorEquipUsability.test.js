'use strict';
// lootAdvisorEquipUsability.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live bug found 2026-12-09: LootAdvisor.lua's possibleUpgrade() flagged a Shield as a "possible
// upgrade (ilvl 55 vs your 45)" for a Priest character, who cannot equip any shield at all. A
// shield's itemType is "Armor" (subType "Shields") - not "Weapon" (so the pre-existing
// weaponUnusableForMe check, gated to itemType == "Weapon", never ran) and not one of
// Cloth/Leather/Mail/Plate (so wrongArmorTypeForMe never caught it either). The fix broadens the
// same ns.ItemUnusableByMe tooltip red-line scan (already trusted for weapons) to run for every
// equippable item reaching possibleUpgrade, since the scan itself is generic - it just reads the
// client's own real "Requires X" line, never an itemType-specific rule. LootRollAdvisor.lua had
// the identical itemType == "Weapon" gate on its own roll-need/pass advice and got the same fix.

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

// equippedIlvl: item level of whatever's already in the SecondaryHandSlot (the shield's real
// slot). unusable: what ns.ItemUnusableByMe should report for the dropped item's link.
function freshState(opts) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    `ns.ItemUnusableByMe = function(link) return ${opts.unusable ? 'true' : 'false'} end`,
    // Real shape: SecondaryHandSlot is the only slot INVTYPE_SHIELD maps to (LootAdvisor.lua's own
    // SLOT_NAMES table) - a plain id (the exact number doesn't matter here) plus a matching
    // equipped-item link/ilvl.
    'local SECONDARY_HAND_SLOT_ID = 17',
    'GetInventorySlotInfo = function(slotName)',
    '  if slotName == "SecondaryHandSlot" then return SECONDARY_HAND_SLOT_ID end',
    '  return nil',
    'end',
    `GetInventoryItemLink = function(unit, slotId) return ${opts.equippedIlvl === null ? 'nil' : '"item:9999"'} end`,
    `ns.GetItemInfo = function(link) return "Equipped Shield", link, 2, ${opts.equippedIlvl === null ? 0 : opts.equippedIlvl} end`,
    'ns.PlayerArmorType = function() return "Cloth" end', // Priest - never matches "Shields" either way
    'ns.CharacterStore = function() return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['LootAdvisor.lua']);
  return L;
}

test('REGRESSION (live bug 2026-12-09): a shield my class cannot equip at all is never flagged a "possible upgrade", even at a much higher ilvl', () => {
  const L = freshState({ unusable: true, equippedIlvl: 45 });
  run(L, 'result = ns.PossibleUpgrade("INVTYPE_SHIELD", 55, "Shields", "Armor", "item:12345")');
  assert.strictEqual(getGlobal(L, 'result', 'number'), undefined,
    'a shield reported unusable by the game client must never be called an upgrade');
});

test('sanity/control: a usable off-hand item at a genuinely higher ilvl is still flagged a possible upgrade', () => {
  const L = freshState({ unusable: false, equippedIlvl: 45 });
  run(L, 'result = ns.PossibleUpgrade("INVTYPE_SHIELD", 55, "Shields", "Armor", "item:12345")');
  assert.strictEqual(getGlobal(L, 'result', 'number'), 45,
    'a genuinely usable, higher-ilvl item must still be flagged (this fix must not suppress real upgrades)');
});

test('an empty off-hand slot with a usable shield is flagged as the "slot is currently empty" case (ilvl 0), not suppressed', () => {
  const L = freshState({ unusable: false, equippedIlvl: null });
  run(L, 'result = ns.PossibleUpgrade("INVTYPE_SHIELD", 55, "Shields", "Armor", "item:12345")');
  assert.strictEqual(getGlobal(L, 'result', 'number'), 0);
});

console.log(`\n${passed} test(s) passed.`);
