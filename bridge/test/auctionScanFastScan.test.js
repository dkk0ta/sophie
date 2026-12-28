'use strict';
// auctionScanFastScan.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-01 fast bulk scan (C_AuctionHouse.ReplicateItems), built on the user's explicit request
// after confirming live (via /sophiedebug auctionapi) that the API exists on this real
// Blizzard WoW: Forever server. User's explicit choice: fast scan is the DEFAULT, with
// ns.FeatureEnabled("auctionScanFast") as the off-switch, falling back to the existing slow scan
// automatically whenever fast isn't usable (cooldown, feature off, API missing, or a timeout).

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

// `fastFeatureEnabled` controls ns.FeatureEnabled("auctionScanFast"); `replicateRows` seeds the
// mock ReplicateItems data as a JS array of {itemID, count, buyoutPrice}. Also wires a minimal
// slow-scan mock (browse query resolves immediately, empty result set) so a fallback to the slow
// path in these tests completes cleanly rather than hanging mid-browse-query.
function freshState(fastFeatureEnabled, replicateRows) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    `ns.FeatureEnabled = function(key) if key == "auctionScanFast" then return ${fastFeatureEnabled} end return true end`,
    'function GetTime() return 0 end',
    'SophieDB = {}',
    'AuctionHouseFrame = { IsShown = function() return true end }',
    'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
    `_REPLICATE_ROWS = {${replicateRows.map((r) => `{ itemID = ${r.itemID}, count = ${r.count}, buyoutPrice = ${r.buyoutPrice} }`).join(',')}}`,
    '_MOCK = { replicateCallCount = 0, browseResults = {} }',
    'C_AuctionHouse = {',
    '  ReplicateItems = function() _MOCK.replicateCallCount = _MOCK.replicateCallCount + 1; return true end,',
    '  GetNumReplicateItems = function() return #_REPLICATE_ROWS end,',
    '  GetReplicateItemInfo = function(index)',
    '    local row = _REPLICATE_ROWS[index + 1]', // test's rows are 1-indexed Lua-side; real index arg is 0-based
    '    if not row then return nil end',
    '    return nil, nil, row.count, nil, nil, nil, nil, nil, nil, row.buyoutPrice, nil, nil, nil, nil, nil, nil, row.itemID, true',
    '  end,',
    // Minimal slow-scan mock so a fallback completes instantly with an honest "nothing to check" -
    // these tests are about fast-scan DISPATCH, not slow-scan behavior (covered elsewhere).
    '  GetBrowseResults = function() return _MOCK.browseResults end,',
    '  SendBrowseQuery = function(query) return true end,',
    '  IsThrottledMessageSystemReady = function() return true end,',
    '}',
    'function CreateFrame(frameType)',
    '  local frame = { _scripts = {} }',
    '  function frame:RegisterEvent(event) end',
    '  function frame:SetScript(kind, fn) self._scripts[kind] = fn; _FRAME_BY_SCRIPT = _FRAME_BY_SCRIPT or {}; table.insert(_FRAME_BY_SCRIPT, frame) end',
    '  _LAST_FRAME = frame',
    '  return frame',
    'end',
    // Fires the OnEvent handler of whichever frame was created MOST RECENTLY with that script -
    // installReplicate() and the slow scan\'s install() each create their own frame.
    'function _TriggerLastFrameEvent(event, arg)',
    '  local fn = _LAST_FRAME and _LAST_FRAME._scripts["OnEvent"]',
    '  if fn then fn(_LAST_FRAME, event, arg) end',
    'end',
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
  ].join('\n'));
  loadAddonFiles(L, ['AuctionScan.lua']);
  run(L, 'ns.AuctionScan.Attach(SophieDB)'); // real addon does this via UI.lua at ADDON_LOADED
  return L;
}

function lastLine(L) {
  run(L, '_LAST_LINE = _LINES[#_LINES]');
  return getGlobal(L, '_LAST_LINE', 'string');
}

function allLines(L) {
  run(L, '_ALL_LINES = table.concat(_LINES, "|")');
  return getGlobal(L, '_ALL_LINES', 'string');
}

function main() {
  test('REGRESSION: with the feature on and no cooldown, /sophiescan uses the fast scan - ReplicateItems is actually called', () => {
    const L = freshState(true, [{ itemID: 1, count: 1, buyoutPrice: 10000 }]);
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)');
    run(L, '_calls = _MOCK.replicateCallCount');
    assert.strictEqual(getGlobal(L, '_calls', 'number'), 1, 'ReplicateItems must actually be called when the fast path is chosen');
  });

  test('REGRESSION: a real REPLICATE_ITEM_LIST_UPDATE event aggregates rows into one entry per distinct item and reports a real completion message', () => {
    const L = freshState(true, [
      { itemID: 100, count: 1, buyoutPrice: 10000 }, // two separate listings of the SAME item...
      { itemID: 100, count: 2, buyoutPrice: 15000 }, // ...this one's cheaper per-unit (7500/unit vs 10000/unit)
      { itemID: 200, count: 1, buyoutPrice: 5000 },
    ]);
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)');
    run(L, '_TriggerLastFrameEvent("REPLICATE_ITEM_LIST_UPDATE")');
    const line = lastLine(L);
    assert.ok(line.includes('2 distinct item'), `expected 2 DISTINCT items (100 and 200) despite 3 total rows, got: ${line}`);
    assert.ok(line.includes('3 total auction'), `expected the raw row count (3) reported too, got: ${line}`);

    // Confirms the cheaper-per-unit listing actually won, and the cache now has real data a
    // tooltip could read - same cache the slow scan and appendAuctionLine both use.
    run(L, '_cached100 = ns.AuctionScan.Cached(100)');
    run(L, '_lowest100 = _cached100.lowestUnitPrice');
    assert.strictEqual(getGlobal(L, '_lowest100', 'number'), 7500, 'the lowest PER-UNIT price across both of item 100\'s listings must win, not just the first row seen');
  });

  test('REGRESSION: the 15-minute account-wide cooldown is respected - a second scan soon after the first falls back to the slow method with an honest message, and does NOT call ReplicateItems again', () => {
    const L = freshState(true, [{ itemID: 1, count: 1, buyoutPrice: 10000 }]);
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)');
    run(L, '_TriggerLastFrameEvent("REPLICATE_ITEM_LIST_UPDATE")'); // first scan completes, consumes the cooldown

    run(L, '_LINES = {}'); // reset to isolate the second call's own output
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)'); // immediately re-run - cooldown has NOT elapsed
    run(L, '_calls = _MOCK.replicateCallCount');
    assert.strictEqual(getGlobal(L, '_calls', 'number'), 1, 'ReplicateItems must not be called a second time while still on cooldown');
    const line = allLines(L);
    assert.ok(line.toLowerCase().includes('cooling down'), `expected an honest cooldown message, got: ${line}`);
  });

  test('REGRESSION: turning the auctionScanFast feature OFF always uses the slow scan, even though ReplicateItems is available and off cooldown', () => {
    const L = freshState(false, [{ itemID: 1, count: 1, buyoutPrice: 10000 }]);
    run(L, 'ns.AuctionScan.Run(_RecordingPrint)');
    run(L, '_calls = _MOCK.replicateCallCount');
    assert.strictEqual(getGlobal(L, '_calls', 'number'), 0, 'ReplicateItems must never be called while the feature toggle is off');
  });

  test('REGRESSION: if ReplicateItems itself is unavailable (older client), /sophiescan silently uses the slow scan without ever attempting the fast one', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'function GetTime() return 0 end',
      'SophieDB = {}',
      'AuctionHouseFrame = { IsShown = function() return true end }',
      'Enum = { AuctionHouseFilter = { PoorQuality = 1 }, AuctionHouseSortOrder = { Price = 1, Name = 2 } }',
      // No ReplicateItems/GetNumReplicateItems/GetReplicateItemInfo at all on this C_AuctionHouse.
      'C_AuctionHouse = {',
      '  GetBrowseResults = function() return {} end,',
      '  SendBrowseQuery = function(query) return true end,',
      '  IsThrottledMessageSystemReady = function() return true end,',
      '}',
      'function CreateFrame(frameType)',
      '  local frame = { _scripts = {} }',
      '  function frame:RegisterEvent(event) end',
      '  function frame:SetScript(kind, fn) self._scripts[kind] = fn end',
      '  return frame',
      'end',
      '_LINES = {}',
      'function _RecordingPrint(line) table.insert(_LINES, line) end',
    ].join('\n'));
    loadAddonFiles(L, ['AuctionScan.lua']);
    run(L, '_ok, _reason = ns.AuctionScan.Run(_RecordingPrint)');
    assert.strictEqual(getGlobal(L, '_ok', 'boolean'), true, 'the slow fallback must still succeed cleanly when ReplicateItems simply does not exist');
  });

  test('REGRESSION (live bug, 2026-12-13, same mistake as SLASH_SOPHIERELAYDEBUG1 before it): /sophieauctionapidebug is actually registered as a real slash command', () => {
    const L = freshState(true, []);
    // The SLASH_ variable's NAME must match its SlashCmdList handler key (SOPHIEAUCTIONAPIDEBUG,
    // not SOPHIEAUCTIONAPIDEBUG) - that's the actual pairing WoW's own slash-command registration
    // keys off, independent of the registered command TEXT (checked by the same assertion).
    // Corrected 2026-12-15: the 2026-12-14 "/sophieqwen -> /sophie" rename pass stripped "QWEN"
    // from this variable's NAME (not just its string value) without also renaming the SlashCmdList
    // handler key below to match, which silently broke the real in-game command - caught only by
    // live-testing in WoW itself, not by this test (which had been "fixed" to check the same
    // broken pairing).
    assert.strictEqual(getGlobal(L, 'SLASH_SOPHIEAUCTIONAPIDEBUG1', 'string'), '/sophieauctionapidebug',
      'the SLASH_x1 global must be set, or WoW never recognizes the command at all ("Type \'/help\'...")');
    run(L, '_isFn = type(SlashCmdList.SOPHIEAUCTIONAPIDEBUG) == "function"');
    assert.strictEqual(getGlobal(L, '_isFn', 'boolean'), true, 'SlashCmdList entry must be a real function');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
