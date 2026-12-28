'use strict';
// gearBisEnrichment.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the real gap
// found live 2026-12-04: a natural "which is the BIS for me with 50 for my chest" question names
// no spec, so the bridge's existing wowtbc.gg BIS_KEYWORDS grounding (which already has real data
// for 29 specs) never fires - ground.js's own design deliberately refuses to GUESS a spec rather
// than risk a wrong one. This drives the real GearBisEnrichment.lua against a fake talent API
// (same shape as the real classic-era globals TalentCritique.lua already uses), proving the
// player's own real, most-points talent tab gets attached as a plain "shadow priest"-shaped phrase
// - the exact text ground.js's findSpecSlug already matches directly, no bridge change needed.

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

// tabs: array of { name, points } in tab-index order. classToken: e.g. "PRIEST". level: number or
// nil (simulates UnitLevel failing/unavailable).
function freshState({ tabs, classToken, level, talentApiAvailable = true } = {}) {
  const L = newWowLuaState(createState());
  const tabList = Array.isArray(tabs) ? tabs : [];
  run(L, [
    'ns = ns or {}',
    `local TABS = {${tabList.map((t) => `{name = ${JSON.stringify(t.name)}, points = ${t.points}}`).join(', ')}}`,
    `local TALENT_API_AVAILABLE = ${talentApiAvailable ? 'true' : 'false'}`,
    'if TALENT_API_AVAILABLE then',
    '  GetNumTalentTabs = function() return #TABS end',
    '  GetTalentTabInfo = function(i) local t = TABS[i]; return t.name, nil, t.points end',
    'end',
    `UnitClass = function() return ${classToken ? `nil, ${JSON.stringify(classToken)}` : 'nil, nil'} end`,
    `UnitLevel = function() return ${typeof level === 'number' ? level : 'nil'} end`,
  ].join('\n'));
  loadAddonFiles(L, ['GearBisEnrichment.lua']);
  return L;
}

function enrich(L, question) {
  run(L, `_RESULT = ns.EnrichGearBisQuestion(${JSON.stringify(question)})`);
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the exact live gap): a natural "bis" question with no named spec gets the real likely spec attached', () => {
    const L = freshState({
      tabs: [{ name: 'Discipline', points: 2 }, { name: 'Holy', points: 3 }, { name: 'Shadow', points: 25 }],
      classToken: 'PRIEST',
      level: 50,
    });
    const result = enrich(L, 'which is the bis for me with 50 for my chest');
    assert.ok(result.toLowerCase().includes('shadow priest'), `expected the real likely spec attached, got: ${result}`);
    assert.ok(result.includes('level 50'), `expected the real level attached, got: ${result}`);
    assert.ok(result.startsWith('which is the bis for me'), 'the player\'s own original question must survive unchanged at the front');
  });

  test('picks the talent tab with the MOST points spent, not the first or last tab', () => {
    const L = freshState({
      tabs: [{ name: 'Arms', points: 5 }, { name: 'Fury', points: 31 }, { name: 'Protection', points: 1 }],
      classToken: 'WARRIOR',
      level: 60,
    });
    const result = enrich(L, 'what should i wear in my chest slot');
    assert.ok(result.toLowerCase().includes('fury warrior'), `expected the highest-points tab, got: ${result}`);
  });

  test('other gear/BiS phrasings also trigger the enrichment ("best in slot", "upgrade for my")', () => {
    const L = freshState({
      tabs: [{ name: 'Elemental', points: 20 }],
      classToken: 'SHAMAN',
    });
    assert.ok(enrich(L, "what's best in slot for my weapon").toLowerCase().includes('elemental shaman'));
    assert.ok(enrich(L, 'got an upgrade for my helm?').toLowerCase().includes('elemental shaman'));
  });

  test('REGRESSION (real live bug 2026-12-05): "which head item should i get" - no "bis"/"upgrade" wording at all - still gets the real spec attached', () => {
    const L = freshState({
      tabs: [{ name: 'Discipline', points: 2 }, { name: 'Holy', points: 3 }, { name: 'Shadow', points: 25 }],
      classToken: 'PRIEST',
      level: 51,
    });
    const result = enrich(L, 'which head item should i get');
    assert.ok(result.toLowerCase().includes('shadow priest'), `expected the real likely spec attached, got: ${result}`);
    assert.ok(result.startsWith('which head item should i get'), 'the player\'s own original question must survive unchanged at the front');
  });

  test('a gear/BiS question is left COMPLETELY unchanged if no talent points are spent yet (never guesses a spec)', () => {
    const L = freshState({
      tabs: [{ name: 'Discipline', points: 0 }, { name: 'Holy', points: 0 }, { name: 'Shadow', points: 0 }],
      classToken: 'PRIEST',
      level: 10,
    });
    const original = 'what is the bis for my chest';
    assert.strictEqual(enrich(L, original), original);
  });

  test('a gear/BiS question is left unchanged if the talent API never became available (Blizzard_TalentUI failed to load)', () => {
    const L = freshState({ tabs: [], classToken: 'PRIEST', talentApiAvailable: false });
    const original = 'what is the bis for my chest';
    assert.strictEqual(enrich(L, original), original);
  });

  test('a completely unrelated question (no gear/BiS keyword at all) is left completely unchanged', () => {
    const L = freshState({
      tabs: [{ name: 'Shadow', points: 25 }],
      classToken: 'PRIEST',
      level: 50,
    });
    const original = 'what is the lore of maraudon';
    assert.strictEqual(enrich(L, original), original);
  });

  test('a question that already matches NaturalLanguageCommand.lua\'s dedicated GEARSET action ("my gear") is unaffected by this file (not double-handled) - this just proves the enrichment itself is a no-op on text with no gear/BiS KEYWORD from its own list', () => {
    const L = freshState({
      tabs: [{ name: 'Shadow', points: 25 }],
      classToken: 'PRIEST',
      level: 50,
    });
    const original = 'check my gear';
    assert.strictEqual(enrich(L, original), original, 'GearBisEnrichment itself has no "gear" keyword in its own list, by design - GEARSET intercepts that phrasing earlier, before this ever runs');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
