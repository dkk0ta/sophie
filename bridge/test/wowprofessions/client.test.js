'use strict';
// Tests for wowprofessions/client.js's HTML leveling-route parser and disk cache. Run with
// `node test/wowprofessions/client.test.js`. Every test passes its own temp `cacheDir` override -
// never touches the real live %APPDATA%\Sophie\wowProfessionsCache (same convention as
// forever/client.test.js and wowtbc/client.test.js).

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const {
  fetchLevelingGuide, parseLevelingGuide, cacheFilePath, CACHE_DIR,
} = require('../../src/wowprofessions/client');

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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-wowprofessions-test-'));
}

// A real excerpt's exact shape, confirmed live via a direct curl fetch (not a markdown-converted
// fetch) against https://www.wow-professions.com/forever/alchemy-leveling-guide on 2026-12-07.
// Includes the real, Forever-specific note "Apprentice Alchemy has no level requirement in
// Forever" nearby in the full page (not in this trimmed excerpt) confirming this is genuinely
// server-specific content, not generic Classic text pasted over.
const SAMPLE_APPRENTICE_HTML = `
<h2 id="Apprentice" class="gtitle">Apprentice Alchemy (1-70)</h2>
<div class="route-step">
<div class="route-range">1-11</div>
<p>10x <a rel="nofollow noopener noreferrer" class="white" target="_blank" href="https://www.wowhead.com/forever/spell=1245250"><img align="absmiddle" class="icon" src="https://wow.zamimg.com/images/wow/icons/small/inv_potion_77.jpg">Elixir of Minor Force</a> - 10 Silverleaf, 10 Empty Vial</p>
<p>The vials are sold by Alchemy Supply and Trade Supply vendors, most trainers have one nearby. In Undercity the closest one is <a href="/forever/npc/algernon"><img  src="/images/icons/horde.png" width="15" height="15">Algernon</a>, in Dolanaar it's <a href="/forever/npc/narret-shadowgrove"><img  src="/images/icons/alliance.png" width="15" height="15">Narret Shadowgrove</a>.</p>
</div>
<div class="route-step">
<div class="route-range">11-56</div>
<p>45x <a rel="nofollow noopener noreferrer" class="white" target="_blank" href="https://www.wowhead.com/forever/spell=7183"><img align="absmiddle" class="icon" src="https://wow.zamimg.com/images/wow/icons/small/inv_potion_63.jpg">Elixir of Minor Defense</a> - 45 Silverleaf, 45 Peacebloom, 45 Empty Vial</p>
</div>
<div class="route-step">
<div class="route-range">56-70</div>
<p>15x <a rel="nofollow noopener noreferrer" class="white" target="_blank" href="https://www.wowhead.com/forever/spell=2331"><img align="absmiddle" class="icon" src="https://wow.zamimg.com/images/wow/icons/small/inv_potion_70.jpg">Minor Mana Potion</a> - 15 Mageroyal, 15 Peacebloom, 15 Empty Vial</p>
</div>
<h2 id="Expert" class="gtitle">Expert Alchemy (150-225)</h2>
<div class="route-step">
<div class="route-range">150-166</div>
<p>16x <a rel="nofollow noopener noreferrer" class="white" target="_blank" href="https://www.wowhead.com/forever/spell=7845"><img align="absmiddle" class="icon" src="https://wow.zamimg.com/images/wow/icons/small/inv_potion_55.jpg">Elixir of Fire Power</a> - 32 Fire Oil, 16 Kingsblood, 16 Leaded Vial</p></div>
`;

async function main() {
  await test('CACHE_DIR defaults under the real %APPDATA%\\Sophie', () => {
    assert.ok(CACHE_DIR.includes('Sophie'));
  });

  await test('cacheFilePath produces a filesystem-safe name', () => {
    const p = cacheFilePath('leveling_alchemy', 'C:\\fake');
    assert.ok(p.endsWith('.json'));
    assert.ok(!p.slice('C:\\fake'.length).includes('/'));
  });

  await test('parseLevelingGuide extracts real route-steps with their tier, range, and craft line', () => {
    const steps = parseLevelingGuide(SAMPLE_APPRENTICE_HTML);
    assert.strictEqual(steps.length, 4, `expected 4 route-steps, got: ${JSON.stringify(steps)}`);
    assert.strictEqual(steps[0].tier, 'Apprentice Alchemy (1-70)');
    assert.deepStrictEqual(steps[0].range, [1, 11]);
    assert.strictEqual(steps[0].craftLines[0], '10x Elixir of Minor Force - 10 Silverleaf, 10 Empty Vial');
  });

  await test('REGRESSION: a route-step prose line (vendor note) is NOT picked up as a craft line', () => {
    const steps = parseLevelingGuide(SAMPLE_APPRENTICE_HTML);
    assert.strictEqual(steps[0].craftLines.length, 1, `expected only the real "10x ..." craft line, got: ${JSON.stringify(steps[0].craftLines)}`);
  });

  await test('REGRESSION: a route-step whose closing </div> is on the SAME line as its last <p> (no newline) still parses correctly', () => {
    const steps = parseLevelingGuide(SAMPLE_APPRENTICE_HTML);
    const expertStep = steps.find((s) => s.tier === 'Expert Alchemy (150-225)');
    assert.ok(expertStep, 'expected the Expert-tier step to parse despite the inline closing tag');
    assert.deepStrictEqual(expertStep.range, [150, 166]);
    assert.strictEqual(expertStep.craftLines[0], '16x Elixir of Fire Power - 32 Fire Oil, 16 Kingsblood, 16 Leaded Vial');
  });

  await test('a tier heading correctly attaches to every step under it until the next heading', () => {
    const steps = parseLevelingGuide(SAMPLE_APPRENTICE_HTML);
    const apprenticeSteps = steps.filter((s) => s.tier === 'Apprentice Alchemy (1-70)');
    assert.strictEqual(apprenticeSteps.length, 3, `expected all 3 Apprentice-tier steps tagged correctly, got: ${JSON.stringify(steps.map((s) => s.tier))}`);
  });

  await test('parseLevelingGuide degrades to [] on unexpected/empty input, never throws', () => {
    assert.deepStrictEqual(parseLevelingGuide(''), []);
    assert.deepStrictEqual(parseLevelingGuide('<html>no route steps here</html>'), []);
    assert.deepStrictEqual(parseLevelingGuide(null), []);
  });

  await test('fetchLevelingGuide fetches, parses, and caches on first call; serves from cache on the next (no second fetch)', async () => {
    const cacheDir = tempCacheDir();
    const realFetch = global.fetch;
    let fetchCalls = 0;
    global.fetch = async () => { fetchCalls++; return { ok: true, text: async () => SAMPLE_APPRENTICE_HTML }; };
    try {
      const steps = await fetchLevelingGuide('alchemy', { forceRefresh: true, cacheDir });
      assert.strictEqual(steps.length, 4);
      assert.strictEqual(fetchCalls, 1);
      global.fetch = async () => { throw new Error('should not be called - cache should serve this'); };
      const cached = await fetchLevelingGuide('alchemy', { cacheDir });
      assert.strictEqual(cached.length, 4);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchLevelingGuide returns null on a non-ok HTTP response, never throws', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: false, text: async () => '' });
    try {
      const result = await fetchLevelingGuide('alchemy', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchLevelingGuide returns null on a network error, never throws', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('network down'); };
    try {
      const result = await fetchLevelingGuide('alchemy', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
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
