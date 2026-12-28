'use strict';
// auctionFriendWatch.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// AuctionFriendWatch.lua, the AH-watchlist sharing feature built on top of SophieRelay.lua's
// generalized envelope API (see sophieRelayTwoWordNames.test.js). Covers: the watchah/auctionwatches
// commands, the AHWATCH_REQ/AHWATCH_FOUND round trip, matching a real AuctionScan.lua scan result
// against a stored friend request, and the per-item notify cooldown (must use time(), never
// GetTime() - persisted data surviving a relog, per this project's standing "GetTime()-vs-relog"
// bug-class rule).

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

// TYPE_SEP is a plain space (see SophieRelay.lua - the earlier "\31" control-byte separator was a
// real live bug, caught on the very first live test of this envelope: WoW's SendChatMessage rejects
// non-printable control bytes in chat text ("Chat message must be UTF-8 text"), even though a lone
// byte < 0x80 is technically valid UTF-8. A space is unambiguous since no msgType contains one.
function envelope(msgType, data) {
  return `[SQRelay] ${msgType} ${data}`;
}

function luaEnvelopeExpr(msgType, data) {
  return JSON.stringify(`[SQRelay] ${msgType} ${data}`);
}

function freshState() {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn, _, ...) return fn(...) end',
    'SophieDB = {}',
    // Generic enough to host BOTH SophieRelay.lua's dispatcher frame (created at load time, kept
    // on the legacy _G.__relayOnEvent global the existing tests below already call directly) AND
    // BagItemCache.lua's own GET_ITEM_INFO_RECEIVED listener frame (created lazily, only once
    // ns.AwaitItemInfo is first called) - tracked separately via _G.__itemInfoFrame so the two
    // frames'  OnEvent handlers can never clobber each other.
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
    // Records every SendChatMessage call (ns.RelaySendAny can fire both a whisper AND a party
    // broadcast for the same logical send - see its own comment in SophieRelay.lua) so a test can
    // inspect either the whisper specifically or all calls, not just whichever happened last.
    'SendChatMessage = function(message, channel, language, target)',
    '  _G.__relaySent = { message = message, channel = channel, target = target }',
    '  _G.__relaySentAll = _G.__relaySentAll or {}',
    '  table.insert(_G.__relaySentAll, { message = message, channel = channel, target = target })',
    '  return true',
    'end',
    // Not grouped by default - AuctionFriendWatch.lua's own tests focus on the plain whisper path;
    // a dedicated test below sets IsInGroup=true to cover RelaySendAny's dual-send behavior.
    'IsInGroup = function() return false end',
    'IsInRaid = function() return false end',
    'GetTime = function() return 1000000 end',
    '_G.__scanListeners = {}',
    'ns.AuctionScan = { AddScanCompleteListener = function(fn) table.insert(_G.__scanListeners, fn) end }',
    '_G.__toasted = nil',
    'ns.ShowToast = function(title, msg) _G.__toasted = msg end',
    '_G.__printed = {}',
    'print = function(msg) table.insert(_G.__printed, tostring(msg)) end',
    'time = function() return 5000000 end', // fixed, relog-safe fake "real" time, distinct from GetTime()
  ].join('\n'));
  // BagItemCache.lua must load BEFORE the ns.GetItemInfo test stub is set - it unconditionally
  // reassigns ns.GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo at its own load time
  // (the real "one shared fix point" every feature file is meant to call through), which would
  // silently clobber a stub set before it back to nil (neither C_Item nor a bare GetItemInfo
  // global exists in this harness).
  loadAddonFiles(L, ['BagItemCache.lua']);
  run(L, [
    // real item-info fixture: one itemId -> real item name, used by buildNameIndex(). Supports
    // simulating the real "not cached yet" WoW client quirk ns.AwaitItemInfo (BagItemCache.lua,
    // just loaded above) exists to handle - an itemId in _G.__uncachedItemIds behaves exactly
    // like a real item the client hasn't resolved from the server yet: GetItemInfo returns nil
    // until the test fires GET_ITEM_INFO_RECEIVED for it.
    '_G.__uncachedItemIds = {}',
    'ns.GetItemInfo = function(itemId)',
    '  if _G.__uncachedItemIds[itemId] then return nil end',
    '  local names = { [1001] = "Essence of Water", [1002] = "Linen Cloth" }',
    '  return names[itemId]',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['SophieRelay.lua', 'AuctionFriendWatch.lua']);
  return L;
}

function setUncached(L, itemId) {
  run(L, `_G.__uncachedItemIds[${itemId}] = true`);
}

function resolveItemInfo(L, itemId) {
  run(L, `_G.__uncachedItemIds[${itemId}] = nil`);
  run(L, `_G.__fireItemInfoReceived(${itemId})`);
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

function printedJoined(L) {
  run(L, '__printedJoined = table.concat(__printed, " | ")');
  return getGlobal(L, '__printedJoined', 'string');
}

// AuctionFriendWatch.lua's say() prefers ns.ShowToast when available (stubbed here to capture into
// __toasted) over a plain print() - combine both so a test doesn't need to know which path a given
// message takes internally.
function allOutput(L) {
  run(L, '__allOutput = table.concat(__printed, " | ") .. " | " .. tostring(__toasted)');
  return getGlobal(L, '__allOutput', 'string');
}

function wasSent(L) {
  run(L, '_WAS_SENT = __relaySent ~= nil');
  return getGlobal(L, '_WAS_SENT', 'boolean');
}

function fireScan(L, resultsLuaExpr) {
  run(L, `for _, fn in ipairs(__scanListeners) do fn(${resultsLuaExpr}) end`);
}

function main() {
  test('watchah asks a trusted friend to watch for an item, over the relay', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    relay(L, 'watchah Jane Doe Essence of Water');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('AHWATCH_REQ', 'Essence of Water'));
  });

  test('watchah with an UNTRUSTED name still falls back to the honest single-word split (same as send)', () => {
    const L = freshState();
    relay(L, 'watchah RandomPerson Essence of Water');
    // RandomPerson is not trusted, so ns.RelayMatchTrustedName falls back to single-word split:
    // name="RandomPerson", item="Essence of Water" - still attempts the relay (consistent failure
    // mode as plain `send` to an untrusted/typo'd name - WoW itself would report the real error).
    assert.strictEqual(sentTarget(L), 'RandomPerson');
    assert.strictEqual(sentRawMessage(L), envelope('AHWATCH_REQ', 'Essence of Water'));
  });

  test('watchah with no item name at all prints a usage message and sends nothing', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    relay(L, 'watchah Jane Doe');
    assert.strictEqual(wasSent(L), false);
    assert.ok(allOutput(L).toLowerCase().includes('usage'));
  });

  test('an incoming AHWATCH_REQ from a trusted sender is stored and acknowledged', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    assert.ok(allOutput(L).includes('Essence of Water'), 'should acknowledge the stored request');
    run(L, '_WATCHERS = SophieDB.auctionFriendWatch.friendRequests["jane doe"].items["essence of water"].display');
    assert.strictEqual(getGlobal(L, '_WATCHERS', 'string'), 'Essence of Water');
  });

  test('an incoming AHWATCH_REQ from an UNTRUSTED sender is rejected (same trusted-list gate as any relay)', () => {
    const L = freshState();
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Random Stranger")`);
    run(L, '_HAS_STORE = SophieDB.auctionFriendWatch ~= nil and SophieDB.auctionFriendWatch.friendRequests["random stranger"] ~= nil')
    assert.strictEqual(getGlobal(L, '_HAS_STORE', 'boolean'), false, 'an untrusted request must never be stored');
  });

  test('a real AuctionScan.lua scan-complete result matching a stored friend request triggers an AHWATCH_FOUND relay back', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    run(L, '_G.__relaySent, _G.__toasted = nil, nil'); // the ack above used say()/ShowToast, not RelaySend - clear just in case
    // real AuctionScan.lua results shape: { [itemId] = { lowestUnitPrice, quantityAtLowest, totalListings, scannedAt } }
    fireScan(L, '{ [1001] = { lowestUnitPrice = 120000, quantityAtLowest = 2, totalListings = 5, scannedAt = 123 } }');
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('AHWATCH_FOUND', 'Essence of Water~12g0s'));
  });

  test('REGRESSION (caught before live testing): the real AHWATCH_FOUND payload never contains a bare "|" - WoW chat treats "|" as its own escape character and SendChatMessage rejects an unrecognized escape sequence', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, '{ [1001] = { lowestUnitPrice = 120000, quantityAtLowest = 2, totalListings = 5, scannedAt = 123 } }');
    const raw = sentRawMessage(L);
    assert.ok(raw.includes('~'), 'must use the safe ~ separator between item name and price');
    assert.ok(!raw.includes('|'), 'must never send a bare | - WoW chat rejects it as an invalid escape code');
  });

  test('REGRESSION (real live bug, 2026-12-14): a matching item whose name is NOT yet cached client-side at scan-complete time must still notify once GET_ITEM_INFO_RECEIVED resolves it, not silently miss - live symptom was a real 12-listing match for "Mining Pick" that never notified at all, no error anywhere, root-caused by checking the real SavedVariables file directly (lastNotifiedAt was completely absent, proving the match itself never even registered)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    setUncached(L, 1001); // simulate the real client not having this item's name cached yet
    fireScan(L, '{ [1001] = { lowestUnitPrice = 120000, quantityAtLowest = 2, totalListings = 5, scannedAt = 123 } }');
    assert.strictEqual(wasSent(L), false, 'must not have already decided "no match" before the name even resolves');
    resolveItemInfo(L, 1001); // the real GET_ITEM_INFO_RECEIVED arriving moments later
    assert.strictEqual(sentTarget(L), 'Jane Doe');
    assert.strictEqual(sentRawMessage(L), envelope('AHWATCH_FOUND', 'Essence of Water~12g0s'));
  });

  test('a scan with no matching item sends nothing', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, '{ [1002] = { lowestUnitPrice = 50000, quantityAtLowest = 1, totalListings = 1, scannedAt = 123 } }');
    assert.strictEqual(wasSent(L), false, 'Linen Cloth is not what was watched for');
  });

  test('the same match does not re-notify again within the cooldown window (no repeat-spam every scan)', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    const matchExpr = '{ [1001] = { lowestUnitPrice = 120000, quantityAtLowest = 2, totalListings = 5, scannedAt = 123 } }';
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, matchExpr); // first match: notifies
    assert.strictEqual(wasSent(L), true);
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, matchExpr); // same tick/cooldown window: must stay quiet
    assert.strictEqual(wasSent(L), false, 'must not re-notify the same item again inside the cooldown window');
  });

  test('a match DOES re-notify once the cooldown window (time()-based, relog-safe) has passed', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Essence of Water')}, "Jane Doe")`);
    const matchExpr = '{ [1001] = { lowestUnitPrice = 120000, quantityAtLowest = 2, totalListings = 5, scannedAt = 123 } }';
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, matchExpr);
    assert.strictEqual(wasSent(L), true);
    // simulate real-world time passing: advance the fake time() clock past our own 30-min watch
    // cooldown, and GetTime() too (it also has to clear SophieRelay.lua's own unrelated 10s
    // global send-cooldown, which applies to every relay send regardless of feature).
    run(L, 'time = function() return 5000000 + 60 * 60 end');
    run(L, 'GetTime = function() return 1000000 + 60 * 60 end');
    run(L, '_G.__relaySent, _G.__toasted = nil, nil');
    fireScan(L, matchExpr);
    assert.strictEqual(wasSent(L), true, 'must notify again once enough real-world time has passed');
  });

  test('an incoming AHWATCH_FOUND from a trusted sender is shown with the honest "worth a look" framing', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_FOUND', 'Essence of Water~12g0s')}, "Jane Doe")`);
    assert.ok(allOutput(L).includes('Essence of Water'));
    assert.ok(allOutput(L).toLowerCase().includes('worth a look'));
    assert.ok(allOutput(L).toLowerCase().includes('not a confirmed bargain'));
  });

  test('auctionwatches lists both directions once populated', () => {
    const L = freshState();
    relay(L, 'add Jane Doe');
    relay(L, 'watchah Jane Doe Essence of Water');
    run(L, `__relayOnEvent(nil, nil, ${luaEnvelopeExpr('AHWATCH_REQ', 'Linen Cloth')}, "Jane Doe")`);
    relay(L, 'auctionwatches');
    const joined = printedJoined(L);
    assert.ok(joined.includes('Essence of Water'), 'should list what I asked Jane Doe to watch for');
    assert.ok(joined.includes('Linen Cloth'), 'should list what Jane Doe asked me to watch for');
  });

  test('auctionwatches with nothing stored says so plainly instead of printing nothing', () => {
    const L = freshState();
    relay(L, 'auctionwatches');
    assert.ok(printedJoined(L).toLowerCase().includes('no auction-house friend watches yet'));
  });

  test('REGRESSION (found during laptop deploy review): watchah ALSO broadcasts over party/raid when grouped, not whisper-only, since a Free Trial account\'s blocked whisper reports no detectable error', () => {
    const L = freshState();
    run(L, 'IsInGroup = function() return true end');
    relay(L, 'add Jane Doe');
    run(L, '_G.__relaySentAll = {}');
    relay(L, 'watchah Jane Doe Essence of Water');
    run(L, [
      '_WHISPER_COUNT, _PARTY_COUNT = 0, 0',
      'for _, sent in ipairs(__relaySentAll) do',
      '  if sent.channel == "WHISPER" then _WHISPER_COUNT = _WHISPER_COUNT + 1 end',
      '  if sent.channel == "PARTY" then _PARTY_COUNT = _PARTY_COUNT + 1 end',
      'end',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_WHISPER_COUNT', 'number'), 1, 'must still try the whisper');
    assert.strictEqual(getGlobal(L, '_PARTY_COUNT', 'number'), 1, 'must also broadcast to the group, since a blocked whisper looks identical to a sent one from here');
  });

  test('watchah sends whisper-only when NOT grouped (no spurious party broadcast with nobody to reach)', () => {
    const L = freshState(); // IsInGroup is false by default in freshState()
    relay(L, 'add Jane Doe');
    run(L, '_G.__relaySentAll = {}');
    relay(L, 'watchah Jane Doe Essence of Water');
    run(L, [
      '_WHISPER_COUNT, _PARTY_COUNT = 0, 0',
      'for _, sent in ipairs(__relaySentAll) do',
      '  if sent.channel == "WHISPER" then _WHISPER_COUNT = _WHISPER_COUNT + 1 end',
      '  if sent.channel == "PARTY" then _PARTY_COUNT = _PARTY_COUNT + 1 end',
      'end',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_WHISPER_COUNT', 'number'), 1);
    assert.strictEqual(getGlobal(L, '_PARTY_COUNT', 'number'), 0);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
