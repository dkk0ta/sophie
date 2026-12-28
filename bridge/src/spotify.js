'use strict';
// Sophie (Qwen build) - a fun, low-stakes flavor feature: read what's playing in the desktop
// Spotify app, and send it play/pause/next/previous, from the bridge (an OS-level process) rather
// than WoW's own Lua sandbox, which has no way to reach another application at all.
//
// Deliberately the CHEAP route, not the Spotify Web API: no OAuth, no stored credentials, no new
// secret-management surface in a bridge that currently has none at all. Two real OS-level tricks,
// both well-established and needing nothing but what Windows itself already exposes:
//   - "now playing": Spotify's own desktop window title becomes "Artist - Track" while something
//     is playing (a long-standing, widely used trick - no API call, just reading a window title).
//     When paused/idle, the title is just "Spotify Free"/"Spotify Premium"/"Spotify".
//   - control: Windows' global media keys (VK_MEDIA_PLAY_PAUSE/NEXT_TRACK/PREV_TRACK) are routed
//     by the OS to whatever app holds the active media session, the same as a real keyboard's
//     media keys - no need for Spotify to even be the focused window.
//
// Same injectable-exec convention as wowProcessWatch.js, so tests never need a real Spotify
// process or to actually send OS-level key events.

const { execFile } = require('child_process');

const SPOTIFY_PROCESS_NAME = 'Spotify';
// Confirmed convention (Spotify's own desktop client, not the Web API): idle/paused title is just
// the app name, with or without a tier suffix - never contains " - " in that state, which is what
// distinguishes it from a real "Artist - Track" title below.
const IDLE_TITLE_RE = /^spotify(\s+(free|premium))?$/i;

const MEDIA_KEY_VK_CODES = {
  playpause: 0xB3,
  next: 0xB0,
  previous: 0xB1,
};

// a real Japanese track title ("丸ノ内サディスティック" by Sheena
// Ringo) came back as literal "?" characters in the bubble. Confirmed live (reproduced directly
// via a bare PowerShell call, not assumed): PowerShell's default output encoding on this system
// can't represent non-ASCII characters at all, so it silently replaces them with "?" BEFORE Node
// ever receives the bytes - this isn't a Node-side decode problem, the data is already lost by the
// time it leaves PowerShell. Fixed by forcing `[Console]::OutputEncoding` to real UTF-8 as the
// very first thing every script here runs, confirmed live to actually preserve the real characters
// end to end (`node -e` round-trip test against a real Japanese string, before and after).
function runPowerShell(script, execFileFn, timeoutMs) {
  const utf8Script = '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; ' + script;
  return new Promise((resolve) => {
    execFileFn(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', utf8Script],
      { timeout: timeoutMs, windowsHide: true, encoding: 'utf8' },
      (err, stdout) => {
        if (err) { resolve(null); return; }
        resolve(typeof stdout === 'string' ? stdout.trim() : null);
      },
    );
  });
}

// Returns null if Spotify isn't running, or isn't actively playing anything (both treated the
// same way here - an honest "nothing to report" rather than guessing). Otherwise
// { artist, track, raw }. Multiple Spotify.exe processes are normal (helper processes) - only the
// one with a real, non-empty, non-idle window title is the main window.
async function getNowPlaying({ execFileFn = execFile, timeoutMs = 5000 } = {}) {
  const script = `(Get-Process -Name ${SPOTIFY_PROCESS_NAME} -ErrorAction SilentlyContinue | `
    + "Where-Object { $_.MainWindowTitle -ne '' } | Select-Object -First 1 -ExpandProperty MainWindowTitle)";
  const title = await runPowerShell(script, execFileFn, timeoutMs);
  if (!title || IDLE_TITLE_RE.test(title)) return null;
  const separatorIndex = title.indexOf(' - ');
  if (separatorIndex === -1) return { artist: null, track: title, raw: title };
  return {
    artist: title.slice(0, separatorIndex),
    track: title.slice(separatorIndex + 3),
    raw: title,
  };
}

// "play spotify" played the song then instantly stopped it again
// - confirmed via research (not guessed) that media keys (Play/Pause, Next, Previous) are real
// Win32 "extended" keys, and keybd_event calls for them need KEYEVENTF_EXTENDEDKEY (0x0001) set on
// BOTH the key-down and key-up events, alongside KEYEVENTF_KEYUP (0x0002) on the up event - this
// code was sending flags 0/2 (missing the extended-key bit entirely on both), which can make the
// OS/the receiving app process the simulated press inconsistently, matching the exact
// play-then-immediately-pause symptom reported live.
const KEYEVENTF_EXTENDEDKEY = 0x0001;
const KEYEVENTF_KEYUP = 0x0002;

// `action` is one of 'playpause' | 'next' | 'previous'. Returns true only if the OS-level call
// itself completed without error - this can't actually confirm Spotify was the app that received
// it (the OS routes media keys to whichever app holds the active media session, not necessarily
// Spotify), so callers should phrase a success message accordingly (see main.js's own wording).
async function controlPlayback(action, { execFileFn = execFile, timeoutMs = 5000 } = {}) {
  const vkCode = MEDIA_KEY_VK_CODES[action];
  if (!vkCode) return false;
  const script = 'Add-Type -TypeDefinition \'using System;using System.Runtime.InteropServices;'
    + 'public class SophieMediaKey{[DllImport("user32.dll")]public static extern void keybd_event'
    + '(byte b,byte s,uint f,UIntPtr e);}\'; '
    + `[SophieMediaKey]::keybd_event(${vkCode},0,${KEYEVENTF_EXTENDEDKEY},[UIntPtr]::Zero); `
    + 'Start-Sleep -Milliseconds 50; '
    + `[SophieMediaKey]::keybd_event(${vkCode},0,${KEYEVENTF_EXTENDEDKEY | KEYEVENTF_KEYUP},[UIntPtr]::Zero)`;
  const result = await runPowerShell(script, execFileFn, timeoutMs);
  return result !== null;
}

// launches Spotify's own "open this track" URI locally (works exactly like
// clicking a spotify: link) - the FALLBACK play path for "play a shared song" (see
// spotifyWebApi.js's playTrackUri, the Web API's own direct remote-play call), used when that
// call isn't available (Free account, no active device) or fails for any other reason. Needs no
// API key/login itself - just tells Windows to open the URI; Spotify (if installed) picks it up.
// trackId is validated against Spotify's own documented ID format (22 base62 characters) before
// ever being interpolated into the PowerShell script - it always comes from spotifyWebApi.js's
// own search results, but never trust an external API response enough to skip that check.
const SPOTIFY_TRACK_ID_RE = /^[A-Za-z0-9]{22}$/;

async function launchTrackUri(trackId, { execFileFn = execFile, timeoutMs = 5000 } = {}) {
  if (typeof trackId !== 'string' || !SPOTIFY_TRACK_ID_RE.test(trackId)) return false;
  const script = `Start-Process "spotify:track:${trackId}"`;
  const result = await runPowerShell(script, execFileFn, timeoutMs);
  return result !== null;
}

module.exports = {
  getNowPlaying, controlPlayback, launchTrackUri, IDLE_TITLE_RE, MEDIA_KEY_VK_CODES, SPOTIFY_TRACK_ID_RE,
};
