'use strict';
// incomingGoldRouting.test.js -- real behavioral coverage (via the fengari Lua VM harness, see
// luaVm.js) for the 2026-12-01 "how much gold is incoming" feature's NATURAL-LANGUAGE ROUTING in
// NaturalLanguageCommand.lua. This is exactly the kind of logic bug luaSyntax.test.js (plain
// parsing) could never catch: GOLD's pre-existing patterns ("how much gold") are a literal
// substring of "how much gold is incoming", so without the `exclude` guard added alongside
// INCOMING_GOLD, a player asking about incoming auction gold would silently get routed to the
// plain session gold tracker instead.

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
  // NaturalLanguageCommand.lua's TryLocalCommand gates on this; INCOMING_GOLD/GOLD's own run()
  // closures call real SlashCmdList entries / ns functions, which this test replaces with
  // recorders below rather than the real feature files (those have their own dependencies/tests).
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    '_GOLD_CALLS = 0',
    '_INCOMING_CALLS = 0',
    'SlashCmdList.SOPHIEGOLD = function() _GOLD_CALLS = _GOLD_CALLS + 1 end',
    'ns.ReportIncomingGold = function() _INCOMING_CALLS = _INCOMING_CALLS + 1 end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function routeAndCount(L, text) {
  run(L, '_GOLD_CALLS = 0; _INCOMING_CALLS = 0');
  run(L, `ns.TryLocalCommand(${JSON.stringify(text)})`);
  return { gold: getGlobal(L, '_GOLD_CALLS', 'number'), incoming: getGlobal(L, '_INCOMING_CALLS', 'number') };
}

function main() {
  test('REGRESSION: "how much gold is incoming" routes to the incoming-gold advisor, NOT the plain session gold tracker', () => {
    const L = freshState();
    const result = routeAndCount(L, 'how much gold is incoming');
    assert.strictEqual(result.incoming, 1, 'should have dispatched to ns.ReportIncomingGold exactly once');
    assert.strictEqual(result.gold, 0, 'must NOT also/instead fire the plain gold tracker - "how much gold" is a literal substring of this phrase');
  });

  test('"incoming gold" (word order reversed) also routes to the incoming-gold advisor', () => {
    const L = freshState();
    const result = routeAndCount(L, 'incoming gold');
    assert.strictEqual(result.incoming, 1);
    assert.strictEqual(result.gold, 0);
  });

  test('a PLAIN "how much gold do I have" (no "incoming") still routes to the ordinary session gold tracker, unaffected by the new exclude list', () => {
    const L = freshState();
    const result = routeAndCount(L, 'how much gold do i have');
    assert.strictEqual(result.gold, 1, 'the ordinary gold question must still work exactly as before');
    assert.strictEqual(result.incoming, 0);
  });

  test('"my gold" (a different GOLD pattern, no "incoming") is unaffected by the exclude list', () => {
    const L = freshState();
    const result = routeAndCount(L, 'my gold');
    assert.strictEqual(result.gold, 1);
    assert.strictEqual(result.incoming, 0);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
