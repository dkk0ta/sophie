'use strict';
// auctionScanIntentRouting.test.js -- real behavioral coverage (via the fengari Lua VM harness,
// see luaVm.js) for the 2026-12-03 auction-scan intent fallback in NaturalLanguageCommand.lua.
// "auction scan now" fell through to the plain AI ask, which hallucinated
// "Auction scan is a retail feature, WoW: Forever doesn't have that" - it contains none of
// AUCTION_DEALS's exact phrases ("scan the auction house", "scan the ah", ...), and
// SCAN_PROGRESS's phrases are deliberately about a scan ALREADY running, not starting one. Same
// "NL pattern too narrow" bug class as the macro fallback (macroIntentRouting.test.js).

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
    '_SCAN_CALL_COUNT = 0',
    'SlashCmdList.SOPHIESCAN = function() _SCAN_CALL_COUNT = _SCAN_CALL_COUNT + 1 end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function routeAndCount(L, text) {
  run(L, '_SCAN_CALL_COUNT = 0');
  run(L, `ns.TryLocalCommand(${JSON.stringify(text)})`);
  return getGlobal(L, '_SCAN_CALL_COUNT', 'number');
}

function main() {
  test('REGRESSION (the actual live bug): "auction scan now" now routes to /sophiescan', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'auction scan now'), 1);
  });

  test('"can you run an ah scan" also triggers (word "ah" as a standalone word)', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'can you run an ah scan'), 1);
  });

  test('"start an auction scan please" also triggers', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'start an auction scan please'), 1);
  });

  test('the "ah" word match does not fire on a word that merely contains "ah" (e.g. "chair")', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'scan my chair for something'), 0);
  });

  test('"scan" with no auction/ah context at all does not trigger', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'scan the dungeon for traps'), 0);
  });

  test('"auction" with no "scan" word does not trigger this fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndCount(L, 'how much is this worth at auction'), 0);
  });

  test('existing exact AUCTION_DEALS phrasing ("scan the ah") is unaffected - still routes to the deal finder, not this fallback', () => {
    const L = freshState();
    run(L, '_DEALS_CALLS = 0');
    run(L, 'ns.FindAuctionDeals = function() _DEALS_CALLS = _DEALS_CALLS + 1 end');
    run(L, "ns.TryLocalCommand('scan the ah')");
    run(L, '_DEALS_COUNT = _DEALS_CALLS');
    const dealsCount = getGlobal(L, '_DEALS_COUNT', 'number');
    const scanCount = getGlobal(L, '_SCAN_CALL_COUNT', 'number');
    assert.strictEqual(dealsCount, 1, 'should still reach the existing AUCTION_DEALS action');
    assert.strictEqual(scanCount, 0, 'should NOT also fire the new fallback');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
