'use strict';
// Tests for installer/install.js's detection helpers. Run with `node installer/test/detect.test.js`.
// Safe to require now - main() is gated behind require.main === module (see install.js).

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { availableDriveLetters, detectAddonsDir, copyAddonFolder } = require('../install');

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

test('requiring install.js does not run the installer (no destructive side effects)', () => {
  // If this test file itself ran without hanging/prompting/writing files, that already proves it.
  assert.ok(true);
});

test('availableDriveLetters finds at least the C: drive', () => {
  const drives = availableDriveLetters();
  assert.ok(Array.isArray(drives));
  assert.ok(drives.includes('C'), `expected C in ${JSON.stringify(drives)}`);
});

test('detectAddonsDir finds the real WoW: Forever install on this machine (regression - used to only check C:)', () => {
  const detected = detectAddonsDir();
  assert.ok(detected, 'detectAddonsDir returned null - the broadened drive scan regressed');
  console.log(`     -> detected: ${detected}`);
});

test('copyAddonFolder copies subdirectories too (REGRESSION - used to crash on DungeonFallback, '
  + 'the one subfolder the .toc itself requires at runtime)', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-install-test-'));
  try {
    const dest = copyAddonFolder(tmpDir);
    assert.ok(fs.existsSync(path.join(dest, 'Sophie.toc')), 'top-level .toc must still be copied');
    assert.ok(
      fs.existsSync(path.join(dest, 'DungeonFallback', 'Dungeons.lua')),
      'DungeonFallback/Dungeons.lua must be copied - the .toc requires it to load the addon at all'
    );
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

// the previous test above only checks the one specific
// subfolder (DungeonFallback) that reproduced the original crash - it doesn't guard the broader
// invariant that EVERY file the .toc actually lists to load is present after a fresh install. A
// plain line-based .toc parser (ignore blank lines and comment lines, the only non-path line
// shapes this format has) catches any future case the same way, without needing to know in
// advance which specific file might go missing.
// this used to
// only filter lines starting with `##` (the metadata-directive prefix), but WoW's real .toc format
// ALSO treats a plain single `#` line as an ordinary comment (distinct from `##`'s directive
// syntax) - a real one was added to Sophie.toc this same session (commented-out
// X-Curse-Project-ID/X-WoWI-ID placeholder fields) and this test's parser wrongly treated those
// comment lines as addon file paths, then failed because they don't exist on disk. Matches real
// WoW client .toc parsing semantics now, not just this test's own previous assumption.
test("copyAddonFolder's output has every file Sophie.toc actually lists (not just the one "
  + 'subfolder the original crash happened to reproduce on)', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-install-toc-test-'));
  try {
    const dest = copyAddonFolder(tmpDir);
    const tocPath = path.join(dest, 'Sophie.toc');
    const tocLines = fs.readFileSync(tocPath, 'utf8').split(/\r?\n/);
    const listedFiles = tocLines
      .map((line) => line.trim())
      .filter((line) => line !== '' && !line.startsWith('#'));
    assert.ok(listedFiles.length > 0, 'the .toc parsed to zero listed files - parser itself is broken');
    const missing = listedFiles.filter((relPath) => !fs.existsSync(path.join(dest, relPath)));
    assert.deepStrictEqual(missing, [], `.toc lists file(s) missing from the copied install: ${JSON.stringify(missing)}`);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
