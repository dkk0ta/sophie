'use strict';
// history.test.js -- per-character conversation history (added 2026-11-30 to fix a real bug:
// qwenClient.js sent zero history per call, confirmed the cause behind live reports of Sophie
// "forgetting what was just asked" / inventing fake recall). All real file I/O here goes through
// an injected temp `historyDir`, never the real %APPDATA%\Sophie\history folder - same
// pattern wowtbc/client.test.js uses for its own cacheDir.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { historyAsMessages, appendTurn, loadTurns, historyPath, MAX_TURNS, MAX_FIELD_CHARS } = require('../src/history');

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

function tempDir(prefix) {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

function main() {
  test('loadTurns/historyAsMessages return empty for a character with no history file yet - honest "nothing remembered", never throws', () => {
    const dir = tempDir('sophie-history-empty-');
    assert.deepStrictEqual(loadTurns('Nobody-Forever', dir), []);
    assert.deepStrictEqual(historyAsMessages('Nobody-Forever', dir), []);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('appendTurn then historyAsMessages round-trips one real exchange as {role, content} pairs, oldest first', () => {
    const dir = tempDir('sophie-history-roundtrip-');
    appendTurn('Thrall-Forever', 'what class am I', 'you are a shaman', dir);
    const messages = historyAsMessages('Thrall-Forever', dir);
    assert.deepStrictEqual(messages, [
      { role: 'user', content: 'what class am I' },
      { role: 'assistant', content: 'you are a shaman' },
    ]);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test(`appendTurn trims to the most recent ${MAX_TURNS} turns, oldest dropped first`, () => {
    const dir = tempDir('sophie-history-trim-');
    for (let i = 1; i <= MAX_TURNS + 3; i++) {
      appendTurn('Jaina-Forever', `question ${i}`, `answer ${i}`, dir);
    }
    const turns = loadTurns('Jaina-Forever', dir);
    assert.strictEqual(turns.length, MAX_TURNS, 'should never exceed MAX_TURNS stored turns');
    assert.strictEqual(turns[0].question, 'question 4', 'oldest turns should have been dropped, not the newest');
    assert.strictEqual(turns[turns.length - 1].question, `question ${MAX_TURNS + 3}`, 'the most recent turn should still be present');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('appendTurn hard-truncates an unusually long question/answer so one message can never blow the context budget', () => {
    const dir = tempDir('sophie-history-truncate-');
    const longText = 'x'.repeat(MAX_FIELD_CHARS * 3);
    appendTurn('Varian-Forever', longText, longText, dir);
    const turns = loadTurns('Varian-Forever', dir);
    assert.ok(turns[0].question.length <= MAX_FIELD_CHARS, 'stored question must be capped');
    assert.ok(turns[0].answer.length <= MAX_FIELD_CHARS, 'stored answer must be capped');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('REGRESSION: two different character keys never read or write each other\'s history - the exact account-wide-DB bug class fixed elsewhere this session', () => {
    const dir = tempDir('sophie-history-isolation-');
    appendTurn('Anduin-Forever', 'a question only Anduin asked', 'an answer only Anduin got', dir);
    appendTurn('Sylvanas-Forever', 'a completely different question', 'a completely different answer', dir);

    const anduin = historyAsMessages('Anduin-Forever', dir);
    const sylvanas = historyAsMessages('Sylvanas-Forever', dir);
    assert.strictEqual(anduin.length, 2);
    assert.strictEqual(sylvanas.length, 2);
    assert.ok(anduin[0].content.includes('Anduin'), 'Anduin\'s history must not contain Sylvanas\'s exchange');
    assert.ok(sylvanas[0].content.includes('different'), 'Sylvanas\'s history must not contain Anduin\'s exchange');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('a corrupt/unreadable history file degrades to empty history rather than throwing or crashing the caller', () => {
    const dir = tempDir('sophie-history-corrupt-');
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(historyPath('Broken-Forever', dir), 'not valid json{{{', 'utf8');
    assert.deepStrictEqual(loadTurns('Broken-Forever', dir), []);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('two-word Forever character names (e.g. "Jean Luc-Forever") are sanitized into a safe, still-distinct file name', () => {
    const dir = tempDir('sophie-history-twoword-');
    appendTurn('Jean Luc-Forever', 'two word name question', 'two word name answer', dir);
    const messages = historyAsMessages('Jean Luc-Forever', dir);
    assert.strictEqual(messages.length, 2, 'a two-word character name must still read back its own history correctly');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  test('REGRESSION (Codex review 2026-11-30): two DISTINCT character keys that sanitize to the identical filename stay fully isolated', () => {
    // Both of these sanitize to "Jean_Luc-Forever" under the old plain character-replace scheme -
    // the exact collision the review flagged as a latent cross-character bug.
    const dir = tempDir('sophie-history-collision-');
    appendTurn('Jean!Luc-Forever', 'first colliding key question', 'first colliding key answer', dir);
    appendTurn('Jean?Luc-Forever', 'second colliding key question', 'second colliding key answer', dir);

    const first = historyAsMessages('Jean!Luc-Forever', dir);
    const second = historyAsMessages('Jean?Luc-Forever', dir);
    assert.strictEqual(first.length, 2, 'the first key\'s own history must be intact');
    assert.strictEqual(second.length, 2, 'the second key\'s own history must be intact');
    assert.ok(first[0].content.includes('first'), 'the first key must not see the second key\'s exchange');
    assert.ok(second[0].content.includes('second'), 'the second key must not see the first key\'s exchange');
    assert.notStrictEqual(historyPath('Jean!Luc-Forever', dir), historyPath('Jean?Luc-Forever', dir), 'the two keys must resolve to different files on disk');

    fs.rmSync(dir, { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
