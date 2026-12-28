'use strict';
// characterHistoryWiring.test.js -- covers the 2026-11-30 conversation-history addition at the
// main.js integration level: the character-tag Core.lua now prepends to every outbound question
// (parseCharacterTag), and that a real (non-echo) handleQuestion call actually reads prior
// history into the LLM request and records the new exchange afterward. history.test.js covers
// history.js's own storage behavior in isolation; this file covers the wiring between them.
//
// Uses a fake local HTTP server standing in for Ollama, same pattern qwenClient.test.js already
// uses, plus an injected `historyDir` (handleQuestion's new trailing parameter) so this never
// touches the real %APPDATA%\Sophie\history folder.

const assert = require('assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { handleQuestion, parseCharacterTag } = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');
const { historyAsMessages, appendTurn } = require('../src/history');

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

// Resolves with { server, getLastBody } rather than exposing req/res directly - getLastBody()
// reads a plain closure variable the handler sets BEFORE writing its response, so by the time the
// client's askQwen() call has resolved, the body it sent is already captured - no listener-
// ordering race to reason about.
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
  await test('parseCharacterTag strips a real "[[sophiechar:Name-Realm]]" prefix and recovers both parts', () => {
    const { characterKey, question } = parseCharacterTag('[[sophiechar:Thrall-Forever]]what class am I');
    assert.strictEqual(characterKey, 'Thrall-Forever');
    assert.strictEqual(question, 'what class am I');
  });

  await test('parseCharacterTag returns characterKey=null and the message unchanged when there is no tag (e.g. an old addon build)', () => {
    const { characterKey, question } = parseCharacterTag('plain question with no tag');
    assert.strictEqual(characterKey, null);
    assert.strictEqual(question, 'plain question with no tag');
  });

  await test('parseCharacterTag is defensive against a non-string input rather than throwing', () => {
    const { characterKey, question } = parseCharacterTag(undefined);
    assert.strictEqual(characterKey, null);
    assert.strictEqual(question, undefined);
  });

  await test('REGRESSION: handleQuestion feeds prior history into the LLM request and strips the character tag before it ever reaches the model', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-dir-'));
    ensureSlotsExist(addonsDir);

    appendTurn('Jaina-Forever', 'what is my class', 'you are a mage', historyDir);

    const { server, getLastBody } = await fakeOllamaAnswering('[[happy]]a real answer');
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    // sequence 10 -> some deterministic slot; the exact slot doesn't matter for this test.
    await handleQuestion(config, '[[sophiechar:Jaina-Forever]]what should I do with this item', 10, 100000, () => {}, historyDir);

    const capturedBody = getLastBody();
    assert.ok(capturedBody, 'the fake Ollama server should have received a request');
    const userMessages = capturedBody.messages.filter((m) => m.role === 'user');
    const assistantMessages = capturedBody.messages.filter((m) => m.role === 'assistant');
    assert.ok(userMessages.some((m) => m.content === 'what is my class'), 'prior real question should be in the request as a user message');
    assert.ok(assistantMessages.some((m) => m.content === 'you are a mage'), 'prior real answer should be in the request as an assistant message');
    assert.ok(userMessages.some((m) => m.content === 'what should I do with this item'), 'the new question should be the final user message');
    assert.ok(
      !capturedBody.messages.some((m) => m.content.includes('sophiechar')),
      'the character tag itself must never reach the model',
    );

    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION: handleQuestion records the new exchange (tag/mood-tag stripped) into that character\'s history, available on the next call', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-record-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-record-dir-'));
    ensureSlotsExist(addonsDir);

    const { server, getLastBody } = await fakeOllamaAnswering('[[calm]]here is my real answer');
    const { port } = server.address();
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` }, wowtbc: { enabled: false } };

    await handleQuestion(config, '[[sophiechar:Anduin-Forever]]a brand new question', 11, 100000, () => {}, historyDir);

    const stored = historyAsMessages('Anduin-Forever', historyDir);
    assert.ok(stored.some((m) => m.role === 'user' && m.content === 'a brand new question'));
    assert.ok(
      stored.some((m) => m.role === 'assistant' && m.content === 'here is my real answer'),
      'the stored answer must have the [[mood]] tag stripped, same text the player actually heard/read',
    );

    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION (2026-11-30): an UNRECOGNIZED mood word (e.g. "[[cheerful]]", not one of the 12 real moods) is still stripped, never left in the text Sophie shows/speaks/remembers', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-unknownmood-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-unknownmood-dir-'));
    ensureSlotsExist(addonsDir);

    const { server } = await fakeOllamaAnswering('[[cheerful]]this should not show the tag');
    const { port } = server.address();
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` }, wowtbc: { enabled: false } };

    await handleQuestion(config, '[[sophiechar:Grom-Forever]]a question with an unlisted mood word', 15, 100000, () => {}, historyDir);

    const stored = historyAsMessages('Grom-Forever', historyDir);
    const storedAnswer = stored.find((m) => m.role === 'assistant');
    assert.ok(storedAnswer, 'the answer should still be recorded');
    assert.strictEqual(storedAnswer.content, 'this should not show the tag', 'the unrecognized mood tag must be stripped from the stored/spoken text just like a recognized one');

    server.close();
    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION: echo mode never writes to history - test/wire-check traffic must never pollute a real character\'s memory', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-echo-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-echo-dir-'));
    ensureSlotsExist(addonsDir);

    const config = { addonsDir, llm: { mode: 'echo' } };
    await handleQuestion(config, '[[sophiechar:Varian-Forever]]echo test question', 12, 100000, () => {}, historyDir);

    assert.deepStrictEqual(historyAsMessages('Varian-Forever', historyDir), [], 'echo-mode traffic must leave history empty');

    fs.rmSync(addonsDir, { recursive: true, force: true });
    fs.rmSync(historyDir, { recursive: true, force: true });
  });

  await test('REGRESSION: a failed LLM call never writes its placeholder "couldn\'t reach my local model" text into history', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-fail-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-charhist-fail-dir-'));
    ensureSlotsExist(addonsDir);

    // No server listening on this port at all -> askQwen's request should fail/reject.
    const config = { addonsDir, llm: { mode: 'ollama', baseUrl: 'http://127.0.0.1:1', timeoutMs: 500 }, wowtbc: { enabled: false } };
    await handleQuestion(config, '[[sophiechar:Sylvanas-Forever]]a question that will fail', 13, 100000, () => {}, historyDir);

    assert.deepStrictEqual(historyAsMessages('Sylvanas-Forever', historyDir), [], 'a failed call must not leave fabricated placeholder text in history');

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
