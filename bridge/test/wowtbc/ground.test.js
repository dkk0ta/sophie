'use strict';
// Tests for wowtbc/ground.js - the question-matching logic and the end-to-end groundQuestion
// gate. Run with `node test/wowtbc/ground.test.js`.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { groundQuestion, findSpecSlug, findDungeonSlug, findProfessionSlug } = require('../../src/wowtbc/ground');
const { BIS_SPECS, CLASS_GUIDE_SPECS } = require('../../src/wowtbc/slugs');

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

function tempCacheDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-wowtbc-ground-test-'));
}

async function main() {
  await test('findSpecSlug matches the real slug text directly ("fire mage")', () => {
    assert.strictEqual(findSpecSlug('what is my fire mage rotation', BIS_SPECS), 'fire-mage');
  });

  await test('findSpecSlug matches a real community nickname ("moonkin") to its canonical slug', () => {
    assert.strictEqual(findSpecSlug('best talents for moonkin', CLASS_GUIDE_SPECS), 'balance-druid');
  });

  await test('findSpecSlug resolves an ambiguous nickname ("prot") to the spec list it checks against', () => {
    // "prot" maps to protection-warrior in SPEC_ALIASES - must only resolve if that exact slug
    // is actually present in the list being checked against.
    assert.strictEqual(findSpecSlug('prot build', ['protection-warrior', 'fire-mage']), 'protection-warrior');
  });

  await test('findSpecSlug returns null for an alias whose canonical slug is not in the given list', () => {
    assert.strictEqual(findSpecSlug('ret talents', ['fire-mage', 'frost-mage']), null);
  });

  await test('findSpecSlug returns null when nothing matches at all', () => {
    assert.strictEqual(findSpecSlug('what is the weather like', BIS_SPECS), null);
  });

  await test('findDungeonSlug matches a real alias ("stocks") to its canonical slug', () => {
    assert.strictEqual(findDungeonSlug('what drops in stocks'), 'the-stockade');
  });

  await test('findDungeonSlug matches the real hyphenated slug text with spaces ("sunken temple")', () => {
    assert.strictEqual(findDungeonSlug('loot in sunken temple'), 'the-temple-of-atal-hakkar');
  });

  await test('findProfessionSlug matches a real profession name', () => {
    assert.strictEqual(findProfessionSlug('what should I craft in alchemy'), 'alchemy');
  });

  await test('findProfessionSlug returns null for an unrelated question', () => {
    assert.strictEqual(findProfessionSlug('what is my dps'), null);
  });

  await test('groundQuestion returns the question unchanged for a plain non-matching question', async () => {
    const question = 'what should I do next';
    const result = await groundQuestion(question, { cacheDir: tempCacheDir() });
    assert.strictEqual(result, question);
  });

  await test('groundQuestion returns the question unchanged for an empty/non-string input', async () => {
    assert.strictEqual(await groundQuestion(''), '');
    assert.strictEqual(await groundQuestion(undefined), undefined);
  });

  await test(
    'REGRESSION: groundQuestion does NOT inject a BiS list for a gear question with no explicit spec named ' +
    '(injecting a guessed spec\'s BiS list would be actively misleading, worse than no grounding)',
    async () => {
      const question = 'My equipped gear: Foo (12). Level 20 Warrior. Should I use/keep this?';
      const realFetch = global.fetch;
      let fetchCalled = false;
      global.fetch = async () => { fetchCalled = true; return { ok: false }; };
      try {
        const result = await groundQuestion(question, { cacheDir: tempCacheDir() });
        assert.strictEqual(result, question);
        assert.strictEqual(fetchCalled, false, 'no lookup should even be attempted without an explicit spec');
      } finally {
        global.fetch = realFetch;
      }
    }
  );

  await test('groundQuestion appends real BiS grounding when a spec + "bis" keyword are both explicit', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      json: async () => ({
        result: {
          pageContext: {
            bisList: {
              class: 'mage', spec: 'fire',
              'pre-raid': { gear: { head: [{ id: 1, name: 'Test Helm', alternative: false }] } },
            },
          },
        },
      }),
    });
    try {
      const question = "what's the bis gear for fire mage";
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.startsWith(question));
      assert.ok(result.includes('Test Helm'));
      assert.ok(result.includes("don't guess or override it"));
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('REGRESSION (real live bug 2026-12-05): "which head item should i get for fire mage" - no "bis"/"upgrade" wording at all - still grounds', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      json: async () => ({
        result: {
          pageContext: {
            bisList: {
              class: 'mage', spec: 'fire',
              'pre-raid': { gear: { head: [{ id: 1, name: 'Test Helm', alternative: false }] } },
            },
          },
        },
      }),
    });
    try {
      const question = 'which head item should i get for fire mage';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.startsWith(question));
      assert.ok(result.includes('Test Helm'), `expected real BiS data attached, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('groundQuestion returns the original question unchanged if the matched lookup fetch fails', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: false });
    try {
      const question = "what's the bis gear for fire mage";
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.strictEqual(result, question);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('REGRESSION: groundQuestion never throws even if fetch itself throws mid-lookup', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('boom'); };
    try {
      const question = "what's the bis gear for fire mage";
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.strictEqual(result, question);
    } finally {
      global.fetch = realFetch;
    }
  });

  // groundQuestion must extract a real level mentioned
  // in the question (as GearBisEnrichment.lua's new enrichment attaches, e.g. ", level 50") and
  // pass it into getBisList so an endgame-only item is never presented as a leveling player's BiS.
  await test('groundQuestion extracts a mentioned level and filters out a too-high-level BiS item', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      json: async () => ({
        result: {
          pageContext: {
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
          },
        },
      }),
    });
    try {
      const question = 'which is the bis for me with 50 for my head (For reference: I\'m a shadow priest, level 50.)';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(!result.includes('Spellweaver'), `a level-50 player must never be told a level-60 item is their BiS, got: ${result}`);
      assert.ok(result.includes('Crimson Felt Hat'));
    } finally {
      global.fetch = realFetch;
    }
  });

  // foreverchanges.pro wiring - a talent/build question now appends BOTH the
  // generic wowtbc.gg class guide AND the server-specific foreverchanges.pro delta, never one
  // replacing the other. The mock below distinguishes the two real URLs groundQuestion now calls
  // within a single BUILD_KEYWORDS match.
  await test('groundQuestion appends BOTH the wowtbc.gg class guide AND the foreverchanges.pro delta for a talent/build question', async () => {
    const realFetch = global.fetch;
    global.fetch = async (url) => {
      if (String(url).includes('wowtbc.gg')) {
        return {
          ok: true,
          json: async () => ({ result: { pageContext: { specData: { general: 'Fire mage general guide.' } } } }),
        };
      }
      if (String(url).includes('foreverchanges.pro')) {
        return {
          ok: true,
          text: async () => '<button class="v2-row  v2-kind-modified"><span class="v2-row-text">'
            + '<strong>Fireball</strong><span><spell-text>Damage increased by 10%.</spell-text></span></span>'
            + '<span class="v2-row-meta"><small>Spell · Fire</small></span></button>',
        };
      }
      return { ok: false };
    };
    try {
      const question = 'best talent build for fire mage';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes('Fire mage general guide'), 'the generic wowtbc.gg guide must still be present');
      assert.ok(result.includes('Fireball'), 'the Forever-specific delta must be appended too');
      assert.ok(result.includes('Damage increased by 10%'));
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('groundQuestion appends real recent patch notes for a "what\'s changed" style question', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      text: async () => '<rss><channel><item><title>December 4, 2026</title>'
        + '<pubDate>Fri, 04 Dec 2026</pubDate><description>A real hotfix entry.</description></item></channel></rss>',
    });
    try {
      const question = 'did anything change recently with warrior tanking';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes('December 4, 2026'));
      assert.ok(result.includes('patch notes'));
    } finally {
      global.fetch = realFetch;
    }
  });

  // real hallucination found live, flagged by Codex's own review the same day -
  // a question about where an item/recipe comes from (no real data source exists for this at all)
  // must get an honest "you don't have verified source data" caveat, never silence that lets the
  // model free-associate a plausible-sounding but fabricated creature/drop-rate/recipe-source.
  await test('groundQuestion appends an honest "no verified source data" caveat for a drop-source question with no known dungeon', async () => {
    const result = await groundQuestion('what drops the recipe for Flask of Natural Accuracy', { cacheDir: tempCacheDir() });
    assert.ok(result.includes('do NOT have a verified NPC-drop-source'), `expected the honest caveat, got: ${result}`);
    assert.ok(result.includes("don't have confirmed"));
  });

  await test('groundQuestion still prefers REAL dungeon loot data over the generic drop-source caveat when a known dungeon IS named', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      json: async () => ({
        result: {
          pageContext: {
            loot: [{ dungeon: 'Maraudon', bosses: [{ name: 'Princess Theradras', items: [1] }] }],
            gearData: [{ id: 1, name: 'Test Trinket' }],
          },
        },
      }),
    });
    try {
      const result = await groundQuestion('what drops in maraudon', { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes('Test Trinket'), `expected the REAL known-dungeon loot data to win, got: ${result}`);
      assert.ok(!result.includes('do NOT have a verified'), 'the honest-caveat fallback must not override real data that was actually found');
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('groundQuestion\'s drop-source caveat does not fire on an unrelated question', async () => {
    const question = 'what is the weather like today';
    const result = await groundQuestion(question, { cacheDir: tempCacheDir() });
    assert.strictEqual(result, question);
  });

  // ADDED 2026-12-07 (user found wow-professions.com and confirmed it personally accurate for
  // WoW: Forever) - a leveling-flavored profession question now appends the real step-by-step
  // crafting route from wow-professions.com's /forever/<slug>-leveling-guide instead of (or ahead
  // of) wowtbc.gg's plain recipe-category list, same "never guess at recipes/reagents" posture.
  await test('groundQuestion appends the real wow-professions.com leveling route for a leveling-flavored profession question', async () => {
    const realFetch = global.fetch;
    global.fetch = async (url) => {
      if (String(url).includes('wow-professions.com')) {
        return {
          ok: true,
          text: async () => '<h2 class="gtitle">Apprentice Alchemy (1-70)</h2>'
            + '<div class="route-step"><div class="route-range">1-11</div>'
            + '<p>10x <a><img>Elixir of Minor Force</a> - 10 Silverleaf, 10 Empty Vial</p></div>',
        };
      }
      return { ok: false };
    };
    try {
      const question = 'how do I level up alchemy';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes('Elixir of Minor Force'), `expected the real leveling route appended, got: ${result}`);
      assert.ok(result.includes('1-11'), `expected the real skill range appended, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  // the real reported shape -
  // "how do I level up alchemy from 225? which trainer?" - never matched either of
  // findMentionedSkill's original two patterns ("skill N"/"N skill"), so the leveling branch always
  // called getLevelingGuideSummary() with no skill at all and picked the opening Apprentice-tier
  // steps regardless of what the player actually asked.
  await test('REGRESSION: "how do I level up alchemy from 225? which trainer?" grounds from the real skill range covering 225, not from the Apprentice opening', async () => {
    const realFetch = global.fetch;
    global.fetch = async (url) => {
      if (String(url).includes('wow-professions.com')) {
        return {
          ok: true,
          text: async () => '<h2 class="gtitle">Apprentice Alchemy (1-70)</h2>'
            + '<div class="route-step"><div class="route-range">1-11</div>'
            + '<p>10x <a><img>Elixir of Minor Force</a> - 10 Silverleaf, 10 Empty Vial</p></div>'
            + '<h2 class="gtitle">Artisan Alchemy (225-300)</h2>'
            + '<div class="route-step"><div class="route-range">225-230</div>'
            + '<p>5x <a><img>Major Troll\'s Blood Potion</a> - 5 Dreamfoil, 5 Crystal Vial</p></div>',
        };
      }
      return { ok: false };
    };
    try {
      const question = 'how do I level up alchemy from 225? which trainer?';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes("Major Troll's Blood Potion"),
        `expected the real 225-230 step (covering the stated skill) appended, got: ${result}`);
      assert.ok(result.includes('225-230'), `expected the real skill range appended, got: ${result}`);
      assert.ok(!result.includes('Elixir of Minor Force'),
        `must NOT start from the Apprentice opening once a real current skill is stated, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  // wow-professions.com's parser deliberately
  // drops vendor/trainer prose, so a trainer question asked alongside a leveling question got the
  // real craft-route grounding but no signal at all that trainer data isn't part of it - leaving
  // the model free to guess a trainer name/city. Now an explicit honest-absence caveat is appended.
  await test('REGRESSION: "which trainer?" asked alongside a leveling question gets an honest trainer-data-absence caveat appended to the real leveling grounding', async () => {
    const realFetch = global.fetch;
    global.fetch = async (url) => {
      if (String(url).includes('wow-professions.com')) {
        return {
          ok: true,
          text: async () => '<h2 class="gtitle">Apprentice Alchemy (1-70)</h2>'
            + '<div class="route-step"><div class="route-range">1-11</div>'
            + '<p>10x <a><img>Elixir of Minor Force</a> - 10 Silverleaf, 10 Empty Vial</p></div>',
        };
      }
      return { ok: false };
    };
    try {
      const question = 'how do I level up alchemy? which trainer?';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.includes('Elixir of Minor Force'), `expected the real leveling route still appended, got: ${result}`);
      assert.ok(result.toLowerCase().includes("don't have confirmed trainer-location data"),
        `expected an honest trainer-data-absence caveat appended, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('REGRESSION: a trainer question still gets the honest caveat even when every real-data fetch fails (fetch-failure/fallback path)', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: false });
    try {
      const question = 'which trainer teaches alchemy recipes?';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(result.toLowerCase().includes("don't have confirmed trainer-location data"),
        `expected the honest caveat even with no real grounding fetched at all, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('an ordinary profession question with no trainer wording at all is unaffected by the new caveat', async () => {
    const realFetch = global.fetch;
    global.fetch = async (url) => {
      if (String(url).includes('wowtbc.gg')) {
        return {
          ok: true,
          json: async () => ({ result: { pageContext: { profession: { categories: [{ name: 'Potions', recipes: [{ name: 'Minor Healing Potion' }] }] } } } }),
        };
      }
      return { ok: false };
    };
    try {
      const question = 'what should I craft in alchemy';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.ok(!result.toLowerCase().includes('trainer'), `must not mention trainers at all when none was asked about, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('groundQuestion does NOT fetch the leveling route for an ordinary (non-leveling-flavored) profession question - falls through to the plain recipe-category guide instead', async () => {
    const realFetch = global.fetch;
    let sawLevelingFetch = false;
    global.fetch = async (url) => {
      if (String(url).includes('wow-professions.com')) sawLevelingFetch = true;
      if (String(url).includes('wowtbc.gg')) {
        return {
          ok: true,
          json: async () => ({ result: { pageContext: { profession: { categories: [{ name: 'Potions', recipes: [{ name: 'Minor Healing Potion' }] }] } } } }),
        };
      }
      return { ok: false };
    };
    try {
      const question = 'what should I craft in alchemy';
      const result = await groundQuestion(question, { cacheDir: tempCacheDir(), forceRefresh: true });
      assert.strictEqual(sawLevelingFetch, false, 'the leveling-route source should never be fetched for a non-leveling-flavored question');
      assert.ok(result.includes('Minor Healing Potion'), `expected the plain recipe-category guide to still fire, got: ${result}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
