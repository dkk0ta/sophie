'use strict';
// pvpSummaryAutoWindow.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for a real
// bug found by code review 2026-12-05 (no live repro needed, the logic flaw is deterministic): a
// brand-new install's PvpSummary.lua `store()` defaulted `lastAutoSummaryAt` to 0, which
// `checkAutoSummary()` reads as "a week overdue" on its very first 30-minute tick after install -
// firing an automatic summary labeled "for this past week" but actually built from
// `sinceEpoch = 0`, i.e. ALL-TIME data. A new player who already has weeks of PvP history before
// this ever first runs would get a misleadingly-labeled summary. Fixed: default to `time()`
// instead of 0, so the window only starts counting from the moment this first initializes.

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles, getGlobal } = require('./luaVm');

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

function freshState(nowEpoch) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'DB = { pvpSummary = nil }',
    'ns.CharacterStore = function() return DB end',
    'ns.FeatureEnabled = function() return true end',
    'IsInInstance = function() return false end',
    `time = function() return ${nowEpoch} end`,
  ].join('\n'));
  loadAddonFiles(L, ['PvpSummary.lua']);
  return L;
}

function main() {
  test('REGRESSION (the exact live gap): a brand-new install\'s first-ever store() touch sets lastAutoSummaryAt to NOW, not 0', () => {
    const L = freshState(500000);
    run(L, 'ns.RecordConfirmedPvpDeath("MAGE", "Horde", "Jaina", "openworld")');
    run(L, '_RESULT = DB.pvpSummary.lastAutoSummaryAt');
    const lastAutoSummaryAt = getGlobal(L, '_RESULT', 'number');
    assert.strictEqual(lastAutoSummaryAt, 500000, 'a fresh install must start its weekly clock at the current time, not 0');
  });

  test('a SAVED existing lastAutoSummaryAt (including a real 0 from before this fix) is never overwritten by the default', () => {
    const L = newWowLuaState(createState());
    run(L, [
      'ns = ns or {}',
      'DB = { pvpSummary = { lastAutoSummaryAt = 123456 } }',
      'ns.CharacterStore = function() return DB end',
      'ns.FeatureEnabled = function() return true end',
      'IsInInstance = function() return false end',
      'time = function() return 999999 end',
    ].join('\n'));
    loadAddonFiles(L, ['PvpSummary.lua']);
    run(L, 'ns.RecordConfirmedPvpDeath("MAGE", "Horde", "Jaina", "openworld")');
    run(L, '_RESULT = DB.pvpSummary.lastAutoSummaryAt');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 123456, 'an already-saved timestamp must survive untouched');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
