'use strict';
// Tests for wowprofessions/lookup.js's step-picking and grounding-text generation.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { getLevelingGuideSummary, pickRelevantSteps } = require('../../src/wowprofessions/lookup');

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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-wowprofessions-lookup-test-'));
}

const STEPS = [
  { tier: 'Apprentice Alchemy (1-70)', range: [1, 11], craftLines: ['10x Elixir of Minor Force - 10 Silverleaf, 10 Empty Vial'] },
  { tier: 'Apprentice Alchemy (1-70)', range: [11, 56], craftLines: ['45x Elixir of Minor Defense - 45 Silverleaf, 45 Peacebloom, 45 Empty Vial'] },
  { tier: 'Apprentice Alchemy (1-70)', range: [56, 70], craftLines: ['15x Minor Mana Potion - 15 Mageroyal, 15 Peacebloom, 15 Empty Vial'] },
  { tier: 'Journeyman Alchemy (70-150)', range: [70, 90], craftLines: ['23x Elixir of Minor Fortitude - 46 Earthroot, 23 Peacebloom, 23 Empty Vial'] },
  { tier: 'Journeyman Alchemy (70-150)', range: [90, 120], craftLines: ['30x Elixir of Wisdom - 30 Mageroyal, 60 Briarthorn, 30 Empty Vial'] },
];

function sampleHtml() {
  // Minimal HTML producing exactly the STEPS above via the real parser, kept in sync by hand.
  return STEPS.map((s) => `<h2 class="gtitle">${s.tier}</h2><div class="route-step"><div class="route-range">${s.range[0]}-${s.range[1]}</div><p>${s.craftLines[0]}</p></div>`)
    .join('');
}

async function main() {
  await test('pickRelevantSteps with no skill given returns the first 3 steps (a fresh-profession ask)', () => {
    const picked = pickRelevantSteps(STEPS, undefined);
    assert.strictEqual(picked.length, 3);
    assert.deepStrictEqual(picked[0].range, [1, 11]);
  });

  await test('pickRelevantSteps with a skill INSIDE a known range starts there', () => {
    const picked = pickRelevantSteps(STEPS, 80);
    assert.deepStrictEqual(picked[0].range, [70, 90]);
  });

  await test('pickRelevantSteps with a skill below every known range starts from the beginning', () => {
    const picked = pickRelevantSteps(STEPS, 0);
    // 0 is falsy but a valid number - Number.isFinite(0) is true, so this must still work.
    assert.deepStrictEqual(picked[0].range, [1, 11]);
  });

  await test('pickRelevantSteps with a skill ABOVE every known range falls back to the last few steps', () => {
    const picked = pickRelevantSteps(STEPS, 500);
    assert.deepStrictEqual(picked[picked.length - 1].range, [90, 120]);
  });

  await test('getLevelingGuideSummary returns a real, capped grounding line naming the recipe and quantity', async () => {
    const cacheDir = tempCacheDir();
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: true, text: async () => sampleHtml() });
    try {
      const summary = await getLevelingGuideSummary('alchemy', 80, { forceRefresh: true, cacheDir });
      assert.ok(summary, 'expected a real summary');
      assert.ok(summary.includes('70-90: 23x Elixir of Minor Fortitude'), `expected the real relevant step named, got: ${summary}`);
      assert.ok(summary.includes('alchemy'), `expected the profession named, got: ${summary}`);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('getLevelingGuideSummary returns null (never throws) when the fetch fails', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('network down'); };
    try {
      const summary = await getLevelingGuideSummary('alchemy', 80, { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(summary, null);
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
