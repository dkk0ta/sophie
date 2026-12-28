'use strict';
// raidLockoutProactiveReminder.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// the new 2026-12-07 feature (user idea): RaidLockoutTracker.lua used to be ask-only
// (/sophielockouts or "my lockouts") - this adds a proactive, once-per-reset-window nudge when
// a locked/extended instance is close to expiring AND still has unfinished bosses.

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

function freshState() {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'DB = { raidLockoutTracker = { remindedResetAt = {} } }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__said = {}',
    'ns.ShowToast = function(_, message) table.insert(_G.__said, message) end',
    'C_Timer = C_Timer or {}',
    '_G.__tickers = {}',
    'C_Timer.NewTicker = function(_, cb) table.insert(_G.__tickers, cb); return {} end',
    'time = function() return _G.__now or 1000 end',
    '_G.__now = 1000',
  ].join('\n'));
  loadAddonFiles(L, ['RaidLockoutTracker.lua']);
  return L;
}

function proactiveTick(L) { run(L, '__tickers[1]()'); }

function saidMessages(L) {
  run(L, '_RESULT = table.concat(__said, "||")');
  const joined = getGlobal(L, '_RESULT', 'string');
  return joined ? joined.split('||') : [];
}

function setSavedInstance({ name, reset, locked = true, extended = false, difficultyName = '10 Player', numEncounters = 4, encounterProgress = 2 }) {
  return [
    'GetNumSavedInstances = function() return 1 end',
    `GetSavedInstanceInfo = function(i) return ${JSON.stringify(name)}, 1, ${reset}, 1, ${locked}, ${extended}, 1, true, 10, ${JSON.stringify(difficultyName)}, ${numEncounters}, ${encounterProgress} end`,
  ].join('\n');
}

function main() {
  test('REGRESSION: a lockout close to expiring with unfinished bosses gets a real proactive nudge', () => {
    const L = freshState();
    run(L, setSavedInstance({ name: 'Molten Core', reset: 5 * 3600 })); // 5h left, within the 6h window
    proactiveTick(L);
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Molten Core') && m.includes('still time to finish it')), `expected a proactive nudge, got: ${JSON.stringify(said)}`);
    assert.ok(said.some((m) => m.includes('2/4 bosses down')), `expected real boss progress in the nudge, got: ${JSON.stringify(said)}`);
  });

  test('a lockout with plenty of time left (outside the 6h window) is NOT nudged', () => {
    const L = freshState();
    run(L, setSavedInstance({ name: 'Molten Core', reset: 48 * 3600 })); // 2 days left
    proactiveTick(L);
    assert.strictEqual(saidMessages(L).length, 0, 'expected no nudge when plenty of time remains');
  });

  test('REGRESSION: a FULLY CLEARED lockout (all bosses down) is never nudged even if it is about to expire', () => {
    const L = freshState();
    run(L, setSavedInstance({ name: 'Molten Core', reset: 3600, numEncounters: 4, encounterProgress: 4 }));
    proactiveTick(L);
    assert.strictEqual(saidMessages(L).length, 0, 'expected no nudge for a fully-cleared instance');
  });

  test('REGRESSION: the same still-open lockout is only nudged ONCE, not every 10-minute poll', () => {
    const L = freshState();
    run(L, setSavedInstance({ name: 'Molten Core', reset: 5 * 3600 }));
    proactiveTick(L);
    run(L, '_G.__now = 1000 + 600'); // 10 minutes later, same lockout, reset counted down a bit
    run(L, setSavedInstance({ name: 'Molten Core', reset: 5 * 3600 - 600 }));
    proactiveTick(L);
    const said = saidMessages(L).filter((m) => m.includes('still time to finish it'));
    assert.strictEqual(said.length, 1, `expected exactly one nudge across two polls of the same lockout, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION: a genuinely NEW lockout cycle (a fresh raid lockout after the old one reset) nudges again', () => {
    const L = freshState();
    run(L, setSavedInstance({ name: 'Molten Core', reset: 5 * 3600 }));
    proactiveTick(L);
    // Time passes well beyond the old reset, a brand new lockout starts with its own fresh timer -
    // the new absolute reset epoch is far from the old stored one, so this must nudge again.
    run(L, '_G.__now = 1000 + (7 * 24 * 3600)');
    run(L, setSavedInstance({ name: 'Molten Core', reset: 5 * 3600 }));
    proactiveTick(L);
    const said = saidMessages(L).filter((m) => m.includes('still time to finish it'));
    assert.strictEqual(said.length, 2, `expected a fresh lockout cycle to nudge again, got: ${JSON.stringify(said)}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
