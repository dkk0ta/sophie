'use strict';
// Sophie (Qwen build) - every real wowtbc.gg "WoW Forever" URL slug this module reads, verified
// live by fetching each landing page's own HTML and extracting its real <a href> links (2026-11-
//26) - never hand-typed from general WoW knowledge, since a guessed slug that's slightly wrong
// (e.g. a renamed spec) would silently 404 and this project's whole posture is "verify, don't
// guess." Re-run the same extraction if wowtbc.gg restructures its site.

// 29 real spec-class slugs from /warcraftforever/bis-list/ - used for BiS lookups.
const BIS_SPECS = [
    'affliction-warlock', 'arcane-mage', 'arms-warrior', 'assassination-rogue', 'balance-druid',
    'beast-mastery-hunter', 'combat-rogue', 'demonology-warlock', 'destruction-warlock',
    'discipline-priest', 'elemental-shaman', 'enhancement-shaman', 'feral-dps-druid',
    'feral-tank-druid', 'fire-mage', 'frost-mage', 'fury-warrior', 'holy-paladin', 'holy-priest',
    'marksmanship-hunter', 'protection-paladin', 'protection-warrior', 'restoration-druid',
    'restoration-shaman', 'retribution-paladin', 'shadow-priest', 'shockadin-paladin',
    'subtlety-rogue', 'survival-hunter', 'survival-melee-hunter',
];

// 28 real spec-class slugs from /warcraftforever/class-guides/ - a near-subset of BIS_SPECS
// (missing shockadin-paladin and survival-melee-hunter there) - kept as its own list rather than
// assumed identical, since wowtbc.gg itself doesn't keep them in lockstep.
const CLASS_GUIDE_SPECS = [
    'affliction-warlock', 'arcane-mage', 'arms-warrior', 'assassination-rogue', 'balance-druid',
    'beast-mastery-hunter', 'combat-rogue', 'demonology-warlock', 'destruction-warlock',
    'discipline-priest', 'elemental-shaman', 'enhancement-shaman', 'feral-dps-druid',
    'feral-tank-druid', 'fire-mage', 'frost-mage', 'fury-warrior', 'holy-paladin', 'holy-priest',
    'marksmanship-hunter', 'protection-paladin', 'protection-warrior', 'restoration-druid',
    'restoration-shaman', 'retribution-paladin', 'shadow-priest', 'subtlety-rogue',
    'survival-hunter',
];

// 9 real classes from /warcraftforever/talent-calculator/ (its 10th entry, "legacy", is a
// different/older talent-tree variant, deliberately excluded here - this module always wants the
// current Forever trees).
const TALENT_CLASSES = [
    'druid', 'hunter', 'mage', 'paladin', 'priest', 'rogue', 'shaman', 'warlock', 'warrior',
];

// 33 real dungeon slugs from /warcraftforever/loot-tables/dungeons/.
const DUNGEONS = [
    'alcaz-prison', 'blackfathom-deeps', 'blackmaw-hold', 'blackrock-depths',
    'blackrock-spire-lower', 'blackrock-spire-upper', 'city-of-dalaran', 'dire-maul-east',
    'dire-maul-north', 'dire-maul-west', 'excavation-site-wetlands', 'gnomeregan',
    'hall-of-thanes', 'krol-dok-stronghold', 'maraudon', 'ragefire-chasm', 'razorfen-downs',
    'razorfen-kraul', 'ruins-of-lordaeron', 'scarlet-monastery-armory',
    'scarlet-monastery-cathedral', 'scarlet-monastery-graveyard', 'scarlet-monastery-library',
    'scholomance', 'shadowfang-keep', 'shaper-s-terrace', 'stratholme', 'the-deadmines',
    'the-drowned-city', 'the-stockade', 'the-temple-of-atal-hakkar', 'uldaman', 'wailing-caverns',
    'zul-farrak',
];
// Common short names/typos a player would actually type, same spirit as
// addon/Sophie/DungeonFallback/DungeonAliases.lua's own alias table (a separate, Lua-side
// list - duplicated here deliberately rather than shared, since this is JS matching free-typed
// player text server-side, not the addon's own local quest-log lookups).
const DUNGEON_ALIASES = {
    'alcaz-prison': ['alcaz'],
    'blackfathom-deeps': ['bfd'],
    'blackmaw-hold': ['blackmaw'],
    'blackrock-depths': ['brd', 'depths'],
    'blackrock-spire-lower': ['lbrs', 'lower blackrock spire', 'lower spire'],
    'blackrock-spire-upper': ['ubrs', 'upper blackrock spire', 'upper spire'],
    'city-of-dalaran': ['dala', 'dalaran'],
    'dire-maul-east': ['dme', 'dire maul east'],
    'dire-maul-north': ['dmn', 'dire maul north', 'tribute'],
    'dire-maul-west': ['dmw', 'dire maul west'],
    'excavation-site-wetlands': ['excavation', 'excavation site'],
    'hall-of-thanes': ['hot', 'halls of thanes'],
    'krol-dok-stronghold': ["krol'dok", 'krol dok'],
    'ruins-of-lordaeron': ['rol'],
    'scarlet-monastery-armory': ['sm armory', 'scarlet monastery armory'],
    'scarlet-monastery-cathedral': ['sm cathedral', 'scarlet monastery cathedral'],
    'scarlet-monastery-graveyard': ['sm graveyard', 'sm gy', 'scarlet monastery graveyard'],
    'scarlet-monastery-library': ['sm library', 'sm lib', 'scarlet monastery library'],
    'razorfen-downs': ['rfd'],
    'razorfen-kraul': ['rfk', 'kraul'],
    'ragefire-chasm': ['rfc'],
    'shadowfang-keep': ['sfk'],
    "shaper-s-terrace": ["shaper's terrace", 'shapers terrace'],
    'the-deadmines': ['deadmines', 'dm', 'vc'],
    'the-drowned-city': ['drowned city'],
    'the-stockade': ['stocks', 'stockade', 'stockades'],
    'the-temple-of-atal-hakkar': ['sunken temple', "atal'hakkar", 'atal hakkar', 'st'],
    'zul-farrak': ['zf', 'zul farrak', "zul'farrak"],
};

// Common community nicknames for a spec, not wowtbc.gg's own slug text - the player (or
// TalentAdvisor.lua's free-text /sophietalents path) is far more likely to type "moonkin" or
// "ret" than "balance-druid" or "retribution-paladin". Maps nickname -> the real slug (checked
// against BIS_SPECS/CLASS_GUIDE_SPECS above, not invented).
const SPEC_ALIASES = {
    moonkin: 'balance-druid', boomkin: 'balance-druid',
    feral: 'feral-dps-druid', cat: 'feral-dps-druid',
    bear: 'feral-tank-druid', 'feral tank': 'feral-tank-druid',
    resto: 'restoration-druid', // ambiguous between druid/shaman - druid checked first by callers
    ele: 'elemental-shaman', elemental: 'elemental-shaman',
    enhance: 'enhancement-shaman', enh: 'enhancement-shaman',
    bm: 'beast-mastery-hunter', 'beast mastery': 'beast-mastery-hunter',
    mm: 'marksmanship-hunter', marks: 'marksmanship-hunter',
    surv: 'survival-hunter',
    arcane: 'arcane-mage',
    fire: 'fire-mage',
    frost: 'frost-mage', // no frost death knight in TBC-era content, unambiguous here
    shadow: 'shadow-priest', spriest: 'shadow-priest',
    disc: 'discipline-priest', discipline: 'discipline-priest',
    holy: 'holy-priest', // ambiguous between priest/paladin - priest checked first by callers
    prot: 'protection-warrior', // ambiguous between warrior/paladin - warrior checked first
    protection: 'protection-warrior',
    ret: 'retribution-paladin', retadin: 'retribution-paladin', retribution: 'retribution-paladin',
    arms: 'arms-warrior',
    fury: 'fury-warrior',
    aff: 'affliction-warlock', affliction: 'affliction-warlock',
    demo: 'demonology-warlock', demonology: 'demonology-warlock',
    destro: 'destruction-warlock', destruction: 'destruction-warlock',
    sub: 'subtlety-rogue', subtlety: 'subtlety-rogue',
    combat: 'combat-rogue',
    assassination: 'assassination-rogue', sin: 'assassination-rogue',
    shockadin: 'shockadin-paladin',
};

// 8 real profession slugs from /warcraftforever/professions/.
const PROFESSIONS = [
    'alchemy', 'blacksmithing', 'cooking', 'enchanting', 'engineering', 'first-aid',
    'leatherworking', 'tailoring',
];

module.exports = {
    BIS_SPECS, CLASS_GUIDE_SPECS, TALENT_CLASSES, DUNGEONS, DUNGEON_ALIASES, PROFESSIONS,
    SPEC_ALIASES,
};
