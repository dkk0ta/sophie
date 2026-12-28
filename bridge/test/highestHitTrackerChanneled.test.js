'use strict';
// highestHitTrackerChanneled.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live bug reported 2026-12-06 (user screenshot): "New record! Mind Flay hit for 5595 damage" -
// Mind Flay is a channeled priest spell (3 ticks per cast), and C_DamageMeter's totalAmount is a
// CUMULATIVE total for (spellID, target) across the WHOLE FIGHT (see HighestHitTracker.lua's own
// header), not one cast's damage - 5595 was several Mind Flay casts/ticks summed, not a real single
// hit. Fixed by adding Mind Flay (and the other well-known vanilla channeled damage spells sharing
// this exact failure mode) to the existing DOT_SPELL_NAME_FRAGMENTS exclusion list. This drives the
// real HighestHitTracker.lua against a fake C_DamageMeter, proving a channeled spell's inflated
// total is now skipped in favor of a real single-cast spell's own total.

const assert = require('assert');
const { lua, to_luastring, to_jsstring } = require('fengari');
const { newWowLuaState, createState, run, loadAddonFiles } = require('./luaVm');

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

function pushJs(L, fn) {
  lua.lua_pushjsfunction(L, fn);
}

function stubCapturingPrint(L, lines) {
  pushJs(L, (L) => {
    const n = lua.lua_gettop(L);
    const parts = [];
    for (let i = 1; i <= n; i++) parts.push(to_jsstring(lua.lua_tostring(L, i)));
    lines.push(parts.join(' '));
    return 0;
  });
  lua.lua_setglobal(L, to_luastring('print'));
}

// combatSpells: [{ spellID, name, totalAmount }] - name is resolved via a fake GetSpellInfo keyed
// by spellID, matching this project's own "GetSpellInfo first" convention for this Classic client.
function freshState(combatSpells) {
  const lines = [];
  const L = newWowLuaState(createState());
  stubCapturingPrint(L, lines);
  const spellsLua = combatSpells
    .map((s) => `{ spellID = ${s.spellID}, totalAmount = ${s.totalAmount} }`)
    .join(', ');
  const namesLua = combatSpells
    .map((s) => `[${s.spellID}] = ${JSON.stringify(s.name)}`)
    .join(', ');
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'local DB = { highestHitTracker = {} }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    'ns.ShowToast = function(_, message) print("[toast] " .. message) end',
    `local SPELL_NAMES = { ${namesLua} }`,
    'GetSpellInfo = function(id) return SPELL_NAMES[id] end',
    'InCombatLockdown = function() return false end',
    'UnitGUID = function() return "Player-1-00000001" end',
    'Enum = { DamageMeterType = { DamageDone = 1 }, DamageMeterSessionType = { Current = 1 } }',
    `local SPELLS = { ${spellsLua} }`,
    'C_DamageMeter = { GetCombatSessionSourceFromType = function() return { combatSpells = SPELLS } end }',
    'C_Timer = C_Timer or {}',
    'C_Timer.After = function(_, cb) cb() end',
    'C_Timer.NewTicker = function() return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['HighestHitTracker.lua']);
  return { L, lines };
}

function runDebugTest(L) {
  run(L, 'SlashCmdList.SOPHIEHITDEBUG("test")');
}

function main() {
  test('REGRESSION (the exact live bug): a channeled spell (Mind Flay) with an inflated fight-total is skipped in favor of a real single-cast spell', () => {
    const { L, lines } = freshState([
      { spellID: 15407, name: 'Mind Flay', totalAmount: 5595 }, // the exact reported bug
      { spellID: 8092, name: 'Mind Blast', totalAmount: 612 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine, `expected a result line, got: ${JSON.stringify(lines)}`);
    assert.ok(resultLine.includes('amount=612'), `expected Mind Blast's real total chosen instead of Mind Flay's inflated one, got: ${resultLine}`);
    assert.ok(resultLine.includes('Mind Blast'), `expected Mind Blast named as the record, got: ${resultLine}`);
    assert.ok(!resultLine.includes('amount=5595'), `must never pick Mind Flay's cumulative total as "the record", got: ${resultLine}`);
  });

  test('when EVERY combatSpells entry is a channeled/DoT spell, nothing is picked as a false record', () => {
    const { L, lines } = freshState([
      { spellID: 15407, name: 'Mind Flay', totalAmount: 5595 },
      { spellID: 980, name: 'Curse of Agony', totalAmount: 900 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine, `expected a result line, got: ${JSON.stringify(lines)}`);
    assert.ok(resultLine.includes('amount=nil'), `expected no real single-hit candidate found, got: ${resultLine}`);
  });

  test('a real single-cast spell with no channeled/DoT competitors is still correctly recorded', () => {
    const { L, lines } = freshState([
      { spellID: 8092, name: 'Mind Blast', totalAmount: 612 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine && resultLine.includes('amount=612') && resultLine.includes('Mind Blast'),
      `expected Mind Blast correctly recorded, got: ${resultLine}`);
  });

  test('other known vanilla channeled damage spells (Drain Life, Hurricane) are also excluded, not just Mind Flay', () => {
    const { L, lines } = freshState([
      { spellID: 689, name: 'Drain Life', totalAmount: 4000 },
      { spellID: 16914, name: 'Hurricane', totalAmount: 3500 },
      { spellID: 1082, name: 'Claw', totalAmount: 240 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine.includes('amount=240') && resultLine.includes('Claw'),
      `expected the only real single-cast spell (Claw) chosen over both channeled spells, got: ${resultLine}`);
  });

  test('REGRESSION (real live bug, 2026-12-07): "New record! Devouring Plague hit for 3380 damage" - another real vanilla DoT missing from the exclusion list, same bug class as Mind Flay', () => {
    const { L, lines } = freshState([
      { spellID: 17942, name: 'Devouring Plague', totalAmount: 3380 },
      { spellID: 8092, name: 'Mind Blast', totalAmount: 612 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine.includes('amount=612'), `expected Mind Blast's real total chosen instead of Devouring Plague's inflated one, got: ${resultLine}`);
    assert.ok(!resultLine.includes('amount=3380'), `must never pick Devouring Plague's cumulative total as "the record", got: ${resultLine}`);
  });

  test('REGRESSION: a record PERSISTED BEFORE the Devouring Plague fix is cleared the next time the debug command runs, not left stuck forever', () => {
    const { L, lines } = freshState([]);
    run(L, [
      'GetSpellInfo = function(id) if id == 17942 then return "Devouring Plague" end end',
      'ns.CharacterStore().highestHitTracker.best = { amount = 3380, spellID = 17942, at = 1000 }',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEHITDEBUG("")');
    const line = lines.find((l) => l.includes('personalBest='));
    assert.ok(line, `expected a status line, got: ${JSON.stringify(lines)}`);
    assert.ok(line.includes('personalBest=none yet'), `expected the contaminated Devouring Plague record to be cleared, got: ${line}`);
  });

  test('REGRESSION: "/sophiedebug hit list" (new 2026-12-06 diagnostic) shows Mind Flay present but explicitly excluded', () => {
    const { L, lines } = freshState([
      { spellID: 15407, name: 'Mind Flay', totalAmount: 5595 },
      { spellID: 8092, name: 'Mind Blast', totalAmount: 612 },
    ]);
    run(L, 'SlashCmdList.SOPHIEHITDEBUG("list")');
    const mindFlayLine = lines.find((l) => l.includes('Mind Flay'));
    const mindBlastLine = lines.find((l) => l.includes('Mind Blast'));
    assert.ok(mindFlayLine && mindFlayLine.includes('totalAmount=5595'), `expected Mind Flay listed with its real total, got: ${JSON.stringify(lines)}`);
    assert.ok(mindFlayLine.toLowerCase().includes('excluded'), `expected Mind Flay explicitly marked excluded, got: ${mindFlayLine}`);
    assert.ok(mindBlastLine && mindBlastLine.includes('eligible'), `expected Mind Blast marked as an eligible single-hit candidate, got: ${mindBlastLine}`);
  });

  test('"hit list" degrades honestly (no crash) when there is no fight data to list', () => {
    const { L, lines } = freshState([]);
    run(L, 'SlashCmdList.SOPHIEHITDEBUG("list")');
    const noDataLine = lines.find((l) => l.includes('no fight data to list'));
    assert.ok(noDataLine, `expected an honest no-data message, got: ${JSON.stringify(lines)}`);
  });

  test('REGRESSION (confirmed live 2026-12-06): a record PERSISTED BEFORE the Mind Flay fix is cleared the next time the debug command runs, not left stuck forever', () => {
    const { L, lines } = freshState([]);
    run(L, [
      'GetSpellInfo = function(id) if id == 17314 then return "Mind Flay" end end',
      'ns.CharacterStore().highestHitTracker.best = { amount = 5595, spellID = 17314, at = 1000 }',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEHITDEBUG("")');
    const line = lines.find((l) => l.includes('personalBest='));
    assert.ok(line, `expected a status line, got: ${JSON.stringify(lines)}`);
    assert.ok(line.includes('personalBest=none yet'), `expected the contaminated Mind Flay record to be cleared, got: ${line}`);
  });

  test('a genuinely real persisted record (not a channeled/DoT spell) is left untouched', () => {
    const { L, lines } = freshState([]);
    run(L, [
      'GetSpellInfo = function(id) if id == 8092 then return "Mind Blast" end end',
      'ns.CharacterStore().highestHitTracker.best = { amount = 612, spellID = 8092, at = 1000 }',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEHITDEBUG("")');
    const line = lines.find((l) => l.includes('personalBest='));
    assert.ok(line.includes('612 damage') && line.includes('Mind Blast'), `expected the real record preserved, got: ${line}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
