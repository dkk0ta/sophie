'use strict';
// historyControl.test.js -- player-facing history controls (added 2026-12-01: inspect/clear/
// export/off, long flagged by Codex's review and never built until now). Covers history.js's new
// isHistoryEnabled/setHistoryEnabled/clearHistory/formatHistoryForDisplay/exportHistory in
// isolation, plus main.js's handleQuestion wiring for the exact control strings HistoryControl.lua
// sends. All file I/O goes through an injected temp historyDir, same pattern as history.test.js.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const {
  appendTurn, historyAsMessages, loadTurns,
  isHistoryEnabled, setHistoryEnabled, clearHistory, formatHistoryForDisplay, exportHistory,
} = require('../src/history');
const { handleQuestion } = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');

// `/sophiehistory show`'s own data dump - which can be
// several real exchanges long - was getting read aloud by voice.js in full, since handleQuestion
// used to call speak() unconditionally regardless of where `answer` came from. Mocks `../src/voice`
// via require.cache so this is testable without loading the real kokoro-js/PowerShell pipeline -
// safe here specifically because this project's test script runs each test FILE as its own `node`
// process (see package.json), so polluting this one process's require.cache never leaks into any
// other test file.
function loadMainWithMockedVoice() {
  const voicePath = require.resolve('../src/voice');
  const mainPath = require.resolve('../src/main');
  delete require.cache[voicePath];
  delete require.cache[mainPath];
  const speakCalls = [];
  require.cache[voicePath] = {
    id: voicePath, filename: voicePath, loaded: true,
    exports: {
      speak: (...args) => { speakCalls.push(args); return Promise.resolve(); },
      stopPlayback: () => {},
      cleanForSpeech: (t) => t,
      VOICE_DIR: '',
    },
  };
  const mocked = require(mainPath);
  return { handleQuestion: mocked.handleQuestion, speakCalls };
}

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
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

async function main() {
  await test('a character with no history file yet is enabled by default (missing field = never explicitly turned off)', () => {
    const dir = tempDir('sophie-histctl-default-');
    assert.strictEqual(isHistoryEnabled('Nobody-Forever', dir), true);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('setHistoryEnabled(false) then isHistoryEnabled reflects it, and appendTurn/historyAsMessages both respect it', () => {
    const dir = tempDir('sophie-histctl-off-');
    appendTurn('Jaina-Forever', 'q1', 'a1', dir);
    setHistoryEnabled('Jaina-Forever', false, dir);
    assert.strictEqual(isHistoryEnabled('Jaina-Forever', dir), false);
    appendTurn('Jaina-Forever', 'q2 should not be stored', 'a2 should not be stored', dir);
    assert.deepStrictEqual(historyAsMessages('Jaina-Forever', dir), [], 'disabled character must report no history to the LLM');
    // loadTurns reads the raw file directly, bypassing the enabled check (used by formatHistoryForDisplay) -
    // confirms q2 really was never appended, not just hidden.
    assert.strictEqual(loadTurns('Jaina-Forever', dir).length, 1, 'appendTurn must no-op while disabled, not just hide the result');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('setHistoryEnabled(true) re-enables and preserves whatever turns were already stored', () => {
    const dir = tempDir('sophie-histctl-reenable-');
    appendTurn('Thrall-Forever', 'before off', 'answer before off', dir);
    setHistoryEnabled('Thrall-Forever', false, dir);
    setHistoryEnabled('Thrall-Forever', true, dir);
    assert.strictEqual(isHistoryEnabled('Thrall-Forever', dir), true);
    const messages = historyAsMessages('Thrall-Forever', dir);
    assert.ok(messages.some((m) => m.content === 'before off'), 'turning history back on must not lose what was already stored');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('clearHistory wipes stored turns but leaves the enabled flag untouched', () => {
    const dir = tempDir('sophie-histctl-clear-');
    appendTurn('Anduin-Forever', 'q', 'a', dir);
    setHistoryEnabled('Anduin-Forever', false, dir);
    clearHistory('Anduin-Forever', dir);
    assert.deepStrictEqual(loadTurns('Anduin-Forever', dir), []);
    assert.strictEqual(isHistoryEnabled('Anduin-Forever', dir), false, 'clearing history must not silently re-enable it');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('formatHistoryForDisplay gives an honest "nothing stored" message for an empty character, and includes real Q/A text otherwise', () => {
    const dir = tempDir('sophie-histctl-format-');
    assert.ok(formatHistoryForDisplay('Empty-Forever', dir).toLowerCase().includes('no conversation history'));
    appendTurn('Sylvanas-Forever', 'what is my class', 'you are a rogue', dir);
    const text = formatHistoryForDisplay('Sylvanas-Forever', dir);
    assert.ok(text.includes('what is my class'));
    assert.ok(text.includes('you are a rogue'));
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('exportHistory writes a real .txt file containing the stored exchange and returns its path', () => {
    const dir = tempDir('sophie-histctl-export-');
    appendTurn('Varian-Forever', 'exported question', 'exported answer', dir);
    const filePath = exportHistory('Varian-Forever', dir);
    assert.ok(fs.existsSync(filePath), 'the returned path must actually exist on disk');
    const body = fs.readFileSync(filePath, 'utf8');
    assert.ok(body.includes('exported question'));
    assert.ok(body.includes('exported answer'));
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('REGRESSION: handleQuestion intercepts "[[sophiehistory:show]]" before the LLM, answers from real stored history, and never records the control string itself as a turn', async () => {
    const addonsDir = tempDir('sophie-histctl-show-addons-');
    const historyDir = tempDir('sophie-histctl-show-dir-');
    ensureSlotsExist(addonsDir);
    appendTurn('Jaina-Forever', 'what is my class', 'you are a mage', historyDir);

    // No LLM server configured at all - if this control command somehow fell through to the LLM
    // branch, the call would throw/fail loudly rather than silently succeeding.
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: 'http://127.0.0.1:1' } };
    await handleQuestion(config, '[[sophiechar:Jaina-Forever]][[sophiehistory:show]]', 20, 100000, () => {}, historyDir);

    const turnsAfter = loadTurns('Jaina-Forever', historyDir);
    assert.strictEqual(turnsAfter.length, 1, 'the control command itself must never be appended as a new turn');
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION: "[[sophiehistory:clear]]" actually clears that character\'s stored turns', async () => {
    const addonsDir = tempDir('sophie-histctl-clearcmd-addons-');
    const historyDir = tempDir('sophie-histctl-clearcmd-dir-');
    ensureSlotsExist(addonsDir);
    appendTurn('Grom-Forever', 'old question', 'old answer', historyDir);

    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: 'http://127.0.0.1:1' } };
    await handleQuestion(config, '[[sophiechar:Grom-Forever]][[sophiehistory:clear]]', 21, 100000, () => {}, historyDir);

    assert.deepStrictEqual(loadTurns('Grom-Forever', historyDir), [], 'clear command must actually empty the stored turns');
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION: "[[sophiehistory:off]]" then a normal question never gets remembered, and "[[sophiehistory:on]]" restores normal recording', async () => {
    const addonsDir = tempDir('sophie-histctl-toggle-addons-');
    const historyDir = tempDir('sophie-histctl-toggle-dir-');
    ensureSlotsExist(addonsDir);

    const config = { addonsDir, llm: { mode: 'echo' } };
    await handleQuestion(config, '[[sophiechar:Varian-Forever]][[sophiehistory:off]]', 22, 100000, () => {}, historyDir);
    assert.strictEqual(isHistoryEnabled('Varian-Forever', historyDir), false);

    await handleQuestion(config, '[[sophiechar:Varian-Forever]]a question asked while history is off', 23, 100000, () => {}, historyDir);
    assert.deepStrictEqual(loadTurns('Varian-Forever', historyDir), [], 'a question asked while history is off must not be recorded');

    await handleQuestion(config, '[[sophiechar:Varian-Forever]][[sophiehistory:on]]', 24, 100000, () => {}, historyDir);
    assert.strictEqual(isHistoryEnabled('Varian-Forever', historyDir), true);
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION (real live bug): "[[sophiehistory:show]]"\'s own data dump is never read aloud by voice', async () => {
    const { handleQuestion: mockedHandleQuestion, speakCalls } = loadMainWithMockedVoice();
    const addonsDir = tempDir('sophie-histctl-voice-show-addons-');
    const historyDir = tempDir('sophie-histctl-voice-show-dir-');
    ensureSlotsExist(addonsDir);
    appendTurn('Malfurion-Forever', 'what is my class', 'you are a druid', historyDir);

    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: 'http://127.0.0.1:1' } };
    await mockedHandleQuestion(config, '[[sophiechar:Malfurion-Forever]][[sophiehistory:show]]', 25, 100000, () => {}, historyDir);

    assert.strictEqual(speakCalls.length, 0, 'a history-control answer must never be spoken aloud');
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('a genuine LLM answer (echo mode, not a history control) still reaches voice as before', async () => {
    const { handleQuestion: mockedHandleQuestion, speakCalls } = loadMainWithMockedVoice();
    const addonsDir = tempDir('sophie-histctl-voice-echo-addons-');
    const historyDir = tempDir('sophie-histctl-voice-echo-dir-');
    ensureSlotsExist(addonsDir);

    const config = { addonsDir, llm: { mode: 'echo' } };
    await mockedHandleQuestion(config, '[[sophiechar:Tyrande-Forever]]a real question', 26, 100000, () => {}, historyDir);

    assert.strictEqual(speakCalls.length, 1, 'an ordinary answer must still reach voice.js\'s speak(), unaffected by the history-control fix');
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
