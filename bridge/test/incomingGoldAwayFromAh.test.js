'use strict';
// incomingGoldAwayFromAh.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-01 live feedback: "/sophieincoming should be used while I am away from the AH."
// The live AH query itself genuinely requires the Auction House open (the server only answers
// owned-auction queries during an active AH session), so IncomingGoldAdvisor.lua now caches the
// last real result per character and auto-refreshes it on every AUCTION_HOUSE_SHOW, answering an
// away-from-AH question from that cache instead. This test drives the real file through both
// paths with a minimal in-Lua C_AuctionHouse/CreateFrame mock (same technique as
// auctionScanBrowseFix.test.js), plus the real CharacterStore.lua for the per-character cache.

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
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.AuctionScan = { FormatAge = function(updatedAt) return "12 minutes ago" end }',
    'SophieDB = {}',
    '_AH_OPEN = false',
    'AuctionHouseFrame = { IsShown = function() return _AH_OPEN end }',
    'Enum = { AuctionStatus = { Active = 0, Sold = 1 } }',
    '_MOCK = { ownedAuctions = {}, queryCount = 0 }',
    'C_AuctionHouse = {',
    '  GetOwnedAuctions = function() return _MOCK.ownedAuctions end,',
    '  QueryOwnedAuctions = function(sorts) _MOCK.queryCount = _MOCK.queryCount + 1; return true end,',
    '}',
    // Minimal CreateFrame mock - two independent frames get created by this file (the manual
    // on-demand listenFrame, and the passive autoFrame registered at load time) - track both by
    // the event each one registers, since that is how the test tells them apart.
    '_FRAMES_BY_EVENT = {}',
    'function CreateFrame(frameType)',
    '  local frame = { _scripts = {} }',
    '  function frame:RegisterEvent(event) _FRAMES_BY_EVENT[event] = frame end',
    '  function frame:SetScript(kind, fn) self._scripts[kind] = fn end',
    '  return frame',
    'end',
    'function _TriggerFrameEvent(event, arg)',
    '  local frame = _FRAMES_BY_EVENT[event]',
    '  local fn = frame and frame._scripts["OnEvent"]',
    '  if fn then fn(frame, event, arg) end',
    'end',
    '_LINES = {}',
    'function _RecordingPrint(line) table.insert(_LINES, line) end',
  ].join('\n'));
  loadAddonFiles(L, ['CharacterStore.lua', 'IncomingGoldAdvisor.lua']);
  return L;
}

function lastLine(L) {
  run(L, '_LAST_LINE = _LINES[#_LINES]');
  return getGlobal(L, '_LAST_LINE', 'string');
}

function main() {
  test('away from the AH with no cache yet: an honest "no data yet" message, never a crash or a fabricated number', () => {
    const L = freshState();
    run(L, 'ns.ReportIncomingGold(_RecordingPrint)');
    assert.ok(lastLine(L).toLowerCase().includes("don't have any auction data yet"));
  });

  test('REGRESSION: at the AH, a manual check does a live query, reports the real total, AND saves it to the per-character cache', () => {
    const L = freshState();
    run(L, '_AH_OPEN = true');
    run(L, [
      '_MOCK.ownedAuctions = {',
      '  { status = Enum.AuctionStatus.Sold, bidAmount = 300000 },', // 30g sold
      '  { status = Enum.AuctionStatus.Active, buyoutAmount = 50000 },', // 5g still possible
      '}',
      'ns.ReportIncomingGold(_RecordingPrint)',
    ].join('\n'));
    run(L, '_queryCount = _MOCK.queryCount');
    assert.strictEqual(getGlobal(L, '_queryCount', 'number'), 1, 'a live query must actually have been sent while at the AH');

    // Simulates the real OWNED_AUCTIONS_UPDATED event arriving.
    run(L, '_TriggerFrameEvent("OWNED_AUCTIONS_UPDATED")');
    const line = lastLine(L);
    assert.ok(line.includes('30g') && line.includes('sold'), `expected the sold total in the reply, got: ${line}`);
    assert.ok(line.includes('5g') && line.includes('if your remaining'), `expected the possible total in the reply, got: ${line}`);
  });

  test("REGRESSION (the actual live request): away from the AH AFTER a prior visit answers from the cache, with an honest age note, not an error", () => {
    const L = freshState();
    // First, a real visit at the AH (mirrors the previous test's flow) to populate the cache.
    run(L, '_AH_OPEN = true');
    run(L, [
      '_MOCK.ownedAuctions = { { status = Enum.AuctionStatus.Sold, bidAmount = 200000 } }',
      'ns.ReportIncomingGold(_RecordingPrint)',
      '_TriggerFrameEvent("OWNED_AUCTIONS_UPDATED")',
    ].join('\n'));

    // Now walk away from the Auction House and ask again.
    run(L, '_AH_OPEN = false');
    run(L, 'ns.ReportIncomingGold(_RecordingPrint)');
    const line = lastLine(L);
    assert.ok(line.includes('12 minutes ago'), `expected the cache age note, got: ${line}`);
    assert.ok(line.includes('20g') && line.includes('sold'), `expected the CACHED sold total (not a fresh query), got: ${line}`);
  });

  test('REGRESSION: visiting the Auction House (AUCTION_HOUSE_SHOW) silently refreshes the cache even if the player never runs the command themselves', () => {
    const L = freshState();
    run(L, '_AH_OPEN = true');
    run(L, [
      '_MOCK.ownedAuctions = { { status = Enum.AuctionStatus.Sold, bidAmount = 999900 } }', // ~99g99s
      '_TriggerFrameEvent("AUCTION_HOUSE_SHOW")', // the passive auto-refresh, no command typed
    ].join('\n'));
    run(L, '_queryCount = _MOCK.queryCount');
    assert.strictEqual(getGlobal(L, '_queryCount', 'number'), 1, 'visiting the AH alone must have triggered the auto-refresh query');
    assert.strictEqual(lastLine(L), undefined, 'the auto-refresh must be silent - it must never print anything on its own');

    run(L, '_TriggerFrameEvent("OWNED_AUCTIONS_UPDATED")'); // the query's own result arrives
    run(L, '_AH_OPEN = false')
    run(L, 'ns.ReportIncomingGold(_RecordingPrint)'); // now ask, away from the AH
    const line = lastLine(L);
    assert.ok(line.includes('99g 99s'), `expected the silently-cached total to be usable afterward, got: ${line}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
