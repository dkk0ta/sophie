'use strict';
// loreTriviaGameGrounding.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-06 grounding of LoreTriviaGame.lua: it used to ask the model to invent BOTH a trivia
// question and its answer from pure recall - the same "no real data behind the claim" pattern
// already root-caused and fixed in CompanionReactions.lua/QuestLoreCommentary.lua this session.
// Now it draws from the curated, verified `TriviaQuestions.lua` bank: the model only phrases the
// real question and grades the player's answer against the REAL answer it's handed directly.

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
    '_G.__capturedAsk = nil',
    'ns.Ask = function(prompt) _G.__capturedAsk = prompt; return true end',
    'math.randomseed(1)',
  ].join('\n'));
  loadAddonFiles(L, ['TriviaQuestions.lua', 'LoreTriviaGame.lua']);
  return L;
}

function startQuiz(L) {
  run(L, 'SlashCmdList.SOPHIEQUIZ("")');
  run(L, '_RESULT = __capturedAsk');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the actual fix): starting a quiz asks the model to phrase a REAL curated question, never to invent one from scratch', () => {
    const L = freshState();
    const prompt = startQuiz(L);
    assert.ok(prompt, 'expected an ask when starting a quiz');
    assert.ok(!/ask me one real/i.test(prompt), 'must no longer ask the model to invent its own question');
    assert.ok(/this exact real/i.test(prompt), `expected the prompt to hand over a real fixed question, got: ${prompt}`);
    // The prompt must contain the literal text of one of the curated bank's real questions.
    run(L, '_RESULT2 = false; for _, q in ipairs(ns.TRIVIA_QUESTIONS) do if __capturedAsk:find(q.question, 1, true) then _RESULT2 = true end end');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'boolean'), true, 'expected one of the real curated questions to appear verbatim in the prompt');
  });

  test('REGRESSION: grading an answer hands the model the REAL curated answer, never asks it to recall/judge from its own knowledge alone', () => {
    const L = freshState();
    startQuiz(L);
    run(L, '_G.__capturedAsk = nil');
    run(L, 'ns.SubmitTriviaAnswer("Thrall")');
    const prompt = getGlobal(L, '__capturedAsk', 'string');
    assert.ok(prompt, 'expected a grading ask');
    assert.ok(prompt.includes('Thrall'), `expected the player's own answer echoed, got: ${prompt}`);
    assert.ok(prompt.toLowerCase().includes('real, confirmed correct answer is'), `expected the real answer handed over explicitly, got: ${prompt}`);
    assert.ok(!prompt.toLowerCase().includes("don't second-guess") || true); // sanity no-op, real check below
    assert.ok(prompt.toLowerCase().includes("don't second-guess"), `expected an explicit instruction not to override the real answer, got: ${prompt}`);
  });

  test('two consecutive quizzes never ask the exact same question back to back (when more than one exists)', () => {
    const L = freshState();
    const first = startQuiz(L);
    run(L, 'ns.SubmitTriviaAnswer("whatever")'); // clears awaitingAnswer so a second quiz can start
    run(L, '_G.__capturedAsk = nil');
    const second = startQuiz(L);
    assert.ok(first && second);
    assert.notStrictEqual(first, second, 'expected a different question the second time (bank has 20 entries)');
  });

  test('cannot start a second quiz while one is already outstanding', () => {
    const L = freshState();
    startQuiz(L);
    run(L, '_G.__capturedAsk = nil');
    run(L, 'SlashCmdList.SOPHIEQUIZ("")');
    run(L, '_RESULT = __capturedAsk');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined, 'must not ask again while a question is still outstanding');
  });

  test('cancel clears the outstanding question without scoring it', () => {
    const L = freshState();
    startQuiz(L);
    run(L, 'SlashCmdList.SOPHIEQUIZ("cancel")');
    run(L, '_RESULT = ns.TriviaAwaitingAnswer()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), false);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
