'use strict';
// factQuestionEnrichment.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// PlayerFactIndex.lua's ns.EnrichFactQuestion. Covers a real gap: a direct singular self-identity
// question like "what class am I" matched no RECALL_KEYWORDS entry (only the generic "what do you
// know about me" phrasing and the PLURAL "what classes do I play" alts question existed), so it
// was sent completely ungrounded and the model hallucinated an answer instead.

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
    'ns.CharacterStore = function() return { factIndex = { facts = {',
    '  class = { value = "Priest", updatedAt = 0 },',
    '  race = { value = "NightElf", updatedAt = 0 },',
    '  faction = { value = "Alliance", updatedAt = 0 },',
    '} } } end',
  ].join('\n'));
  loadAddonFiles(L, ['PlayerFactIndex.lua']);
  return L;
}

function enrich(L, text) {
  run(L, `_RESULT = ns.EnrichFactQuestion(${JSON.stringify(text)})`);
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the actual live bug): "what class am I" now gets the real class fact attached', () => {
    const L = freshState();
    const result = enrich(L, 'what class am I');
    assert.ok(result.includes('Priest'), `expected the real class attached, got: ${result}`);
  });

  test('"what\'s my race" gets the real race fact attached', () => {
    const L = freshState();
    const result = enrich(L, "what's my race");
    assert.ok(result.includes('NightElf'), `expected the real race attached, got: ${result}`);
  });

  test('a question that never asks about the player\'s own identity is left completely unchanged', () => {
    const L = freshState();
    const result = enrich(L, 'what should I do next');
    assert.strictEqual(result, 'what should I do next');
  });

  test('the original "what do you know about me" phrasing still works, unaffected by the new keywords', () => {
    const L = freshState();
    const result = enrich(L, 'what do you know about me');
    assert.ok(result.includes('Priest'), `expected the real class attached, got: ${result}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
