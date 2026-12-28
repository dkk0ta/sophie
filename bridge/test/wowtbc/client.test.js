'use strict';
// Tests for wowtbc/client.js's disk cache and fetch wrapper. Run with `node test/wowtbc/client.test.js`.
// Every test passes its own temp `cacheDir` override (same dependency-injection convention as
// instanceLock.test.js's lockPath override) - never touches the real live
// %APPDATA%\Sophie\wowtbcCache, same real bug class this project already paid for once (see
// main.test.js's saveConfigFn injection comment: a test writing into the real location can
// silently corrupt the live bridge's own state).

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { fetchPageContext, cacheFilePath, CACHE_DIR } = require('../../src/wowtbc/client');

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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-wowtbc-test-'));
}

async function main() {
  await test('CACHE_DIR defaults under the real %APPDATA%\\Sophie (sanity check, not used by other tests here)', () => {
    assert.ok(CACHE_DIR.includes('Sophie'));
  });

  await test('cacheFilePath produces a filesystem-safe name for a real-shaped urlPath', () => {
    const p = cacheFilePath('warcraftforever/bis-list/fire-mage', 'C:\\fake');
    assert.ok(p.endsWith('.json'));
    assert.ok(!p.slice('C:\\fake'.length).includes('/')); // slashes must not survive into the filename
  });

  await test('fetchPageContext returns the real pageContext from a mocked HTTP response', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({
      ok: true,
      json: async () => ({ result: { pageContext: { hello: 'world' } } }),
    });
    try {
      const result = await fetchPageContext('fake/path/one', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.deepStrictEqual(result, { hello: 'world' });
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchPageContext returns null (never throws) on a non-OK HTTP response', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: false, json: async () => ({}) });
    try {
      const result = await fetchPageContext('fake/path/two', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchPageContext returns null on malformed JSON shape (no result.pageContext)', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => ({ ok: true, json: async () => ({ unexpected: true }) });
    try {
      const result = await fetchPageContext('fake/path/three', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('fetchPageContext returns null (never throws) when fetch itself rejects', async () => {
    const realFetch = global.fetch;
    global.fetch = async () => { throw new Error('network down'); };
    try {
      const result = await fetchPageContext('fake/path/four', { forceRefresh: true, cacheDir: tempCacheDir() });
      assert.strictEqual(result, null);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('REGRESSION: a second call within the TTL uses the disk cache, not a second network fetch', async () => {
    const realFetch = global.fetch;
    let callCount = 0;
    global.fetch = async () => {
      callCount++;
      return { ok: true, json: async () => ({ result: { pageContext: { callCount } } }) };
    };
    const cacheDir = tempCacheDir();
    try {
      const first = await fetchPageContext('fake/path/five', { forceRefresh: true, cacheDir });
      const second = await fetchPageContext('fake/path/five', { cacheDir }); // no forceRefresh - should hit cache
      assert.strictEqual(callCount, 1);
      assert.deepStrictEqual(first, second);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test('REGRESSION: a cache entry older than its ttlMs is treated as expired and refetched', async () => {
    const realFetch = global.fetch;
    let callCount = 0;
    global.fetch = async () => {
      callCount++;
      return { ok: true, json: async () => ({ result: { pageContext: { callCount } } }) };
    };
    const cacheDir = tempCacheDir();
    try {
      await fetchPageContext('fake/path/six', { forceRefresh: true, cacheDir });
      // ttlMs: 0 means "anything already on disk is immediately stale" - exercises the expiry
      // branch without needing a real sleep.
      await fetchPageContext('fake/path/six', { ttlMs: 0, cacheDir });
      assert.strictEqual(callCount, 2);
    } finally {
      global.fetch = realFetch;
    }
  });

  await test(
    'REAL INTEGRATION: a live fetch of a real wowtbc.gg page-data.json returns the real confirmed shape',
    async () => {
      const result = await fetchPageContext('warcraftforever/talent-calculator/mage', {
        forceRefresh: true, cacheDir: tempCacheDir(),
      });
      assert.ok(result, 'expected a real pageContext, got null - wowtbc.gg may be unreachable or restructured');
      assert.ok(Array.isArray(result.talentData), 'expected talentData array (confirmed live 2026-11-26)');
      assert.ok(result.talentData.length > 0);
    }
  );

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
