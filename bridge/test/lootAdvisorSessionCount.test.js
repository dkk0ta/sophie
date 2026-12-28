'use strict';
// lootAdvisorSessionCount.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for a real
// live bug reported 2026-12-08: after a 44-minute dungeon run, itemsLootedThisSession read 261 -
// far more than could plausibly have been looted. Root cause: LootAdvisor.lua's checkBags() used
// to increment the session counter once per itemId newly PRESENT in bags compared only to the
// previous tick's membership (a plain boolean set). Fully consuming/using/vendoring every copy of
// an itemId (the last food item eaten, the last bandage used, a stack of ore sold) removed it from
// that membership set; looting even ONE more of the SAME item later made it "newly present" again
// and re-triggered the counter - repeatedly, for every such appear/disappear/reappear cycle, wildly
// inflating the total over a long session with lots of consumable use.
//
// Fixed by tracking real summed stack QUANTITY per itemId and only ever counting a genuine increase
// over the last known quantity, so depleting an item to zero and picking up more of it later only
// ever counts the items actually gained, never re-counting what was already counted before.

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

function freshState() {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    'ns.ShowToast = function() end',
    'local DB = { lootAdvisor = {} }',
    'ns.CharacterStore = function() return DB end',
    // Always a common (quality 1) item, well below MIN_QUALITY (Rare) - buildNotes short-circuits
    // on the quality gate, so no GetInventorySlotInfo/GetInventoryItemLink stubs are needed for
    // these counting-only tests.
    'ns.GetItemInfo = function(id) return ("Item" .. tostring(id)), nil, 1, 1, nil, "Trade Goods", "Misc" end',
    // Bag model entirely controlled by the test via _G.__bags = { [bag] = { [slot] = { itemId=, count= } } }.
    '_G.__bags = {}',
    'C_Container = {',
    '  GetContainerNumSlots = function(bag) local b = _G.__bags[bag]; return b and #b or 0 end,',
    '  GetContainerItemID = function(bag, slot) local b = _G.__bags[bag]; local e = b and b[slot]; return e and e.itemId or nil end,',
    '  GetContainerItemInfo = function(bag, slot) local b = _G.__bags[bag]; local e = b and b[slot]; if not e then return nil end; return { stackCount = e.count } end,',
    '}',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['LootAdvisor.lua']);
  return L;
}

// slots: array of { itemId, count }, placed into bag 0 only - enough for these tests.
function setBag0(L, slots) {
  const slotsLua = slots.map((s) => `{ itemId = ${s.itemId}, count = ${s.count} }`).join(', ');
  run(L, `_G.__bags = { [0] = { ${slotsLua} } }`);
}

function tick(L) {
  run(L, '__ticker()');
}

function itemsLooted(L) {
  run(L, '_RESULT = ns.ItemsLootedThisSession()');
  return getGlobal(L, '_RESULT', 'number');
}

function main() {
  test('first poll with bags already populated is just a baseline - nothing falsely reports as just arrived', () => {
    const L = freshState();
    setBag0(L, [{ itemId: 2770, count: 5 }]); // Copper Ore, already in bags before the addon ever polled
    tick(L);
    assert.strictEqual(itemsLooted(L), 0, 'whatever is already in bags at the first poll must not count as newly looted');
  });

  test('looting a real 5-stack in one go counts all 5, not just 1', () => {
    const L = freshState();
    tick(L); // baseline: empty bags
    setBag0(L, [{ itemId: 2770, count: 5 }]);
    tick(L);
    assert.strictEqual(itemsLooted(L), 5, 'a 5-item stack arriving at once must count as 5 items looted, not 1');
  });

  test('picking up more of an already-held stack counts only the real increase', () => {
    const L = freshState();
    tick(L); // baseline
    setBag0(L, [{ itemId: 2770, count: 5 }]);
    tick(L); // +5
    setBag0(L, [{ itemId: 2770, count: 8 }]);
    tick(L); // +3 more (8 - 5)
    assert.strictEqual(itemsLooted(L), 8, 'expected the real total quantity gained (5 + 3), not a re-count of the whole new stack size');
  });

  test('REGRESSION (the exact live bug): fully consuming an item then looting more of the SAME item never re-counts what was already counted', () => {
    const L = freshState();
    tick(L); // baseline: empty
    setBag0(L, [{ itemId: 2770, count: 5 }]);
    tick(L); // +5 (now counted)
    setBag0(L, []); // all 5 used/vendored/consumed - itemId fully gone from bags
    tick(L); // real time has passed with nothing new; must not double-count the 5 already gone
    setBag0(L, [{ itemId: 2770, count: 3 }]); // looted 3 more of the SAME itemId after depleting it
    tick(L); // +3 real new items
    assert.strictEqual(itemsLooted(L), 8,
      'expected exactly the real total ever gained (5 + 3 = 8) - the old boolean-presence bug would have kept incrementing by 1 on every reappearance regardless of quantity, inflating the count on a long session with lots of consumable use');
  });

  test('the running total is persisted into CharacterStore after every tick, same as before', () => {
    const L = freshState();
    tick(L);
    setBag0(L, [{ itemId: 2770, count: 2 }]);
    tick(L);
    run(L, '_RESULT = ns.CharacterStore().lootAdvisor.itemsLootedThisSession');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 2, 'expected the persisted field to match the real running total');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
