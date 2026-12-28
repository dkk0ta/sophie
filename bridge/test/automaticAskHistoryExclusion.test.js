'use strict';
// automaticAskHistoryExclusion.test.js -- real bug found live 2026-12-01: a player's own
// /sophiehistory show surfaced DeathFlavorReaction.lua's internal engineered prompt ("your
// reaction MUST name the actual attack/ability...") as if it were something THEY had typed.
// Conversation history used to record every ask identically, with no way to tell an
// automatic/ambient feature's own prompt apart from a real manual question. Fixed: Core.lua now
// tags every automatic ask with "[[sophieauto:1]]" (never a manual one), and main.js strips it
// and skips recording that exchange into history.

const assert = require('assert');
const http = require('http');
const { handleQuestion, parseCharacterTag } = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');
const { historyAsMessages } = require('../src/history');
const fs = require('fs');
const os = require('os');
const path = require('path');

// Same pattern characterHistoryWiring.test.js already uses - a real HTTP server standing in for
// Ollama, so a genuine (non-echo) round-trip actually happens and realExchange becomes true.
function fakeOllamaAnswering(answerText) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: answerText } }));
      });
    });
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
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

async function main() {
  await test('parseCharacterTag recognizes the automatic-ask tag and strips it, leaving isAutomatic=true', () => {
    const result = parseCharacterTag('[[sophiechar:Thrall-Forever]][[sophieauto:1]]an engineered prompt');
    assert.strictEqual(result.characterKey, 'Thrall-Forever');
    assert.strictEqual(result.question, 'an engineered prompt');
    assert.strictEqual(result.isAutomatic, true);
  });

  await test('parseCharacterTag defaults isAutomatic to false for an ordinary manual question', () => {
    const result = parseCharacterTag('[[sophiechar:Thrall-Forever]]a real manual question');
    assert.strictEqual(result.isAutomatic, false);
    assert.strictEqual(result.question, 'a real manual question');
  });

  await test('parseCharacterTag defaults isAutomatic to false when there is no character tag at all (e.g. an old addon build)', () => {
    const result = parseCharacterTag('plain question with no tag');
    assert.strictEqual(result.isAutomatic, false);
  });

  await test('REGRESSION: handleQuestion never records an automatic ask into conversation history, even on a genuine successful round-trip', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-autoexclusion-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-autoexclusion-dir-'));
    ensureSlotsExist(addonsDir);
    const server = await fakeOllamaAnswering('a real synthesized answer');
    const { port } = server.address();
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` }, wowtbc: { enabled: false } };

    await handleQuestion(config, '[[sophiechar:Grom-Forever]][[sophieauto:1]]an internal engineered prompt', 30, 100000, () => {}, historyDir);
    assert.deepStrictEqual(historyAsMessages('Grom-Forever', historyDir), [], 'an automatic ask must never be recorded into history, even on a genuine successful round-trip');

    // A genuine manual question right after, same character, must still record normally - the
    // fix must not accidentally suppress history for every future question on that character.
    await handleQuestion(config, '[[sophiechar:Grom-Forever]]a real manual question', 31, 100000, () => {}, historyDir);
    const stored = historyAsMessages('Grom-Forever', historyDir);
    assert.ok(stored.some((m) => m.role === 'user' && m.content === 'a real manual question'), 'a genuine manual question must still be recorded normally');

    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });
}

(async () => {
  await main();
  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
})();
