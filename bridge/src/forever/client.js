'use strict';
// Sophie (Qwen build) - foreverchanges.pro data client. foreverchanges.pro's /class/<name>
// pages are plain server-rendered HTML - the real talent/spell change rows are literal
// `<button class="v2-row v2-kind-X">...<strong>Name</strong>...<spell-text>...</spell-text>...
// <small>Category</small>` markup already in the first response body, no JS execution needed to
// see them (unlike the site's own /changes page, which paginates past the first ~13 entries via a
// client-side "Show more" button - deliberately NOT used here for that reason; the per-class pages
// have the same data without that problem).
//
// wowtbc.gg (the sibling grounding source) covers generic Classic/TBC knowledge; this module
// covers the opposite and narrower thing - what WoW: Forever itself changed vs Classic. The two
// are complementary, not competing: ground.js appends both when a question matches a known spec.
//
// Disk-cached under %APPDATA%\Sophie\foreverChangesCache\*.json with a TTL, same convention as
// wowtbc/client.js - a third-party fan site, not an API meant for polling.

const fs = require('fs');
const path = require('path');
const { CONFIG_DIR } = require('../config');

const CACHE_DIR = path.join(CONFIG_DIR, 'foreverChangesCache');
const DEFAULT_TTL_MS = 24 * 60 * 60 * 1000; // 24h - this data changes with server patches, not hourly
const FETCH_TIMEOUT_MS = 8000;

function cacheFilePath(key, cacheDir = CACHE_DIR) {
    // key is always one of this module's own known, hardcoded class/feed names - never
    // player-typed text - so a plain replace is enough to make it filesystem-safe.
    const safeName = key.replace(/[^a-z0-9]+/gi, '_').replace(/^_+|_+$/g, '');
    return path.join(cacheDir, safeName + '.json');
}

function readCache(key, ttlMs, cacheDir) {
    try {
        const raw = fs.readFileSync(cacheFilePath(key, cacheDir), 'utf8');
        const entry = JSON.parse(raw);
        if (typeof entry !== 'object' || entry === null || typeof entry.fetchedAt !== 'number') return null;
        if (Date.now() - entry.fetchedAt > ttlMs) return null;
        return entry.data;
    } catch {
        return null;
    }
}

function writeCache(key, data, cacheDir) {
    try {
        fs.mkdirSync(cacheDir, { recursive: true });
        fs.writeFileSync(cacheFilePath(key, cacheDir), JSON.stringify({ fetchedAt: Date.now(), data }));
    } catch {
        // A cache write failing should never break a real answer already in hand.
    }
}

function decodeEntities(s) {
    return s.replace(/&#x27;/g, "'").replace(/&amp;/g, '&').replace(/&quot;/g, '"')
        .replace(/&#x2F;/g, '/').replace(/<!--\s*-->/g, '');
}

function stripTags(s) {
    return decodeEntities(String(s).replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim();
}

// Parses every real "v2-row" change entry out of a /class/<name> page's raw HTML into
// { kind, name, cat, text } objects - confirmed live against the Priest page (92 real rows,
// including "Mind Flay": modified, "Talent · Shadow Magic", "63 instead of 75."). Returns [] on
// any unexpected shape rather than throwing - a site layout change should degrade this feature to
// "no grounding available," never crash a real question.
function parseClassChangeRows(html) {
    if (typeof html !== 'string' || html === '') return [];
    const rows = [];
    const rowRe = /<button class="v2-row\s+v2-kind-(\w+)"[^>]*>([\s\S]*?)<\/button>/g;
    let m;
    while ((m = rowRe.exec(html))) {
        const kind = m[1];
        const inner = m[2];
        const nameMatch = inner.match(/<strong>([\s\S]*?)<\/strong>/);
        const name = nameMatch ? stripTags(nameMatch[1]) : null;
        if (!name) continue;
        const smallMatch = inner.match(/<small>([\s\S]*?)<\/small>/);
        const cat = smallMatch ? stripTags(smallMatch[1]) : null;
        const texts = [...inner.matchAll(/<spell-text>([\s\S]*?)<\/spell-text>/g)].map((x) => stripTags(x[1]));
        rows.push({ kind, name, cat, text: texts.join(' ') });
    }
    return rows;
}

// Fetches https://foreverchanges.pro/class/<classSlug> and returns its parsed change rows.
// classSlug is always one of TALENT_CLASSES (see ../wowtbc/slugs.js, reused here - same 9 real
// class names) - never player-typed text.
async function fetchClassChanges(classSlug, {
    ttlMs = DEFAULT_TTL_MS, forceRefresh = false, cacheDir = CACHE_DIR,
} = {}) {
    const cacheKey = `class_${classSlug}`;
    if (!forceRefresh) {
        const cached = readCache(cacheKey, ttlMs, cacheDir);
        if (cached !== null) return cached;
    }
    const url = `https://foreverchanges.pro/class/${classSlug}`;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    try {
        const res = await fetch(url, { signal: controller.signal });
        if (!res.ok) return null;
        const html = await res.text();
        const rows = parseClassChangeRows(html);
        if (rows.length === 0) return null;
        writeCache(cacheKey, rows, cacheDir);
        return rows;
    } catch {
        return null;
    } finally {
        clearTimeout(timer);
    }
}

// Fetches https://foreverchanges.pro/patch-notes/feed.xml and returns [{ title, pubDate,
// description }] for each real <item> entry, newest first (the feed's own order) - a plain RSS
// 2.0 feed, confirmed live (real dated hotfix/build entries, e.g. "Battleplate of Glory: the
// 3-piece bonus now reduces the cooldown of Challenging Shout by 5 min").
function parseRssItems(xml) {
    if (typeof xml !== 'string' || xml === '') return [];
    const items = [];
    const itemRe = /<item>([\s\S]*?)<\/item>/g;
    let m;
    while ((m = itemRe.exec(xml))) {
        const inner = m[1];
        const title = (inner.match(/<title>(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?<\/title>/) || [])[1];
        const pubDate = (inner.match(/<pubDate>([\s\S]*?)<\/pubDate>/) || [])[1];
        const description = (inner.match(/<description>(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?<\/description>/) || [])[1];
        if (!title) continue;
        items.push({
            title: stripTags(title),
            pubDate: pubDate ? pubDate.trim() : null,
            description: description ? stripTags(description) : null,
        });
    }
    return items;
}

async function fetchRecentPatchNotes({
    ttlMs = DEFAULT_TTL_MS, forceRefresh = false, cacheDir = CACHE_DIR,
} = {}) {
    const cacheKey = 'patch_notes_feed';
    if (!forceRefresh) {
        const cached = readCache(cacheKey, ttlMs, cacheDir);
        if (cached !== null) return cached;
    }
    const url = 'https://foreverchanges.pro/patch-notes/feed.xml';
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    try {
        const res = await fetch(url, { signal: controller.signal });
        if (!res.ok) return null;
        const xml = await res.text();
        const items = parseRssItems(xml);
        if (items.length === 0) return null;
        writeCache(cacheKey, items, cacheDir);
        return items;
    } catch {
        return null;
    } finally {
        clearTimeout(timer);
    }
}

module.exports = {
    fetchClassChanges, fetchRecentPatchNotes, parseClassChangeRows, parseRssItems, cacheFilePath, CACHE_DIR,
};
