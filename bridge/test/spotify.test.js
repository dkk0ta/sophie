'use strict';
// spotify.test.js -- covers the fun "now playing"/media-key control flavor feature added
// 2026-12-04 (src/spotify.js). Uses a fake `execFileFn` (same injectable-exec convention as
// wowProcessWatch.js) so these never need a real Spotify process or to actually send OS-level key
// events - no real `powershell.exe`/`Add-Type`/`keybd_event` call happens in this test file.

const assert = require('assert');
const { getNowPlaying, controlPlayback, launchTrackUri, IDLE_TITLE_RE } = require('../src/spotify');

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

// Mimics child_process.execFile's own callback shape: (file, args, opts, callback).
function fakeExecFile(stdout, err = null) {
  return (_file, _args, _opts, callback) => callback(err, stdout);
}

// Captures the exact script text every call sent, instead of answering it - used by the
// UTF-8-encoding regression test below, which only cares WHAT was sent to PowerShell, not what it
// answers back.
function capturingExecFile(capturedScripts) {
  return (_file, args, opts, callback) => {
    capturedScripts.push(args[args.length - 1]);
    callback(null, '');
  };
}

async function main() {
  await test('getNowPlaying parses a real "Artist - Track" window title into both parts', async () => {
    const result = await getNowPlaying({ execFileFn: fakeExecFile('Daft Punk - One More Time') });
    assert.deepStrictEqual(result, { artist: 'Daft Punk', track: 'One More Time', raw: 'Daft Punk - One More Time' });
  });

  await test('getNowPlaying returns null (honest "nothing to report") when Spotify is idle/paused', async () => {
    const result = await getNowPlaying({ execFileFn: fakeExecFile('Spotify Premium') });
    assert.strictEqual(result, null);
  });

  await test('getNowPlaying returns null when Spotify is not running at all (empty title)', async () => {
    const result = await getNowPlaying({ execFileFn: fakeExecFile('') });
    assert.strictEqual(result, null);
  });

  await test('getNowPlaying returns null, never throws, if the PowerShell call itself fails', async () => {
    const result = await getNowPlaying({ execFileFn: fakeExecFile(null, new Error('boom')) });
    assert.strictEqual(result, null);
  });

  await test('getNowPlaying degrades to the raw title (no crash) for a title with no " - " separator at all', async () => {
    const result = await getNowPlaying({ execFileFn: fakeExecFile('Spotify') }); // matches IDLE_TITLE_RE already, but test a genuinely odd one too
    assert.strictEqual(result, null);
    const oddTitle = await getNowPlaying({ execFileFn: fakeExecFile('SomeWeirdTitleWithNoSeparator') });
    assert.deepStrictEqual(oddTitle, { artist: null, track: 'SomeWeirdTitleWithNoSeparator', raw: 'SomeWeirdTitleWithNoSeparator' });
  });

  await test('IDLE_TITLE_RE matches the real idle title variants Spotify actually uses', () => {
    assert.ok(IDLE_TITLE_RE.test('Spotify'));
    assert.ok(IDLE_TITLE_RE.test('Spotify Free'));
    assert.ok(IDLE_TITLE_RE.test('Spotify Premium'));
    assert.ok(!IDLE_TITLE_RE.test('Daft Punk - One More Time'));
  });

  await test('controlPlayback returns true when the OS-level call completes without error, for every real action', async () => {
    assert.strictEqual(await controlPlayback('playpause', { execFileFn: fakeExecFile('') }), true);
    assert.strictEqual(await controlPlayback('next', { execFileFn: fakeExecFile('') }), true);
    assert.strictEqual(await controlPlayback('previous', { execFileFn: fakeExecFile('') }), true);
  });

  await test('controlPlayback returns false (never throws) if the OS-level call itself fails', async () => {
    const result = await controlPlayback('playpause', { execFileFn: fakeExecFile(null, new Error('boom')) });
    assert.strictEqual(result, false);
  });

  // a real Japanese track title ("丸ノ内サディスティック" by
  // Sheena Ringo) came back as literal "?" characters - reproduced directly via a bare PowerShell
  // call (not assumed): PowerShell's own default output encoding can't represent non-ASCII
  // characters at all, replacing them with "?" before Node ever receives the bytes. Confirmed live
  // that forcing `[Console]::OutputEncoding` to UTF-8 as the first statement of every script fixes
  // this end to end (a real `node -e` round-trip test against the real string, before/after).
  await test('REGRESSION (2026-12-04): every PowerShell call forces UTF-8 output encoding first, so non-ASCII track/artist names survive', async () => {
    const capturedNowPlaying = [];
    await getNowPlaying({ execFileFn: capturingExecFile(capturedNowPlaying) });
    assert.ok(capturedNowPlaying[0].startsWith('[Console]::OutputEncoding = [System.Text.Encoding]::UTF8;'));

    const capturedControl = [];
    await controlPlayback('playpause', { execFileFn: capturingExecFile(capturedControl) });
    assert.ok(capturedControl[0].startsWith('[Console]::OutputEncoding = [System.Text.Encoding]::UTF8;'));
  });

  // "play spotify" played then instantly stopped again -
  // confirmed via research that media keys need KEYEVENTF_EXTENDEDKEY (0x0001) set on BOTH the
  // key-down and key-up events; this code used to send flags 0/2 (missing the extended-key bit
  // entirely), which this test would have caught.
  await test('REGRESSION (2026-12-05): controlPlayback sets KEYEVENTF_EXTENDEDKEY on both the key-down and key-up events', async () => {
    const captured = [];
    await controlPlayback('playpause', { execFileFn: capturingExecFile(captured) });
    const script = captured[0];
    assert.ok(/keybd_event\(\d+,\s*0,\s*1,/.test(script), `key-down must carry flag 1 (KEYEVENTF_EXTENDEDKEY), got: ${script}`);
    assert.ok(/keybd_event\(\d+,\s*0,\s*3,/.test(script), `key-up must carry flag 3 (EXTENDEDKEY|KEYUP), got: ${script}`);
  });

  await test('controlPlayback returns false for an unrecognized action, without ever calling execFile', async () => {
    let called = false;
    const result = await controlPlayback('shuffle', { execFileFn: () => { called = true; } });
    assert.strictEqual(result, false);
    assert.strictEqual(called, false, 'an unrecognized action must never reach a real OS-level call');
  });

  await test('launchTrackUri launches spotify:track:<id> for a valid Spotify track id', async () => {
    const captured = [];
    const result = await launchTrackUri('6rqhFgbbKwnb9MLmUQDhG6', { execFileFn: capturingExecFile(captured) });
    assert.strictEqual(result, true);
    assert.ok(captured[0].includes('Start-Process "spotify:track:6rqhFgbbKwnb9MLmUQDhG6"'));
  });

  await test('launchTrackUri refuses a malformed id without ever calling execFile (injection guard)', async () => {
    let called = false;
    const result = await launchTrackUri('abc"; Remove-Item C:\\; "', { execFileFn: () => { called = true; } });
    assert.strictEqual(result, false);
    assert.strictEqual(called, false, 'a malformed track id must never reach a real OS-level call');
  });

  await test('launchTrackUri returns false (never throws) if the OS-level call itself fails', async () => {
    const result = await launchTrackUri('6rqhFgbbKwnb9MLmUQDhG6', { execFileFn: fakeExecFile(null, new Error('boom')) });
    assert.strictEqual(result, false);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
    process.exit(1);
  }
}

main();
