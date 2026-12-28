'use strict';
// dungeonIntentRouting.test.js -- real behavioral coverage (fengari Lua VM harness, see luaVm.js)
// for the 2026-12-05 dungeon-recommendation NL fallback in NaturalLanguageCommand.lua. REAL BUG
// FOUND LIVE: "which dungeon with lvl 51?" and a typo'd "which dungeonw hould i go?" both fell
// through to the plain AI ask, which hallucinated "there are no dungeons for level 51" and
// invented a "heroic instance" (this server has none) - neither phrase matches
// DUNGEON_RECOMMENDATION's exact ACTIONS patterns (all built around "what/which dungeon should i
// do/run"). Same "NL pattern too narrow" bug class as the macro/auction-scan/Spotify fallbacks.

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
    '_CALLS = {}',
    'ns.RecommendDungeonForLevel = function() table.insert(_CALLS, "recommend") end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function routeAndGetCalls(L, text) {
  run(L, '_CALLS = {}');
  run(L, `ns.TryLocalCommand(${JSON.stringify(text)})`);
  run(L, '_RESULT = table.concat(_CALLS, ",")');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the actual live bug): "which dungeon with lvl 51?" routes to the local recommendation, not the plain AI', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'which dungeon with lvl 51?'), 'recommend');
  });

  test('a differently-worded dungeon question with no exact ACTIONS match ("which dungeon should i go") still routes correctly', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'which dungeon should i go'), 'recommend');
  });

  test('REGRESSION (the actual live bug, exact typo preserved): "which dungeonw hould i go?" still routes correctly, even with the space merged into the next word', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'which dungeonw hould i go?'), 'recommend');
  });

  test('the original exact-phrase case ("what dungeon should i do") still routes correctly, unaffected by the new fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'what dungeon should i do'), 'recommend');
  });

  test('a question that never mentions "dungeon" at all is not affected by this fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'what should I do next'), '');
  });

  test('a plain substring match is intentional (not just a standalone word) - deliberately casts a wide net since no other real English word contains "dungeon"', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'dungeoneering is not a real profession here'), 'recommend');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
