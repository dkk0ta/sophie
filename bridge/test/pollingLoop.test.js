'use strict';
// pollingLoop.test.js -- regression test for a real bug: startPollingLoop used to drive polling
// with setInterval, which doesn't wait for one tick's async capture+decode work to finish before
// firing the next one. If a capture ever took longer than the poll interval, ticks could overlap
// and run concurrently. Fixed to self-reschedule with setTimeout only after each tick completes.
// This test proves that property directly with a deliberately slow fake captureFn, rather than
// just trusting the code looks right.

const assert = require('assert');
const { startPollingLoop } = require('../src/main');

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
  await test('startPollingLoop never has two captureFn calls in flight at once, even when capture is slow', async () => {
    const pollIntervalMs = 20; // deliberately shorter than the fake capture's own delay below
    const config = { addonsDir: '/tmp/does-not-matter', pollIntervalMs, pixel: {}, windowOffset: { x: 0, y: 0 } };

    let inFlight = 0;
    let overlapDetected = false;
    let callCount = 0;

    const slowCaptureFn = async () => {
      callCount++;
      inFlight++;
      if (inFlight > 1) {
        overlapDetected = true;
      }
      await new Promise((resolve) => setTimeout(resolve, 50)); // slower than pollIntervalMs
      inFlight--;
      // Return something that will fail to decode cleanly (wrong length) rather than a real
      // frame - we only care about call timing here, not message content.
      return [];
    };

    startPollingLoop(config, slowCaptureFn);

    // Let several poll intervals' worth of time pass - if ticks overlapped, callCount would be
    // much higher than what a strictly sequential (wait-then-reschedule) loop could achieve.
    await new Promise((resolve) => setTimeout(resolve, 250));

    assert.strictEqual(overlapDetected, false, 'a capture call started while a previous one was still in flight');
    // Sequential loop: ~250ms / (50ms capture + 20ms interval) ≈ 3-4 calls, never overlapping.
    assert.ok(callCount >= 1 && callCount <= 6, `expected a small number of sequential calls, got ${callCount}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
