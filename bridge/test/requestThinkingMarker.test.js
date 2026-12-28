'use strict';
// requestThinkingMarker.test.js -- CONTROLLED EXPERIMENT, not a permanent feature (see main.js's
// REQUEST_THINKING_RE and CompanionReactions.lua's own header for the full story). qwen3:8b runs
// with `think: false` for every question by default (a 2026-11-25 latency decision) - but a real
// live hallucination 2026-12-04 (the "Twilight Fire Guard... used in alchemy" fabrication, despite
// an explicit "only if CERTAIN" instruction) suggested the model can't actually introspect on its
// own certainty without chain-of-thought reasoning. This lets ONE specific, low-frequency prompt
// (CompanionReactions.lua's creature-sighting ask) opt into `think: true` via a
// `[[sophiethink:1]]` suffix marker, to test that theory live, without touching any other
// question's behavior. These tests cover the bridge-side wiring: the marker must be stripped
// before the model ever sees it, and must flip `think: true` in the real Ollama request body for
// ONLY the marked question.

const assert = require('assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { handleQuestion } = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');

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

function fakeOllamaAnswering(answerText) {
  let lastBody = null;
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        lastBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: answerText } }));
      });
    });
    server.listen(0, '127.0.0.1', () => resolve({ server, getLastBody: () => lastBody }));
  });
}

async function main() {
  await test('REGRESSION: a question carrying the [[sophiethink:1]] marker sets think:true in the real request AND strips the marker itself out of the model-visible text', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-thinkmarker-addons-'));
    ensureSlotsExist(addonsDir);
    const { server, getLastBody } = await fakeOllamaAnswering('[[happy]]a real answer');
    const { port } = server.address();
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` }, wowtbc: { enabled: false } };

    await handleQuestion(
      config,
      'I just saw a creature called "Test Beast" for the first time. [[sophiethink:1]]',
      20, 100000, () => {},
    );

    const body = getLastBody();
    assert.strictEqual(body.think, true, 'the real Ollama request must have think:true for this marked question');
    assert.ok(
      !body.messages.some((m) => m.content.includes('sophiethink')),
      'the marker itself must never reach the model',
    );
    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  await test('an ordinary question with no marker keeps the default think:false, unaffected by the experiment', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-thinkmarker-default-addons-'));
    ensureSlotsExist(addonsDir);
    const { server, getLastBody } = await fakeOllamaAnswering('[[happy]]a real answer');
    const { port } = server.address();
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` }, wowtbc: { enabled: false } };

    await handleQuestion(config, 'what class am I', 21, 100000, () => {});

    const body = getLastBody();
    assert.strictEqual(body.think, false, 'every other question must still default to think:false');
    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
