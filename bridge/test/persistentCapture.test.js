'use strict';
// Tests for src/persistentCapture.js. Run with `node test/persistentCapture.test.js`.
// Includes both a mocked-process test (queueing/framing logic, no real PowerShell) and a real
// integration test (actually spawns PowerShell and captures this machine's real screen).

const assert = require('assert');
const { EventEmitter } = require('events');
const { Readable, Writable } = require('stream');
const { createPersistentCapture, parseResponseLine } = require('../src/persistentCapture');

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

// Builds a fake child_process-shaped object for testing the queueing/framing logic without a
// real PowerShell process. The test drives its stdout by calling fakeChild.stdout.push(line).
function makeFakeChild() {
  const child = new EventEmitter();
  child.stdout = new Readable({ read() {} });
  const written = [];
  child.stdin = new Writable({
    write(chunk, enc, cb) {
      written.push(chunk.toString());
      cb();
    },
  });
  child.kill = () => {
    child.emit('exit');
  };
  child._written = written;
  return child;
}

async function main() {
  await test('parseResponseLine decodes a valid OK: line into the right number of cells', () => {
    const line = 'OK:' + Array(64).fill('1,2,3').join(';');
    const cells = parseResponseLine(line, 8);
    assert.strictEqual(cells.length, 64);
    assert.deepStrictEqual(cells[0], { r: 1, g: 2, b: 3 });
  });

  await test('parseResponseLine throws with the PowerShell-reported message for an ERR: line', () => {
    assert.throws(() => parseResponseLine('ERR:something broke', 8), /something broke/);
  });

  await test('parseResponseLine throws on a malformed line (neither OK: nor ERR:)', () => {
    assert.throws(() => parseResponseLine('garbage', 8));
  });

  await test('capture() resolves with the parsed cells once the matching response line arrives', async () => {
    const fakeChild = makeFakeChild();
    const handle = createPersistentCapture({ spawnFn: () => fakeChild });

    const promise = handle.capture({ origin: { x: 5, y: 5 }, cellPitch: 7.125, gridSize: 8 });
    assert.ok(fakeChild._written.some((w) => w.includes('5,5,7.125,7.125,8')));

    fakeChild.stdout.push('OK:' + Array(64).fill('9,8,7').join(';') + '\n');
    const cells = await promise;
    assert.strictEqual(cells.length, 64);
    assert.deepStrictEqual(cells[0], { r: 9, g: 8, b: 7 });
  });

  await test('two overlapping capture() calls resolve in FIFO order, matched to the right response', async () => {
    const fakeChild = makeFakeChild();
    const handle = createPersistentCapture({ spawnFn: () => fakeChild });

    const first = handle.capture({ origin: { x: 1, y: 1 }, cellPitch: 6, gridSize: 8 });
    const second = handle.capture({ origin: { x: 2, y: 2 }, cellPitch: 6, gridSize: 8 });

    fakeChild.stdout.push('OK:' + Array(64).fill('1,1,1').join(';') + '\n');
    fakeChild.stdout.push('OK:' + Array(64).fill('2,2,2').join(';') + '\n');

    const [firstCells, secondCells] = await Promise.all([first, second]);
    assert.deepStrictEqual(firstCells[0], { r: 1, g: 1, b: 1 });
    assert.deepStrictEqual(secondCells[0], { r: 2, g: 2, b: 2 });
  });

  await test('capture() rejects if the process exits with requests still pending', async () => {
    const fakeChild = makeFakeChild();
    const handle = createPersistentCapture({ spawnFn: () => fakeChild });

    const promise = handle.capture({ origin: { x: 1, y: 1 }, cellPitch: 6, gridSize: 8 });
    fakeChild.emit('exit');

    await assert.rejects(promise, /exited unexpectedly/);
  });

  await test(
    'REGRESSION: a process that dies BEFORE any request was ever made does not cause later capture() calls to hang forever',
    async () => {
      const fakeChild = makeFakeChild();
      const handle = createPersistentCapture({ spawnFn: () => fakeChild });

      // Process dies right away - no capture() has been called yet, so `pending` is empty.
      fakeChild.emit('exit');

      // A LATER capture() call must reject immediately (not hang), since the process is
      // already known dead.
      await assert.rejects(handle.capture({ origin: { x: 1, y: 1 }, cellPitch: 6, gridSize: 8 }), /exited unexpectedly/);
    }
  );

  await test('capture() falls back to anchorX/anchorY + windowOffset when origin is not given (matches capture.js)', async () => {
    const fakeChild = makeFakeChild();
    const handle = createPersistentCapture({ spawnFn: () => fakeChild });

    handle.capture({ anchorX: 4, anchorY: 4, windowOffset: { x: 10, y: 20 }, cellPx: 6, gridSize: 8 });
    assert.ok(
      fakeChild._written.some((w) => w.startsWith('14,24,6,6,8')),
      `expected a request line starting with 14,24,6,6,8, got: ${JSON.stringify(fakeChild._written)}`
    );
  });

  await test(
    'REAL INTEGRATION: spawns an actual persistent PowerShell process and captures this real screen twice without spawning a new process',
    async () => {
      // Defensive timeout: if the process hangs (e.g. a stdin/stdout framing bug like the one
      // this exact test caught on its first run), fail fast with a clear message instead of
      // hanging the whole test runner forever.
      function withTimeout(promise, ms, label) {
        return Promise.race([
          promise,
          new Promise((_, reject) => setTimeout(() => reject(new Error(`${label} timed out after ${ms}ms`)), ms)),
        ]);
      }

      const handle = createPersistentCapture();
      try {
        const pid1 = handle._child.pid;
        const cellsA = await withTimeout(
          handle.capture({ origin: { x: 4, y: 4 }, cellPitch: 6, gridSize: 8 }),
          8000,
          'first capture()'
        );
        const cellsB = await withTimeout(
          handle.capture({ origin: { x: 4, y: 4 }, cellPitch: 6, gridSize: 8 }),
          8000,
          'second capture()'
        );
        assert.strictEqual(cellsA.length, 64);
        assert.strictEqual(cellsB.length, 64);
        assert.strictEqual(handle._child.pid, pid1, 'same process must still be alive for both captures');
      } finally {
        handle.stop();
      }
    }
  );

  console.log(`\n${passed} test(s) passed.`);
  const failed = Boolean(process.exitCode);
  if (failed) {
    console.error('\nSOME TESTS FAILED.');
  }
  // Force-exit: a child PowerShell process's stdio pipes can keep Node's event loop alive even
  // after stop() has been called on all of them, and this is just a test script, not a
  // long-running service - better to guarantee it actually terminates.
  process.exit(failed ? 1 : 0);
}

main();
