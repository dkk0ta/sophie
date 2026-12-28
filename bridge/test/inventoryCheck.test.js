'use strict';
// inventoryCheck.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// InventoryCheck.lua, the cross-player bag-count feature built on top of SophieRelay.lua's
// generalized envelope API (same pattern as auctionFriendWatch.test.js). Covers: the checkbags
// command, the INVCHECK_REQ/INVCHECK_REPLY round trip against a real bag scan, a genuine zero
// (friend has none - still a real honest reply, not silence), and the trusted-contact gate every
// relay feature here already shares.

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

function envelope(msgType, data) {
  return `[SQRelay] ${msgType} ${data}`;
}

function luaEnvelopeExpr(msgType, data) {
  return JSON.stringify(`[SQRelay] ${msgType} ${data}`);
}

// bagContents: array of { bag, slot, itemId, stackCount } - deliberately sparse/out of order to
// exercise the real multi-bag scan loop, not just bag 0.
function freshState(bagContents, itemNames) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
    'SophieDB = {}',
    // Same generalized CreateFrame mock as auctionFriendWatch.test.js - hosts both
    // SophieRelay.lua's dispatcher frame (kept on the legacy _G.__relayOnEvent global) and
    // BagItemCache.lua's own GET_ITEM_INFO_RECEIVED listener frame, tracked separately so neither
    // clobbers the other.
    'CreateFrame = function()',
    '  local frame = { __events = {} }',
    '  frame.RegisterEvent = function(self, event)',
    '    self.__events[event] = true',
    '    if event == "GET_ITEM_INFO_RECEIVED" then _G.__itemInfoFrame = self end',
    '  end',
    '  frame.SetScript = function(self, name, handler)',
    '    if name == "OnEvent" then',
    '      self.__onEvent = handler',
    '      if not self.__events["GET_ITEM_INFO_RECEIVED"] then _G.__relayOnEvent = handler end',
    '    end',
    '  end',
    '  return frame',
    'end',
    '_G.__fireItemInfoReceived = function(itemId)',
    '  if _G.__itemInfoFrame and _G.__itemInfoFrame.__onEvent then',
    '    _G.__itemInfoFrame.__onEvent(_G.__itemInfoFrame, "GET_ITEM_INFO_RECEIVED", itemId)',
    '  end',
    'end',
    'ChatFrame_AddMessageEventFilter = function() end',
    'SendChatMessage = function(message, channel, language, target)',
    '  _G.__relaySent = { message = message, channel = channel, target = target }',
    '  return true',
    'end',
    'IsInGroup = function() return false end',
    'IsInRaid = function() return false end',
    'GetTime = function() return 1000000 end',
    'time = function() return 5000000 end',
    '_G.__printed = {}',
    'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
    '_G.__toasted = nil',
    'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    // Real multi-bag layout: C_Container.GetContainerNumSlots(bag) -> slot count,
    // GetContainerItemID(bag, slot) -> itemId or nil, GetContainerItemInfo(bag, slot) -> a table
    // with .stackCount, same shape ItemWatchlist.lua's own currentBagItemCounts() already assumes.
    `_BAGS = {}`,
    ...bagContents.map(
      (e) => `_BAGS[${e.bag}] = _BAGS[${e.bag}] or {}; _BAGS[${e.bag}][${e.slot}] = { itemId = ${e.itemId}, stackCount = ${e.stackCount} }`
    ),
    'C_Container = {',
    '  GetContainerNumSlots = function(bag) local slots = _BAGS[bag]; local max = 0; if slots then for slot in pairs(slots) do if slot > max then max = slot end end end; return max end,',
    '  GetContainerItemID = function(bag, slot) local slots = _BAGS[bag]; local entry = slots and slots[slot]; return entry and entry.itemId end,',
    '  GetContainerItemInfo = function(bag, slot) local slots = _BAGS[bag]; local entry = slots and slots[slot]; if not entry then return nil end; return { stackCount = entry.stackCount } end,',
    '}',
    `_G.__uncachedItemIds = {}`,
    `_ITEM_NAMES = { ${Object.entries(itemNames || {})
      .map(([id, name]) => `[${id}] = ${JSON.stringify(name)}`)
      .join(', ')} }`,
  ].join('\n'));
  loadAddonFiles(L, ['BagItemCache.lua']);
  run(L, [
    'ns.GetItemInfo = function(itemId)',
    '  if _G.__uncachedItemIds[itemId] then return nil end',
    '  return _ITEM_NAMES[itemId]',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['SophieRelay.lua', 'InventoryCheck.lua']);
  return L;
}

function relay(L, input) {
  run(L, `_G.__relaySent = nil
SlashCmdList.SOPHIERELAY(${JSON.stringify(input)})`);
}

function sentTarget(L) {
  run(L, '_RELAY_TARGET = __relaySent and __relaySent.target or nil');
  return getGlobal(L, '_RELAY_TARGET', 'string');
}

function sentRawMessage(L) {
  run(L, '_RELAY_RAW = __relaySent and __relaySent.message or nil');
  return getGlobal(L, '_RELAY_RAW', 'string');
}

function allOutput(L) {
  run(L, '__allOutput = table.concat(__printed, " | ") .. " | " .. tostring(__toasted)');
  return getGlobal(L, '__allOutput', 'string');
}

function wasSent(L) {
  run(L, '_WAS_SENT = __relaySent ~= nil');
  return getGlobal(L, '_WAS_SENT', 'boolean');
}

function main() {
  test('checkbags asks a trusted friend how many of an item they have, over the relay', () => {
    const L = freshState([], {});
    relay(L, 'add Jane Doe');
    relay(L, 'checkbags Jane Doe Linen Cloth');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('INVCHECK_REQ', 'Linen Cloth'));
  });

  test('checkbags with no item name at all prints a usage message and sends nothing', () => {
    const L = freshState([], {});
    relay(L, 'add Jane Doe');
    relay(L, 'checkbags Jane Doe');
    assert.strictEqual(wasSent(L), false);
    assert.ok(allOutput(L).toLowerCase().includes('usage'));
  });

  test('an incoming INVCHECK_REQ from a trusted sender replies with the REAL bag count, summed across stacks/bags', () => {
    // 1002 = Linen Cloth, two stacks spread across two different bags - must sum to 45, not just
    // report whichever stack happened to be scanned first.
    const L = freshState(
      [
        { bag: 0, slot: 1, itemId: 1002, stackCount: 20 },
        { bag: 1, slot: 3, itemId: 1002, stackCount: 25 },
        { bag: 0, slot: 2, itemId: 9999, stackCount: 5 }, // unrelated item, must not be counted
      ],
      { 1002: 'Linen Cloth', 9999: 'Some Other Item' }
    );
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REQ', 'Linen Cloth')}, "Jane Doe")`);
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('INVCHECK_REPLY', 'Linen Cloth~45'));
  });

  test('a genuine zero (the friend really has none) still sends a real, honest reply - not silence', () => {
    const L = freshState([{ bag: 0, slot: 1, itemId: 9999, stackCount: 3 }], { 9999: 'Some Other Item' });
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REQ', 'Linen Cloth')}, "Jane Doe")`);
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('INVCHECK_REPLY', 'Linen Cloth~0'));
  });

  test('an incoming INVCHECK_REQ from an UNTRUSTED sender is ignored entirely (same trusted-list gate as any relay)', () => {
    const L = freshState([{ bag: 0, slot: 1, itemId: 1002, stackCount: 20 }], { 1002: 'Linen Cloth' });
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REQ', 'Linen Cloth')}, "Random Stranger")`);
    assert.strictEqual(wasSent(L), false, 'an untrusted request must never get a reply at all');
  });

  test('a matching item whose name is NOT yet cached client-side still gets a real answer once GET_ITEM_INFO_RECEIVED resolves it, not a false zero', () => {
    const L = freshState([{ bag: 0, slot: 1, itemId: 1002, stackCount: 7 }], { 1002: 'Linen Cloth' });
    relay(L, 'add Jane Doe');
    run(L, '_G.__uncachedItemIds[1002] = true'); // simulate the real "not cached yet" client quirk
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REQ', 'Linen Cloth')}, "Jane Doe")`);
    assert.strictEqual(wasSent(L), false, 'must not already answer before the name resolves');
    run(L, '_G.__uncachedItemIds[1002] = nil');
    run(L, '_G.__fireItemInfoReceived(1002)');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('INVCHECK_REPLY', 'Linen Cloth~7'));
  });

  test('an incoming INVCHECK_REPLY with a real positive count is shown honestly', () => {
    const L = freshState([], {});
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REPLY', 'Linen Cloth~45')}, "Jane Doe")`);
    assert.ok(allOutput(L).includes('45'));
    assert.ok(allOutput(L).includes('Linen Cloth'));
  });

  test('an incoming INVCHECK_REPLY of zero is phrased as "has none", not a bare "0"', () => {
    const L = freshState([], {});
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('INVCHECK_REPLY', 'Linen Cloth~0')}, "Jane Doe")`);
    assert.ok(allOutput(L).toLowerCase().includes('none'));
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
