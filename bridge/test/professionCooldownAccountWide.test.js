'use strict';
// professionCooldownAccountWide.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// the 2026-12-08 feature: "ask Sophie and she can say all my characters' prof CDs" (user's own
// words). ProfessionCooldownReminder.lua's cooldown knowledge used to live ONLY in an in-memory
// Lua local (wasOnCooldown) - wiped by every /reload, never readable from another character at
// all. This persists a REAL wall-clock (time(), never GetTime()) ready-at timestamp into each
// character's own CharacterStore subtree - CharacterStore.lua's own header already documents that
// SophieDB is ONE account-wide SavedVariables table, so any character can already read any
// other character's subtree; this just actually uses that for the first time for this data.
//
// User's own explicit requirement: "It has obv survive a reload" - the LAST test below simulates
// exactly that: persists data in one fresh Lua VM (character A), then loads the addon file into a
// COMPLETELY SEPARATE fresh VM (no shared in-memory state at all, the closest this harness can get
// to a real WoW /reload) using only the same literal SophieDB table a real SavedVariables file
// would have on disk, logged in as a DIFFERENT character B, and confirms the cross-character read
// still finds character A's real persisted cooldown.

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

// `dbLua` (optional): a literal Lua table expression for a pre-existing `_G.SophieDB` - lets a
// test simulate a /reload by handing a FRESH VM the exact same account-wide table a real
// SavedVariables file would already contain, rather than ever sharing JS-side state between VMs.
function freshState(currentCharacterKey, dbLua) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__said = {}',
    'ns.ShowToast = function(_, message) table.insert(_G.__said, message) end',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    'StaticPopupDialogs = {}',
    'StaticPopup_Show = function() end',
    // Controllable real wall-clock stand-in - the real bug class this project guards against
    // (GetTime()-vs-relog) means persisted data MUST use time(), not GetTime(), so this test
    // controls them as two genuinely independent clocks, same as a real relog would have.
    '_G.__now = 1000000',
    'time = function() return _G.__now end',
    '_G.__gameTime = 500',
    'GetTime = function() return _G.__gameTime end',
    // Real CharacterStore.lua shape: one account-wide SophieDB.characters table, keyed by
    // character, exactly as that file's own header documents.
    `_G.SophieDB = ${dbLua || '{ characters = {} }'}`,
    `_G.__currentCharacterKey = ${JSON.stringify(currentCharacterKey)}`,
    [
      'ns.CharacterStore = function()',
      '  local db = _G.SophieDB',
      '  db.characters = db.characters or {}',
      '  db.characters[_G.__currentCharacterKey] = db.characters[_G.__currentCharacterKey] or {}',
      '  return db.characters[_G.__currentCharacterKey]',
      'end',
    ].join('\n'),
  ].join('\n'));
  loadAddonFiles(L, ['ProfessionCooldownReminder.lua']);
  return L;
}

function mockTradeSkill(recipes) {
  const idsLua = recipes.map((r) => r.id).join(', ');
  const infoLua = recipes.map((r) => `[${r.id}] = { name = ${JSON.stringify(r.name)} }`).join(', ');
  const cdLua = recipes.map((r) => `[${r.id}] = ${r.secondsRemaining}`).join(', ');
  return [
    `local RECIPE_INFO = { ${infoLua} }`,
    `local RECIPE_CD = { ${cdLua} }`,
    'C_TradeSkillUI = {',
    `  GetAllRecipeIDs = function() return { ${idsLua} } end,`,
    '  GetRecipeInfo = function(id) return RECIPE_INFO[id] end,',
    '  GetRecipeCooldown = function(id) return RECIPE_CD[id] end,',
    '}',
    '_G.__setRecipeCooldown = function(id, seconds) RECIPE_CD[id] = seconds end',
    'C_Container = { GetContainerNumSlots = function() return 0 end }', // no item-cooldown items in play for these tests
  ].join('\n');
}

function tick(L) {
  run(L, '__ticker()');
}

function lastSaid(L) {
  run(L, '_RESULT = __said[#__said]');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('a real on-cooldown recipe persists a real time()-based readyAt into THIS character\'s own store', () => {
    const L = freshState('Jordan-Testrealm');
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L);
    run(L, '_RESULT = _G.SophieDB.characters["Jordan-Testrealm"].professionCooldowns["Mooncloth"].readyAt');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 1000000 + 269719,
      'expected a real time()+secondsRemaining timestamp, not a GetTime()-relative one');
  });

  test('ns.AllAccountProfessionCooldownsStillActive() reads a DIFFERENT character\'s persisted cooldown while logged in as this one', () => {
    const L = freshState('Jordan-Testrealm');
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L); // persists for Jordan-Testrealm
    // Simulate logging into a SECOND character on the same account, same live SophieDB table.
    run(L, '_G.__currentCharacterKey = "Casey-Testrealm"');
    run(L, mockTradeSkill([{ id: 20009, name: 'Transmute: Arcanite', secondsRemaining: 169200 }]));
    tick(L); // persists for Casey-Testrealm
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    assert.ok(said.includes('Mooncloth (Jordan-Testrealm)'), `expected the OTHER character's real cooldown listed, got: ${said}`);
    assert.ok(said.includes('Transmute: Arcanite (Casey-Testrealm)'), `expected this character's own cooldown listed too, got: ${said}`);
  });

  test('REGRESSION (2026-12-09, user screenshot): recipes for the SAME character that share the exact same ready time (e.g. the 3 Alchemy Transmutes, which really do share one server-side cooldown) collapse into ONE compact segment instead of repeating the character name and ready time 3 times', () => {
    const L = freshState('Avery-Testrealm');
    run(L, mockTradeSkill([
      { id: 1, name: 'Transmute: Legionite', secondsRemaining: 17940 },
      { id: 2, name: 'Transmute: Elemental Fire', secondsRemaining: 17940 },
      { id: 3, name: 'Transmute: Arcanite', secondsRemaining: 17940 },
    ]));
    tick(L);
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    // Order isn't guaranteed (table iteration order), only that all 3 ended up in ONE segment -
    // a single "(Avery-Testrealm)" with all 3 recipe names somewhere before it on that line.
    const segment = said.match(/^(.*\(Avery-Testrealm\))/m);
    assert.ok(segment, `expected a "(Avery-Testrealm)" segment in the output, got: ${said}`);
    for (const name of ['Transmute: Legionite', 'Transmute: Elemental Fire', 'Transmute: Arcanite']) {
      assert.ok(segment[1].includes(name), `expected "${name}" inside the collapsed segment, got: ${segment[1]}`);
    }
    assert.strictEqual((said.match(/Avery-Testrealm/g) || []).length, 1,
      `expected the character name to appear only once (collapsed), got: ${said}`);
  });

  test('REGRESSION (2026-12-10, user screenshot): a character with a MIX of matching and non-matching ready times still collapses the matching subset - the old all-or-nothing logic bailed out and listed every recipe separately the instant ANY entry on that character differed', () => {
    const L = freshState('Avery-Testrealm');
    run(L, mockTradeSkill([
      { id: 1, name: 'Transmute: Legionite', secondsRemaining: 17940 },
      { id: 2, name: 'Transmute: Elemental Fire', secondsRemaining: 17940 },
      { id: 3, name: 'Transmute: Arcanite', secondsRemaining: 17940 },
      { id: 4, name: 'Mooncloth', secondsRemaining: 30000 },
    ]));
    tick(L);
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    const transmuteSegment = said.match(/^(.*\(Avery-Testrealm\))/m);
    assert.ok(transmuteSegment, `expected a "(Avery-Testrealm)" segment in the output, got: ${said}`);
    for (const name of ['Transmute: Legionite', 'Transmute: Elemental Fire', 'Transmute: Arcanite']) {
      assert.ok(said.includes(name), `expected "${name}" present, got: ${said}`);
    }
    assert.ok(said.includes('Mooncloth (Avery-Testrealm)'), `expected Mooncloth listed on its own different-time segment, got: ${said}`);
    // The 3 same-time transmutes must share ONE segment together, not 3 separate ones.
    const segments = said.split('; ').filter((s) => s.includes('Transmute:'));
    assert.strictEqual(segments.length, 1, `expected the 3 matching transmutes merged into ONE segment, got ${segments.length} segments: ${said}`);
  });

  test('recipes for the SAME character with DIFFERENT ready times are listed separately, not collapsed', () => {
    const L = freshState('Avery-Testrealm');
    run(L, mockTradeSkill([
      { id: 1, name: 'Transmute: Legionite', secondsRemaining: 17940 },
      { id: 2, name: 'Mooncloth', secondsRemaining: 5000 },
    ]));
    tick(L);
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    assert.ok(said.includes('Transmute: Legionite (Avery-Testrealm)'), `expected first recipe listed on its own, got: ${said}`);
    assert.ok(said.includes('Mooncloth (Avery-Testrealm)'), `expected second recipe listed on its own, got: ${said}`);
  });

  test('an entry whose real time has already passed is excluded (never a stuck-forever ghost entry)', () => {
    const L = freshState('Jordan-Testrealm');
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L);
    run(L, '_G.__now = _G.__now + 269719 + 1'); // real time has now passed the stored readyAt
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    assert.ok(said.includes('No profession cooldowns'), `expected an honest "none active" message once real time has passed, got: ${said}`);
  });

  test('a live re-check confirming the recipe is truly off cooldown PRUNES the persisted entry, not just relies on it expiring naturally', () => {
    const L = freshState('Jordan-Testrealm');
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L); // persists a future readyAt
    run(L, '__setRecipeCooldown(18560, 0)');
    tick(L); // real re-check: truly off cooldown now
    run(L, '_RESULT = _G.SophieDB.characters["Jordan-Testrealm"].professionCooldowns["Mooncloth"]');
    run(L, '_RESULT_IS_NIL = (_RESULT == nil)');
    assert.strictEqual(getGlobal(L, '_RESULT_IS_NIL', 'boolean'), true,
      'expected the persisted entry removed once a real check confirms it is genuinely off cooldown');
  });

  test('REGRESSION (user\'s explicit requirement: "it has obv survive a reload"): a completely fresh Lua VM (no shared in-memory state) loading the SAME literal SophieDB table a real SavedVariables file would hold still finds another character\'s real persisted cooldown', () => {
    // Character A's data, persisted in an EARLIER, now-discarded VM/session (simulated directly as
    // the literal table a real reload would read back from disk, with real timestamps - exactly
    // what persistCooldownState's own time()+secondsRemaining produced in the first test above).
    const priorSessionDb = '{ characters = { ["Jordan-Testrealm"] = { professionCooldowns = { '
      + '["Mooncloth"] = { readyAt = 1500000 } } } } }';
    const L = freshState('Casey-Testrealm', priorSessionDb); // logged in as a DIFFERENT character, fresh VM
    run(L, '_G.__now = 1000000'); // real time is still before Mooncloth's stored readyAt (1500000)
    run(L, 'ns.AnswerAccountProfessionCooldowns()');
    const said = lastSaid(L);
    assert.ok(said.includes('Mooncloth (Jordan-Testrealm)'),
      `expected a fresh VM/session to still read the OTHER character's real persisted cooldown from the shared account-wide table, got: ${said}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
