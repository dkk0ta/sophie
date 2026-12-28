'use strict';
// macroIntentRouting.test.js -- real behavioral coverage (via the fengari Lua VM harness, see
// luaVm.js) for the 2026-12-02 macro-creation intent fallback in NaturalLanguageCommand.lua.
// three separate real macro requests ("can you build an shield macro with
// mouseover for allies", "can you create an macro where mind flay...", "can u try to do that
// macro") all missed the exact-phrase triggers ("make me a macro", "create a macro", etc.) -
// real phrasing varies more than a fixed contiguous substring can cover - so every one silently
// fell through to the ordinary ungrounded conversational pipeline instead of the real
// macro-creation code, explaining why Sophie kept insisting Mind Flay is "instant cast" and
// refusing even AFTER real grounding was added to the macro-creation prompt specifically: that
// grounding was simply never reached.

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
    '_MACRO_CALLS = {}',
    'SlashCmdList.SOPHIEMACRO = function(text) table.insert(_MACRO_CALLS, text) end',
  ].join('\n'));
  loadAddonFiles(L, ['NaturalLanguageCommand.lua']);
  return L;
}

function routeAndCapture(L, text) {
  run(L, '_MACRO_CALLS = {}');
  run(L, `ns.TryLocalCommand(${JSON.stringify(text)})`);
  run(L, '_MACRO_CALL_COUNT = #_MACRO_CALLS; _MACRO_CALL_1 = _MACRO_CALLS[1]');
  return {
    count: getGlobal(L, '_MACRO_CALL_COUNT', 'number'),
    text: getGlobal(L, '_MACRO_CALL_1', 'string'),
  };
}

function main() {
  test('REGRESSION (the actual live bug): "can you build an shield macro with mouseover for allies" now routes to macro creation', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can you build an shield macro with mouseover for allies?');
    assert.strictEqual(result.count, 1, 'should have dispatched to SOPHIEMACRO exactly once');
    assert.strictEqual(result.text, 'can you build an shield macro with mouseover for allies?', 'the WHOLE original message should be passed through as the request - no fixed phrase to cut after');
  });

  test('REGRESSION (the actual live bug): "can you create an macro where mind flay will be cast..." now routes to macro creation', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can you create an macro where mind flay will be cast but it will not be cancel if i click again');
    assert.strictEqual(result.count, 1);
  });

  test('"generate" (shares no root with the original 4 verbs) also triggers the fallback', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can you generate a macro for me that casts fireball');
    assert.strictEqual(result.count, 1);
  });

  test('the original exact-phrase triggers still work unchanged (no regression from adding the fallback)', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'make me a macro for frost bolt');
    assert.strictEqual(result.count, 1);
  });

  test('2026-12-29: "do" (preceding the macro keyword) now also triggers the fallback - "can u try to do that macro?" was the exact live phrasing this gap left unfixed', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can u try to do that macro?');
    assert.strictEqual(result.count, 1, '"do" is now a recognized creation verb when it precedes "macro"/"marco"');
  });

  test('REGRESSION (the actual live bug, 2026-12-29): "Sophie do a sinister strike and eviscerate marco" (typo'
    + ' for "macro", "do" as the only verb) now routes to macro creation', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'Sophie do a sinister strike and eviscerate marco');
    assert.strictEqual(result.count, 1);
  });

  test('"do" AFTER the macro keyword (a question about an EXISTING macro, not a creation request) does not trigger', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'what does my current macro do');
    assert.strictEqual(result.count, 0, '"do" only counts as creation intent when it precedes the macro/marco keyword');
  });

  test('"do" as a bare substring inside an unrelated word (not a whole word) does not trigger', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can you undo my macro');
    assert.strictEqual(result.count, 0, '"undo" must not be misread as the word "do"');
  });

  test('a creation verb with no mention of "macro" at all does not trigger (e.g. an unrelated "make" request)', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'can you make me a sandwich');
    assert.strictEqual(result.count, 0);
  });

  test('"macro" with no creation verb in a completely unrelated context does not trigger', () => {
    const L = freshState();
    const result = routeAndCapture(L, 'what does my current macro do');
    assert.strictEqual(result.count, 0);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
