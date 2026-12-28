'use strict';
// auctionScanPagination.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// SECOND live bug reported 2026-12-01, same day as the favorites-shortcut fix: a scan only ever
// covered ~161 items on an AH with clearly thousands listed. Root cause (verified against
// warcraft.wiki.gg): C_AuctionHouse.SendBrowseQuery() only loads ONE batch of up to 500 results;
// HasFullBrowseResults()/RequestMoreBrowseResults() exist specifically to page through the rest,
// and nothing in this file ever called them. This test drives the real file's new
// requestMoreIfNeeded/awaitBrowseResponse pagination loop through a simulated multi-page AH.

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

// `pagesAvailable` controls how many times _MOCK.hasFull reports false before finally reporting
// true, simulating an AH with that many 500-item batches. Each RequestMoreBrowseResults() call
// appends `itemsPerPage` more distinct items to the browse results, same as a real server adding
// the next batch to C_AuctionHouse.GetBrowseResults().
function freshState(pagesAvailable, itemsPerPage) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'function GetTime() return 0 end',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
    `_MOCK = { browseResults = {}, pagesAvailable = ${pagesAvailable}, itemsPerPage = ${itemsPerPage}, pagesServed = 0, requestMoreCount = 0, itemSearchResults = {} }`,
    // Page 1 arrives as part of the initial SendBrowseQuery itself (same as the real AH).
    'for i = 1, _MOCK.itemsPerPage do table.insert(_MOCK.browseResults, { itemKey = { itemID = i } }) end',
    '_MOCK.pagesServed = 1',
    'C_AuctionHouse = {',
    '  GetBrowseResults = function() return _MOCK.browseResults end,',
    '  SendBrowseQuery = function(query) return true end,',
    '  IsThrottledMessageSystemReady = function() return true end,',
    '  HasFullBrowseResults = function() return _MOCK.pagesServed >= _MOCK.pagesAvailable end,',
    '  RequestMoreBrowseResults = function()',
    '    _MOCK.requestMoreCount = _MOCK.requestMoreCount + 1',
    '    _MOCK.pagesServed = _MOCK.pagesServed + 1',
    '    local base = (_MOCK.pagesServed - 1) * _MOCK.itemsPerPage',
    '    for i = 1, _MOCK.itemsPerPage do table.insert(_MOCK.browseResults, { itemKey = { itemID = base + i } }) end',
    '    return true',
    '  end,',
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
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
  ].join('\n'));
  loadAddonFiles(L, ['AuctionScan.lua']);
  return L;
}

function main() {
  test('REGRESSION (live, 2026-12-01, second report): a 3-page AH (1500 items) gets fully paged through, not left at the first 500', () => {
    const L = freshState(3, 500);
    run(L, 'ns.AuctionScan.Scan(function() end, nil)'); // sends the initial query (page 1 already "arrived")
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // page 1 result -> HasFullBrowseResults() false -> requests page 2
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // page 2 result -> still false -> requests page 3
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // page 3 result -> HasFullBrowseResults() now true -> starts the real scan

    run(L, '_requestCount = _MOCK.requestMoreCount');
    assert.strictEqual(getGlobal(L, '_requestCount', 'number'), 2, 'RequestMoreBrowseResults must be called exactly twice to get all 3 pages (page 1 is the initial query itself)');

    run(L, '_total = ns.AuctionScan.Progress().total');
    assert.strictEqual(getGlobal(L, '_total', 'number'), 1500, 'the final item set must cover ALL 3 pages (1500 items), not just the first 500');
  });

  test('a single-page AH (HasFullBrowseResults true immediately) never calls RequestMoreBrowseResults at all', () => {
    const L = freshState(1, 161); // mirrors the real live report: 161 items, fully loaded on the first page
    run(L, 'ns.AuctionScan.Scan(function() end, nil)');
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")');
    run(L, '_requestCount = _MOCK.requestMoreCount');
    assert.strictEqual(getGlobal(L, '_requestCount', 'number'), 0, 'a genuinely single-page result must not trigger any extra page requests');
    run(L, '_total = ns.AuctionScan.Progress().total');
    assert.strictEqual(getGlobal(L, '_total', 'number'), 161);
  });

  test('the MAX_BROWSE_BATCHES safety cap stops an AH that (implausibly) never reports HasFullBrowseResults() = true, instead of looping forever', () => {
    const L = freshState(1000, 10); // "never finishes" - pagesAvailable far beyond the safety cap
    run(L, 'ns.AuctionScan.Scan(function() end, nil)');
    // Drive it well past the cap - each event synchronously triggers the next request (no real
    // timer needed, since C_Timer.After is a no-op in this harness and the event path is primary).
    run(L, 'for i = 1, 60 do _TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED") end');
    run(L, '_requestCount = _MOCK.requestMoreCount');
    const requestCount = getGlobal(L, '_requestCount', 'number');
    assert.ok(requestCount <= 40, `expected the safety cap to stop requesting more pages well before 60, got ${requestCount} requests`);
    // And the scan must still have actually STARTED (not stuck forever) using whatever was gathered.
    run(L, '_total = ns.AuctionScan.Progress().total');
    assert.ok(getGlobal(L, '_total', 'number') > 0, 'must fall through to scanning whatever was gathered once the cap is hit, not hang indefinitely');
  });

  test('REGRESSION (live, 2026-12-01, same day): AuctionScan.Run only prints a page-gathering update every 10th page, not on every single one', () => {
    const L = freshState(25, 100); // 25 pages - enough to see the throttle kick in more than once
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)');
    for (let i = 0; i < 24; i++) {
      run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")');
    }
    run(L, [
      '_gatherLines = 0',
      'for _, line in ipairs(_LINES) do',
      '  if line:find("gathering auction listings", 1, true) then _gatherLines = _gatherLines + 1 end',
      'end',
    ].join('\n'));
    const gatherLines = getGlobal(L, '_gatherLines', 'number');
    assert.ok(gatherLines <= 3, `expected at most ~2-3 throttled page updates across 25 pages, got ${gatherLines} (spam regression)`);
    assert.ok(gatherLines >= 1, 'expected at least one page update for a 25-page gather, got none');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
