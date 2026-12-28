'use strict';
// highestHealTrackerDevouringPlague.test.js -- real Lua-VM regression coverage (luaVm.js/fengari)
// for the live bug reported 2026-12-07 (user screenshot): "New record! Devouring Plague healed for
// 4856" - Devouring Plague is a Shadow Priest damage DoT that also heals the caster per tick (its
// self-heal component), so C_DamageMeter's cumulative HealingDone total for it across the WHOLE
// FIGHT can masquerade as one big heal, same bug class as HighestHitTracker.lua's Devouring Plague/
// Mind Flay damage-side bug. Fixed by adding "devouring plague" to HighestHealTracker.lua's existing
// HOT_SPELL_NAME_FRAGMENTS exclusion list (previously only traditional HoTs), plus the same
// clearRecordIfContaminated self-healing mechanism HighestHitTracker.lua already has (this file
// never had one at all, so a record persisted before this fix would otherwise stay stuck forever).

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
    'local DB = { highestHealTracker = {} }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    'ns.ShowToast = function(_, message) print("[toast] " .. message) end',
    `local SPELL_NAMES = { ${namesLua} }`,
    'GetSpellInfo = function(id) return SPELL_NAMES[id] end',
    'InCombatLockdown = function() return false end',
    'UnitGUID = function() return "Player-1-00000001" end',
    'Enum = { DamageMeterType = { HealingDone = 2 }, DamageMeterSessionType = { Current = 1 } }',
    `local SPELLS = { ${spellsLua} }`,
    'C_DamageMeter = { GetCombatSessionSourceFromType = function() return { combatSpells = SPELLS } end }',
    'C_Timer = C_Timer or {}',
    'C_Timer.After = function(_, cb) cb() end',
    'C_Timer.NewTicker = function() return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['HighestHealTracker.lua']);
  return { L, lines };
}

function runDebugTest(L) {
  run(L, 'SlashCmdList.SOPHIEHEALDEBUG("test")');
}

function main() {
  test('REGRESSION (real live bug, 2026-12-07): "New record! Devouring Plague healed for 4856" - its self-heal component is excluded in favor of a real single-cast heal', () => {
    const { L, lines } = freshState([
      { spellID: 17942, name: 'Devouring Plague', totalAmount: 4856 },
      { spellID: 2061, name: 'Flash Heal', totalAmount: 900 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine, `expected a result line, got: ${JSON.stringify(lines)}`);
    assert.ok(resultLine.includes('amount=900'), `expected Flash Heal's real total chosen instead of Devouring Plague's inflated one, got: ${resultLine}`);
    assert.ok(!resultLine.includes('amount=4856'), `must never pick Devouring Plague's cumulative healing total as "the record", got: ${resultLine}`);
  });

  test('a real single-cast heal with no HoT/self-heal competitors is still correctly recorded', () => {
    const { L, lines } = freshState([
      { spellID: 2061, name: 'Flash Heal', totalAmount: 900 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine && resultLine.includes('amount=900') && resultLine.includes('Flash Heal'),
      `expected Flash Heal correctly recorded, got: ${resultLine}`);
  });

  test('traditional HoTs (Rejuvenation) are still excluded alongside Devouring Plague', () => {
    const { L, lines } = freshState([
      { spellID: 774, name: 'Rejuvenation', totalAmount: 1200 },
      { spellID: 17942, name: 'Devouring Plague', totalAmount: 4856 },
      { spellID: 2061, name: 'Flash Heal', totalAmount: 900 },
    ]);
    runDebugTest(L);
    const resultLine = lines.find((l) => l.includes('highestThisFight amount='));
    assert.ok(resultLine.includes('amount=900') && resultLine.includes('Flash Heal'),
      `expected the only real single-cast heal (Flash Heal) chosen over both excluded spells, got: ${resultLine}`);
  });

  test('REGRESSION: a record PERSISTED BEFORE this fix (Devouring Plague, 4856) is cleared the next time the debug command runs, not left stuck forever', () => {
    const { L, lines } = freshState([]);
    run(L, [
      'GetSpellInfo = function(id) if id == 17942 then return "Devouring Plague" end end',
      'ns.CharacterStore().highestHealTracker.best = { amount = 4856, spellID = 17942, at = 1000 }',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEHEALDEBUG("")');
    const line = lines.find((l) => l.includes('personalBest='));
    assert.ok(line, `expected a status line, got: ${JSON.stringify(lines)}`);
    assert.ok(line.includes('personalBest=none yet'), `expected the contaminated Devouring Plague heal record to be cleared, got: ${line}`);
  });

  test('a genuinely real persisted heal record (not a HoT/self-heal spell) is left untouched', () => {
    const { L, lines } = freshState([]);
    run(L, [
      'GetSpellInfo = function(id) if id == 2061 then return "Flash Heal" end end',
      'ns.CharacterStore().highestHealTracker.best = { amount = 900, spellID = 2061, at = 1000 }',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEHEALDEBUG("")');
    const line = lines.find((l) => l.includes('personalBest='));
    assert.ok(line.includes('900 healing') && line.includes('Flash Heal'), `expected the real record preserved, got: ${line}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
