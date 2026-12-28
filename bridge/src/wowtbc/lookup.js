'use strict';
// Sophie (Qwen build) - turns a real wowtbc.gg page-data.json pageContext (see client.js) into a
// short plain-text grounding blurb for the model's prompt - never raw JSON (expensive in tokens,
// and the model reasons better over prose than over a data dump), never more than a handful of
// lines. Every function here degrades to null on missing/malformed data rather than throwing or
// guessing a field that isn't there - the live site's own shape could change under us.
//
// Talent-tree NUMBERS are deliberately NOT surfaced here in detail - TalentTooltipReader.lua
// already reads the exact live client tooltip for this server's own real tuning, which this
// project's own header comment there calls "strictly more reliable than any website: it reflects
// this server's own real tuning directly, never stale, never guessed." This module instead
// surfaces the things only an external site actually has: which named BUILD a real guide
// recommends and why, not exact numeric descriptions that could drift from this server's own
// tuning.

const { fetchPageContext } = require('./client');

function stripHtml(text) {
    if (typeof text !== 'string') return '';
    return text.replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();
}

// For "what talent build should I run" - real build NAMES/PATHS, not raw per-talent numbers.
// (bisTalentOne..Five + talentBuildNames live on the CLASS GUIDE page, not the talent calculator
// page - the calculator only has raw per-talent data, deliberately not surfaced here in detail.)
// `fetchOpts` passes straight through to client.fetchPageContext (cacheDir/ttlMs/forceRefresh) -
// same dependency-injection convention as the rest of this project, so tests never touch the
// real live cache.
async function getClassGuide(specSlug, fetchOpts) {
    const pc = await fetchPageContext(`warcraftforever/class-guides/${specSlug}`, fetchOpts);
    if (!pc || typeof pc !== 'object') return null;
    const sd = pc.specData;
    const lines = [];
    if (sd && typeof sd.general === 'string' && sd.general.trim()) {
        lines.push(stripHtml(sd.general));
    }
    if (Array.isArray(pc.talentBuildNames) && pc.talentBuildNames.length > 0) {
        lines.push('Named talent builds for this spec: ' + pc.talentBuildNames.filter(n => typeof n === 'string').join(', ') + '.');
    }
    const bisTalents = [pc.bisTalentOne, pc.bisTalentTwo, pc.bisTalentThree, pc.bisTalentFour, pc.bisTalentFive]
        .filter(t => typeof t === 'string' && t.trim() !== '');
    if (bisTalents.length > 0) {
        lines.push('Key talents this guide calls out: ' + bisTalents.join(', ') + '.');
    }
    if (sd && Array.isArray(sd.single) && sd.single.length > 0) {
        const steps = sd.single.filter(s => typeof s === 'string').slice(0, 8);
        if (steps.length > 0) lines.push('Single-target rotation (in order): ' + steps.join(' -> ') + '.');
    }
    if (lines.length === 0) return null;
    return lines.join(' ');
}

// a level-50 Shadow Priest asked "what's the BiS for my chest/
// head" (via GearBisEnrichment.lua's new spec-attaching enrichment) and got told "Spellweaver's
// Turban" is their real-50 BiS head - that item's own real data (gearData's `other_stats.
// min_level`) requires level 60. The "pre-raid"/"pre-raid-realistic" phases this function always
// reads are BOTH endgame lists (gear to have RIGHT BEFORE you start raiding, i.e. already level
// 60) - wowtbc.gg's own dataset has no mid-leveling BiS phase at all, and this function never
// checked any item's own level requirement against the asking player's real level before this fix.
// `playerLevel` (optional, extracted from the question text by ground.js) now filters each slot's
// own ranked pick list down to the first entry the player can ACTUALLY equip at their real level,
// using gearData's real `other_stats.min_level` (falls back to including an item with no
// min_level recorded at all - most sub-60 items don't bother setting one, so "unknown" has to mean
// "assume fine" rather than silently dropping most of the list). A slot where EVERY real candidate
// requires a higher level than the player has is dropped entirely (never suggests a near-miss as
// if it were obtainable) and the grounding text says so honestly instead of silently presenting an
// endgame list as if it fit a leveling character.
async function getBisList(specSlug, fetchOpts, playerLevel) {
    const pc = await fetchPageContext(`warcraftforever/bis-list/${specSlug}`, fetchOpts);
    const bisList = pc && pc.bisList;
    if (!bisList || typeof bisList !== 'object') return null;
    // Phase keys vary by spec ("pre-raid", raid tier names, etc.) - use whichever phase key
    // sorts first alphabetically only as a LAST resort; prefer "pre-raid" if present since that's
    // the one phase name confirmed live and is the most broadly relevant starting point.
    const phaseKey = bisList['pre-raid'] ? 'pre-raid'
        : Object.keys(bisList).find(k => k !== 'class' && k !== 'spec' && typeof bisList[k] === 'object');
    const phase = phaseKey && bisList[phaseKey];
    const gear = phase && phase.gear;
    if (!gear || typeof gear !== 'object') return null;

    // `min_level` alone missed a
    // second real case - "Virtuous Cowl" has NO `min_level` at all, it's gated by a quest chain
    // instead (`other_stats.quest_level: 58`, confirmed by fetching wowtbc.gg's live data
    // directly) - a level-50 player got it recommended anyway. Both fields are real, independent
    // level gates on this dataset; a pick is only safe if NEITHER one exceeds the player's level.
    const minLevelById = new Map();
    if (typeof playerLevel === 'number' && Array.isArray(pc.gearData)) {
        for (const item of pc.gearData) {
            if (!item || typeof item.id !== 'number' || !item.other_stats) continue;
            const candidates = [item.other_stats.min_level, item.other_stats.quest_level]
                .filter((v) => typeof v === 'number');
            if (candidates.length > 0) minLevelById.set(item.id, Math.max(...candidates));
        }
    }
    const fitsLevel = (pick) => {
        if (typeof playerLevel !== 'number') return true; // no real level known - behave as before
        const minLevel = pick && typeof pick.id === 'number' ? minLevelById.get(pick.id) : undefined;
        return typeof minLevel !== 'number' || minLevel <= playerLevel;
    };

    const parts = [];
    let omittedSlots = 0;
    for (const slot of Object.keys(gear)) {
        const picks = gear[slot];
        if (!Array.isArray(picks) || picks.length === 0) continue;
        const eligible = picks.filter(fitsLevel);
        if (eligible.length === 0) { omittedSlots += 1; continue; } // every real candidate needs a higher level - never suggest one anyway
        const top = eligible.find((p) => p && p.alternative === false) || eligible[0];
        if (top && typeof top.name === 'string') parts.push(`${slot}: ${top.name}`);
    }
    if (parts.length === 0) return null;
    // Honest limit, found live the same day as the fix above: this filter only catches a
    // min_level/quest_level this source happens to record - a pick sourced from a dungeon this
    // source doesn't tag with any level at all (most dungeon-drop entries have neither field) could
    // still need a higher real level than shown here. Said explicitly rather than silently
    // implying every surviving pick is guaranteed reachable right now.
    let levelNote;
    if (typeof playerLevel === 'number') {
        const omittedClause = omittedSlots > 0
            ? ` - ${omittedSlots} slot(s) omitted here because every recorded pick needs a higher `
                + 'level, rather than suggesting one you can\'t wear/finish yet'
            : '';
        levelNote = ` (filtered to drop any item whose own recorded level/quest requirement `
            + `exceeds level ${playerLevel}${omittedClause}; a pick with NO recorded level here `
            + '(e.g. an unflagged dungeon drop) could still turn out to need more than this, so '
            + 'mention that honestly if asked to confirm one specifically, don\'t treat every '
            + 'surviving pick as a hard guarantee)';
    } else {
        levelNote = ' (this source\'s own BiS lists are endgame/pre-raid gear, i.e. already max '
            + 'level - if the player is still leveling, say so honestly rather than presenting '
            + 'this as immediately obtainable)';
    }
    return `Real BiS (${phaseKey}) for ${bisList.spec || ''} ${bisList.class || ''}${levelNote}: ` + parts.join(', ') + '.';
}

// For "what should I bring"/"what loot/quests does X have" - real boss/quest reward names,
// resolved from gearData's own item id->name table rather than left as bare numeric ids.
async function getLootTable(dungeonSlug, fetchOpts) {
    const pc = await fetchPageContext(`warcraftforever/loot-tables/dungeons/${dungeonSlug}`, fetchOpts);
    const lootArr = pc && Array.isArray(pc.loot) ? pc.loot : null;
    const entry = lootArr && lootArr[0];
    if (!entry || typeof entry !== 'object') return null;
    const gearData = Array.isArray(pc.gearData) ? pc.gearData : [];
    const nameById = new Map();
    for (const item of gearData) {
        if (item && typeof item.id === 'number' && typeof item.name === 'string') nameById.set(item.id, item.name);
    }
    const resolve = (ids) => (Array.isArray(ids) ? ids : [])
        .map((id) => nameById.get(id))
        .filter((n) => typeof n === 'string');
    const bossLines = [];
    if (Array.isArray(entry.bosses)) {
        for (const boss of entry.bosses) {
            if (!boss || boss.name === 'Trash' || typeof boss.name !== 'string') continue;
            const names = resolve(boss.items).slice(0, 5);
            if (names.length > 0) bossLines.push(`${boss.name}: ${names.join(', ')}`);
        }
    }
    const questLines = [];
    if (Array.isArray(entry.quests)) {
        for (const quest of entry.quests) {
            if (!quest || typeof quest.name !== 'string') continue;
            const names = resolve(quest.items);
            if (names.length > 0) questLines.push(`"${quest.name}": ${names.join(', ')}`);
        }
    }
    if (bossLines.length === 0 && questLines.length === 0) return null;
    const parts = [`Real loot for ${entry.dungeon || dungeonSlug}`];
    if (bossLines.length > 0) parts.push('Boss drops - ' + bossLines.slice(0, 8).join('; '));
    if (questLines.length > 0) parts.push('Quest rewards - ' + questLines.slice(0, 4).join('; '));
    return parts.join('. ') + '.';
}

// For "what should I craft"/profession questions - real recipe names, not invented ones.
// nameFilter (optional) narrows to recipes whose own name contains it, for a specific-item ask;
// otherwise returns a capped sample across categories so the prompt stays short.
async function getProfessionGuide(professionSlug, nameFilter, fetchOpts) {
    const pc = await fetchPageContext(`warcraftforever/professions/${professionSlug}`, fetchOpts);
    const categories = pc && pc.profession && Array.isArray(pc.profession.categories) ? pc.profession.categories : null;
    if (!categories) return null;
    const lowered = typeof nameFilter === 'string' && nameFilter.trim() !== '' ? nameFilter.toLowerCase() : null;
    const lines = [];
    for (const category of categories) {
        if (!category || !Array.isArray(category.recipes)) continue;
        const names = category.recipes
            .filter((r) => r && typeof r.name === 'string' && (!lowered || r.name.toLowerCase().includes(lowered)))
            .map((r) => r.name);
        if (names.length === 0) continue;
        lines.push(`${category.name}: ${names.slice(0, lowered ? names.length : 6).join(', ')}`);
        if (!lowered && lines.length >= 6) break; // cap total categories shown for an unfiltered ask
    }
    if (lines.length === 0) return null;
    return `Real ${professionSlug} recipes - ` + lines.join('; ') + '.';
}

// Onyxia attunement chain - the only real quest-chain data wowtbc.gg has (confirmed live;
// Horde's own chain was empty on the site at the time this was checked, Alliance only).
//
// ground.js's ATTUNE_KEYWORDS fires
// on any manually-typed question containing "onyxia"/"attune", with no faction check anywhere in
// this pipeline (the wire protocol never sends faction for a free-text question - only Lua-side
// features that read UnitFactionGroup locally know it, and this isn't one of them). Before this
// fix, a Horde player asking "how do I attune for Onyxia" got this Alliance-only chain injected
// under ground.js's own "use this directly, don't guess or override it" instruction - exactly the
// posture that risks the model confidently repeating wrong-faction NPC/quest names to a Horde
// player instead of admitting it doesn't have their side's chain. Fixed by making the caveat part
// of the grounding text itself (the one thing guaranteed to reach the model every time this fires,
// regardless of which faction actually asked) rather than attempting a real faction check this
// pipeline has no data for.
async function getAttunementChain(fetchOpts) {
    const pc = await fetchPageContext('warcraftforever/attunement-tracker', fetchOpts);
    const steps = pc && Array.isArray(pc.onyxiaAllianceAttuneData) ? pc.onyxiaAllianceAttuneData : null;
    if (!steps || steps.length === 0) return null;
    const lines = steps
        .filter((s) => s && typeof s.step === 'number')
        .sort((a, b) => a.step - b.step)
        .map((s) => `${s.step}. ${stripHtml(s.description)}`);
    if (lines.length === 0) return null;
    return 'Real Onyxia attunement chain (Alliance ONLY - this source has no Horde chain data, so '
        + "if the player might be Horde, say this is the Alliance version and you're not sure about "
        + 'the Horde equivalent, rather than presenting it as if it applies to any faction): '
        + lines.join(' ');
}

module.exports = { getClassGuide, getBisList, getLootTable, getProfessionGuide, getAttunementChain, stripHtml };
