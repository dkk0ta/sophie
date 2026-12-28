'use strict';
// spotifyAuth.test.js -- unit coverage for the OAuth exchange/refresh logic behind the per-player
// Spotify Web API integration. Spotify's shared-app 5-user cap applies per-app, not globally, so
// each player authenticating against their OWN Spotify Developer app never hits it. No real
// network call is ever made;
// httpsRequestFn is faked with a minimal EventEmitter-based req/res pair, same DI convention as
// installer/ollamaSetup.js's httpsGetFn tests.

const assert = require('assert');
const { EventEmitter } = require('events');
const {
  exchangeCodeForTokens, refreshAccessToken, buildAuthorizeUrl, basicAuthHeader,
} = require('../src/spotifyAuth');

let passed = 0;
function test(name, fn) {
  const result = fn();
  return Promise.resolve(result).then(() => {
    passed++;
    console.log(`ok   - ${name}`);
  }).catch((err) => {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  });
}

// Fakes https.request(options, callback): captures the written body/headers for assertions and
// lets the test script a canned JSON response (status + body).
function fakeHttpsRequestFn({ statusCode, jsonBody, errorInstead } = {}) {
  const calls = [];
  const fn = (options, callback) => {
    const req = new EventEmitter();
    req.write = (chunk) => { req._written = (req._written || '') + chunk; };
    req.end = () => {
      calls.push({ options, body: req._written });
      if (errorInstead) {
        req.emit('error', new Error('simulated network failure'));
        return;
      }
      const res = new EventEmitter();
      res.statusCode = statusCode;
      callback(res);
      res.emit('data', Buffer.from(JSON.stringify(jsonBody)));
      res.emit('end');
    };
    return req;
  };
  fn.calls = calls;
  return fn;
}

async function main() {
  await test('exchangeCodeForTokens: a successful response returns access+refresh tokens', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({
      statusCode: 200,
      jsonBody: { access_token: 'AT123', refresh_token: 'RT456', expires_in: 3600 },
    });
    const result = await exchangeCodeForTokens({
      code: 'AUTHCODE', clientId: 'cid', clientSecret: 'secret',
      redirectUri: 'http://127.0.0.1:8732/callback', httpsRequestFn,
    });
    assert.strictEqual(result.ok, true);
    assert.strictEqual(result.accessToken, 'AT123');
    assert.strictEqual(result.refreshToken, 'RT456');
    assert.strictEqual(result.expiresIn, 3600);
    // Real request shape sanity check - the auth code and redirect URI must actually be sent.
    assert.ok(httpsRequestFn.calls[0].body.includes('code=AUTHCODE'));
    assert.ok(httpsRequestFn.calls[0].body.includes(encodeURIComponent('http://127.0.0.1:8732/callback')));
    assert.ok(httpsRequestFn.calls[0].options.headers.Authorization.startsWith('Basic '));
  });

  await test('exchangeCodeForTokens: an error response is reported honestly, not thrown or silently swallowed', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({
      statusCode: 400,
      jsonBody: { error: 'invalid_grant', error_description: 'Authorization code expired' },
    });
    const result = await exchangeCodeForTokens({
      code: 'STALE', clientId: 'cid', clientSecret: 'secret',
      redirectUri: 'http://127.0.0.1:8732/callback', httpsRequestFn,
    });
    assert.strictEqual(result.ok, false);
    assert.ok(result.error.includes('expired'));
  });

  await test('refreshAccessToken: returns a fresh access token and keeps the old refresh token if none was reissued', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({
      statusCode: 200,
      jsonBody: { access_token: 'NEWAT', expires_in: 3600 }, // no refresh_token in this response
    });
    const result = await refreshAccessToken({
      refreshToken: 'OLDRT', clientId: 'cid', clientSecret: 'secret', httpsRequestFn,
    });
    assert.strictEqual(result.ok, true);
    assert.strictEqual(result.accessToken, 'NEWAT');
    assert.strictEqual(result.refreshToken, 'OLDRT', 'must keep the original refresh token when Spotify does not issue a new one');
  });

  await test('refreshAccessToken: a network-level failure is reported, never throws uncaught', async () => {
    const httpsRequestFn = fakeHttpsRequestFn({ errorInstead: true });
    await assert.rejects(
      refreshAccessToken({ refreshToken: 'RT', clientId: 'cid', clientSecret: 'secret', httpsRequestFn }),
    );
  });

  await test('buildAuthorizeUrl includes the real client id, redirect uri and both required scopes', () => {
    const url = buildAuthorizeUrl({ clientId: 'cid123', redirectUri: 'http://127.0.0.1:8732/callback' });
    assert.ok(url.startsWith('https://accounts.spotify.com/authorize?'));
    assert.ok(url.includes('client_id=cid123'));
    assert.ok(url.includes(encodeURIComponent('http://127.0.0.1:8732/callback')));
    assert.ok(url.includes('user-modify-playback-state'));
    assert.ok(url.includes('user-read-playback-state'));
  });

  await test('basicAuthHeader base64-encodes "clientId:clientSecret" correctly', () => {
    const header = basicAuthHeader('abc', 'xyz');
    const decoded = Buffer.from(header.replace('Basic ', ''), 'base64').toString('utf8');
    assert.strictEqual(decoded, 'abc:xyz');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
