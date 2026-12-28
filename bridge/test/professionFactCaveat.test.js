'use strict';
// professionFactCaveat.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// PlayerFactIndex.lua's ns.FactSummaryText. A generic "never invent detail you don't have"
// prompt instruction isn't concrete enough to stop the model from inventing a specific-sounding
// fake recipe/item name tied to a bare "professions: X & Y" fact, so FactSummaryText() appends a
// fact-specific caveat directly, so every caller (CompanionChat/Diary/Opinion/Story) gets it
// automatically.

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

function stateWithFacts(factsLua) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    `ns.CharacterStore = function() return { factIndex = { facts = { ${factsLua} } } } end`,
  ].join('\n'));
  loadAddonFiles(L, ['PlayerFactIndex.lua']);
  return L;
}

function summary(L) {
  run(L, '_RESULT = ns.FactSummaryText()');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the actual live bug): a professions fact gets the anti-invention caveat appended', () => {
    const L = stateWithFacts('professions = { value = "Enchanting & Skinning", updatedAt = 0 }');
    const result = summary(L);
    assert.ok(result.includes('professions: Enchanting & Skinning'), `expected the real fact, got: ${result}`);
    assert.ok(/never invent a specific-sounding recipe\/item\/material/.test(result),
      `expected the anti-invention caveat, got: ${result}`);
  });

  test('a character with no professions fact gets no caveat appended at all', () => {
    const L = stateWithFacts('class = { value = "Priest", updatedAt = 0 }');
    const result = summary(L);
    assert.ok(result.includes('class: Priest'), `expected the real fact, got: ${result}`);
    assert.ok(!/never invent/.test(result), `caveat should not appear without a professions fact, got: ${result}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
