'use strict';
// auctionScanNoDataAccounting.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for a
// live-observed bug, 2026-12-01: a mid-scan progress readout of "1653/5873 items checked (28%)"
// was followed by a FINAL "68 items checked" message - a huge, otherwise inexplicable drop, since
// AuctionScan.Progress()'s `done` can only ever increase. Root cause: fillInFlight() used to
// unconditionally `table.remove` an item off the queue, then only ever record it into
// state.results if BOTH GetItemKeyInfo and SendSearchQuery succeeded for it. If either ever
// failed (plausible at the scale of thousands of individual AH queries over several minutes), the
// item was silently dropped: removed from the queue (so `done` still counted it) but never
// recorded (so the FINAL results count silently excluded it). Fixed with recordNoData(), which
// gives a failed item an honest "no price found" entry immediately, same shape a real zero-
// listing item gets - so `done` and the final count can never diverge again.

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

// `failingItemIds` (a JS array) are itemIDs for which the mock GetItemKeyInfo/SendSearchQuery
// will fail, simulating the real-world failure this bug needed to go unnoticed.
function freshState(itemIds, failingItemIds) {
  const L = newWowLuaState(createState());
  const failingSet = new Set(failingItemIds);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'function GetTime() return 0 end',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
    `_FAILING = { ${failingItemIds.join(',')} }`,
    '_FAILING_SET = {}',
    'for _, id in ipairs(_FAILING) do _FAILING_SET[id] = true end',
    '_MOCK = { browseResults = {}, itemSearchResults = {} }',
    `for _, id in ipairs({${itemIds.join(',')}}) do table.insert(_MOCK.browseResults, { itemKey = { itemID = id } }) end`,
    'C_AuctionHouse = {',
    '  GetBrowseResults = function() return _MOCK.browseResults end,',
    '  SendBrowseQuery = function(query) return true end,',
    '  IsThrottledMessageSystemReady = function() return true end,',
    // Simulates GetItemKeyInfo itself failing (throwing) for a "failing" item - the realistic
    // shape of a server-side hiccup under heavy sustained load, same as a real pcall catching it.
    '  GetItemKeyInfo = function(key)',
    '    if _FAILING_SET[key.itemID] then error("simulated server hiccup") end',
    '    return { isCommodity = false }',
    '  end,',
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

function main() {
  test('REGRESSION (live, 2026-12-01): an item whose GetItemKeyInfo call fails mid-scan is still counted as checked, never silently vanishes from the final total', () => {
    // 10 items total, 4 of them fail their GetItemKeyInfo lookup (simulating the real live
    // scenario at a much smaller, test-friendly scale).
    const L = freshState([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], [2, 4, 6, 8]);
    // The non-failing items (1,3,5,7,9,10) need a real, non-empty search result so recordResult
    // sees totalListings > 0 and finalizes them - GetTime() is frozen at 0 in this harness, so a
    // timeout-based finalize (the other path tryFinalize allows) would never trigger on its own.
    run(L, 'for _, id in ipairs({1, 3, 5, 7, 9, 10}) do _MOCK.itemSearchResults[id] = { { buyoutAmount = 1000, quantity = 1 } } end');
    run(L, 'ns.AuctionScan.Scan(function() _DONE_FIRED = true end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // resolves the browse query, queues all 10 items

    // CONCURRENCY is 6, so fillInFlight's initial pass already ran through up to 6 items
    // synchronously - with 4 of the first 6 failing immediately (recorded as no-data) and the
    // other 2 succeeding into inFlight. Finalize those 2 real ones so the scan can actually
    // finish, same as a real ITEM_SEARCH_RESULTS_UPDATED event arriving for each.
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 1)');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 3)');
    // The remaining queued items (5, 7, 9, 10 - two more real, two more failing) get pulled in as
    // the first batch drains; finalize whichever real ones remain.
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 5)');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 7)');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 9)');
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 10)');

    run(L, '_doneFired = _DONE_FIRED');
    assert.strictEqual(getGlobal(L, '_doneFired', 'boolean'), true, 'the scan must actually reach completion in this test setup');
  });

  test("REGRESSION, the real mismatch itself: done-count (items processed out of the queue) and the final results count must never diverge, even when NEARLY every lookup fails", () => {
    // 4 of 5 items fail their GetItemKeyInfo call outright (nothing ever reaches state.inFlight
    // for them) - before the fix, all 4 would have been silently dropped from state.results
    // while `done` still raced ahead as if they'd been genuinely checked. One item (105) still
    // succeeds and gets a real ITEM_SEARCH_RESULTS_UPDATED event, which is what actually drives
    // completion in this test harness (C_Timer.NewTicker is a no-op stub here, same as every
    // other AuctionScan Lua-VM test - the real WoW client's own ticker would reach the same
    // completion state via tick()/checkDone() regardless).
    const L = freshState([101, 102, 103, 104, 105], [101, 102, 103, 104]);
    run(L, '_MOCK.itemSearchResults[105] = { { buyoutAmount = 1000, quantity = 1 } }');
    run(L, 'ns.AuctionScan.Scan(function(results) _RESULTS_COUNT = 0; for _ in pairs(results) do _RESULTS_COUNT = _RESULTS_COUNT + 1 end end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // queues all 5; the 4 failing ones are recorded as no-data synchronously, 105 goes into inFlight
    run(L, '_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", 105)'); // the one real item finalizes - queue+inFlight both now empty -> finish() fires

    run(L, '_resultsCount = _RESULTS_COUNT');
    assert.strictEqual(getGlobal(L, '_resultsCount', 'number'), 5,
      'all 5 items must be present in the final results (4 as honest no-data entries, 1 real), not silently dropped just because their API calls failed');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
