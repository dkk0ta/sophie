'use strict';
// Sophie (Qwen build) - ZoneOverview.lua's on-entry zone overview needs each zone's continent and
// level range to be exactly right (e.g. Felwood is in Kalimdor, levels 48-55, not Eastern
// Kingdoms levels 40-50) - the model can't be trusted to recall this from memory. Era/framing
// prompt fixes alone don't stop this kind of error - continent and level range are permanent,
// static, easily-verified facts, so the right fix is real data, not better wording. Unlike
// wowtbc.gg's build/BiS/loot data (which covers server-specific tuning and can drift), a vanilla
// zone's continent and level range are fixed game geography that has never changed since original
// vanilla WoW release - safe to keep as a static table rather than a live fetch.
//
// SOURCED, not guessed: every entry below was pulled directly from
// https://warcraft.wiki.gg/wiki/Classic_zones (41 zones total) via a real page fetch, not written
// from memory. Deliberately only the two continents that exist in this vanilla/Classic-era
// content (Eastern Kingdoms, Kalimdor) - no Outland/Northrend/later-expansion zones belong here at
// all, matching this project's "vanilla/Classic-era WoW ONLY" prompt rule everywhere else.
//
// Moonglade has no real level range (a no-mob druid sanctuary) - stored as `levels: null` so
// callers can describe it without inventing a number.
const ZONES = {
    // Eastern Kingdoms
    'dun morogh': { continent: 'Eastern Kingdoms', levels: '1-10' },
    'elwynn forest': { continent: 'Eastern Kingdoms', levels: '1-10' },
    'tirisfal glades': { continent: 'Eastern Kingdoms', levels: '1-10' },
    'westfall': { continent: 'Eastern Kingdoms', levels: '10-20' },
    'loch modan': { continent: 'Eastern Kingdoms', levels: '10-20' },
    'silverpine forest': { continent: 'Eastern Kingdoms', levels: '10-20' },
    'redridge mountains': { continent: 'Eastern Kingdoms', levels: '15-25' },
    'duskwood': { continent: 'Eastern Kingdoms', levels: '18-30' },
    'wetlands': { continent: 'Eastern Kingdoms', levels: '20-30' },
    'hillsbrad foothills': { continent: 'Eastern Kingdoms', levels: '20-35' },
    'arathi highlands': { continent: 'Eastern Kingdoms', levels: '30-40' },
    'alterac mountains': { continent: 'Eastern Kingdoms', levels: '30-40' },
    'stranglethorn vale': { continent: 'Eastern Kingdoms', levels: '30-45' },
    'badlands': { continent: 'Eastern Kingdoms', levels: '35-45' },
    'swamp of sorrows': { continent: 'Eastern Kingdoms', levels: '35-45' },
    'the hinterlands': { continent: 'Eastern Kingdoms', levels: '40-50' },
    'hinterlands': { continent: 'Eastern Kingdoms', levels: '40-50' },
    'searing gorge': { continent: 'Eastern Kingdoms', levels: '45-50' },
    'the blasted lands': { continent: 'Eastern Kingdoms', levels: '45-55' },
    'blasted lands': { continent: 'Eastern Kingdoms', levels: '45-55' },
    'burning steppes': { continent: 'Eastern Kingdoms', levels: '50-58' },
    'western plaguelands': { continent: 'Eastern Kingdoms', levels: '51-58' },
    'eastern plaguelands': { continent: 'Eastern Kingdoms', levels: '53-60' },
    'blackrock mountain': { continent: 'Eastern Kingdoms', levels: '49-60' },
    'deadwind pass': { continent: 'Eastern Kingdoms', levels: '55-60' },
    // Kalimdor
    'durotar': { continent: 'Kalimdor', levels: '1-10' },
    'mulgore': { continent: 'Kalimdor', levels: '1-10' },
    'teldrassil': { continent: 'Kalimdor', levels: '1-10' },
    'darkshore': { continent: 'Kalimdor', levels: '10-20' },
    'the barrens': { continent: 'Kalimdor', levels: '10-25' },
    'barrens': { continent: 'Kalimdor', levels: '10-25' },
    'stonetalon mountains': { continent: 'Kalimdor', levels: '15-27' },
    'ashenvale': { continent: 'Kalimdor', levels: '18-30' },
    'thousand needles': { continent: 'Kalimdor', levels: '25-35' },
    'desolace': { continent: 'Kalimdor', levels: '30-40' },
    'dustwallow marsh': { continent: 'Kalimdor', levels: '35-40' },
    'feralas': { continent: 'Kalimdor', levels: '40-50' },
    'tanaris': { continent: 'Kalimdor', levels: '40-50' },
    'azshara': { continent: 'Kalimdor', levels: '45-55' },
    "un'goro crater": { continent: 'Kalimdor', levels: '48-55' },
    'ungoro crater': { continent: 'Kalimdor', levels: '48-55' },
    'felwood': { continent: 'Kalimdor', levels: '48-55' },
    'winterspring': { continent: 'Kalimdor', levels: '53-60' },
    'silithus': { continent: 'Kalimdor', levels: '55-60' },
    'moonglade': { continent: 'Kalimdor', levels: null },
};

// Longest-name-first so "the hinterlands" matches before a shorter false positive would, and so
// a zone name containing another shorter zone's name as a substring (none currently do, but
// future entries might) resolves to the more specific match.
const ZONE_KEYS_BY_LENGTH = Object.keys(ZONES).sort((a, b) => b.length - a.length);

// Loose substring match (not strict word-boundary) - same deliberate tradeoff as ground.js's own
// findSlugByName: a rare false positive costs nothing worse than a skipped grounding opportunity.
function findZoneKey(lowered) {
    for (const key of ZONE_KEYS_BY_LENGTH) {
        if (lowered.includes(key)) return key;
    }
    return null;
}

// Returns a short grounding sentence, or null if the zone isn't in the table (an unrecognized or
// Forever-added zone) - callers must leave the question ungrounded in that case, never invent a
// continent/range of their own.
function getZoneInfo(zoneNameOrQuestion) {
    if (typeof zoneNameOrQuestion !== 'string') return null;
    const lowered = zoneNameOrQuestion.toLowerCase();
    const key = findZoneKey(lowered);
    if (!key) return null;
    const info = ZONES[key];
    const properName = key.replace(/\b\w/g, c => c.toUpperCase());
    if (info.levels) {
        return `${properName} is in ${info.continent}, levels ${info.levels}.`;
    }
    return `${properName} is in ${info.continent} (no standard level range - a special-purpose zone).`;
}

module.exports = { ZONES, findZoneKey, getZoneInfo };
