'use strict';
// qwenClient.test.js -- regression test for a real bug found live 2026-11-25: qwen3's hybrid
// "thinking" mode defaults ON, costing 3-20x the latency of the same warm model with it off (and,
// in one live test, produced a confidently wrong answer thinking didn't help with at all). See
// qwenClient.js's revision note for the full story.

const assert = require('assert');
const http = require('http');
const { askQwen } = require('../src/llm/qwenClient');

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

function withFakeServer(handler) {
  return new Promise((resolve) => {
    const server = http.createServer(handler);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

async function main() {
  await test('REGRESSION: askQwen sends think:false by default, not the model default (thinking on)', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    await askQwen('test question', { baseUrl: `http://127.0.0.1:${port}` });
    assert.strictEqual(receivedBody.think, false, 'the request body must explicitly disable thinking by default');

    server.close();
  });

  await test('REGRESSION (real live investigation 2026-12-02): askQwen sends keep_alive:"30m" so Ollama does not unload the model on its own 5-minute idle default between ordinary play-session gaps', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    await askQwen('test question', { baseUrl: `http://127.0.0.1:${port}` });
    assert.strictEqual(receivedBody.keep_alive, '30m', 'a cold model reload (confirmed via /api/ps + no OLLAMA_KEEP_ALIVE override) plausibly explained real 10-13s latency spikes that blew past SlotWatcher.lua\'s fixed 10s one-shot delivery window, losing bubble text while voice (unaffected, bridge-side) still played');

    server.close();
  });

  await test('askQwen lets a caller opt back into thinking explicitly via the think option', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    await askQwen('test question', { baseUrl: `http://127.0.0.1:${port}`, think: true });
    assert.strictEqual(receivedBody.think, true, 'an explicit think:true override must be respected');

    server.close();
  });

  await test('askQwen still extracts message.content correctly alongside a thinking field, if the server sends one', async () => {
    const server = await withFakeServer((req, res) => {
      req.on('data', () => {});
      req.on('end', () => {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'the real answer', thinking: 'a long internal chain of thought' } }));
      });
    });
    const { port } = server.address();

    const answer = await askQwen('test question', { baseUrl: `http://127.0.0.1:${port}` });
    assert.strictEqual(answer, 'the real answer', 'only message.content should be used, never the thinking field');

    server.close();
  });

  await test('askQwen splices history messages between the system prompt and the current question, oldest first (added 2026-11-30)', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    const history = [
      { role: 'user', content: 'earlier question' },
      { role: 'assistant', content: 'earlier answer' },
    ];
    await askQwen('the new question', { baseUrl: `http://127.0.0.1:${port}`, history });

    assert.strictEqual(receivedBody.messages.length, 4, 'system + 2 history messages + the new question');
    assert.strictEqual(receivedBody.messages[0].role, 'system');
    assert.deepStrictEqual(receivedBody.messages[1], { role: 'user', content: 'earlier question' });
    assert.deepStrictEqual(receivedBody.messages[2], { role: 'assistant', content: 'earlier answer' });
    assert.deepStrictEqual(receivedBody.messages[3], { role: 'user', content: 'the new question' });

    server.close();
  });

  await test('askQwen silently drops a malformed history entry instead of sending a broken request body', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    const history = [
      { role: 'user', content: 'a fine entry' },
      { role: 'system', content: 'not a valid history role' },
      { content: 'missing a role entirely' },
      null,
      { role: 'assistant', content: 42 }, // content must be a string
    ];
    await askQwen('the new question', { baseUrl: `http://127.0.0.1:${port}`, history });

    assert.strictEqual(receivedBody.messages.length, 3, 'system + the one valid history entry + the new question');
    assert.deepStrictEqual(receivedBody.messages[1], { role: 'user', content: 'a fine entry' });

    server.close();
  });

  await test('askQwen defaults to no history at all when the option is omitted - must not break any existing caller', async () => {
    let receivedBody = null;
    const server = await withFakeServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        receivedBody = JSON.parse(data);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content: 'ok' } }));
      });
    });
    const { port } = server.address();

    await askQwen('a question with no history option at all', { baseUrl: `http://127.0.0.1:${port}` });

    assert.strictEqual(receivedBody.messages.length, 2, 'system + the question, exactly as before this change');

    server.close();
  });

  let liveServerUp = false;
  try {
    const probe = http.get('http://127.0.0.1:11434/api/tags', { timeout: 500 }, (res) => res.resume());
    liveServerUp = await new Promise((resolve) => {
      probe.on('response', () => resolve(true));
      probe.on('error', () => resolve(false));
      probe.on('timeout', () => resolve(false));
    });
  } catch (err) {
    liveServerUp = false;
  }

  if (liveServerUp) {
    await test('REAL INTEGRATION: a live call to the real Ollama/qwen3:8b server with think:false completes well within the bridge\'s own 30s timeout', async () => {
      const start = Date.now();
      const answer = await askQwen('In one short sentence, what currency does WoW use for small purchases?', { timeoutMs: 30000 });
      const elapsedMs = Date.now() - start;
      assert.strictEqual(typeof answer, 'string');
      assert.ok(answer.length > 0, 'the real model should return non-empty text');
      assert.ok(elapsedMs < 15000, `expected a think:false warm call to finish well under 15s, took ${elapsedMs}ms`);
    });
  } else {
    console.log('skip - REAL INTEGRATION test (no live Ollama server reachable at 127.0.0.1:11434 right now)');
  }

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
