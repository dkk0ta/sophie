'use strict';
// spotifyAuth.js - OAuth authorization-code exchange/refresh for each player's OWN Spotify
// Developer app (installer/spotifyLogin.js is the one-time interactive login; this module is the
// reusable token-exchange logic both that script and the bridge's own runtime token refresh share).
//
// Per-player API key design: the Spotify Web API's default/dev-mode user cap applies PER APP,
// not globally, so a shared single app would hit that cap quickly. Each player registering their
// OWN app and only ever authenticating THEMSELVES against it trivially stays under any per-app
// cap, since it only ever has one user.
//
// Same injectable-HTTP convention as installer/ollamaSetup.js's httpsGetFn, so no test here ever
// makes a real network call.

const https = require('https');

const TOKEN_HOST = 'accounts.spotify.com';
const TOKEN_PATH = '/api/token';

function postForm(host, urlPath, formBody, extraHeaders, httpsRequestFn = https.request) {
  return new Promise((resolve, reject) => {
    const req = httpsRequestFn({
      host,
      path: urlPath,
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Content-Length': Buffer.byteLength(formBody),
        ...extraHeaders,
      },
    }, (res) => {
      let data = '';
      res.on('data', (chunk) => { data += chunk; });
      res.on('end', () => {
        let parsed = null;
        try { parsed = JSON.parse(data); } catch (err) { /* leave null, caller sees raw */ }
        resolve({ statusCode: res.statusCode, body: parsed, raw: data });
      });
    });
    req.on('error', reject);
    req.write(formBody);
    req.end();
  });
}

function basicAuthHeader(clientId, clientSecret) {
  return 'Basic ' + Buffer.from(`${clientId}:${clientSecret}`).toString('base64');
}

// Exchanges a one-time authorization `code` (from the redirect callback) for an access token +
// refresh token. Returns { ok: true, accessToken, refreshToken, expiresIn } or { ok: false, error }.
async function exchangeCodeForTokens({ code, clientId, clientSecret, redirectUri, httpsRequestFn } = {}) {
  const body = `grant_type=authorization_code&code=${encodeURIComponent(code)}`
    + `&redirect_uri=${encodeURIComponent(redirectUri)}`;
  const res = await postForm(TOKEN_HOST, TOKEN_PATH, body,
    { Authorization: basicAuthHeader(clientId, clientSecret) }, httpsRequestFn);
  if (res.statusCode !== 200 || !res.body || !res.body.access_token) {
    return { ok: false, error: (res.body && (res.body.error_description || res.body.error)) || `HTTP ${res.statusCode}` };
  }
  return {
    ok: true,
    accessToken: res.body.access_token,
    refreshToken: res.body.refresh_token || null,
    expiresIn: res.body.expires_in || 3600,
  };
}

// Exchanges a stored refresh token for a fresh access token - Spotify's refresh tokens are
// long-lived (don't expire from normal use), access tokens are ~1 hour.
async function refreshAccessToken({ refreshToken, clientId, clientSecret, httpsRequestFn } = {}) {
  const body = `grant_type=refresh_token&refresh_token=${encodeURIComponent(refreshToken)}`;
  const res = await postForm(TOKEN_HOST, TOKEN_PATH, body,
    { Authorization: basicAuthHeader(clientId, clientSecret) }, httpsRequestFn);
  if (res.statusCode !== 200 || !res.body || !res.body.access_token) {
    return { ok: false, error: (res.body && (res.body.error_description || res.body.error)) || `HTTP ${res.statusCode}` };
  }
  return {
    ok: true,
    accessToken: res.body.access_token,
    // Spotify's refresh response sometimes omits a new refresh_token (meaning the old one is still
    // valid) - only overwrite the stored one if a new one was actually issued.
    refreshToken: res.body.refresh_token || refreshToken,
    expiresIn: res.body.expires_in || 3600,
  };
}

// user-modify-playback-state: needed to actually start playback remotely (Premium-only endpoint).
// user-read-playback-state: needed to check for an active device before trying to play.
const AUTH_SCOPES = ['user-modify-playback-state', 'user-read-playback-state'];

function buildAuthorizeUrl({ clientId, redirectUri, scopes = AUTH_SCOPES, state }) {
  const params = new URLSearchParams({
    client_id: clientId,
    response_type: 'code',
    redirect_uri: redirectUri,
    scope: scopes.join(' '),
  });
  if (state) params.set('state', state);
  return `https://accounts.spotify.com/authorize?${params.toString()}`;
}

module.exports = {
  exchangeCodeForTokens, refreshAccessToken, buildAuthorizeUrl, AUTH_SCOPES, postForm, basicAuthHeader,
};
