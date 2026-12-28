'use strict';
// Sophie (Qwen build) - the actual grounding step: looks at the plain-text question the addon
// sent (no wire-protocol change needed - Lua's own prompts already name the player's class/spec/
// dungeon in plain words, e.g. TalentAdvisor.lua's "Recommend a good leveling talent build for
// Warrior at level 30"), and if it clearly matches one of the 6 real wowtbc.gg categories this
// module covers, fetches the matching real data and appends it to the question as grounding
// before the model ever sees it.
//
// Deliberately conservative about WHEN to inject: only fires on an explicit class/spec/dungeon/
// profession name actually present in the text, never guessed from vague wording - the same
// "never guess, degrade honestly" posture as everywhere else in this project. A question like
// GearsetAdvisor.lua's "infer my likely spec from this gear" is intentionally left unmatched here
// (no explicit spec to look up), since injecting a wrong spec's BiS list would be actively
// misleading, worse than no grounding at all.
//
// Returns the ORIGINAL question unchanged on any failure to match or fetch - this must never
// throw or block a real question from reaching the model.

const { getClassGuide, getBisList, getLootTable, getProfessionGuide, getAttunementChain } = require('./lookup');
const { BIS_SPECS, CLASS_GUIDE_SPECS, DUNGEONS, DUNGEON_ALIASES, PROFESSIONS, SPEC_ALIASES } = require('./slugs');
// foreverchanges.pro - a SEPARATE, narrower source than wowtbc.gg above. Where
// wowtbc.gg covers generic Classic/TBC knowledge, foreverchanges.pro covers only what WoW: Forever
// itself changed vs Classic (talent reworks, spell number tweaks, recent hotfixes) - the exact gap
// that made SpellTooltipReader.lua necessary in the first place (Mind Flay being wrongly called
// "instant cast" - a real server-specific deviation no generic Classic source would know about).
// The two sources are complementary and both get appended when a build/talent question matches a
// known spec - never a replacement for one another.
const { getClassChangesSummary, getRecentPatchNotes } = require('../forever/lookup');
// real hallucination found live - ZoneOverview.lua's "I just entered the zone"
// overview told the player Felwood is in the Eastern Kingdoms, levels 40-50 (actually Kalimdor,
// 48-55). A continent/level-range mistake is NOT the kind of thing a wording/framing fix prevents -
// it's permanent, static game geography, not server-specific tuning, so (unlike builds/BiS/loot
// above) a local sourced table is the right fix rather than a live fetch - see zoneData.js's own
// header for where this table came from.
const { getZoneInfo } = require('../zoneData');
// wow-professions.com - the user found this site directly and confirmed it
// personally accurate for WoW: Forever's profession leveling routes (a real risk: many generic
// "Classic leveling guide" sites get Forever's rebalanced recipes/costs wrong, same class of
// problem foreverchanges.pro exists to fix for talents). Covers the step-by-step CRAFTING ROUTE
// (what to make at which skill range) - a separate, narrower thing than getProfessionGuide's own
// "what recipes exist" category list above, so both get appended when a leveling-flavored
// profession question matches, never a replacement for one another.
const { getLevelingGuideSummary } = require('../wowprofessions/lookup');

function containsPhrase(lowered, phrase) {
    // Loose substring match, not strict word-boundary - a few false positives (e.g. "Prot" inside
    // a longer unrelated word) cost nothing worse than a skipped grounding opportunity, and this
    // mirrors the loose matching NaturalLanguageCommand.lua's own ACTIONS table already uses.
    return lowered.includes(phrase);
}

function findSlugByName(lowered, slugList) {
    for (const slug of slugList) {
        if (containsPhrase(lowered, slug.replace(/-/g, ' ')) || containsPhrase(lowered, slug)) return slug;
    }
    return null;
}

function findSpecSlug(lowered, slugList) {
    const direct = findSlugByName(lowered, slugList);
    if (direct) return direct;
    for (const alias of Object.keys(SPEC_ALIASES)) {
        if (containsPhrase(lowered, alias)) {
            const canonical = SPEC_ALIASES[alias];
            if (slugList.includes(canonical)) return canonical;
        }
    }
    return null;
}

function findDungeonSlug(lowered) {
    const direct = findSlugByName(lowered, DUNGEONS);
    if (direct) return direct;
    for (const slug of Object.keys(DUNGEON_ALIASES)) {
        for (const alias of DUNGEON_ALIASES[slug]) {
            if (containsPhrase(lowered, alias)) return slug;
        }
    }
    return null;
}

function findProfessionSlug(lowered) {
    return findSlugByName(lowered, PROFESSIONS);
}

function appendGrounding(question, grounding) {
    return `${question} (Real data from a WoW Forever community site - use this directly, ` +
        `don't guess or override it: ${grounding})`;
}

// Separate from appendGrounding() above because that wrapper's fixed wording ("a WoW Forever
// community site") would misdescribe this source - zoneData.js's table comes from a general
// Classic WoW reference (warcraft.wiki.gg), not a Forever-specific guide. Still real, verified,
// sourced data though - just needs its own honest label.
function appendZoneGrounding(question, grounding) {
    return `${question} (Real data from a standard Classic WoW zone reference - use this ` +
        `directly, don't guess or override it: ${grounding})`;
}

// "which head item should i get" matched none of the
// phrases below (no "bis"/"upgrade"/"what gear" wording) - fell through completely ungrounded and
// got a dismissive non-answer instead of a real recommendation. Mirrors the same new phrases added
// to GearBisEnrichment.lua's GEAR_BIS_KEYWORDS the same day - both have to recognize the question
// for grounding to actually reach the model (the Lua side attaches the player's real spec, this
// side decides whether to fetch real BiS data at all).
const BIS_KEYWORDS = /\bbis\b|best in slot|upgrade|what gear|what should i wear|item should i (get|wear|use)|which item|what item/;
const BUILD_KEYWORDS = /talent|\bbuild\b|rotation|opener|how (do|should) i play|spec(?!ific)/;
const LOOT_KEYWORDS = /loot|drop|reward|what.*(gives|gets)/;
const ATTUNE_KEYWORDS = /onyxia|attune/;
// Scoped to ZoneOverview.lua's own exact phrasing ("I just entered the zone", "its level range")
// rather than firing on any passing mention of a zone name in an unrelated question - a
// death/kill/quest reaction naming the zone incidentally doesn't need this appended.
const ZONE_OVERVIEW_KEYWORDS = /entered the zone|its level range/;
// "what's changed recently" / "is X still like this" - grounds on real dated hotfix/build
// entries from foreverchanges.pro's own patch-note feed, not the model's stale training-data
// assumption about what's currently live on this server.
const PATCH_NOTE_KEYWORDS = /patch note|hotfix|what('s| is| has) changed|did .* change|still (work|the same)/;

// Asking where an item/recipe comes from (a creature's drops, a flask recipe's source) is a
// known hallucination risk: Sophie can invent a plausible but entirely false NPC-drop/
// recipe-source relationship. There is NO real data source this project has for NPC drop tables
// or recipe acquisition sources at all (wowtbc.gg's own `getLootTable` above only covers known
// DUNGEON bosses/quests, nothing about an arbitrary world NPC) - so unlike every other branch in
// this file, this one can never fetch real grounding data. Instead it injects an explicit,
// honest caveat telling the model it does NOT have verified source data for this class of
// question, so it says so plainly rather than confidently inventing a creature/drop-rate/
// acquisition method - a generic "don't guess" wording in the system prompt alone is not enough
// to prevent this; a question-specific caveat is the difference between an instruction the model
// can actually act on and one it can't.
const DROP_SOURCE_KEYWORDS = /\bdrops?\b|where (do|does|can i) .*(get|find)|recipe.*(source|from)|where.*(sold|taught|learn)|acquisition|obtained? from/;

// wow-professions.com's leveling-guide parser (client.js's parseLevelingGuide) deliberately
// DROPS prose like vendor/trainer notes and only keeps craft-route lines (see that file's own
// header) - so a trainer question asked IN THE SAME breath as a leveling question ("how do I
// level up alchemy from 225? which trainer?") would otherwise get the real craft-route grounding
// but ZERO signal that trainer data specifically isn't part of it, leaving the model free to
// guess a trainer name/city from pure recall. Checked separately from DROP_SOURCE_KEYWORDS above
// (which needs "where"/"learn"/"taught" wording) because a bare "which trainer?" matches none of
// those. No real trainer-location database exists anywhere in this project to ground this on
// instead - same honest-absence posture as DROP_SOURCE_KEYWORDS.
const TRAINER_KEYWORDS = /\btrainer(s)?\b|who teaches|which npc teaches/;

// Every real BIS_SPECS/CLASS_GUIDE_SPECS slug ends with its own class name (verified: "arcane-mage"
// -> mage, "beast-mastery-hunter" -> hunter, "shockadin-paladin" -> paladin, etc.) - this derives
// the class slug foreverchanges.pro actually uses (a plain class name, see wowtbc/slugs.js's
// TALENT_CLASSES) from a spec slug already found elsewhere in this file, rather than a second guess.
function classSlugFromSpecSlug(specSlug) {
    const parts = String(specSlug).split('-');
    return parts[parts.length - 1];
}

// real bug found live - a level-50 player got an endgame-only BiS item
// (Spellweaver's Turban, real min level 60) presented as their level-50 pick, because this
// function never passed any level into getBisList at all. The only channel available for a
// player's real level here is the plain question text itself (no wire-protocol change) -
// GearBisEnrichment.lua's new enrichment already appends ", level 50" for exactly this reason, and
// a player who types their own level directly (e.g. "level 50 priest") is covered the same way.
function findMentionedLevel(lowered) {
    const match = lowered.match(/\blevel\s*(\d{1,3})\b/) || lowered.match(/\blvl\s*(\d{1,3})\b/);
    if (!match) return undefined;
    const level = parseInt(match[1], 10);
    return Number.isFinite(level) && level > 0 && level <= 255 ? level : undefined;
}

// same purpose as findMentionedLevel above, but for a profession SKILL number
// ("skill 150", "150 skill", "at 225 alchemy") rather than a character level - the two are
// different numbers the player could mention in the same sentence, so this is deliberately a
// separate, narrower pattern rather than reusing findMentionedLevel.
//
// the original two patterns missed the most ordinary
// real phrasing - "how do I level up alchemy from 225?" - so getLevelingGuideSummary() got called
// with no skill at all and always picked the Apprentice-tier opening steps regardless of what the
// player actually asked. Added "from N"/"at N" - safe to broaden here (unlike findMentionedLevel,
// which runs on every question) because this function is ONLY ever called from the already-scoped
// profession-leveling branch below (a profession name AND a leveling-flavored phrase both already
// matched), so there's no risk of misreading an unrelated "from level 50" character-level mention
// as a profession skill number in some other kind of question.
function findMentionedSkill(lowered) {
    const match = lowered.match(/\bskill\s*(\d{1,3})\b/) || lowered.match(/\b(\d{1,3})\s*skill\b/)
        || lowered.match(/\bfrom\s*(\d{1,3})\b/) || lowered.match(/\bat\s*(\d{1,3})\b/);
    if (!match) return undefined;
    const skill = parseInt(match[1], 10);
    return Number.isFinite(skill) && skill > 0 && skill <= 300 ? skill : undefined;
}

// Scoped to an explicit leveling/crafting-route phrasing, not any passing mention of a profession
// name - "what should I craft next"/"how do I level alchemy" wants the real route; "what's my
// alchemy skill" or an unrelated mention doesn't need this appended.
const PROFESSION_LEVELING_KEYWORDS = /level(ing)? (up |my )?(alchemy|blacksmithing|cooking|enchanting|engineering|first aid|leatherworking|tailoring)|leveling guide|what (do|should) i (make|craft) next|craft(ing)? route/;

// `fetchOpts` passes straight through to every lookup call (cacheDir/ttlMs/forceRefresh) - same
// dependency-injection convention as the rest of this project, so a test can point this whole
// function at a throwaway cache dir instead of the real live one.
async function groundQuestion(question, fetchOpts) {
    if (typeof question !== 'string' || question.trim() === '') return question;
    const lowered = question.toLowerCase();

    try {
        if (ZONE_OVERVIEW_KEYWORDS.test(lowered)) {
            const grounding = getZoneInfo(lowered);
            if (grounding) return appendZoneGrounding(question, grounding);
        }

        if (ATTUNE_KEYWORDS.test(lowered)) {
            const grounding = await getAttunementChain(fetchOpts);
            if (grounding) return appendGrounding(question, grounding);
        }

        if (PATCH_NOTE_KEYWORDS.test(lowered)) {
            const grounding = await getRecentPatchNotes(6, fetchOpts);
            if (grounding) return appendGrounding(question, grounding);
        }

        const professionSlug = findProfessionSlug(lowered);
        if (professionSlug) {
            // Computed up front and applied at EVERY return path below (not just the leveling-
            // route success path) - a trainer question deserves this honest caveat whether the
            // craft-route fetch succeeds, falls through to the plain recipe guide, or fails
            // entirely, since no path here has real trainer-location data regardless.
            const trainerCaveat = TRAINER_KEYWORDS.test(lowered)
                ? ' (You do NOT have a verified trainer-location database for WoW: Forever - if '
                    + "this also asks where to find a trainer, say plainly that you don't have "
                    + 'confirmed trainer-location data rather than guessing a city or NPC name.)'
                : '';
            if (PROFESSION_LEVELING_KEYWORDS.test(lowered)) {
                const levelingGrounding = await getLevelingGuideSummary(
                    professionSlug, findMentionedSkill(lowered), fetchOpts);
                if (levelingGrounding) return appendGrounding(question, levelingGrounding) + trainerCaveat;
            }
            const grounding = await getProfessionGuide(professionSlug, undefined, fetchOpts);
            if (grounding) return appendGrounding(question, grounding) + trainerCaveat;
            if (trainerCaveat) return question + trainerCaveat;
        }

        if (LOOT_KEYWORDS.test(lowered)) {
            const dungeonSlug = findDungeonSlug(lowered);
            if (dungeonSlug) {
                const grounding = await getLootTable(dungeonSlug, fetchOpts);
                if (grounding) return appendGrounding(question, grounding);
            }
        }

        if (BIS_KEYWORDS.test(lowered)) {
            const specSlug = findSpecSlug(lowered, BIS_SPECS);
            if (specSlug) {
                const grounding = await getBisList(specSlug, fetchOpts, findMentionedLevel(lowered));
                if (grounding) return appendGrounding(question, grounding);
            }
        }

        if (BUILD_KEYWORDS.test(lowered)) {
            const specSlug = findSpecSlug(lowered, CLASS_GUIDE_SPECS);
            if (specSlug) {
                const groundings = [];
                const classGuide = await getClassGuide(specSlug, fetchOpts);
                if (classGuide) groundings.push(classGuide);
                // Forever-specific deltas ALONGSIDE the generic Classic guide above, never instead
                // of it - wowtbc.gg's rotation/build-name knowledge is still real and useful, this
                // just adds what this particular server changed on top of it.
                const foreverChanges = await getClassChangesSummary(classSlugFromSpecSlug(specSlug), fetchOpts);
                if (foreverChanges) groundings.push(foreverChanges);
                if (groundings.length > 0) return appendGrounding(question, groundings.join(' '));
            }
        }

        // Checked LAST, after every real-data branch above has already had its chance (a known
        // dungeon's real loot table from LOOT_KEYWORDS above is strictly better than this generic
        // caveat, and must win when it applies) - this is the honest fallback for everything else
        // this project has no real source for: a world NPC's drops, a recipe's acquisition method,
        // a vendor/trainer location. Never fetches, never fails, always fires on a match.
        if (DROP_SOURCE_KEYWORDS.test(lowered)) {
            // Deliberately NOT appendGrounding() - that wrapper's own fixed wording ("Real data...
            // use this directly") is wrong here; this is an honest ABSENCE of data, not a dataset
            // to trust.
            return `${question} (You do NOT have a verified NPC-drop-source, drop-rate, or `
                + 'recipe-acquisition-source database for WoW: Forever - this kind of specific '
                + 'sourcing fact is not something you can look up or reliably recall. If you are '
                + 'not CERTAIN from well-established, verified knowledge exactly where this '
                + "specific item/recipe comes from, say plainly that you don't have confirmed "
                + 'source data for it rather than inventing a creature, drop rate, vendor, or '
                + 'acquisition method - admitting uncertainty here is correct, a confident guess '
                + 'is not.)';
        }
    } catch {
        return question; // never let a grounding failure block the real question
    }

    return question;
}

module.exports = { groundQuestion, findSpecSlug, findDungeonSlug, findProfessionSlug };
