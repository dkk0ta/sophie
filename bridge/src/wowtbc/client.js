'use strict';
// Sophie (Qwen build) - wowtbc.gg data client. wowtbc.gg's "WoW Forever" section is a
// Gatsby-built static site: every page's real content is a plain JSON file at
// https://wowtbc.gg/page-data/<same path>/page-data.json, fetchable with a bare HTTP GET - no
// scraping, no headless browser, no JS execution needed. This is categorically different from
// "the AI fetches a URL" (which this build's qwen3:8b model cannot do at all, no tool-calling in
// this simple chat-completion setup) - the BRIDGE itself, a plain Node process with full internet
// access, does the fetch, and hands the already-real data to the model as grounding text. That
// distinction is why BlizzardTracker.lua (which asked the AI to fetch RSS itself) was correctly
// left unported, while this is a legitimate, different design.
//
// Disk-cached under %APPDATA%\Sophie\wowtbcCache\*.json with a TTL - this is a third-party fan
// site, not an API meant for polling; caching avoids hitting it on every single matching question
// and keeps most of this working even if the site is briefly down. A cache value's "fresh until"
// timestamp is stored IN the cache file, so a corrupt/missing cache entry degrades to "treat as
// expired, refetch" rather than crashing.

const fs = require('fs');
const path = require('path');
const { CONFIG_DIR } = require('../config');

const CACHE_DIR = path.join(CONFIG_DIR, 'wowtbcCache');
const DEFAULT_TTL_MS = 24 * 60 * 60 * 1000; // 24h - this data changes with server patches, not hourly
const FETCH_TIMEOUT_MS = 8000;

function cacheFilePath(urlPath, cacheDir = CACHE_DIR) {
    // urlPath is always one of this module's own known, hardcoded paths (see slugs.js) - never
    // player-typed text - so a plain replace is enough to make it filesystem-safe, no need for a
    // hash or injection defense here.
    const safeName = urlPath.replace(/[^a-z0-9]+/gi, '_').replace(/^_+|_+$/g, '');
    return path.join(cacheDir, safeName + '.json');
}

function readCache(urlPath, ttlMs, cacheDir) {
    try {
        const raw = fs.readFileSync(cacheFilePath(urlPath, cacheDir), 'utf8');
        const entry = JSON.parse(raw);
        if (typeof entry !== 'object' || entry === null || typeof entry.fetchedAt !== 'number') return null;
        if (Date.now() - entry.fetchedAt > ttlMs) return null;
        return entry.data;
    } catch {
        return null; // missing file, bad JSON, anything else - just means "no usable cache"
    }
}

function writeCache(urlPath, data, cacheDir) {
    try {
        fs.mkdirSync(cacheDir, { recursive: true });
        fs.writeFileSync(cacheFilePath(urlPath, cacheDir), JSON.stringify({ fetchedAt: Date.now(), data }));
    } catch {
        // Cache write failing (disk full, permissions) should never break a real answer that
        // already came back from the network - the caller already has `data` regardless.
    }
}

// Fetches https://wowtbc.gg/page-data/<urlPath>/page-data.json and returns its real
// `result.pageContext` object - the one piece every page-data.json consistently nests its actual
// content under (confirmed live across all 6 categories this module reads from: talent-
// calculator, bis-list, class-guides, loot-tables, professions, attunement-tracker). Returns null
// on ANY failure (network, timeout, bad JSON, unexpected shape) rather than throwing - a grounding
// lookup that can't get real data should silently fall back to the model's own unaided answer,
// never block or crash the question it was trying to help answer.
async function fetchPageContext(urlPath, {
    ttlMs = DEFAULT_TTL_MS, forceRefresh = false, cacheDir = CACHE_DIR,
} = {}) {
    if (!forceRefresh) {
        const cached = readCache(urlPath, ttlMs, cacheDir);
        if (cached !== null) return cached;
    }
    const url = `https://wowtbc.gg/page-data/${urlPath}/page-data.json`;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    try {
        const res = await fetch(url, { signal: controller.signal });
        if (!res.ok) return null;
        const json = await res.json();
        const pageContext = json && json.result && json.result.pageContext;
        if (typeof pageContext !== 'object' || pageContext === null) return null;
        writeCache(urlPath, pageContext, cacheDir);
        return pageContext;
    } catch {
        return null;
    } finally {
        clearTimeout(timer);
    }
}

module.exports = { fetchPageContext, cacheFilePath, CACHE_DIR };
