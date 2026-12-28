'use strict';
// Sophie (Qwen build) - turns wow-professions.com's real leveling-guide steps (see client.js) into
// a short plain-text grounding blurb, same "never raw data, degrade to null on anything missing"
// posture as wowtbc/lookup.js and forever/lookup.js.

const { fetchLevelingGuide } = require('./client');

// Picks the steps relevant to `currentSkill` (if given): the step whose range covers it, plus the
// next couple after - what a "what should I craft next" question actually needs. With no skill
// given, returns the first few steps instead (a fresh-profession "where do I start" ask).
function pickRelevantSteps(steps, currentSkill) {
    if (typeof currentSkill !== 'number' || !Number.isFinite(currentSkill)) {
        return steps.slice(0, 3);
    }
    let startIndex = steps.findIndex((s) => currentSkill >= s.range[0] && currentSkill < s.range[1]);
    if (startIndex === -1) startIndex = steps.findIndex((s) => s.range[0] >= currentSkill);
    if (startIndex === -1) startIndex = Math.max(0, steps.length - 3);
    return steps.slice(startIndex, startIndex + 3);
}

// `professionSlug` is one of wowtbc/slugs.js's PROFESSIONS. `currentSkill` (optional) is the
// player's own stated current skill level, if their question named one - never guessed.
async function getLevelingGuideSummary(professionSlug, currentSkill, fetchOpts) {
    const steps = await fetchLevelingGuide(professionSlug, fetchOpts);
    if (!Array.isArray(steps) || steps.length === 0) return null;
    const relevant = pickRelevantSteps(steps, currentSkill);
    if (relevant.length === 0) return null;
    const lines = relevant.map((s) => `${s.range[0]}-${s.range[1]}: ${s.craftLines[0]}`);
    return `Real WoW: Forever ${professionSlug} leveling route (community-tracked from `
        + `wow-professions.com, use this directly, don't guess at recipes or reagent counts): `
        + lines.join(' | ') + '.';
}

module.exports = { getLevelingGuideSummary, pickRelevantSteps };
