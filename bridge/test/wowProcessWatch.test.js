'use strict';
// wowProcessWatch.test.js -- closes a diagnosed-not-fixed CURRENT.md open item: AI Voice used to
// keep playing after the player quit WoW entirely, since voice plays via the bridge's own detached
// OS process, fully decoupled from the WoW client. This module watches the real Wow.exe process
// (injectable `checkFn` here, a real `tasklist` call in production) and fires `onExit` exactly
// once per running -> not-running transition, which main.js wires to voice.js's stopPlayback().

const assert = require('assert');
const { createProcessWatch } = require('../src/wowProcessWatch');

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

// A fake checkFn whose answer is driven by a queue the test controls directly, one value per
// poll() call - mirrors the real checkFn's async callback shape without touching a real process.
function fakeCheckFn(answers) {
  let i = 0;
  return (callback) => {
    const next = i < answers.length ? answers[i] : answers[answers.length - 1];
    i++;
    callback(next, null);
  };
}

function main() {
  test('onExit fires on a true -> false transition', () => {
    let exitCount = 0;
    const watch = createProcessWatch({ checkFn: fakeCheckFn([true, true, false]), onExit: () => exitCount++ });
    watch.poll(); // running
    watch.poll(); // still running
    watch.poll(); // just exited
    assert.strictEqual(exitCount, 1, 'onExit should fire exactly once for the one real transition');
  });

  test('onExit does NOT fire on the very first poll, even if WoW is already closed at bridge startup', () => {
    let exitCount = 0;
    const watch = createProcessWatch({ checkFn: fakeCheckFn([false]), onExit: () => exitCount++ });
    watch.poll();
    assert.strictEqual(exitCount, 0, 'there is no prior "running" state to transition FROM on the first poll');
  });

  test('onExit does NOT fire again while WoW simply stays closed afterward', () => {
    let exitCount = 0;
    const watch = createProcessWatch({ checkFn: fakeCheckFn([true, false, false, false]), onExit: () => exitCount++ });
    watch.poll();
    watch.poll();
    watch.poll();
    watch.poll();
    assert.strictEqual(exitCount, 1, 'onExit must fire once for the transition, not once per poll while closed');
  });

  test('a relaunch (false -> true -> false) fires onExit again for the SECOND exit', () => {
    let exitCount = 0;
    const watch = createProcessWatch({ checkFn: fakeCheckFn([true, false, true, false]), onExit: () => exitCount++ });
    watch.poll();
    watch.poll();
    watch.poll();
    watch.poll();
    assert.strictEqual(exitCount, 2, 'each independent exit after a relaunch should fire its own callback');
  });

  test('an unknown result (checkFn error) is never treated as an exit, and never overwrites the last known state', () => {
    let exitCount = 0;
    const checkFn = (callback) => callback(null, new Error('tasklist failed'));
    const watch = createProcessWatch({ checkFn, onExit: () => exitCount++ });
    watch.poll();
    watch.poll();
    assert.strictEqual(exitCount, 0, 'a flaky/failed check must never fire a false exit');
  });

  test('REGRESSION: a flaky check sandwiched between two real polls does not erase the running state needed to detect the real exit after it', () => {
    let exitCount = 0;
    const answers = [true, null, false]; // running, then an unknown blip, then a real exit
    let i = 0;
    const checkFn = (callback) => {
      const v = answers[i++];
      if (v === null) callback(null, new Error('transient failure'));
      else callback(v, null);
    };
    const watch = createProcessWatch({ checkFn, onExit: () => exitCount++ });
    watch.poll(); // running=true recorded
    watch.poll(); // unknown - must be ignored, true still remembered
    watch.poll(); // false - real transition from the remembered true
    assert.strictEqual(exitCount, 1, 'the real exit must still be detected despite the flaky poll in between');
  });

  test('start()/stop() wire a real interval without throwing, and stop() is safe to call twice', () => {
    const watch = createProcessWatch({ checkFn: fakeCheckFn([true]), intervalMs: 1000000 });
    watch.start();
    watch.start(); // calling start() twice must not create a second timer/leak
    watch.stop();
    watch.stop(); // calling stop() twice must not throw
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
