'use strict';
// Sophie (Qwen build) - wow-professions.com's real /forever/<slug>-leveling-guide pages, used
// because it is accurate for WoW: Forever specifically (many generic "Classic leveling guide"
// sites get Forever's rebalanced recipes/costs wrong - this project has hit that class of
// problem before, see foreverchanges.pro's own header). Confirmed by fetching the raw HTML
// directly via curl (not from a markdown-converted fetch) that the real step-by-step route is
// plain server-rendered HTML:
// `<div class="route-step"><div class="route-range">N-M</div>
// <p>Qx <a ...><img...>Item Name</a> - reagent list</p>...</div>`, with tier headings
// (`<h2 class="gtitle">Apprentice Alchemy (1-70)</h2>`) preceding groups of steps. No JS execution
// needed - confirmed via a plain curl fetch returning the full route text in the raw response
// body, same "verify against the raw bytes" posture as forever/client.js.
//
// wowtbc.gg's own getProfessionGuide (see ../wowtbc/lookup.js) already covers "what recipes does
// this profession have" via a different source; this is a SEPARATE, narrower thing - the actual
// step-by-step LEVELING ROUTE (what to craft at which skill range, in what quantity) - the two are
// complementary, not competing, same relationship foreverchanges.pro has to wowtbc.gg for talents.
//
// Disk-cached under %APPDATA%\Sophie\wowProfessionsCache\*.json with a TTL, same convention as
// forever/client.js and wowtbc/client.js - a third-party fan site, not an API meant for polling.

const fs = require('fs');
const path = require('path');
const { CONFIG_DIR } = require('../config');

const CACHE_DIR = path.join(CONFIG_DIR, 'wowProfessionsCache');
const DEFAULT_TTL_MS = 7 * 24 * 60 * 60 * 1000; // 7d - a leveling route almost never changes
const FETCH_TIMEOUT_MS = 8000;

function cacheFilePath(key, cacheDir = CACHE_DIR) {
    // key is always one of this module's own known, hardcoded profession slugs - never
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

// Strips <img>/<a>/<span>/<b> wrapper tags but keeps their inner text (an item link's visible
// name), then decodes entities and collapses whitespace - turns "<p>10x <a ...><img...>Elixir of
// Minor Force</a> - 10 Silverleaf, 10 Empty Vial</p>" into the plain line
// "10x Elixir of Minor Force - 10 Silverleaf, 10 Empty Vial", confirmed against the real Alchemy
// page's markup.
function stripTagsKeepText(s) {
    return decodeEntities(String(s)
        .replace(/<img[^>]*>/g, '')
        .replace(/<\/?a[^>]*>/g, '')
        .replace(/<\/?span[^>]*>/g, '')
        .replace(/<\/?b>/g, '')
        .replace(/<br\s*\/?>/g, ' ')
        .replace(/<[^>]+>/g, ''))
        .replace(/\s+/g, ' ').trim();
}

// Parses every real tier heading + route-step into
// [{ tier, range: [lo, hi], craftLines: [...] }] - confirmed live against the real Alchemy page
// ("1-11: 10x Elixir of Minor Force - 10 Silverleaf, 10 Empty Vial" style lines). A route-step's
// non-craft prose (vendor notes, warnings like "don't forget to learn Journeyman Alchemy first")
// is deliberately dropped - short grounding only, same "never raw data" posture as
// foreverchanges.pro's lookup.js. Returns [] on any unexpected shape rather than throwing - a site
// layout change should degrade this feature to "no grounding available," never crash a real
// question.
function parseLevelingGuide(html) {
    if (typeof html !== 'string' || html === '') return [];
    const steps = [];
    let currentTier = null;
    // Each route-step has exactly ONE nested div (its own "route-range" div, opened and closed
    // immediately) before the outer closing </div> - a naive single non-greedy "up to the first
    // </div>" stops at the inner one, so this requires two </div> closes to reach the real end.
    const tokenRe = /<h2[^>]*>([^<]+)<\/h2>|<div class="route-step">([\s\S]*?<\/div>[\s\S]*?)<\/div>/g;
    let m;
    while ((m = tokenRe.exec(html))) {
        if (m[1]) {
            currentTier = decodeEntities(m[1]).trim();
            continue;
        }
        const block = m[2];
        const rangeMatch = block.match(/<div class="route-range">\s*(\d+)\s*-\s*(\d+)\s*<\/div>/);
        if (!rangeMatch) continue;
        const range = [Number(rangeMatch[1]), Number(rangeMatch[2])];
        const craftLines = [];
        const pRe = /<p>([\s\S]*?)<\/p>/g;
        let pm;
        while ((pm = pRe.exec(block))) {
            const line = stripTagsKeepText(pm[1]);
            if (/^\d+x\s+\S/.test(line)) craftLines.push(line);
        }
        if (craftLines.length > 0) steps.push({ tier: currentTier, range, craftLines });
    }
    return steps;
}

// `professionSlug` is always one of wowtbc/slugs.js's PROFESSIONS (e.g. "alchemy") - never
// player-typed text.
async function fetchLevelingGuide(professionSlug, {
    ttlMs = DEFAULT_TTL_MS, forceRefresh = false, cacheDir = CACHE_DIR,
} = {}) {
    const cacheKey = `leveling_${professionSlug}`;
    if (!forceRefresh) {
        const cached = readCache(cacheKey, ttlMs, cacheDir);
        if (cached !== null) return cached;
    }
    const url = `https://www.wow-professions.com/forever/${professionSlug}-leveling-guide`;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    try {
        const res = await fetch(url, { signal: controller.signal, headers: { 'User-Agent': 'Mozilla/5.0' } });
        if (!res.ok) return null;
        const html = await res.text();
        const steps = parseLevelingGuide(html);
        if (steps.length === 0) return null;
        writeCache(cacheKey, steps, cacheDir);
        return steps;
    } catch {
        return null;
    } finally {
        clearTimeout(timer);
    }
}

module.exports = { fetchLevelingGuide, parseLevelingGuide, cacheFilePath, CACHE_DIR };
