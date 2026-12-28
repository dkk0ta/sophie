'use strict';
// fileLog.test.js -- added 2026-12-01 after a real live debugging dead end: voice.js's speak()
// fails silently (its own try/catch only logs via console.error) and the bridge runs with no
// visible console window at all, so there was no trace of the real error anywhere. This mirrors
// console.log/console.error to a real file on disk so a silent failure leaves evidence.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { install, appendLine, MAX_LOG_BYTES } = require('../src/fileLog');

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

function tempLogPath(prefix) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  return path.join(dir, 'bridge.log');
}

function main() {
  test('appendLine writes a timestamped line to a fresh log file', () => {
    const logPath = tempLogPath('sophie-filelog-fresh-');
    appendLine('hello world', logPath);
    const content = fs.readFileSync(logPath, 'utf8');
    assert.ok(content.includes('hello world'));
    assert.ok(/^\[\d{4}-\d{2}-\d{2}T/.test(content), 'expected an ISO timestamp prefix');
    fs.rmSync(path.dirname(logPath), { recursive: true, force: true });
  });

  test('appendLine accumulates multiple lines across calls rather than overwriting', () => {
    const logPath = tempLogPath('sophie-filelog-accumulate-');
    appendLine('first line', logPath);
    appendLine('second line', logPath);
    const content = fs.readFileSync(logPath, 'utf8');
    assert.ok(content.includes('first line'));
    assert.ok(content.includes('second line'));
    fs.rmSync(path.dirname(logPath), { recursive: true, force: true });
  });

  test('appendLine never throws even if the directory cannot be created (e.g. a bogus path) - a logging failure must not crash the caller', () => {
    // A null byte is invalid in a path on both Windows and POSIX - guaranteed to fail mkdir/write.
    const bogusPath = path.join(os.tmpdir(), 'sophie-filelog-bogus-\0', 'bridge.log');
    assert.doesNotThrow(() => appendLine('should not throw', bogusPath));
  });

  test('REGRESSION: appendLine rotates (keeps the most recent half) once the log exceeds MAX_LOG_BYTES, rather than growing forever', () => {
    const logPath = tempLogPath('sophie-filelog-rotate-');
    const bigChunk = 'x'.repeat(1024); // 1 KiB per line
    const linesNeeded = Math.ceil(MAX_LOG_BYTES / 1024) + 5; // comfortably past the cap
    for (let i = 0; i < linesNeeded; i++) appendLine(`${bigChunk}-${i}`, logPath);
    const stat = fs.statSync(logPath);
    assert.ok(stat.size <= MAX_LOG_BYTES + 2048, `expected the log to have rotated back down near the cap, got ${stat.size} bytes`);
    const content = fs.readFileSync(logPath, 'utf8');
    assert.ok(content.includes(`-${linesNeeded - 1}`), 'the most RECENT line must survive rotation, not be the one discarded');
    fs.rmSync(path.dirname(logPath), { recursive: true, force: true });
  });

  test('REGRESSION: install() mirrors real console.log AND console.error calls to the log file, the error one distinguishably prefixed', () => {
    // install() wraps console.log/console.error process-wide exactly ONCE (it's deliberately
    // idempotent - see its own header note) - this is the only test in this file calling it, so
    // its target path is unambiguous.
    const logPath = tempLogPath('sophie-filelog-install-');
    install(logPath);
    console.log('a real console.log call');
    console.error('a real console.error call');
    const content = fs.readFileSync(logPath, 'utf8');
    assert.ok(content.includes('a real console.log call'));
    assert.ok(content.includes('ERROR: a real console.error call'), 'console.error output must be visibly distinguishable from console.log output in the file');
    fs.rmSync(path.dirname(logPath), { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
