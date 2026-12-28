'use strict';
// Tests for wowtbc/lookup.js's extraction functions. Every fixture below is a TRIMMED-DOWN copy
// of a real page-data.json shape, fetched and inspected live from wowtbc.gg on 2026-11-26 (see
// this project's session changelog) - not invented field names. Mocks global.fetch and passes a
// throwaway cacheDir via fetchOpts to every call, so these never touch the real live cache or
// network. Run with `node test/wowtbc/lookup.test.js`.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const {
  getClassGuide, getBisList, getLootTable, getProfessionGuide, getAttunementChain, stripHtml,
} = require('../../src/wowtbc/lookup');

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

function withMockedPageContext(pageContext, fn) {
  return async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: true, json: async () => ({ result: { pageContext } }) });
    const cacheDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-wowtbc-lookup-test-'));
    try {
      await fn({ forceRefresh: true, cacheDir });
    } finally {
      global.fetch = realFetch;
    }
  };
}

async function main() {
  await test('stripHtml removes tags and collapses whitespace from a real attunement-style description', () => {
    const html = 'Talk to <a href="https://x">Helendis Riverhorn</a> in the  Burning  Steppes.';
    assert.strictEqual(stripHtml(html), 'Talk to Helendis Riverhorn in the Burning Steppes.');
  });

  await test('stripHtml returns an empty string for a non-string input rather than throwing', () => {
    assert.strictEqual(stripHtml(undefined), '');
    assert.strictEqual(stripHtml(null), '');
  });

  await test('getClassGuide builds a grounding line from real specData/bisTalent/talentBuildNames fields', withMockedPageContext({
    specData: {
      general: 'Welcome to the PvE Class Guide for Fire Mage in WoW Forever.',
      single: ['Scorch', 'Fireball', 'Fire Blast', 'Scorch'],
    },
    talentBuildNames: ['Fire', 'Fire/Frost'],
    bisTalentOne: 'Ignite',
    bisTalentTwo: 'Pyroblast',
  }, async (fetchOpts) => {
    const text = await getClassGuide('fire-mage', fetchOpts);
    assert.ok(text.includes('Fire Mage'));
    assert.ok(text.includes('Fire, Fire/Frost'));
    assert.ok(text.includes('Ignite, Pyroblast'));
    assert.ok(text.includes('Scorch -> Fireball -> Fire Blast -> Scorch'));
  }));

  await test('getClassGuide returns null when specData is entirely missing (malformed/changed shape)', withMockedPageContext({
    somethingElse: true,
  }, async (fetchOpts) => {
    const text = await getClassGuide('fire-mage', fetchOpts);
    assert.strictEqual(text, null);
  }));

  await test('getBisList picks the "pre-raid" phase and the non-alternative item per slot', withMockedPageContext({
    bisList: {
      class: 'mage', spec: 'fire',
      'pre-raid': {
        gear: {
          head: [
            { id: 1, name: "Sorcerer's Crown", alternative: false },
            { id: 2, name: 'Spellweaver\'s Turban', alternative: true, delta: -3.1 },
          ],
          legs: [{ id: 3, name: 'Some Leggings', alternative: false }],
        },
      },
    },
  }, async (fetchOpts) => {
    const text = await getBisList('fire-mage', fetchOpts);
    assert.ok(text.includes("head: Sorcerer's Crown"));
    assert.ok(text.includes('legs: Some Leggings'));
    assert.ok(!text.includes('Spellweaver')); // the alternative must not be picked over the real BiS
  }));

  await test('getBisList falls back to the first non-class/spec phase key if "pre-raid" is absent', withMockedPageContext({
    bisList: {
      class: 'warrior', spec: 'arms',
      'tier-1': { gear: { head: [{ id: 1, name: 'Tier Helm', alternative: false }] } },
    },
  }, async (fetchOpts) => {
    const text = await getBisList('arms-warrior', fetchOpts);
    assert.ok(text.includes('Tier Helm'));
  }));

  // a level-50 Shadow Priest asked for their BiS
  // chest/head and got told "Spellweaver's Turban" - a real item whose own min_level is 60.
  await test('getBisList with a playerLevel skips the top pick if its real min_level exceeds that level, uses the next eligible one instead', withMockedPageContext({
    bisList: {
      class: 'priest', spec: 'shadow',
      'pre-raid': {
        gear: {
          head: [
            { id: 22267, name: "Spellweaver's Turban", alternative: false },
            { id: 18727, name: 'Crimson Felt Hat', alternative: true, delta: -2 },
          ],
        },
      },
    },
    gearData: [
      { id: 22267, name: "Spellweaver's Turban", other_stats: { min_level: 60 } },
      { id: 18727, name: 'Crimson Felt Hat', other_stats: { min_level: 45 } },
    ],
  }, async (fetchOpts) => {
    const text = await getBisList('shadow-priest', fetchOpts, 50);
    assert.ok(!text.includes('Spellweaver'), `a level-50 player must never be told a level-60 item is their BiS, got: ${text}`);
    assert.ok(text.includes('Crimson Felt Hat'));
    assert.ok(text.includes('level 50'));
  }));

  // the min_level fix above still let
  // "Virtuous Cowl" through for a level-50 player - that item has NO min_level at all, it's gated
  // by a quest chain instead (real data: other_stats.quest_level: 58, confirmed via wowtbc.gg's
  // live page-data.json), a field the first fix never checked.
  await test('getBisList also rejects a pick gated by quest_level (not min_level) above the player\'s level', withMockedPageContext({
    bisList: {
      class: 'priest', spec: 'shadow',
      'pre-raid': {
        gear: {
          head: [
            { id: 226957, name: 'Virtuous Cowl', alternative: false },
            { id: 18727, name: 'Crimson Felt Hat', alternative: true, delta: -2 },
          ],
        },
      },
    },
    gearData: [
      { id: 226957, name: 'Virtuous Cowl', other_stats: { quest_level: 58 } },
      { id: 18727, name: 'Crimson Felt Hat', other_stats: { min_level: 45 } },
    ],
  }, async (fetchOpts) => {
    const text = await getBisList('shadow-priest', fetchOpts, 50);
    assert.ok(!text.includes('Virtuous Cowl'), `a level-50 player must never be told a quest_level-58 item is their BiS, got: ${text}`);
    assert.ok(text.includes('Crimson Felt Hat'));
  }));

  await test('getBisList omits a slot entirely (never suggests an unreachable item) when EVERY real candidate needs a higher level', withMockedPageContext({
    bisList: {
      class: 'priest', spec: 'shadow',
      'pre-raid': {
        gear: {
          head: [{ id: 22267, name: "Spellweaver's Turban", alternative: false }],
          legs: [{ id: 3, name: 'Some Leggings', alternative: false }],
        },
      },
    },
    gearData: [{ id: 22267, name: "Spellweaver's Turban", other_stats: { min_level: 60 } }],
  }, async (fetchOpts) => {
    const text = await getBisList('shadow-priest', fetchOpts, 50);
    assert.ok(!text.includes('head:'), `the head slot must be omitted, not filled with an unreachable item, got: ${text}`);
    assert.ok(text.includes('legs: Some Leggings'), 'a slot with no known min_level data (Some Leggings) must still come through');
    assert.ok(text.includes('omitted'), 'the grounding text itself must say a slot was honestly dropped, not silently vanish');
  }));

  await test('getBisList with NO playerLevel behaves exactly as before (backward compatible, no filtering, generic endgame caveat)', withMockedPageContext({
    bisList: {
      class: 'priest', spec: 'shadow',
      'pre-raid': { gear: { head: [{ id: 22267, name: "Spellweaver's Turban", alternative: false }] } },
    },
    gearData: [{ id: 22267, name: "Spellweaver's Turban", other_stats: { min_level: 60 } }],
  }, async (fetchOpts) => {
    const text = await getBisList('shadow-priest', fetchOpts);
    assert.ok(text.includes('Spellweaver'));
    assert.ok(text.includes('endgame/pre-raid'), 'without a known level, the caveat must still flag this as endgame data');
  }));

  await test('getLootTable resolves boss/quest item ids to real names via gearData, skips "Trash"', withMockedPageContext({
    loot: [{
      dungeon: 'Uldaman',
      bosses: [
        { name: 'Revelosh', items: [9387, 9388] },
        { name: 'Trash', items: [9999] },
      ],
      quests: [{ name: 'Solution to Doom', items: [4746], level: 30 }],
    }],
    gearData: [
      { id: 9387, name: "Revelosh's Boots" },
      { id: 9388, name: 'Another Item' },
      { id: 4746, name: 'Quest Reward Item' },
    ],
  }, async (fetchOpts) => {
    const text = await getLootTable('uldaman', fetchOpts);
    assert.ok(text.includes('Uldaman'));
    assert.ok(text.includes("Revelosh: Revelosh's Boots, Another Item"));
    assert.ok(!text.includes('Trash'));
    assert.ok(text.includes('"Solution to Doom": Quest Reward Item'));
  }));

  await test('getLootTable returns null when an item id has no matching gearData entry at all for that boss', withMockedPageContext({
    loot: [{ dungeon: 'Empty Place', bosses: [{ name: 'Nobody', items: [1] }], quests: [] }],
    gearData: [], // no entry for id 1 - nothing resolvable
  }, async (fetchOpts) => {
    const text = await getLootTable('empty-place', fetchOpts);
    assert.strictEqual(text, null);
  }));

  await test('getProfessionGuide lists real recipe names grouped by category', withMockedPageContext({
    profession: {
      categories: [
        { name: 'Camping', recipes: [{ name: 'Mana Well' }, { name: 'Repair Bot' }] },
        { name: 'Potions', recipes: [{ name: 'Minor Healing Potion' }] },
      ],
    },
  }, async (fetchOpts) => {
    const text = await getProfessionGuide('alchemy', undefined, fetchOpts);
    assert.ok(text.includes('Camping: Mana Well, Repair Bot'));
    assert.ok(text.includes('Potions: Minor Healing Potion'));
  }));

  await test('getProfessionGuide with a nameFilter only includes matching recipes, unlimited count', withMockedPageContext({
    profession: {
      categories: [
        { name: 'Potions', recipes: [{ name: 'Minor Healing Potion' }, { name: 'Major Mana Potion' }] },
      ],
    },
  }, async (fetchOpts) => {
    const text = await getProfessionGuide('alchemy', 'mana', fetchOpts);
    assert.ok(text.includes('Major Mana Potion'));
    assert.ok(!text.includes('Minor Healing Potion'));
  }));

  await test('getAttunementChain sorts by step number and strips HTML from each description', withMockedPageContext({
    onyxiaAllianceAttuneData: [
      { step: 2, description: 'Second <b>step</b>.' },
      { step: 1, description: 'First <b>step</b>.' },
    ],
  }, async (fetchOpts) => {
    const text = await getAttunementChain(fetchOpts);
    const firstIndex = text.indexOf('1. First step.');
    const secondIndex = text.indexOf('2. Second step.');
    assert.ok(firstIndex >= 0 && secondIndex > firstIndex, 'steps must be in ascending order');
  }));

  await test('getAttunementChain returns null when the data array is empty', withMockedPageContext({
    onyxiaAllianceAttuneData: [],
  }, async (fetchOpts) => {
    const text = await getAttunementChain(fetchOpts);
    assert.strictEqual(text, null);
  }));

  // ground.js's ATTUNE_KEYWORDS fires on any manually-typed
  // question containing "onyxia"/"attune" with no faction check anywhere in the pipeline - this
  // source only ever has the Alliance chain, so the grounding text itself must carry the caveat
  // (nothing else in this pipeline ever will). Asserts the exact wording stays present, not just
  // that SOME caveat exists, so a future edit can't accidentally soften or drop it unnoticed.
  await test('getAttunementChain explicitly warns this is Alliance-only and Horde data is unavailable', withMockedPageContext({
    onyxiaAllianceAttuneData: [{ step: 1, description: 'First step.' }],
  }, async (fetchOpts) => {
    const text = await getAttunementChain(fetchOpts);
    assert.ok(text.includes('Alliance ONLY'), `expected an explicit Alliance-only caveat, got: ${text}`);
    assert.ok(
      text.toLowerCase().includes('no horde chain data'),
      `expected an explicit "no Horde chain data" admission, got: ${text}`
    );
    assert.ok(
      text.toLowerCase().includes("you're not sure about"),
      `expected the model to be told to hedge for a possibly-Horde player, got: ${text}`
    );
  }));

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
