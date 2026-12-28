'use strict';
// spotifyWebApi.js - search + remote playback control against the real Spotify Web API, using a
// per-player access token (see spotifyAuth.js's own header for the per-player-app design this
// depends on, which sidesteps the removed feature's shared-app user cap). Deliberately separate
// from spotifyAuth.js (token plumbing) and spotify.js (the OS-level window-title/media-key/local-
// URI-launch approach that needs no login at all) - this is the only file that ever calls
// Spotify's actual catalog/playback HTTP API.

const https = require('https');

const API_HOST = 'api.spotify.com';

function apiRequest(method, urlPath, { accessToken, body, httpsRequestFn = https.request } = {}) {
  return new Promise((resolve, reject) => {
    const bodyStr = body ? JSON.stringify(body) : null;
    const headers = { Authorization: `Bearer ${accessToken}` };
    if (bodyStr) {
      headers['Content-Type'] = 'application/json';
      headers['Content-Length'] = Buffer.byteLength(bodyStr);
    }
    const req = httpsRequestFn({ host: API_HOST, path: urlPath, method, headers }, (res) => {
      let data = '';
      res.on('data', (chunk) => { data += chunk; });
      res.on('end', () => {
        let parsed = null;
        if (data) { try { parsed = JSON.parse(data); } catch (err) { /* some endpoints return no body */ } }
        resolve({ statusCode: res.statusCode, body: parsed });
      });
    });
    req.on('error', reject);
    if (bodyStr) req.write(bodyStr);
    req.end();
  });
}

// Returns { ok: true, trackId, trackName, artistName, uri } for the best match, or
// { ok: false, error } if nothing was found or the call failed.
async function searchTrack(query, { accessToken, httpsRequestFn } = {}) {
  if (typeof query !== 'string' || query.trim() === '') return { ok: false, error: 'empty search query' };
  const urlPath = `/v1/search?type=track&limit=1&q=${encodeURIComponent(query)}`;
  const res = await apiRequest('GET', urlPath, { accessToken, httpsRequestFn });
  if (res.statusCode !== 200 || !res.body) {
    return { ok: false, error: `search failed (HTTP ${res.statusCode})` };
  }
  const item = res.body.tracks && Array.isArray(res.body.tracks.items) && res.body.tracks.items[0];
  if (!item) return { ok: false, error: 'no matching track found' };
  return {
    ok: true,
    trackId: item.id,
    trackName: item.name,
    artistName: Array.isArray(item.artists) && item.artists[0] ? item.artists[0].name : null,
    uri: item.uri,
  };
}

// Tries to start playback of `trackUri` on the player's currently active device. Spotify
// restricts this specific endpoint to PREMIUM accounts (confirmed in their own docs) and requires
// an already-active device (the app open and playing/recently used SOMEWHERE) - both failure modes
// return ok:false with an honest reason rather than guessing, so the caller can fall back to the
// local URI-launch approach (spotify.js's launchTrackUri) instead of claiming a result this call
// never actually achieved.
async function playTrackUri(trackUri, { accessToken, httpsRequestFn } = {}) {
  if (typeof trackUri !== 'string' || trackUri === '') return { ok: false, error: 'no track to play' };
  const res = await apiRequest('PUT', '/v1/me/player/play', {
    accessToken, body: { uris: [trackUri] }, httpsRequestFn,
  });
  // Spotify returns 204 No Content on success - never a JSON body either way.
  if (res.statusCode === 204) return { ok: true };
  if (res.statusCode === 403) return { ok: false, error: 'Spotify Premium is required for remote playback control' };
  if (res.statusCode === 404) return { ok: false, error: 'no active Spotify device found' };
  return { ok: false, error: `playback request failed (HTTP ${res.statusCode})` };
}

module.exports = { searchTrack, playTrackUri };
