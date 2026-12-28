'use strict';
// enemyPlayerAlertNeutralHubZone.test.js -- real Lua-VM regression coverage (luaVm.js/fengari)
// for EnemyPlayerAlert.lua's 2026-12-09 addition (user's own request): suppress the PING entirely
// inside neutral goblin hub cities (Gadgetzan, Ratchet, Booty Bay) and the Moonglade sanctuary,
// where opposing-faction players are the expected norm, not a threat signal - same reasoning the
// feature already applies to battleground/arena instances via inPvpInstance().
//
// Deliberately narrow: only exercises the NEW zone gate, not the whole feature (already covered
// live). Builds a minimal single-nameplate scenario (one real opposing-faction player visible)
// and asserts the only difference between an ordinary zone and a neutral hub zone is whether the
// alert fires at all.
//
// CODEX REVIEW FIX 2026-12-09, two real findings:
// 1. inNeutralHubZone() now checks BOTH GetZoneText() and GetSubZoneText() (the original only
//    checked GetZoneText(), and this project's own WorldPvpZoneFlavor.lua treats that call as
//    returning the top-level zone, not the subzone, contradicting this file's original comment)
//    - freshState() now accepts a subZone override and there's a dedicated test for the
//    subzone-only match.
// 2. Recording sightings (ns.RecentEnemySightings/seenGuidsThisSession, used by EnemyNemesis.lua
//    and the session recap) must continue inside a neutral hub zone - only the player-facing ping
//    is meant to be silenced there. Added a test asserting the sighting is still recorded even
//    though no ping fires.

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

// One opposing-faction player nameplate ("nameplate1"), everything else absent - just enough for
// scan() to find a real alert candidate. `zone` drives GetZoneText(); the harness's own
// UnitFactionGroup/UnitName/UnitClass/UnitLevel stubs are per-VM-wide (not per-unit), so they're
// overridden here with real per-unit logic the production code actually depends on.
function freshState(zone, subZone) {
  const L = newWowLuaState(createState()); // state.faction defaults to 'Horde' (the player)
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedToast = nil',
    'ns.ShowToast = function(_, message) _G.__capturedToast = message end',
    'ns.CharacterStore = function() return { enemyPlayerAlert = {} } end',
    'IsInInstance = function() return false end',
    `GetZoneText = function() return ${JSON.stringify(zone || '')} end`,
    `GetSubZoneText = function() return ${JSON.stringify(subZone || '')} end`,
    'UnitExists = function(unit) return unit == "nameplate1" end',
    'UnitIsPlayer = function(unit) return unit == "nameplate1" end',
    'UnitFactionGroup = function(unit) if unit == "player" then return "Horde" else return "Alliance" end end',
    'UnitGUID = function(unit) return "Player-0-00000001" end',
    'UnitName = function(unit) return "Jaina", nil end',
    'UnitClass = function(unit) return nil, "Mage" end',
    'UnitLevel = function(unit) return 60 end',
    'UnitAffectingCombat = function(unit) return false end',
    'GetTime = function() return 1000 end',
    // Minimal self-stubbing frame: the file registers a PLAYER_ENTERING_WORLD handler at load
    // time (to reset its per-session seen-guid count) - this test never fires that event, so the
    // frame just needs to exist and accept the calls made on it.
    [
      'CreateFrame = function()',
      '  local frame = {}',
      '  function frame:RegisterEvent() end',
      '  function frame:UnregisterEvent() end',
      '  function frame:SetScript() end',
      '  return frame',
      'end',
    ].join('\n'),
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['EnemyPlayerAlert.lua']);
  return L;
}

function tick(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedToast');
  return getGlobal(L, '_RESULT', 'string');
}

function sightingCount(L) {
  run(L, [
    '_COUNT = 0',
    'for _ in pairs(ns.RecentEnemySightings) do _COUNT = _COUNT + 1 end',
  ].join('\n'));
  return getGlobal(L, '_COUNT', 'number');
}

function main() {
  test('an ordinary zone still alerts on a real nearby opposing-faction player', () => {
    const L = freshState('Elwynn Forest');
    const toast = tick(L);
    assert.ok(toast, 'expected an alert for a real nearby enemy player in an ordinary zone');
    assert.ok(toast.includes('Jaina'), `expected the real player name mentioned, got: ${toast}`);
  });

  test('REGRESSION (user request 2026-12-09): Gadgetzan suppresses the alert entirely, even with a real nearby opposing-faction player', () => {
    const L = freshState('Gadgetzan');
    assert.strictEqual(tick(L), undefined, 'expected no alert inside a neutral hub city');
  });

  test('Ratchet suppresses the alert', () => {
    const L = freshState('Ratchet');
    assert.strictEqual(tick(L), undefined);
  });

  test('Booty Bay suppresses the alert', () => {
    const L = freshState('Booty Bay');
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION (user request 2026-12-09): Moonglade (a real sanctuary) suppresses the alert', () => {
    const L = freshState('Moonglade');
    assert.strictEqual(tick(L), undefined);
  });

  test('CODEX REVIEW FIX (2026-12-09): a neutral hub name matched via GetSubZoneText() (not GetZoneText()) still suppresses the ping', () => {
    const L = freshState('Tanaris', 'Gadgetzan');
    assert.strictEqual(tick(L), undefined, 'expected the subzone match alone to suppress the ping');
  });

  test('CODEX REVIEW FIX (2026-12-09): a neutral hub zone still records the sighting, it only silences the player-facing ping', () => {
    const L = freshState('Gadgetzan');
    assert.strictEqual(tick(L), undefined, 'ping should still be suppressed');
    assert.strictEqual(sightingCount(L), 1, 'expected the sighting to still be recorded for EnemyNemesis/recap despite the ping being silenced');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
