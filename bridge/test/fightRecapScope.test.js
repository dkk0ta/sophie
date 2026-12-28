'use strict';
// fightRecapScope.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// FightRecap.lua's 2026-12-09 fixes: (1) a fight was recorded/recapped no matter where it
// happened - a plain overworld mob kill or a battleground skirmish got stored as "lastFight" just
// like a real dungeon/raid boss, so "how'd that fight go" could report numbers from a throwaway
// fight; (2) no instruction stopped the model from re-paraphrasing a real integer like 9321 as a
// European-style "9.321"; (3) PvP damage from a known enemy player was never distinguished from
// NPC damage, so the recap could never name the attacker's actual skill the way
// DeathFlavorReaction.lua already does for a killing blow.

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

function freshState(opts) {
  opts = opts || {};
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.EnqueueAutomaticAsk = function(prompt) lastAutomaticPrompt = prompt end',
    'ns.Ask = function(prompt) lastOnDemandPrompt = prompt; return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    `IsInInstance = function() return ${opts.inInstance ? 'true' : 'false'}, ${opts.instanceType ? `"${opts.instanceType}"` : 'nil'} end`,
    'InCombatLockdown = function() return false end', // check()/recordFight run their own combat-end path directly below in tests
    `UnitExists = function(token) return ${opts.bossPresent ? 'true' : 'false'} end`,
    'UnitGUID = function() return "player-guid" end',
    `ns.RecentEnemySightings = { ${opts.knownAttacker ? `e1 = { name = "${opts.knownAttacker}", class = "${opts.attackerClass || 'Warrior'}", faction = "Horde" }` : ''} }`,
    // C_DamageMeter: DamageTaken has one spell entry attributed to opts.attackerName for
    // opts.attackerAmount (defaults let a test omit PvP data entirely).
    'C_DamageMeter = { IsDamageMeterAvailable = function() return true end,',
    '  GetCombatSessionSourceFromType = function(sessionType, metric, guid)',
    '    if metric == "DamageTaken" then',
    `      return { totalAmount = ${opts.damageTaken !== undefined ? opts.damageTaken : 'nil'}, combatSpells = {`,
    opts.attackerName
      ? `        { totalAmount = ${opts.attackerAmount || 1000}, spellID = 12345, combatSpellDetails = { unitName = "${opts.attackerName}" } },`
      : '',
    '      } }',
    '    end',
    `    return { totalAmount = ${opts.damageDone !== undefined ? opts.damageDone : 'nil'}, combatSpells = {} }`,
    '  end }',
    'Enum = { DamageMeterType = { DamageDone = "DamageDone", DamageTaken = "DamageTaken" }, DamageMeterSessionType = { Current = "Current" } }',
    'GetSpellInfo = function(id) return "Mortal Strike" end',
    'GetTime = function() return 1000 end',
    'time = function() return 1796800000 end',
  ].join('\n'));
  loadAddonFiles(L, ['FightRecap.lua']);
  return L;
}

test('REGRESSION (live bug 2026-12-09): an overworld NPC fight with no known player involved is never recorded as lastFight', () => {
  const L = freshState({ inInstance: false, bossPresent: false });
  run(L, [
    'local GetTimeSeq = { 1000, 1001, 1002, 1006 }',
    'local i = 0',
    'GetTime = function() i = i + 1; return GetTimeSeq[i] or GetTimeSeq[#GetTimeSeq] end',
    'local inCombatSeq = { true, true, false, false }',
    'local j = 0',
    'InCombatLockdown = function() j = j + 1; return inCombatSeq[j] end',
    'for k = 1, 5 do __ticker() end',
    'ns.AskFightRecap()',
  ].join('\n'));
  assert.ok(getGlobal(L, 'lastOnDemandPrompt', 'string').includes('no recent fight on record'),
    'an overworld fight with no known player attacker must never become a reportable lastFight');
});

test('REGRESSION (live bug 2026-12-09): a dungeon boss fight is recorded and fires the automatic recap with the no-locale-number instruction', () => {
  const L = freshState({ inInstance: true, instanceType: 'party', bossPresent: true, damageDone: 9321, damageTaken: 500 });
  run(L, 'SlashCmdList.SOPHIEFIGHTRECAPDEBUG("")'); // just to prove the file loaded cleanly
  // Drive the real poll loop end-to-end: enter combat with a boss up, then leave combat and let
  // the debounce elapse, exactly like check()'s own state machine.
  run(L, [
    'local GetTimeSeq = { 1000, 1001, 1002, 1006 }',
    'local i = 0',
    'GetTime = function() i = i + 1; return GetTimeSeq[i] or GetTimeSeq[#GetTimeSeq] end',
    'local inCombatSeq = { true, true, false, false }',
    'local j = 0',
    'InCombatLockdown = function() j = j + 1; return inCombatSeq[j] end',
    'for k = 1, 5 do __ticker() end',
  ].join('\n'));
  const prompt = getGlobal(L, 'lastAutomaticPrompt', 'string');
  assert.ok(prompt, 'a dungeon boss fight must fire the automatic recap');
  assert.ok(prompt.includes('9321'), 'the real damage-done number must reach the prompt');
  assert.ok(prompt.includes('no thousands'), 'the automatic prompt must include the anti-locale-formatting instruction');
});

test('REGRESSION (live bug 2026-12-09): a PvP hit from a known enemy player is recorded and names the attacker + skill, with the no-locale-number instruction', () => {
  const L = freshState({ inInstance: false, bossPresent: false, knownAttacker: 'Johnny Coffin', attackerClass: 'Rogue', attackerName: 'Johnny Coffin', attackerAmount: 2488 });
  run(L, [
    'local GetTimeSeq = { 1000, 1001, 1002, 1006 }',
    'local i = 0',
    'GetTime = function() i = i + 1; return GetTimeSeq[i] or GetTimeSeq[#GetTimeSeq] end',
    'local inCombatSeq = { true, true, false, false }',
    'local j = 0',
    'InCombatLockdown = function() j = j + 1; return inCombatSeq[j] end',
    'for k = 1, 5 do __ticker() end',
  ].join('\n'));
  run(L, 'ns.AskFightRecap()');
  const prompt = getGlobal(L, 'lastOnDemandPrompt', 'string');
  assert.ok(prompt.includes('Johnny Coffin'), 'the PvP recap must name the real attacker');
  assert.ok(prompt.includes('Mortal Strike'), 'the PvP recap must name the real skill, not just a damage number');
  assert.ok(prompt.includes('MUST name the actual attack'), 'a named PvP skill must get the explicit naming instruction, same as DeathFlavorReaction.lua');
  assert.ok(prompt.includes('no thousands'), 'the on-demand prompt must also include the anti-locale-formatting instruction');
});

test('a dungeon/raid trash fight (no boss tokens) is recorded but never fires the automatic ask', () => {
  const L = freshState({ inInstance: true, instanceType: 'raid', bossPresent: false, damageDone: 500, damageTaken: 200 });
  run(L, [
    'local GetTimeSeq = { 1000, 1001, 1002, 1006 }',
    'local i = 0',
    'GetTime = function() i = i + 1; return GetTimeSeq[i] or GetTimeSeq[#GetTimeSeq] end',
    'local inCombatSeq = { true, true, false, false }',
    'local j = 0',
    'InCombatLockdown = function() j = j + 1; return inCombatSeq[j] end',
    'for k = 1, 5 do __ticker() end',
  ].join('\n'));
  assert.strictEqual(getGlobal(L, 'lastAutomaticPrompt', 'string'), undefined,
    'a non-boss trash fight must never trigger the automatic (unasked) recap');
  run(L, 'ns.AskFightRecap()');
  assert.ok(getGlobal(L, 'lastOnDemandPrompt', 'string').includes('500'),
    'a dungeon/raid trash fight must still be recorded for an explicit on-demand ask');
});

test('CODEX REVIEW FIX (priority 3, 2026-12-09): a stale dungeon boss fight is cleared once a newer, untracked open-world fight concludes - never reported as if it were the current "last fight"', () => {
  const L = freshState({ inInstance: true, instanceType: 'party', bossPresent: true, damageDone: 9321, damageTaken: 500 });
  // First combat cycle: a real dungeon boss fight, recorded as lastFight.
  run(L, [
    'local GetTimeSeq = { 1000, 1001, 1002, 1006 }',
    'local i = 0',
    'GetTime = function() i = i + 1; return GetTimeSeq[i] or GetTimeSeq[#GetTimeSeq] end',
    'local inCombatSeq = { true, true, false, false }',
    'local j = 0',
    'InCombatLockdown = function() j = j + 1; return inCombatSeq[j] end',
    'for k = 1, 5 do __ticker() end',
  ].join('\n'));
  run(L, 'ns.AskFightRecap()');
  assert.ok(getGlobal(L, 'lastOnDemandPrompt', 'string').includes('9321'), 'sanity: the dungeon boss fight was recorded first');

  // Second combat cycle: now leave the instance entirely and fight an ordinary open-world mob with
  // no known player involved - this is the exact untracked-fight shape recordFight() refuses to
  // store as lastFight.
  run(L, [
    'IsInInstance = function() return false end',
    'UnitExists = function() return false end',
    'C_DamageMeter.GetCombatSessionSourceFromType = function(sessionType, metric, guid) return { totalAmount = nil, combatSpells = {} } end',
    'local GetTimeSeq2 = { 2000, 2001, 2002, 2006 }',
    'local i2 = 0',
    'GetTime = function() i2 = i2 + 1; return GetTimeSeq2[i2] or GetTimeSeq2[#GetTimeSeq2] end',
    'local inCombatSeq2 = { true, true, false, false }',
    'local j2 = 0',
    'InCombatLockdown = function() j2 = j2 + 1; return inCombatSeq2[j2] end',
    'for k = 1, 5 do __ticker() end',
  ].join('\n'));
  run(L, 'ns.AskFightRecap()');
  const prompt = getGlobal(L, 'lastOnDemandPrompt', 'string');
  assert.ok(prompt.includes('no recent fight on record'),
    `expected the stale dungeon fight to be cleared once a newer untracked fight concluded, got: ${prompt}`);
});

console.log(`\n${passed} test(s) passed.`);
