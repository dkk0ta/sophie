'use strict';
// characterStoreBehavior.test.js -- the first REAL Lua behavioral test in this project (added
// 2026-12-01, closing a standing gap flagged in Sophie/CURRENT.md: luaSyntax.test.js only parses
// Lua, it can't catch a logic bug like two characters' data actually colliding). Uses luaVm.js
// (fengari, a real Lua VM) to load the real CharacterStore.lua file and exercise it exactly like
// a live WoW client would, including the 2026-11-30 legacy-archive migration and the 2026-12-01
// player-facing recovery path.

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
  run(L, 'SophieDB = {}');
  loadAddonFiles(L, ['CharacterStore.lua']);
  return { state, L };
}

function main() {
  test('CharacterKey() returns "Name-Realm" for a normal single-word character name', () => {
    const { L } = freshState();
    run(L, '_RESULT = ns.CharacterKey()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Thrall-Forever');
  });

  test('CharacterKey() uses a two-word Forever character name WHOLE, never splitting on whitespace (the exact bug class this file\'s own header warns against)', () => {
    const { state, L } = freshState();
    state.name = 'Jean Luc';
    run(L, '_RESULT = ns.CharacterKey()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Jean Luc-Forever');
  });

  test('REGRESSION: two different characters get fully isolated CharacterStore() subtrees - writing a fact under one never leaks into the other', () => {
    const { state, L } = freshState();
    state.name = 'Thrall';
    run(L, 'local char = ns.CharacterStore(); char.myMark = "thrall-only"');

    state.name = 'Jaina';
    run(L, 'local char = ns.CharacterStore(); char.myMark = "jaina-only"; _JAINA_SEES = char.myMark');
    assert.strictEqual(getGlobal(L, '_JAINA_SEES', 'string'), 'jaina-only');

    state.name = 'Thrall'; // relog back to the first character
    run(L, 'local char = ns.CharacterStore(); _THRALL_SEES = char.myMark');
    assert.strictEqual(getGlobal(L, '_THRALL_SEES', 'string'), 'thrall-only', 'Thrall\'s own data must still be intact and must not have become Jaina\'s');
  });

  test('CharacterStore() returns nil (not a crash) when the character identity genuinely is not available yet', () => {
    const { state, L } = freshState();
    state.name = ''; // UnitName("player") returning "" happens very early at load, before real data syncs
    run(L, '_RESULT = ns.CharacterStore()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined);
  });

  test('REGRESSION (2026-11-30 migration): pre-existing flat top-level factIndex is archived, not guessed onto whichever character logs in first', () => {
    const { L } = freshState();
    // Simulates a real pre-migration SavedVariables file: old top-level fields, no `characters`
    // table yet at all.
    run(L, [
      'SophieDB.factIndex = { facts = { race = { value = "Orc" } } }',
    ].join('\n'));

    run(L, 'local char = ns.CharacterStore()'); // first-ever call triggers the one-time migration
    run(L, '_TOP_FACT_INDEX = SophieDB.factIndex');
    assert.strictEqual(getGlobal(L, '_TOP_FACT_INDEX', 'string'), undefined, 'the old top-level field must be gone, not left for a later character to silently inherit');

    run(L, '_ARCHIVED_RACE = SophieDB.legacyAccountWideData.factIndex.facts.race.value');
    assert.strictEqual(getGlobal(L, '_ARCHIVED_RACE', 'string'), 'Orc', 'the real data must survive, just moved into the archive, never lost');

    run(L, '_CHAR_HAS_FACT_INDEX = ns.CharacterStore().factIndex');
    assert.strictEqual(getGlobal(L, '_CHAR_HAS_FACT_INDEX', 'string'), undefined, 'the character that happened to log in first must start honest/empty, not silently inherit the old ambiguous data');
  });

  test('the one-time migration really only runs once - calling CharacterStore() repeatedly does not re-archive or duplicate anything', () => {
    const { L } = freshState();
    run(L, 'SophieDB.factIndex = { facts = { race = { value = "Orc" } } }');
    run(L, 'ns.CharacterStore()');
    run(L, 'ns.CharacterStore()');
    run(L, 'ns.CharacterStore()');
    run(L, '_ARCHIVED_RACE = SophieDB.legacyAccountWideData.factIndex.facts.race.value');
    assert.strictEqual(getGlobal(L, '_ARCHIVED_RACE', 'string'), 'Orc', 'repeated calls must not corrupt the already-archived data');
  });

  test('LegacyArchiveSummary() is nil/honest when there is nothing archived at all', () => {
    const { L } = freshState();
    run(L, '_SUMMARY = ns.LegacyArchiveSummary()');
    assert.strictEqual(getGlobal(L, '_SUMMARY', 'string'), undefined);
  });

  test('REGRESSION (2026-12-01 recovery path): ApplyLegacyArchiveToCurrentCharacter() copies archived facts onto an EMPTY current character', () => {
    const { L } = freshState();
    run(L, 'SophieDB.factIndex = { facts = { race = { value = "Orc" } } }');
    run(L, 'ns.CharacterStore()'); // triggers migration/archive

    run(L, '_APPLIED = ns.ApplyLegacyArchiveToCurrentCharacter()');
    assert.strictEqual(getGlobal(L, '_APPLIED', 'boolean'), true);
    run(L, '_RACE_NOW = ns.CharacterStore().factIndex.facts.race.value');
    assert.strictEqual(getGlobal(L, '_RACE_NOW', 'string'), 'Orc');
  });

  test('REGRESSION (2026-12-01 recovery path): ApplyLegacyArchiveToCurrentCharacter() NEVER overwrites a field the current character already has real data in - the whole point of the archive existing instead of auto-applying', () => {
    const { L } = freshState();
    run(L, 'SophieDB.factIndex = { facts = { race = { value = "ArchivedRace" } } }');
    run(L, 'ns.CharacterStore()'); // triggers migration/archive

    // This character already has its OWN real per-character fact data (as if it had already been
    // playing normally under the per-character system) - applying the archive on top must not
    // clobber it.
    run(L, 'local char = ns.CharacterStore(); char.factIndex = { facts = { race = { value = "RealOwnRace" } } }');

    run(L, '_APPLIED = ns.ApplyLegacyArchiveToCurrentCharacter()');
    run(L, '_RACE_NOW = ns.CharacterStore().factIndex.facts.race.value');
    assert.strictEqual(getGlobal(L, '_RACE_NOW', 'string'), 'RealOwnRace', 'the character\'s own real data must survive untouched');
  });

  // real live bug flagged (not previously root-caused) - GetRealmName() has been
  // observed failing/returning empty on this server for every character tested so far. These
  // regressions confirm CharacterKey()'s new fallback chain behaves correctly in both the case
  // where a second real API happens to work, and the case where nothing does.
  test('REGRESSION (2026-12-04): CharacterKey() falls back to GetNormalizedRealmName() when GetRealmName() itself fails', () => {
    const { L } = freshState();
    run(L, [
      'GetRealmName = function() error("simulated failure, as observed live on this server") end',
      'GetNormalizedRealmName = function() return "Forever" end',
      '_RESULT = ns.CharacterKey()',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Thrall-Forever');
  });

  // on this server BOTH
  // GetRealmName() and GetNormalizedRealmName() return an empty string for every character (not an
  // error - genuinely empty), but UnitFullName("player")'s own realm return value came back as a
  // real, non-empty "Testrealm" - this is the actual working fallback, not a guess.
  test('REGRESSION (2026-12-04, root-caused live): CharacterKey() falls back to UnitFullName("player")\'s realm when both other real APIs return empty', () => {
    const { L } = freshState();
    run(L, [
      'GetRealmName = function() return "" end',
      'GetNormalizedRealmName = function() return "" end',
      'UnitFullName = function() return "Thrall", "Testrealm" end',
      '_RESULT = ns.CharacterKey()',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Thrall-Testrealm');
  });

  test('CharacterKey() falls back to "UnknownRealm" only when ALL THREE real realm APIs fail/are unavailable', () => {
    const { L } = freshState();
    run(L, [
      'GetRealmName = function() return "" end',
      'GetNormalizedRealmName = function() return nil end',
      '_RESULT = ns.CharacterKey()',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Thrall-UnknownRealm');
  });

  test('DebugRealmInfo() runs without erroring even when every real realm API fails (diagnostic command must never itself crash)', () => {
    const { L } = freshState();
    run(L, [
      'GetRealmName = function() error("boom") end',
      'GetNormalizedRealmName = function() error("boom") end',
      'UnitFullName = function() error("boom") end',
      '_OK = pcall(ns.DebugRealmInfo)',
    ].join('\n'));
    assert.strictEqual(getGlobal(L, '_OK', 'boolean'), true);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
