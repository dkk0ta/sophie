'use strict';
// Sophie (Qwen build) - turns foreverchanges.pro's real per-class change rows (see client.js) and
// patch-note feed into short plain-text grounding blurbs, same "never raw data, never more than a
// handful of lines, degrade to null on anything missing" posture as wowtbc/lookup.js.

const { fetchClassChanges, fetchRecentPatchNotes } = require('./client');

// `classSlug` is one of wowtbc/slugs.js's TALENT_CLASSES (e.g. "priest") - derived by the caller
// from a spec slug's own trailing class name (every BIS_SPECS/CLASS_GUIDE_SPECS slug ends with its
// class, e.g. "shadow-priest" -> "priest"), not a separate guess.
//
// Returns a capped summary across all this class's real changes - for "what changed for my class"
// style questions where no single talent/spell name was named.
async function getClassChangesSummary(classSlug, fetchOpts) {
    const rows = await fetchClassChanges(classSlug, fetchOpts);
    if (!Array.isArray(rows) || rows.length === 0) return null;
    const lines = rows.slice(0, 10).map((r) => `${r.name} (${r.cat || 'Talent'}): ${r.text || r.kind}`);
    return `Real WoW: Forever changes vs Classic for ${classSlug} (community-tracked, read from the `
        + `live Forever client - use this directly, don't guess or assume Classic numbers still `
        + `apply): ` + lines.join(' | ') + '.';
}

// Looks up ONE specific talent/spell by name within a class's real change list - for "did X
// change" / spell-mechanics questions where a specific name is already known. `nameFilter` is
// matched as a case-insensitive substring against each row's own name.
async function findChangeByName(classSlug, nameFilter, fetchOpts) {
    if (typeof nameFilter !== 'string' || nameFilter.trim() === '') return null;
    const rows = await fetchClassChanges(classSlug, fetchOpts);
    if (!Array.isArray(rows) || rows.length === 0) return null;
    const lowered = nameFilter.toLowerCase();
    const match = rows.find((r) => typeof r.name === 'string' && r.name.toLowerCase().includes(lowered));
    if (!match) return null;
    return `Real WoW: Forever change vs Classic (community-tracked, read from the live Forever `
        + `client): "${match.name}" (${match.cat || 'Talent'}) - ${match.text || match.kind}.`;
}

// For "what's changed recently" / "is X still like this" - real dated hotfix/build entries, not
// the model's own stale training-data assumptions about this server. Capped to the most recent
// `maxItems` feed entries (the feed's own newest-first order), since the full archive is paginated
// and not worth fetching for a quick grounding blurb.
async function getRecentPatchNotes(maxItems = 6, fetchOpts) {
    const items = await fetchRecentPatchNotes(fetchOpts);
    if (!Array.isArray(items) || items.length === 0) return null;
    const lines = items.slice(0, maxItems).map((it) => {
        const date = it.pubDate ? `[${it.pubDate}] ` : '';
        return `${date}${it.title}`;
    });
    return 'Real recent WoW: Forever patch notes (use this directly, don\'t guess at what\'s '
        + 'currently live): ' + lines.join(' | ') + '.';
}

module.exports = { getClassChangesSummary, findChangeByName, getRecentPatchNotes };
