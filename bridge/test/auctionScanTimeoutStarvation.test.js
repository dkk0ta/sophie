'use strict';
// auctionScanTimeoutStarvation.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for a
// live-observed bug, 2026-12-14: a real AH item ("Mining Pick", 12 real listings confirmed directly
// in the AH browse UI by the player) came back with totalListings=0 from a real slow scan - even
// though the same item scanned correctly (12 listings) twice minutes earlier via the same code
// path. A real live scan's own diagnostic then confirmed it: "32 items got no response from the AH
// in time" out of 5837 total. tryFinalize() can only finalize an item at 0 listings via the
// PER_ITEM_TIMEOUT_SECONDS deadline (a genuinely-empty item ALSO always waits the full deadline -
// GetNumItemSearchResults returning 0 can't be told apart from "no response processed yet" by that
// API alone, so that part is intentional, not a bug). What's diagnosable, and now fixed: whether the
// server ever answered THIS item's query at all before the deadline (entry.gotEvent, set in
// install()'s OnEvent handler on a real ITEM_SEARCH_RESULTS_UPDATED/COMMODITY_SEARCH_RESULTS_UPDATED
// event). An item that finalizes at 0 listings with NO event ever received now gets ONE bounded
// retry pass (longer timeout, just the starved items, not the whole scan) via finish() before
// giving up for real - state.timeoutStarvedItemIds reported to the caller is the count AFTER that
// retry, so it should normally end up at (or near) 0 even when the first pass alone would have
// missed real items.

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

function freshState(itemIds) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
    // Mutable clock, distinct from this harness's fixed time() - PER_ITEM_TIMEOUT_SECONDS deadlines
    // are measured against GetTime(), and this test needs to advance past one on purpose.
    '_G.__now = 0',
    'function GetTime() return _G.__now end',
    // Captures the real scan ticker instead of ignoring it (this harness's default C_Timer.NewTicker
    // is a no-op) so this test can manually drive tick()'s own deadline-check loop once GetTime()
    // has been advanced - exactly what the real C_Timer.NewTicker(POLL_INTERVAL_SECONDS, tick) in
    // AuctionScan.lua would do on its own every 0.2s on a real client.
    'C_Timer = { After = function() end, NewTicker = function(interval, fn) _G.__ticker = fn; return { Cancel = function() end } end }',
    `_MOCK = { browseResults = {}, itemSearchResults = {} }`,
    `for _, id in ipairs({${itemIds.join(',')}}) do table.insert(_MOCK.browseResults, { itemKey = { itemID = id } }) end`,
    'C_AuctionHouse = {',
    '  GetBrowseResults = function() return _MOCK.browseResults end,',
    '  SendBrowseQuery = function(query) return true end,',
    '  IsThrottledMessageSystemReady = function() return true end,',
    '  GetItemKeyInfo = function(key) return { isCommodity = false } end,',
    '  SendSearchQuery = function(key, sorts, exact) return true end,',
    '  GetNumItemSearchResults = function(key) local list = _MOCK.itemSearchResults[key.itemID] or {}; return #list end,',
    '  GetItemSearchResultInfo = function(key, index) local list = _MOCK.itemSearchResults[key.itemID] or {}; return list[index] end,',
    '  GetNumCommoditySearchResults = function(itemId) return 0 end,',
    '  GetCommoditySearchResultInfo = function(itemId, index) return nil end,',
    '}',
    'function CreateFrame(frameType)',
    '  local frame = { _scripts = {} }',
    '  function frame:RegisterEvent(event) end',
    '  function frame:SetScript(kind, fn) self._scripts[kind] = fn end',
    '  _LAST_FRAME = frame',
    '  return frame',
    'end',
    'function _TriggerFrameEvent(event, arg)',
    '  local fn = _LAST_FRAME and _LAST_FRAME._scripts["OnEvent"]',
    '  if fn then fn(_LAST_FRAME, event, arg) end',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['AuctionScan.lua']);
  return L;
}

function advanceTimeAndTick(L, seconds) {
  run(L, `_G.__now = ${seconds}`);
  run(L, 'if _G.__ticker then _G.__ticker() end');
}

function main() {
  test('REGRESSION (real live bug, 2026-12-14, the actual fix): an item that got NO response in the first pass, but DOES get a real response during the retry pass, ends up with its real data and is NOT reported as starved - this is the real "Mining Pick" scenario, fixed', () => {
    const L = freshState([1, 2]);
    // item 1: a real listing, resolved normally via its own event in the first pass.
    run(L, '_MOCK.itemSearchResults[1] = { { buyoutAmount = 1600, quantity = 1 } }');
    run(L, 'ns.AuctionScan.Scan(function(results, starvedCount) _RESULTS = results; _STARVED_COUNT = starvedCount end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // queues both items into inFlight
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 1)'); // item 1 finalizes with real data
    // item 2 gets no response at all in the first pass - advance past PER_ITEM_TIMEOUT_SECONDS (8)
    // and run the ticker's deadline-check loop, same as a real client's own C_Timer.NewTicker would.
    // This should NOT finish the scan yet - it should kick off a bounded retry pass instead.
    advanceTimeAndTick(L, 9);
    run(L, '_doneFiredAfterFirstPass = _RESULTS ~= nil');
    assert.strictEqual(getGlobal(L, '_doneFiredAfterFirstPass', 'boolean'), false, 'the scan must not finalize yet - it should be retrying item 2, not giving up after one timeout');

    // Now simulate the real fix actually working: item 2 finally gets real data and a real event
    // during the retry pass (a longer timeout genuinely giving the server enough time to answer).
    run(L, '_MOCK.itemSearchResults[2] = { { buyoutAmount = 1600, quantity = 1 } }');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 2)');

    run(L, '_item2Listings = _RESULTS[2] and _RESULTS[2].totalListings or -1');
    run(L, '_starved = _STARVED_COUNT');
    assert.strictEqual(getGlobal(L, '_item2Listings', 'number'), 1, 'item 2 must end up with its REAL data (1 real listing) once the retry succeeds, not the false "0 listings" the first pass alone would have reported');
    assert.strictEqual(getGlobal(L, '_starved', 'number'), 0, 'a retry that actually succeeded must not be reported as still-starved');
  });

  test('an item that STILL gets no response even after the retry pass is honestly reported as starved (not silently trusted as confirmed-empty)', () => {
    const L = freshState([1, 2]);
    run(L, '_MOCK.itemSearchResults[1] = { { buyoutAmount = 1600, quantity = 1 } }');
    run(L, 'ns.AuctionScan.Scan(function(results, starvedCount) _RESULTS = results; _STARVED_COUNT = starvedCount end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 1)');
    advanceTimeAndTick(L, 9); // first-pass timeout for item 2 -> kicks off the retry pass
    // item 2 never gets a response in the retry pass either - advance past the longer
    // RETRY_TIMEOUT_SECONDS (20) from when the retry started (GetTime()==9) and tick again.
    advanceTimeAndTick(L, 30);

    run(L, '_item2HasEntry = _RESULTS[2] ~= nil');
    run(L, '_item2Listings = _RESULTS[2] and _RESULTS[2].totalListings or -1');
    run(L, '_starved = _STARVED_COUNT');
    assert.strictEqual(getGlobal(L, '_item2HasEntry', 'boolean'), true, 'item 2 must still be recorded (not silently dropped) - the same honest-accounting guarantee as the 2026-12-01 fix');
    assert.strictEqual(getGlobal(L, '_item2Listings', 'number'), 0, 'item 2 finalizes at 0 listings (no real data ever arrived, even after a retry)');
    assert.strictEqual(getGlobal(L, '_starved', 'number'), 1, 'must be honestly reported as still-starved after a real retry also failed, not silently trusted as confirmed-empty');

    // AuctionScan.LastStarvedDetails() (exposed via /sophieauctionapidebug)
    // should let a later debug command inspect exactly which item(s) stayed starved, plus their
    // real isCommodity classification - the "misclassified item" theory this was built to check.
    run(L, '_lastStarvedCount = #ns.AuctionScan.LastStarvedDetails()');
    run(L, '_lastStarvedItemId = ns.AuctionScan.LastStarvedDetails()[1].itemId');
    assert.strictEqual(getGlobal(L, '_lastStarvedCount', 'number'), 1);
    assert.strictEqual(getGlobal(L, '_lastStarvedItemId', 'number'), 2);
  });

  test('a genuinely-confirmed-empty item (a real event DID arrive in the first pass, it just reported zero listings) is NOT flagged as timeout-starved and gets no retry at all', () => {
    const L = freshState([1, 2]);
    run(L, '_MOCK.itemSearchResults[1] = { { buyoutAmount = 1600, quantity = 1 } }');
    // item 2's mock search results stay an empty list - GetNumItemSearchResults(key) returns 0 -
    // simulating a REAL server answer of "zero current listings," not a missing response.
    run(L, 'ns.AuctionScan.Scan(function(results, starvedCount) _RESULTS = results; _STARVED_COUNT = starvedCount end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 1)'); // item 1 finalizes with real data
    // item 2 DOES get a real event (marks entry.gotEvent = true) - but tryFinalize's own early
    // return still can't finalize a 0-listing item before the deadline (by design, genuinely-empty
    // and not-yet-answered look identical at that API level) - so it stays pending until the
    // deadline, same as the starved case above, but THIS time a real event already arrived.
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 2)');
    advanceTimeAndTick(L, 9);

    run(L, '_item2Listings = _RESULTS[2].totalListings');
    run(L, '_starved = _STARVED_COUNT');
    assert.strictEqual(getGlobal(L, '_item2Listings', 'number'), 0, 'item 2 still finalizes at 0 listings (genuinely empty)');
    assert.strictEqual(getGlobal(L, '_starved', 'number'), 0, 'a confirmed-empty item (real event arrived) must NOT be counted as timeout-starved, and the scan must finish immediately, no retry needed');
  });

  test('no starved items at all reports a starved count of exactly 0, not nil/missing', () => {
    const L = freshState([1]);
    run(L, '_MOCK.itemSearchResults[1] = { { buyoutAmount = 1600, quantity = 1 } }');
    run(L, 'ns.AuctionScan.Scan(function(results, starvedCount) _STARVED_COUNT = starvedCount end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 1)');
    run(L, '_starved = _STARVED_COUNT');
    assert.strictEqual(getGlobal(L, '_starved', 'number'), 0);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
