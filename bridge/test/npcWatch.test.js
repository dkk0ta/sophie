'use strict';
// npcWatch.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the new 2026-12-07
// feature (user idea): "look out for <NPC>" alerts the first time a named NPC appears on a
// visible nameplate nearby, re-alerts on a fresh appearance after they leave, and auto-deactivates
// if the player doesn't confirm a 1-hour check-in popup (StaticPopupDialogs, same convention
// Connections.lua already uses successfully on this client).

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
    'DB = { npcWatch = { names = {}, startedAt = {} } }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__said = {}',
    'ns.ShowToast = function(_, message) table.insert(_G.__said, message) end',
    '_G.__popups = {}',
    'StaticPopupDialogs = {}',
    'StaticPopup_Show = function(name, arg1, arg2, data) table.insert(_G.__popups, { name = name, arg1 = arg1, data = data }) end',
    'C_Timer = C_Timer or {}',
    '_G.__tickers = {}',
    'C_Timer.NewTicker = function(_, cb) table.insert(_G.__tickers, cb); return {} end',
    'time = function() return _G.__now or 1000 end',
    '_G.__now = 1000',
    'UnitExists = function() return false end',
    'UnitName = function() return nil end',
  ].join('\n'));
  loadAddonFiles(L, ['NpcWatch.lua']);
  return L;
}

function scanTick(L) { run(L, '__tickers[1]()'); }
function checkinTick(L) { run(L, '__tickers[2]()'); }

function saidMessages(L) {
  run(L, '_RESULT = table.concat(__said, "||")');
  const joined = getGlobal(L, '_RESULT', 'string');
  return joined ? joined.split('||') : [];
}

function main() {
  test('ns.AddNpcWatch registers a watch and confirms it locally', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Looking out for "Hogger"')), `expected a confirmation, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION: the watched NPC appearing on a nameplate fires exactly one alert, not one per poll while they stay visible', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, [
      'UnitExists = function(u) return u == "nameplate1" end',
      'UnitName = function(u) if u == "nameplate1" then return "Hogger" end return nil end',
    ].join('\n'));
    scanTick(L);
    scanTick(L); // still visible - must not alert twice
    const said = saidMessages(L).filter((m) => m.includes('is nearby'));
    assert.strictEqual(said.length, 1, `expected exactly one nearby-alert, got: ${JSON.stringify(said)}`);
    assert.ok(said[0].includes('"Hogger" is nearby!'), `expected the real display name, got: ${said[0]}`);
  });

  test('REGRESSION: the NPC leaving and coming back re-alerts (not a one-time-ever flag)', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, [
      'UnitExists = function(u) return u == "nameplate1" end',
      'UnitName = function(u) if u == "nameplate1" then return "Hogger" end return nil end',
    ].join('\n'));
    scanTick(L); // first appearance - alerts
    run(L, 'UnitExists = function() return false end'); // leaves
    scanTick(L);
    run(L, [
      'UnitExists = function(u) return u == "nameplate1" end',
      'UnitName = function(u) if u == "nameplate1" then return "Hogger" end return nil end',
    ].join('\n')); // comes back
    scanTick(L);
    const said = saidMessages(L).filter((m) => m.includes('is nearby'));
    assert.strictEqual(said.length, 2, `expected two separate alerts across the leave/return, got: ${JSON.stringify(said)}`);
  });

  test('an unwatched NPC nearby never triggers an alert', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, [
      'UnitExists = function(u) return u == "nameplate1" end',
      'UnitName = function(u) if u == "nameplate1" then return "Mankrik" end return nil end',
    ].join('\n'));
    scanTick(L);
    const said = saidMessages(L).filter((m) => m.includes('is nearby'));
    assert.strictEqual(said.length, 0, `expected no alert for an unwatched NPC, got: ${JSON.stringify(said)}`);
  });

  test('ns.RemoveNpcWatch stops a specific watch, leaving others intact', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, 'ns.AddNpcWatch("Mankrik")');
    run(L, 'ns.RemoveNpcWatch("Hogger")');
    run(L, '_RESULT = DB.npcWatch.names["hogger"] == nil and DB.npcWatch.names["mankrik"] ~= nil');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), true, 'expected Hogger removed, Mankrik still watched');
  });

  test('REGRESSION: after 1 hour (3600s) with no confirmation, a real check-in popup is shown with the right data', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, '_G.__now = 1000 + 3600');
    checkinTick(L);
    run(L, '_RESULT = __popups[1] and __popups[1].name');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'SOPHIE_NPCWATCH_CHECKIN', 'expected the real check-in popup to be shown');
    run(L, '_RESULT2 = __popups[1].data and __popups[1].data.display');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'string'), 'Hogger', 'expected the popup to carry the real display name');
  });

  test('REGRESSION: ignoring the check-in (OnCancel, same as the popup timing out on its own) auto-deactivates the watch', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, [
      'local dialog = StaticPopupDialogs["SOPHIE_NPCWATCH_CHECKIN"]',
      'dialog.OnCancel(nil, { key = "hogger", display = "Hogger" })',
    ].join('\n'));
    run(L, '_RESULT = DB.npcWatch.names["hogger"]');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined, 'expected the watch to be removed after an ignored check-in');
  });

  test('confirming the check-in (OnAccept) keeps the watch active and resets the timer', () => {
    const L = freshState();
    run(L, 'ns.AddNpcWatch("Hogger")');
    run(L, '_G.__now = 1000 + 3600');
    run(L, [
      'local dialog = StaticPopupDialogs["SOPHIE_NPCWATCH_CHECKIN"]',
      'dialog.OnAccept(nil, { key = "hogger", display = "Hogger" })',
    ].join('\n'));
    run(L, '_RESULT = DB.npcWatch.names["hogger"] ~= nil and DB.npcWatch.startedAt["hogger"] == 4600');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), true, 'expected the watch to stay active with a reset timestamp');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
