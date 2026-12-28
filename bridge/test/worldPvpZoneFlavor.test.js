'use strict';
// worldPvpZoneFlavor.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// WorldPvpZoneFlavor.lua (2026-12-06): a one-time, LOCAL-ONLY (no AI call) flavor nudge the first
// time a character enters a known world-PvP-hotspot zone, persisted per character forever.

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

function freshState({ zone = 'Elwynn Forest', storeOverrides = {} } = {}) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    `local DB = { worldPvpZoneFlavor = ${luaTableLiteral(storeOverrides)} }`,
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedToast = nil',
    'ns.ShowToast = function(_, message) _G.__capturedToast = message end',
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['WorldPvpZoneFlavor.lua']);
  return L;
}

function luaTableLiteral(obj) {
  const parts = [];
  for (const [k, v] of Object.entries(obj)) {
    if (v && typeof v === 'object') {
      const inner = Object.keys(v).map((kk) => `[${JSON.stringify(kk)}] = true`).join(', ');
      parts.push(`${k} = { ${inner} }`);
    }
  }
  return `{ ${parts.join(', ')} }`;
}

function tick(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedToast');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('an ordinary, non-hotspot zone never triggers a nudge', () => {
    const L = freshState({ zone: 'Elwynn Forest' });
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION: the FIRST time entering a known world-PvP zone, a real flavor line fires naming it, with no AI call involved', () => {
    const L = freshState({ zone: 'Stranglethorn Vale' });
    const toast = tick(L);
    assert.ok(toast, 'expected a flavor nudge for a known hotspot zone');
    assert.ok(toast.includes('Stranglethorn Vale'), `expected the real zone name mentioned, got: ${toast}`);
  });

  test('the same zone never nudges twice for this character', () => {
    const L = freshState({ zone: 'Hillsbrad Foothills' });
    tick(L);
    run(L, '_G.__capturedToast = nil');
    assert.strictEqual(tick(L), undefined);
  });

  test('a persisted nudgedZones entry from an earlier session is honored (no re-nudge after /reload)', () => {
    const L = freshState({ zone: 'Arathi Highlands', storeOverrides: { nudgedZones: { 'Arathi Highlands': true } } });
    assert.strictEqual(tick(L), undefined);
  });

  test('two different known hotspot zones each nudge independently', () => {
    const L = freshState({ zone: 'Stranglethorn Vale' });
    tick(L);
    run(L, '_G.__capturedToast = nil');
    run(L, 'GetZoneText = function() return "Arathi Highlands" end');
    const toast = tick(L);
    assert.ok(toast && toast.includes('Arathi Highlands'), `expected a separate nudge for the second zone, got: ${toast}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
