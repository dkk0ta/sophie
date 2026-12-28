'use strict';
// auctionScanBrowseFix.test.js -- real Lua-VM regression coverage (via luaVm.js/fengari) for the
// live bug found 2026-12-01: /sophiescan reported "3 items checked" when the Auction House's
// own Browse tab happened to auto-show 3 favorited items - AuctionScan.lua's beginWithBrowseResults
// used to check "is anything already in GetBrowseResults()?" FIRST and, if so, scan ONLY that,
// skipping the broad "scan everything" query entirely. This test builds a minimal in-Lua mock of
// CreateFrame/C_AuctionHouse/Enum/AuctionHouseFrame (none of which the shared luaVm.js harness
// stubs, since they're specific to this one file) and reproduces the exact scenario: pre-existing
// browse results present, then confirms the real fix actually sends the broad query and, once a
// real AUCTION_HOUSE_BROWSE_RESULTS_UPDATED event arrives with a bigger result set, scans the
// FULL set rather than the original small one.
//
// This also would have caught the forward-reference bug from writing this fix (install()'s event
// handler called `startWithKeys` before it was reordered to be declared earlier in the file) -
// exactly the class of real runtime bug luaSyntax.test.js (pure parsing) can never catch.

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

// Builds a fresh Lua state with a minimal CreateFrame/C_AuctionHouse/Enum/AuctionHouseFrame mock,
// then loads the real AuctionScan.lua. `favoriteItemIds` seeds GetBrowseResults() as if the AH's
// own UI had already auto-shown that many favorited items BEFORE any scan starts - the exact
// live-reported scenario.
function freshState(favoriteItemIds) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'function GetTime() return 0 end',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1, CommonQuality = 2, UncommonQuality = 3, RareQuality = 4, EpicQuality = 5, LegendaryQuality = 6, ArtifactQuality = 7 },',
    '  AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
    '_MOCK = { browseResults = {}, sentBrowseQueryCount = 0, itemSearchResults = {} }',
    `for _, id in ipairs({${favoriteItemIds.join(',')}}) do table.insert(_MOCK.browseResults, { itemKey = { itemID = id } }) end`,
    'C_AuctionHouse = {',
    '  GetBrowseResults = function() return _MOCK.browseResults end,',
    '  SendBrowseQuery = function(query) _MOCK.sentBrowseQueryCount = _MOCK.sentBrowseQueryCount + 1; return true end,',
    '  IsThrottledMessageSystemReady = function() return true end,',
    '  GetItemKeyInfo = function(key) return { isCommodity = false } end,',
    '  SendSearchQuery = function(key, sorts, exact) return true end,',
    '  GetNumItemSearchResults = function(key) local list = _MOCK.itemSearchResults[key.itemID] or {}; return #list end,',
    '  GetItemSearchResultInfo = function(key, index) local list = _MOCK.itemSearchResults[key.itemID] or {}; return list[index] end,',
    '  GetNumCommoditySearchResults = function(itemId) return 0 end,',
    '  GetCommoditySearchResultInfo = function(itemId, index) return nil end,',
    '}',
    // Minimal CreateFrame mock - just enough for RegisterEvent/SetScript/GetScript and this
    // test's own _TriggerFrameEvent helper below. Only ONE frame is ever created by this file
    // (install() guards with `if scanFrame then return end`), so _LAST_FRAME is unambiguous.
    'function CreateFrame(frameType)',
    '  local frame = { _events = {}, _scripts = {} }',
    '  function frame:RegisterEvent(event) self._events[event] = true end',
    '  function frame:SetScript(kind, fn) self._scripts[kind] = fn end',
    '  function frame:GetScript(kind) return self._scripts[kind] end',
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
  test('REGRESSION (live, 2026-12-01): the broad query IS sent despite 3 pre-existing favorites, and the scan ends up covering the FULL browse result set once it arrives, not just the original 3', () => {
    const L = freshState([101, 102, 103]);
    run(L, '_ok, _reason = ns.AuctionScan.Scan(function() end, nil)');
    assert.strictEqual(getGlobal(L, '_ok', 'boolean'), true);

    run(L, '_sentCount1 = _MOCK.sentBrowseQueryCount');
    assert.strictEqual(getGlobal(L, '_sentCount1', 'number'), 1, 'the broad browse query must actually be sent, not skipped because favorites were already present');

    // The real AH, after SendBrowseQuery, eventually fires AUCTION_HOUSE_BROWSE_RESULTS_UPDATED
    // with the FULL result set (here: the 3 original favorites + 2 more items that only the broad
    // query would ever surface).
    run(L, [
      '_MOCK.browseResults = {',
      '  { itemKey = { itemID = 101 } }, { itemKey = { itemID = 102 } }, { itemKey = { itemID = 103 } },',
      '  { itemKey = { itemID = 201 } }, { itemKey = { itemID = 202 } },',
      '}',
      '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")',
    ].join('\n'));
    run(L, '_total = ns.AuctionScan.Progress().total');
    assert.strictEqual(getGlobal(L, '_total', 'number'), 5, 'once the real browse-results event arrives, the scan must cover the FULL 5-item set, not just the 3 originally-present favorites');
  });

  test('if the broad query itself cannot be sent (e.g. Enum.AuctionHouseFilter missing on this server), the scan falls back to whatever was already browsed rather than scanning nothing', () => {
    const L = freshState([101, 102]);
    run(L, 'Enum.AuctionHouseFilter = nil'); // simulates sendBrowseQueryForEverything() being unable to build a filter list
    run(L, 'ns.AuctionScan.Scan(function() end, nil)');
    run(L, '_sentCount = _MOCK.sentBrowseQueryCount');
    assert.strictEqual(getGlobal(L, '_sentCount', 'number'), 0, 'the broad query must not have been sent at all');
    run(L, '_total = ns.AuctionScan.Progress().total');
    assert.strictEqual(getGlobal(L, '_total', 'number'), 2, 'falls back to the 2 already-browsed items instead of scanning nothing');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
