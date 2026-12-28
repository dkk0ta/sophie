'use strict';
// dungeonBossRosterRouting.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// live bug reported 2026-12-12: the user directly asked Sophie "what bosses are in Hyjal Summit?"
// (confirmed via bridge.log) - this matched NONE of NaturalLanguageCommand.lua's loot-phrasing
// triggers ("what drops in"/"loot in"/etc), so it fell through to a plain, completely ungrounded
// AI ask. The model invented a boss, "the Earthshatterer" - same "NL pattern too narrow" bug class
// already hit several times in this project. ns.AnswerDungeonLoot already answers this exact
// question correctly (a whole-raid/dungeon query with no specific boss named lists the real boss
// roster) - it just needed a trigger phrase that matches how a player actually asks it.

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles, getGlobal } = require('./luaVm');
const path = require('path');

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
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'SlashCmdList = SlashCmdList or {}',
    'UIParent = UIParent or {}',
    'CreateFrame = function() return { SetOwner = function() end, SetHyperlink = function() end, '
    + 'ClearLines = function() end, NumLines = function() return 0 end } end',
    'UnitClass = function() return nil, nil end',
    // Minimal stand-ins so the rest of this large file loads without error in the test harness -
    // this test only exercises the dungeon-loot/boss-roster trigger, not every other feature's
    // dependencies.
    'ns.EnrichQuestQuestion = ns.EnrichQuestQuestion or function(q) return q end',
  ].join('\n'));
  // Load the REAL ported raid data + the real lookup logic + the real trigger table, same reason
  // raidLootLookup.test.js does - proves the end-to-end real pipeline, not a hand-written fake.
  loadAddonFiles(L, [path.join('DungeonFallback', 'Raids.lua'), 'DungeonLookup.lua', 'NaturalLanguageCommand.lua']);
  return L;
}

function ask(L, question) {
  run(L, `_SAID = nil
ns.ShowToast = function(_, message) _SAID = message end
_HANDLED = ns.TryLocalCommand(${JSON.stringify(question)})`);
  return { handled: getGlobal(L, '_HANDLED', 'boolean'), said: getGlobal(L, '_SAID', 'string') };
}

function main() {
  test('REGRESSION (the exact live bug): "what bosses are in Hyjal Summit?" is handled locally with the REAL boss roster', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'what bosses are in Hyjal Summit?');
    assert.strictEqual(handled, true, 'must be caught locally, never fall through to the AI');
    assert.ok(said, 'must have said something');
    assert.ok(said.includes('Bandalar'), `expected the real Hyjal Summit roster, got: ${said}`);
    assert.ok(!said.includes('Earthshatterer'), 'must never contain the invented boss name');
  });

  test('"which bosses are in Barrow Deeps" also routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'which bosses are in Barrow Deeps');
    assert.strictEqual(handled, true);
    assert.ok(said.includes('Chillhowl'), said);
  });

  test('"what bosses does Onyxia\'s Lair have" also routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, "what bosses does Onyxia's Lair have");
    assert.strictEqual(handled, true);
    assert.ok(said.includes('Onyxia'), said);
  });

  test('an unrelated question containing none of the trigger phrases is NOT handled locally', () => {
    const L = freshState();
    const { handled } = ask(L, 'how are you doing today');
    assert.strictEqual(handled, false, 'an unrelated question must still fall through to the AI as before');
  });

  test('REGRESSION (the exact live bug, 2026-12-28): "what loot does Sonya Darkhallow drop" is handled locally with her REAL loot', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'what loot does Sonya Darkhallow drop');
    assert.strictEqual(handled, true, 'must be caught locally, never fall through to the AI');
    assert.ok(said.includes('Nightwarden Bindings'), `expected her real loot, got: ${said}`);
    assert.ok(!said.includes("doesn't exist"), 'must never claim a real, confirmed boss does not exist');
  });

  test('"what does Umbrinoth drop" (bare "what does" phrasing) also routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'what does Umbrinoth drop');
    assert.strictEqual(handled, true);
    assert.ok(said.includes("Umbrinoth's Heart"), said);
  });

  test('"what items does Chillhowl drop?" (trailing punctuation, plural "drops" form) also routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'what items does Chillhowl drop?');
    assert.strictEqual(handled, true);
    assert.ok(said.includes("Eskhandar's Pelt"), said);
  });

  test('the bare "what does" prefix must NOT hijack an unrelated question that only coincidentally starts that way', () => {
    const L = freshState();
    const { handled } = ask(L, 'what does arcane intellect do for a mage');
    assert.strictEqual(handled, false, 'no trailing "drop"/"drops" - must fall through to the AI as before');
  });

  test('"what does X drop" mid-sentence (not at the very start) must NOT match - anchored to message start only', () => {
    const L = freshState();
    const { handled } = ask(L, 'hey sophie, what does Chillhowl drop');
    assert.strictEqual(handled, false, 'only an exact message-start match is intentionally supported');
  });

  test('REGRESSION (ESCALATED live bug, same day): "what crossbow or range weapon does Sonya Darkhallow drop" (a weapon-type qualifier between "what" and "does") also routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, 'what crossbow or range weapon does Sonya Darkhallow drop');
    assert.strictEqual(handled, true, 'must be caught locally, never fall through to the AI');
    assert.ok(said.includes('Buriza-Do Kyanon'), `expected her real loot, got: ${said}`);
    assert.ok(!said.includes("isn't a real name"), 'must never claim a real, confirmed boss is not real');
  });

  test('a long qualifier phrase between "what" and "does" still requires a trailing "drop"/"drops" - "what crossbow does a mage use" is NOT hijacked', () => {
    const L = freshState();
    const { handled } = ask(L, 'what crossbow does a mage use');
    assert.strictEqual(handled, false, 'no trailing "drop"/"drops" - must fall through to the AI as before');
  });

  test('REGRESSION (ESCALATED live bug, 3rd time same day): a literal leading quote mark before "What" (verbatim from bridge.log) still routes locally', () => {
    const L = freshState();
    const { handled, said } = ask(L, '"What crossbow or range weapon does Sonya Darkhallow drop');
    assert.strictEqual(handled, true, 'a stray leading quote character must not defeat the start-of-message anchor');
    assert.ok(said.includes('Buriza-Do Kyanon'), `expected her real loot, got: ${said}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
