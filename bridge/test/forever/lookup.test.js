'use strict';
// Tests for forever/lookup.js's grounding-text builders. Run with `node test/forever/lookup.test.js`.
// Mocks global.fetch directly (same convention as wowtbc/lookup.test.js) rather than client.js's
// own exports, so these tests exercise the real fetch -> parse -> summarize path end to end.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { getClassChangesSummary, findChangeByName, getRecentPatchNotes } = require('../../src/forever/lookup');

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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-forever-lookup-test-'));
}

const SAMPLE_CLASS_HTML = `
<button class="v2-row  v2-kind-modified" aria-expanded="false">
<span class="v2-row-text"><strong>Mind Flay</strong><span><spell-text>63 instead of 75.</spell-text></span></span>
<span class="v2-row-meta"><small>Talent<!-- --> · Shadow Magic</small></span>
</button>
<button class="v2-row  v2-kind-added" aria-expanded="false">
<span class="v2-row-text"><strong>Twin Disciplines</strong><span><spell-text>Increases instant-cast damage by 1%.</spell-text></span></span>
<span class="v2-row-meta"><small>Talent<!-- --> · Discipline</small></span>
</button>
`;

const SAMPLE_RSS = `<?xml version="1.0"?><rss><channel>
<item><title>December 4, 2026</title><pubDate>Fri, 04 Dec 2026</pubDate><description>Battleplate of Glory changed.</description></item>
<item><title>December 3, 2026</title><pubDate>Thu, 03 Dec 2026</pubDate><description>Stratholme Baron Rivendare fix.</description></item>
</channel></rss>`;

async function withMockedFetch(responseText, fn) {
  const realFetch = global.fetch;
  global.fetch = async () => ({ ok: true, text: async () => responseText });
  try {
    await fn();
  } finally {
    global.fetch = realFetch;
  }
}

async function main() {
  await test('getClassChangesSummary returns a short, capped prose summary mentioning real changes', async () => {
    await withMockedFetch(SAMPLE_CLASS_HTML, async () => {
      const summary = await getClassChangesSummary('priest', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.ok(summary.includes('Mind Flay'));
      assert.ok(summary.includes('63 instead of 75'));
      assert.ok(summary.toLowerCase().includes('forever'));
    });
  });

  await test('getClassChangesSummary returns null (never throws) when the site has nothing parseable', async () => {
    await withMockedFetch('<html>nothing here</html>', async () => {
      const summary = await getClassChangesSummary('priest', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(summary, null);
    });
  });

  await test('findChangeByName finds a specific real change by a case-insensitive substring match', async () => {
    await withMockedFetch(SAMPLE_CLASS_HTML, async () => {
      const grounding = await findChangeByName('priest', 'mind flay', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.ok(grounding.includes('Mind Flay'));
      assert.ok(grounding.includes('63 instead of 75'));
    });
  });

  await test('findChangeByName returns null for a name with no real match, never guesses', async () => {
    await withMockedFetch(SAMPLE_CLASS_HTML, async () => {
      const grounding = await findChangeByName('priest', 'completely made up spell', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(grounding, null);
    });
  });

  await test('findChangeByName returns null on an empty/missing nameFilter rather than matching everything', async () => {
    const result = await findChangeByName('priest', '', { cacheDir: tempCacheDir() });
    assert.strictEqual(result, null);
  });

  await test('getRecentPatchNotes returns dated real entries, capped to maxItems', async () => {
    await withMockedFetch(SAMPLE_RSS, async () => {
      const notes = await getRecentPatchNotes(1, { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.ok(notes.includes('December 4, 2026'));
      assert.ok(!notes.includes('December 3, 2026'), 'maxItems=1 must cap to the single newest entry');
    });
  });

  await test('getRecentPatchNotes returns null (never throws) when the feed is unreachable', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('network down'); };
    try {
      const notes = await getRecentPatchNotes(6, { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(notes, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  console.log(`\n${passed} passed`);
}

main();
