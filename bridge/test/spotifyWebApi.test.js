'use strict';
const assert = require('assert');
const { EventEmitter } = require('events');
const { searchTrack, playTrackUri } = require('../src/spotifyWebApi');

let passed = 0;
function test(name, fn) {
  try { fn(); console.log(`PASS: ${name}`); passed++; }
  catch (err) { console.error(`FAIL: ${name}\n  ${err.message}`); process.exitCode = 1; }
}
async function asyncTest(name, fn) {
  try { await fn(); console.log(`PASS: ${name}`); passed++; }
  catch (err) { console.error(`FAIL: ${name}\n  ${err.message}`); process.exitCode = 1; }
}

// Mirrors spotifyAuth.test.js's fake https.request - simulates the (options, callback) shape with
// a fake req (write/end/on('error')) and fake res (on('data')/on('end') + statusCode).
function fakeHttpsRequestFn({ statusCode, jsonBody, raw, errorInstead, captureOptions } = {}) {
  return (options, callback) => {
    if (captureOptions) captureOptions(options);
    const req = new EventEmitter();
    req.write = () => {};
    req.end = () => {
      if (errorInstead) { req.emit('error', errorInstead); return; }
      const res = new EventEmitter();
      res.statusCode = statusCode;
      callback(res);
      const body = raw !== undefined ? raw : (jsonBody !== undefined ? JSON.stringify(jsonBody) : '');
      if (body) res.emit('data', body);
      res.emit('end');
    };
    return req;
  };
}

(async () => {
  await asyncTest('searchTrack returns the first match on a 200', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({
      statusCode: 200,
      jsonBody: { tracks: { items: [{ id: 'abc123', name: 'Song Name', uri: 'spotify:track:abc123', artists: [{ name: 'Artist Name' }] }] } },
    });
    const res = await searchTrack('Song Name Artist Name', { accessToken: 'TOK', httpsRequestFn });
    assert.strictEqual(res.ok, true);
    assert.strictEqual(res.trackId, 'abc123');
    assert.strictEqual(res.artistName, 'Artist Name');
    assert.strictEqual(res.uri, 'spotify:track:abc123');
  });

  await asyncTest('searchTrack reports honestly when nothing matches', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({ statusCode: 200, jsonBody: { tracks: { items: [] } } });
    const res = await searchTrack('nonsense query', { accessToken: 'TOK', httpsRequestFn });
    assert.strictEqual(res.ok, false);
    assert.ok(res.error.includes('no matching track'));
  });

  await asyncTest('searchTrack sends the query URL-encoded with Bearer auth', async () => {
    let seenOptions = null;
    const httpsRequestFn = fakeHttpsRequestFn({
      statusCode: 200,
      jsonBody: { tracks: { items: [] } },
      captureOptions: (opts) => { seenOptions = opts; },
    });
    await searchTrack('some song', { accessToken: 'MYTOKEN', httpsRequestFn });
    assert.ok(seenOptions.path.includes(encodeURIComponent('some song')));
    assert.strictEqual(seenOptions.headers.Authorization, 'Bearer MYTOKEN');
  });

  await asyncTest('playTrackUri reports success on a 204', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({ statusCode: 204, raw: '' });
    const res = await playTrackUri('spotify:track:abc123', { accessToken: 'TOK', httpsRequestFn });
    assert.strictEqual(res.ok, true);
  });

  await asyncTest('playTrackUri reports Premium requirement on a 403, not a generic error', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({ statusCode: 403, raw: '' });
    const res = await playTrackUri('spotify:track:abc123', { accessToken: 'TOK', httpsRequestFn });
    assert.strictEqual(res.ok, false);
    assert.ok(res.error.includes('Premium'));
  });

  await asyncTest('playTrackUri reports no active device on a 404', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({ statusCode: 404, raw: '' });
    const res = await playTrackUri('spotify:track:abc123', { accessToken: 'TOK', httpsRequestFn });
    assert.strictEqual(res.ok, false);
    assert.ok(res.error.includes('no active'));
  });

  console.log(`\n${passed} passed`);
  process.exit(process.exitCode || 0);
})();
