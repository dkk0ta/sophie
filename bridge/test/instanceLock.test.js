'use strict';
// instanceLock.test.js -- regression test for the root cause behind BASE_STATUS.md's open mystery
// ("fresh slot numbers, never touched this session's own numbering logic, show up already loaded
// in WoW"): nothing stopped two bridge processes from running at once, each with its own in-memory
// slot-number counter racing the other's config.json saves. See instanceLock.js's revision note
// for the full story.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { acquireLock, isProcessAlive } = require('../src/instanceLock');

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

function waitForExit(child) {
  return new Promise((resolve) => child.on('exit', resolve));
}

async function main() {
  await test('acquireLock succeeds when no lock file exists, and writes this process\'s own pid', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');

    const release = acquireLock(lockPath);
    assert.strictEqual(fs.readFileSync(lockPath, 'utf8').trim(), String(process.pid));

    release();
    assert.strictEqual(fs.existsSync(lockPath), false, 'release() should remove the lock file');
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('REGRESSION: acquireLock refuses to start a second time while the first lock-holder is still alive - this is the actual bug behind two bridges racing the same slot-number counter', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');

    // Simulate a real second process: spawn a genuinely separate, long-lived node process and use
    // ITS pid as the existing lock-holder, rather than our own (which would trivially "be alive").
    const child = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 5000)']);
    await new Promise((resolve) => setTimeout(resolve, 150)); // let it actually start
    fs.writeFileSync(lockPath, String(child.pid), 'utf8');

    assert.throws(
      () => acquireLock(lockPath),
      /already running/,
      'a second acquireLock() call must refuse while the first holder is alive'
    );

    child.kill();
    await waitForExit(child);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('acquireLock reclaims a stale lock left by a process that is no longer running (crash/kill, not a graceful exit)', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');

    const child = spawn(process.execPath, ['-e', '']); // exits almost immediately
    await waitForExit(child);
    assert.strictEqual(isProcessAlive(child.pid), false, 'sanity check: the child must actually be dead');
    fs.writeFileSync(lockPath, String(child.pid), 'utf8');

    const release = acquireLock(lockPath); // must NOT throw - the old holder is dead
    assert.strictEqual(fs.readFileSync(lockPath, 'utf8').trim(), String(process.pid), 'the lock should now belong to us');

    release();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('acquireLock reclaims a corrupt/garbage lock file rather than refusing forever', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');
    fs.writeFileSync(lockPath, 'not-a-pid', 'utf8');

    const release = acquireLock(lockPath);
    assert.strictEqual(fs.readFileSync(lockPath, 'utf8').trim(), String(process.pid));

    release();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('release() is a no-op the second time it is called, and never deletes a lock a later process has since claimed', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');

    const release = acquireLock(lockPath);
    release();
    // Simulate a different process claiming the now-free lock before our first release()'s
    // (hypothetical) second call could run.
    fs.writeFileSync(lockPath, '999999', 'utf8');
    release(); // must be a no-op (already released) and must NOT touch the file above
    assert.strictEqual(fs.readFileSync(lockPath, 'utf8').trim(), '999999', 'a second release() call must not clobber a later owner\'s lock');

    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('REGRESSION (the exact live bug, 2026-12-14): a lock-file PID that is alive but whose '
    + 'real image name is NOT node.exe (Windows reused the PID for an unrelated process after the '
    + 'old bridge crashed) is treated as a STALE lock, not a real running bridge', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');
    // Use our OWN real, genuinely-alive pid, but inject a fake tasklist response claiming it's
    // conhost.exe - exactly simulating "the PID is alive, but it's not actually a bridge anymore".
    fs.writeFileSync(lockPath, String(process.pid), 'utf8');
    const fakeTasklist = () => `"conhost.exe","${process.pid}","Console","1","4,096 K"\r\n`;

    const release = acquireLock(lockPath, fakeTasklist); // must NOT throw - this is a stale lock
    assert.strictEqual(fs.readFileSync(lockPath, 'utf8').trim(), String(process.pid), 'reclaimed under our own real pid');

    release();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  await test('windowsImageName returns the real image name string from a tasklist-shaped CSV response', () => {
    const { windowsImageName } = require('../src/instanceLock');
    const fakeTasklist = () => `"node.exe","4242","Console","1","12,345 K"\r\n`;
    assert.strictEqual(windowsImageName(4242, fakeTasklist), 'node.exe');
  });

  await test('an inconclusive image-name check (tasklist unavailable/fails) keeps the ORIGINAL safe '
    + 'default of "alive" rather than wrongly letting a second real bridge start', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-lock-'));
    const lockPath = path.join(dir, 'bridge.lock');
    fs.writeFileSync(lockPath, String(process.pid), 'utf8');
    const throwingTasklist = () => { throw new Error('tasklist: command not found'); };

    assert.throws(
      () => acquireLock(lockPath, throwingTasklist),
      /already running/,
      'an inconclusive tasklist result must not be treated as proof the PID is stale'
    );
    fs.rmSync(dir, { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
