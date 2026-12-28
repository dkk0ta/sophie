'use strict';
// auctionScanProgress.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-01 live request: "is there any way to know when Sophie is finished, or how far along?"
// AuctionScan.Run now (1) prints a throttled "X/Y items checked (Z%)" update every 25 percentage
// points while a scan runs, and (2) reports real live progress instead of a flat "already
// running" message if /sophiescan is run again while one is in flight.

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

// Seeds 8 browse-result items (above CONCURRENCY=6, so some genuinely queue rather than all
// starting in flight at once) and lets the test finalize them one at a time by giving each
// itemID real search results and firing ITEM_SEARCH_RESULTS_UPDATED for it.
function freshState() {
  const L = newWowLuaState(createState());
  const itemIds = [1, 2, 3, 4, 5, 6, 7, 8];
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'function GetTime() return 0 end',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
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
    // Immediately resolves the broad browse query (same trick the browse-fix test uses) so this
    // file's own tests can focus purely on per-item progress, not the browse-query handshake.
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
    '-- gives item itemID a real, non-empty search result so recordResult finalizes it on the first try',
    'function _MakeItemFindable(itemId) _MOCK.itemSearchResults[itemId] = { { buyoutAmount = 1000, quantity = 1 } } end',
  ].join('\n'));
  loadAddonFiles(L, ['AuctionScan.lua']);
  return L;
}

function main() {
  test('REGRESSION: re-running /sophiescan while one is already in progress reports REAL live progress, not a flat "already running" message', () => {
    const L = freshState();
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)'); // starts the scan - sends the broad browse query
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // the browse query's own results arrive - queues all 8 items
    run(L, '_linesBefore = #_LINES');
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)'); // the player re-runs the same command mid-scan
    run(L, '_lastLine = _LINES[#_LINES]');
    const line = getGlobal(L, '_lastLine', 'string');
    assert.ok(/\d+\/\d+ items checked \(\d+%\)/.test(line), `expected a real "N/M items checked (P%)" progress line, got: ${line}`);
    assert.ok(!line.toLowerCase().includes('already running'), 'must not fall back to the old flat message now that real progress is available');
  });

  test('REGRESSION: a long scan prints a throttled progress update as items finish, and a final "complete" message once all are done', () => {
    const L = freshState();
    run(L, [
      'for i = 1, 8 do _MakeItemFindable(i) end',
      'ns.AuctionScan.Run(_RecordingPrint)',
    ].join('\n'));
    run(L, '_TriggerFrameEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")'); // queues all 8 items
    // Finalize all 8 items one at a time, same as the real ITEM_SEARCH_RESULTS_UPDATED event
    // firing as each one's search result actually comes back from the server.
    for (let i = 1; i <= 8; i++) {
      run(L, `_TriggerFrameEvent("ITEM_SEARCH_RESULTS_UPDATED", ${i})`);
    }
    run(L, '_allLines = table.concat(_LINES, "|")');
    const allLines = getGlobal(L, '_allLines', 'string');
    assert.ok(/\(\d+%\)\.\.\.$|\(\d+%\)\.\.\./.test(allLines.replace(/\|/g, '\n')), `expected at least one throttled mid-scan percent update, got: ${allLines}`);
    assert.ok(allLines.includes('scan complete'), `expected a final completion message, got: ${allLines}`);
    assert.ok(allLines.includes('8 item'), `expected the final count to be all 8 items, got: ${allLines}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
