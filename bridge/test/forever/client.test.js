'use strict';
// Tests for forever/client.js's HTML row-parser, RSS parser, and disk cache. Run with
// `node test/forever/client.test.js`. Every test passes its own temp `cacheDir` override - never
// touches the real live %APPDATA%\Sophie\foreverChangesCache (same convention as
// wowtbc/client.test.js).

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const {
  fetchClassChanges, fetchRecentPatchNotes, parseClassChangeRows, parseRssItems, cacheFilePath, CACHE_DIR,
} = require('../../src/forever/client');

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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-forever-test-'));
}

// A real excerpt's exact shape, confirmed live against https://foreverchanges.pro/class/priest -
// includes the nested "spell-ref" case that broke a naive regex during development (see
// client.js's own header comment on why the row is parsed as a whole <button>...</button> chunk).
const SAMPLE_CLASS_HTML = `
<button class="v2-row  v2-kind-modified" aria-expanded="false" aria-controls="v2-detail">
<img alt="" src="/icon/spell_shadow_siphonmana.jpg"/>
<span class="v2-row-text"><strong>Mind Flay</strong><span><spell-text>63 instead of 75.</spell-text></span></span>
<span class="v2-row-meta"><span class="v2-tag hm-tag v2-kind-modified hm-direct " title="x">Changed</span><small>Talent<!-- --> · Shadow Magic</small></span>
<span class="v2-chevron" aria-hidden="true">\u203a</span>
</button>
<button class="v2-row  v2-kind-added" aria-expanded="false" aria-controls="v2-detail">
<span class="v2-row-text"><strong>Twin Disciplines</strong></span>
<span class="v2-row-meta"><span class="v2-tag hm-tag v2-kind-added">New</span><small>Talent<!-- --> · Discipline</small></span>
</button>
<button class="v2-row  v2-kind-modified" aria-expanded="false" aria-controls="v2-detail">
<span class="v2-row-text"><strong>Martyrdom</strong><span><span class="spell-ref"><img src="x.jpg"/>Focused Casting</span><spell-text>&#x27;s Interrupt resistance changes from 10% to 20% at rank 1.</spell-text></span></span>
<span class="v2-row-meta"><span class="v2-tag hm-tag v2-kind-modified">Changed</span><small>Talent<!-- --> · Discipline</small></span>
</button>
`;

const SAMPLE_RSS = `<?xml version="1.0"?><rss><channel>
<item><title>December 4, 2026</title><pubDate>Fri, 04 Dec 2026 00:00:00 GMT</pubDate><description><![CDATA[Battleplate of Glory: the 3-piece bonus now reduces the cooldown of Challenging Shout by 5 min.]]></description></item>
<item><title>December 3, 2026</title><pubDate>Thu, 03 Dec 2026 00:00:00 GMT</pubDate><description>Stratholme: Baron Rivendare now opens the outer portcullis upon his death.</description></item>
</channel></rss>`;

async function main() {
  await test('CACHE_DIR defaults under the real %APPDATA%\\Sophie', () => {
    assert.ok(CACHE_DIR.includes('Sophie'));
  });

  await test('cacheFilePath produces a filesystem-safe name', () => {
    const p = cacheFilePath('class_priest', 'C:\\fake');
    assert.ok(p.endsWith('.json'));
    assert.ok(!p.slice('C:\\fake'.length).includes('/'));
  });

  await test('parseClassChangeRows extracts a real row, including name/category/text', () => {
    const rows = parseClassChangeRows(SAMPLE_CLASS_HTML);
    const mindFlay = rows.find((r) => r.name === 'Mind Flay');
    assert.ok(mindFlay, 'Mind Flay row should be found');
    assert.strictEqual(mindFlay.kind, 'modified');
    assert.strictEqual(mindFlay.cat, 'Talent · Shadow Magic');
    assert.strictEqual(mindFlay.text, '63 instead of 75.');
  });

  await test('parseClassChangeRows handles a row with no <spell-text> (an "added" talent)', () => {
    const rows = parseClassChangeRows(SAMPLE_CLASS_HTML);
    const twin = rows.find((r) => r.name === 'Twin Disciplines');
    assert.ok(twin);
    assert.strictEqual(twin.kind, 'added');
    assert.strictEqual(twin.text, '');
  });

  await test('parseClassChangeRows does not let a nested "spell-ref" span corrupt the NEXT row\'s name (the exact bug a naive single regex hit during development)', () => {
    const rows = parseClassChangeRows(SAMPLE_CLASS_HTML);
    const martyrdom = rows.find((r) => r.name === 'Martyrdom');
    assert.ok(martyrdom, 'Martyrdom row name must stay clean, not swallow markup from its own inner spell-ref span');
    assert.ok(!martyrdom.name.includes('<'), 'name must never contain raw HTML');
    assert.strictEqual(rows.length, 3, 'all 3 sample rows must be found, none merged into another');
  });

  await test('parseClassChangeRows decodes HTML entities (&#x27;) and drops "<!-- -->" comment markers', () => {
    const rows = parseClassChangeRows(SAMPLE_CLASS_HTML);
    const martyrdom = rows.find((r) => r.name === 'Martyrdom');
    assert.ok(martyrdom.text.includes("'s Interrupt"), 'entity-decoded apostrophe expected');
    assert.ok(!martyrdom.cat.includes('<!--'), 'category must not contain a raw comment marker');
  });

  await test('parseClassChangeRows returns [] on empty/garbage input, never throws', () => {
    assert.deepStrictEqual(parseClassChangeRows(''), []);
    assert.deepStrictEqual(parseClassChangeRows('<html>not the real shape</html>'), []);
    assert.deepStrictEqual(parseClassChangeRows(null), []);
  });

  await test('parseRssItems extracts real dated entries in feed order', () => {
    const items = parseRssItems(SAMPLE_RSS);
    assert.strictEqual(items.length, 2);
    assert.strictEqual(items[0].title, 'December 4, 2026');
    assert.ok(items[0].description.includes('Battleplate of Glory'));
    assert.strictEqual(items[1].title, 'December 3, 2026');
  });

  await test('parseRssItems returns [] on empty/garbage input, never throws', () => {
    assert.deepStrictEqual(parseRssItems(''), []);
    assert.deepStrictEqual(parseRssItems('<rss></rss>'), []);
  });

  await test('fetchClassChanges returns parsed rows from a mocked HTTP response and caches them', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: true, text: async () => SAMPLE_CLASS_HTML });
    const cacheDir = tempCacheDir();
    try {
      const rows = await fetchClassChanges('priest', { forceRefresh: true, cacheDir });
      assert.strictEqual(rows.length, 3);
      // Second call with forceRefresh:false should read the cache, not hit "fetch" again.
      global.fetch = async () => { throw new Error('should not be called - cache should serve this'); };
      const cached = await fetchClassChanges('priest', { cacheDir });
      assert.strictEqual(cached.length, 3);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchClassChanges returns null (never throws) on a non-OK HTTP response', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: false, text: async () => '' });
    try {
      const result = await fetchClassChanges('priest', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchClassChanges returns null (never throws) on a network error', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('network down'); };
    try {
      const result = await fetchClassChanges('priest', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchRecentPatchNotes returns parsed RSS items from a mocked HTTP response', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: true, text: async () => SAMPLE_RSS });
    try {
      const items = await fetchRecentPatchNotes({ forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(items.length, 2);
    } finally {
      global.fetch = realFetch;
    }
  });

  console.log(`\n${passed} passed`);
}

main();
