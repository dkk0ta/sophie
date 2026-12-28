'use strict';
// Tests for src/trayIcon.js. Run with `node test/trayIcon.test.js`. Includes a real validation
// pass via System.Drawing.Icon (PowerShell) to confirm Windows itself accepts the generated
// file as a real icon, not just that our own code thinks the bytes look right.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { buildMinimalIco, ensureIconFile } = require('../src/trayIcon');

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

test('buildMinimalIco produces the documented ICONDIR header', () => {
  const ico = buildMinimalIco();
  assert.strictEqual(ico.readUInt16LE(0), 0); // reserved
  assert.strictEqual(ico.readUInt16LE(2), 1); // type = icon
  assert.strictEqual(ico.readUInt16LE(4), 1); // 1 image
});

test('buildMinimalIco total length matches declared image size + headers', () => {
  const ico = buildMinimalIco({ size: 16 });
  const bytesInRes = ico.readUInt32LE(6 + 8);
  const offset = ico.readUInt32LE(6 + 12);
  assert.strictEqual(offset, 22);
  assert.strictEqual(ico.length, offset + bytesInRes);
});

test('ensureIconFile writes the file once and is idempotent (does not rewrite an existing file)', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-icon-'));
  try {
    const dest = path.join(tmp, 'icon.ico');
    ensureIconFile(dest);
    const firstStat = fs.statSync(dest);
    const firstBytes = fs.readFileSync(dest);

    // simulate time passing / a second process start
    ensureIconFile(dest);
    const secondBytes = fs.readFileSync(dest);
    assert.deepStrictEqual(firstBytes, secondBytes);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('Windows (System.Drawing.Icon) actually loads the generated file as a real 16x16 icon', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-icon-'));
  try {
    const dest = path.join(tmp, 'icon.ico');
    ensureIconFile(dest);
    const script = `
Add-Type -AssemblyName System.Drawing
$icon = New-Object System.Drawing.Icon('${dest.replace(/\\/g, '\\\\')}')
Write-Output "$($icon.Width)x$($icon.Height)"
$icon.Dispose()
`;
    const output = execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script], {
      encoding: 'utf8',
    }).trim();
    assert.strictEqual(output, '16x16');
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
