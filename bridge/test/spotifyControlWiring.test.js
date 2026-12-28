'use strict';
// spotifyControlWiring.test.js -- covers main.js's own handleSpotifyControl: the exact-control-
// string convention (same as handleHistoryControl) that lets SpotifyControl.lua ask for "now
// playing," play/pause/next/previous, or share, intercepted BEFORE grounding/the LLM. Uses a fake
// execFileFn (forwarded through to spotify.js) so this never shells out to a real
// `powershell.exe` call.
//
// REMOVED 2026-12-05, RE-ADDED 2026-12-14: a real Spotify Web API (OAuth, search, remote play)
// was briefly built and tested here, then pulled back out over a shared-app 5-user cap. Re-added
// under a per-player-own-app design (see main.js's own header comment above handlePlaySharedTrack)
// - this file's own "playshared" tests below cover just the marker-routing/fallback logic, using
// fake httpsRequestFn/execFileFn/loadConfigFn so nothing here ever makes a real HTTPS call, shells
// out to `powershell.exe`, or touches the real config.json on disk.

const assert = require('assert');
const { EventEmitter } = require('events');
const { handleSpotifyControl } = require('../src/main');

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

function fakeExecFile(stdout, err = null) {
  return (_file, _args, _opts, callback) => callback(err, stdout);
}

async function main() {
  await test('an ordinary question (no control marker) returns null without ever touching execFile', async () => {
    let called = false;
    const result = await handleSpotifyControl('what class am I', { execFileFn: () => { called = true; } });
    assert.strictEqual(result, null);
    assert.strictEqual(called, false);
  });

  await test('"[[sophiespotify:nowplaying]]" reports the real track/artist off the window title', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:nowplaying]]', {
      execFileFn: fakeExecFile('Daft Punk - One More Time'),
    });
    assert.strictEqual(result, 'Right now: "One More Time" by Daft Punk.');
  });

  await test('"[[sophiespotify:nowplaying]]" is honest when nothing is playing, never invents a track', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:nowplaying]]', {
      execFileFn: fakeExecFile('Spotify Premium'),
    });
    assert.strictEqual(result, "Nothing's playing on Spotify right now, as far as I can tell.");
  });

  await test('"[[sophiespotify:share:Name-Realm]]" wraps the real track in a SOPHIE_SHARE marker carrying the recipient name', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:share:Bob-Realm]]', {
      execFileFn: fakeExecFile('Daft Punk - One More Time'),
    });
    assert.strictEqual(result, '[[SOPHIE_SHARE name="Bob-Realm"]]Right now: "One More Time" by Daft Punk.');
  });

  await test('a share request with nothing playing never wraps a marker - there is nothing real to deliver', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:share:Bob-Realm]]', {
      execFileFn: fakeExecFile('Spotify Premium'),
    });
    assert.strictEqual(result, "Nothing's playing on Spotify right now, so there's nothing to share.");
  });

  await test('a two-word character name survives intact in the share marker (Forever allows two-word names)', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:share:Jean Luc-Realm]]', {
      execFileFn: fakeExecFile('Daft Punk - One More Time'),
    });
    assert.strictEqual(result, '[[SOPHIE_SHARE name="Jean Luc-Realm"]]Right now: "One More Time" by Daft Punk.');
  });

  await test('REAL BUG FOUND BY CODEX REVIEW 2026-12-05: "[[sophiespotify:playpause]]" reports only what was sent, never a result the bridge can\'t verify', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:playpause]]', { execFileFn: fakeExecFile('') });
    assert.strictEqual(result, 'Sent play/pause to Windows media controls.');
  });

  await test('"[[sophiespotify:next]]"/"[[sophiespotify:previous]]" each report only what was sent', async () => {
    assert.strictEqual(
      await handleSpotifyControl('[[sophiespotify:next]]', { execFileFn: fakeExecFile('') }),
      'Sent next-track to Windows media controls.',
    );
    assert.strictEqual(
      await handleSpotifyControl('[[sophiespotify:previous]]', { execFileFn: fakeExecFile('') }),
      'Sent previous-track to Windows media controls.',
    );
  });

  await test('a control command degrades honestly (never throws) if the OS-level call itself fails', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:playpause]]', {
      execFileFn: fakeExecFile(null, new Error('boom')),
    });
    assert.strictEqual(result, "Couldn't reach the media controls just now.");
  });

  // Mirrors spotifyAuth.test.js/spotifyWebApi.test.js's fake https.request.
  function fakeHttpsRequestFn(responses) {
    let call = 0;
    return (options, callback) => {
      const resSpec = responses[Math.min(call, responses.length - 1)];
      call++;
      const req = new EventEmitter();
      req.write = () => {};
      req.end = () => {
        const res = new EventEmitter();
        res.statusCode = resSpec.statusCode;
        callback(res);
        const body = resSpec.raw !== undefined ? resSpec.raw : JSON.stringify(resSpec.jsonBody || {});
        if (body) res.emit('data', body);
        res.emit('end');
      };
      return req;
    };
  }
  const CREDS_CONFIG = () => ({ spotify: { clientId: 'CID', clientSecret: 'SECRET', refreshToken: 'REFRESH' } });

  await test('"[[sophiespotify:playshared:...]]" is honest when Spotify login was never set up on this machine', async () => {
    const result = await handleSpotifyControl('[[sophiespotify:playshared:Right now: "One More Time" by Daft Punk.]]', {
      loadConfigFn: () => ({ spotify: {} }),
    });
    assert.ok(result.includes("hasn't been set up"));
  });

  await test('"[[sophiespotify:playshared:...]]" plays the real track via the Web API when it can', async () => {
    const httpsRequestFn = fakeHttpsRequestFn([
      { statusCode: 200, jsonBody: { access_token: 'ACCESS', expires_in: 3600 } }, // refresh
      { statusCode: 200, jsonBody: { tracks: { items: [{ id: 'abc123', name: 'One More Time', uri: 'spotify:track:abc123', artists: [{ name: 'Daft Punk' }] }] } } }, // search
      { statusCode: 204, raw: '' }, // play
    ]);
    const result = await handleSpotifyControl('[[sophiespotify:playshared:Right now: "One More Time" by Daft Punk.]]', {
      loadConfigFn: CREDS_CONFIG, httpsRequestFn,
    });
    assert.strictEqual(result, 'Started playing "One More Time" by Daft Punk on Spotify.');
  });

  await test('"[[sophiespotify:playshared:...]]" falls back to a local URI launch when the Web API play call fails', async () => {
    const httpsRequestFn = fakeHttpsRequestFn([
      { statusCode: 200, jsonBody: { access_token: 'ACCESS', expires_in: 3600 } }, // refresh
      { statusCode: 200, jsonBody: { tracks: { items: [{ id: 'abcdefghijklmnopqrstuv', name: 'One More Time', uri: 'spotify:track:abcdefghijklmnopqrstuv', artists: [{ name: 'Daft Punk' }] }] } } }, // search
      { statusCode: 403, raw: '' }, // play - no Premium
    ]);
    const launchCalls = [];
    const result = await handleSpotifyControl('[[sophiespotify:playshared:Right now: "One More Time" by Daft Punk.]]', {
      loadConfigFn: CREDS_CONFIG, httpsRequestFn,
      execFileFn: (_file, args, _opts, callback) => { launchCalls.push(args[args.length - 1]); callback(null, ''); },
    });
    assert.ok(result.includes('Opened "One More Time" by Daft Punk in Spotify'));
    assert.ok(launchCalls[0].includes('spotify:track:abcdefghijklmnopqrstuv'));
  });

  await test('"[[sophiespotify:playshared:...]]" is honest when nothing matches the search, never guesses a track', async () => {
    const httpsRequestFn = fakeHttpsRequestFn([
      { statusCode: 200, jsonBody: { access_token: 'ACCESS', expires_in: 3600 } }, // refresh
      { statusCode: 200, jsonBody: { tracks: { items: [] } } }, // search - nothing found
    ]);
    const result = await handleSpotifyControl('[[sophiespotify:playshared:Right now: "Some Obscure Track".]]', {
      loadConfigFn: CREDS_CONFIG, httpsRequestFn,
    });
    assert.ok(result.includes("Couldn't find"));
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
