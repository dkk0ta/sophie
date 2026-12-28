'use strict';
// pveNemesisRelogClock.test.js -- regression guard for a real bug found by code review
// 2026-12-05: PveNemesis.lua's recordDeath() persisted entry.deathTimes/entry.lastAdviceAt using
// GetTime() (session-relative, resets to ~0 on every real relog) - the exact "GetTime()-vs-relog"
// bug class EnemyNemesis.lua's own sibling code already documents and avoids via time() (real
// wall-clock Unix time) for its persisted fields. A relog right after an old death would make
// (newSmallGetTime - oldLargePersistedGetTime) deeply NEGATIVE, which still passes the window's
// "<= DEATH_WINDOW" check, so a stale death from a much older session would never actually age
// out. Fixed to use time(), matching EnemyNemesis.lua's own established convention.
//
// recordDeath is a local function (not exposed on `ns`), so this verifies the fix directly against
// the real source text rather than driving it through the full death-resolution timer chain
// (checkDeath is also local, and the harness's C_Timer stub deliberately never invokes callbacks)
// - a plain, deterministic guard against this exact regression recurring silently.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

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

function main() {
  const source = fs.readFileSync(path.join(__dirname, '..', '..', 'addon', 'Sophie', 'PveNemesis.lua'), 'utf8');
  const recordDeathBody = source.slice(
    source.indexOf('local function recordDeath'),
    source.indexOf('-- A death already confirmed')
  );

  test('REGRESSION: recordDeath stamps its persisted timestamp with time(), not GetTime()', () => {
    assert.ok(recordDeathBody.length > 0, 'could not locate recordDeath in PveNemesis.lua - test needs updating');
    assert.ok(/local now = time\(\)/.test(recordDeathBody),
      'recordDeath must stamp its persisted now with time() - persisted fields must survive a relog correctly');
  });

  test('REGRESSION: recordDeath does not regress back to GetTime() for its persisted timestamp', () => {
    assert.ok(!/local now = GetTime\(\)/.test(recordDeathBody),
      'recordDeath must not use GetTime() for a value written into persisted SavedVariables - see EnemyNemesis.lua\'s own "time(), not GetTime()" convention');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
