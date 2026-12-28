'use strict';
// professionCooldownIntentRouting.test.js -- real behavioral coverage (fengari Lua VM harness, see
// luaVm.js) for the 2026-12-08 profession-cooldown NL fallback in NaturalLanguageCommand.lua. REAL
// "when are my proffesional cd over?" fell through to the plain AI ask, which
// hallucinated something completely unrelated ("You're not a guild leader. What class are you?") -
// it contains none of the account-wide profession-cooldown PASSTHROUGH_COMMANDS trigger phrases
// (all built around the exact words "profession cooldowns"/"account wide cooldown"/etc), and the
// player's own typo ("proffesional") wouldn't have matched even a plain "profession" substring
// check. Same "NL pattern too narrow" bug class as the macro/scan/dungeon/Spotify fallbacks.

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
    'ns.AnswerAccountProfessionCooldowns = function() table.insert(_CALLS, "answer") end',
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
  test('REGRESSION (the actual live bug, exact typo preserved): "when are my proffesional cd over?" routes to the local account-wide answer, not the plain AI', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'when are my proffesional cd over?'), 'answer');
  });

  test('a correctly-spelled variant ("when is my professional cooldown done") still routes correctly', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'when is my professional cooldown done'), 'answer');
  });

  test('the original exact-phrase case ("profession cooldowns") still routes correctly via the exact trigger, unaffected by the new fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'profession cooldowns'), 'answer');
  });

  test('a question mentioning "prof" with no cooldown/cd wording at all is not affected by this fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'what professions should I level'), '');
  });

  test('a question mentioning cooldowns with nothing profession-related at all is not affected by this fallback', () => {
    const L = freshState();
    assert.strictEqual(routeAndGetCalls(L, 'is my trinket on cooldown'), '');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
