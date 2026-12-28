'use strict';
// Runs every *.test.js under test/ (recursively) as its own process, so one crashing file
// can't stop the rest, and reports an aggregate pass/fail instead of stopping at the first
// failure. Replaces the old hand-maintained &&-chain in package.json's "test" script - a new
// test file just needs to exist under test/, nothing to wire up here.

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const testDir = __dirname;
// installer/test was a separate, never-run test folder (no package.json pointed at it) -
// included here so `npm test` is the single source of truth for "is everything green."
const installerTestDir = path.join(testDir, '..', '..', 'installer', 'test');

function findTestFiles(dir) {
  const results = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'run-all.js') continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...findTestFiles(full));
    } else if (entry.isFile() && entry.name.endsWith('.test.js')) {
      results.push(full);
    }
  }
  return results;
}

const files = [
  ...findTestFiles(testDir),
  ...(fs.existsSync(installerTestDir) ? findTestFiles(installerTestDir) : []),
].sort();
console.log(`Running ${files.length} test file(s)...\n`);

const failures = [];
for (const file of files) {
  const rel = path.relative(testDir, file).replace(/\\/g, '/');
  const result = spawnSync(process.execPath, [file], { stdio: 'inherit' });
  if (result.status !== 0) {
    failures.push(rel);
  }
}

console.log('\n' + '='.repeat(60));
console.log(`${files.length - failures.length}/${files.length} test file(s) passed.`);
if (failures.length) {
  console.log('\nFailed:');
  for (const f of failures) console.log(`  - ${f}`);
  process.exit(1);
}
