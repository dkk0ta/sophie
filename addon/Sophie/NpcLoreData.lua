local _, ns = ...
-- Hand-curated, source-verified vanilla/Classic-era-only NPC facts. Every entry here was checked
-- against a real source and confirmed to be vanilla-era-safe (no later-expansion content), per the
-- project's rule against invented lore. Keyed by the NPC's exact in-game display name (UnitName
-- match). Used only to supply a real fact for Sophie's "first time seeing this NPC" ambient
-- reaction - the model phrases it naturally but must not add anything beyond what's written here.
-- An NPC not in this table falls back to the existing honest "nothing certain to share" generic
-- reaction; this table is deliberately NOT exhaustive - a shaky guess is dropped rather than
-- forced in, over several candidates ruled out for being instance-only bosses, the wrong zone, or
-- the wrong era entirely.
--
-- Each entry is a table: `fact` (required, the verified one-liner), `verified` (required, the
-- verification date and method, kept for provenance), plus two OPTIONAL quest-chain fields,
-- `questTitle` and `previousQuestInChain`, filled in only when a clean, confirmed-vanilla quest ID
-- was found for that NPC's own named quest (never guessed - omitted rather than filled with an
-- uncertain ID). `verified` records only the verification date and method, not individual source
-- URLs per entry.
ns.NPC_LORE_FACTS = {
  ["Shay Leafrunner"] = {
    fact = "A night elf child NPC in Feralas, part of the 'Wandering Shay' escort quest chain.",
    verified = "2026-12-06, WebSearch",
    questTitle = "Wandering Shay",
    previousQuestInChain = "The Giant Guardian",
  },
  ["Hogger"] = {
    fact = "A gnoll leader in Elwynn Forest, infamous among low-level players as an early tough fight near Echo Ridge.",
    verified = "2026-12-06, WebSearch",
  },
  ["Mankrik"] = {
    fact = "A roaming NPC in the Barrens searching for his missing wife, Mankrik's Wife - one of the most well-known quest-givers in the game.",
    verified = "2026-12-06, WebSearch",
  },
  ["Stalvan Mistmantle"] = {
    fact = "A ghost tied to a Darkshire quest chain in Elwynn Forest/Duskwood, once a respected townsman before turning to dark magic.",
    verified = "2026-12-06, WebSearch",
  },
  ["Gryan Stoutmantle"] = {
    fact = "The commander of the Westfall Brigade, based at Sentinel Hill in Westfall, leading the fight against the Defias Brotherhood.",
    verified = "2026-12-06, WebSearch",
  },
  ["Jaina Proudmoore"] = {
    fact = "The ruler of Theramore Isle in Dustwallow Marsh, leader of its Alliance settlement.",
    verified = "2026-12-06, WebSearch",
  },
  ["Hemet Nesingwary"] = {
    fact = "A big-game hunter who leads an expedition camp in Stranglethorn Vale, known for the Stranglethorn Safari quest chain.",
    verified = "2026-12-06, WebSearch",
  },
  ["Baron Revilgaz"] = {
    fact = "The goblin ruler of Booty Bay in Stranglethorn Vale, who deals with the Bloodsail Buccaneers pirate threat.",
    verified = "2026-12-06, WebSearch",
  },
  ["Verog the Dervish"] = {
    fact = "A centaur commander roaming the Barrens, hunted via a quest chain that starts with defeating his bodyguard Wyeth.",
    verified = "2026-12-06, WebSearch",
  },
  ["Magistrate Henry Maleb"] = {
    fact = "The magistrate of Southshore in Hillsbrad Foothills, giving quests against the Syndicate and other local threats.",
    verified = "2026-12-06, WebSearch",
  },
  ["Marshal Dughan"] = {
    fact = "The Stormwind Army officer in charge of Goldshire and the surrounding area of Elwynn Forest.",
    verified = "2026-12-06, WebSearch",
  },
  ["Thrall"] = {
    fact = "The Warchief of the Horde, found inside Grommash Hold in Orgrimmar.",
    verified = "2026-12-06, WebSearch",
  },
  ["Cairne Bloodhoof"] = {
    fact = "The chieftain of the tauren, found atop High Rise in Thunder Bluff.",
    verified = "2026-12-06, WebSearch",
  },
  ["Magni Bronzebeard"] = {
    fact = "The King of Ironforge and leader of the Bronzebeard dwarves, found at the High Seat in Ironforge.",
    verified = "2026-12-06, WebSearch",
  },
  ["Tyrande Whisperwind"] = {
    fact = "The High Priestess of Elune and leader of the night elves, found at the Temple of the Moon in Darnassus.",
    verified = "2026-12-06, WebSearch",
  },
  ["Sylvanas Windrunner"] = {
    fact = "The Banshee Queen and leader of the Forsaken, ruling from the Undercity beneath Lordaeron's ruins.",
    verified = "2026-12-06, WebSearch",
  },

  -- Teldrassil
  ["Conservator Ilthalaine"] = {
    fact = "A night elf quest-giver at Shadowglen in Teldrassil, who starts new night elves on their earliest quests like 'The Balance of Nature'.",
    verified = "2026-12-06, WebSearch",
  },
  ["Gilshalan Windwalker"] = {
    fact = "A night elf found sitting at the base of Aldrassil in Shadowglen, Teldrassil, who gives early quests like Webwood Venom.",
    verified = "2026-12-06, WebSearch",
  },

  -- Darkshore
  ["Thundris Windweaver"] = {
    fact = "A night elf quest-giver in Auberdine, Darkshore, who sends players after Highborne relics and to scout nearby furbolg camps.",
    verified = "2026-12-06, WebSearch",
  },

  -- Ashenvale
  ["Raene Wolfrunner"] = {
    fact = "The night elf Sentinel who leads the town of Astranaar in Ashenvale, giving quests against the Thistlefur furbolgs.",
    verified = "2026-12-06, WebSearch",
  },

  -- Durotar
  ["Vol'jin"] = {
    fact = "The leader of the Darkspear tribe of trolls; Sen'jin Village in Durotar was founded by him and named for his father, though he himself is found advising Thrall in Orgrimmar.",
    verified = "2026-12-06, WebSearch",
  },
  ["Master Gadrin"] = {
    fact = "An elderly Darkspear troll in Sen'jin Village, Durotar, who leads the effort to reclaim the nearby Echo Isles from the renegade witch doctor Zalazane.",
    verified = "2026-12-06, WebSearch",
    questTitle = "Zalazane",
    previousQuestInChain = "Report to Sen'jin Village",
  },
  ["Zalazane"] = {
    fact = "A witch doctor and former friend of Vol'jin who used dark magic to enslave the Darkspear trolls of the Echo Isles off the coast of Durotar.",
    verified = "2026-12-06, WebSearch",
  },

  -- Mulgore
  ["Chief Hawkwind"] = {
    fact = "The tauren leader of Camp Narache, Mulgore's starting area, who starts the 'Rites of the Earthmother' quest chain that eventually sends players on to Baine Bloodhoof in Bloodhoof Village.",
    verified = "2026-12-06, WebSearch",
    questTitle = "Rites of the Earthmother",
    previousQuestInChain = "A Humble Task",
  },

  -- Stonetalon Mountains
  ["Keeper Albagorm"] = {
    fact = "An Alliance quest-giver stationed at Stonetalon Peak in the Stonetalon Mountains, sending players to scout the nearby Charred Vale.",
    verified = "2026-12-06, WebSearch",
  },

  -- Desolace
  ["Uthek the Wise"] = {
    fact = "A Gelkis centaur shaman near Gelkis Village in Desolace, who offers players an alliance with his clan against their rivals, the Magram.",
    verified = "2026-12-06, WebSearch",
  },

  -- Thousand Needles
  ["Pozzik"] = {
    fact = "A goblin tinker and co-owner of Fizzle and Pozzik's Speedbarge, floating on the Shimmering Deep in Thousand Needles.",
    verified = "2026-12-06, WebSearch",
  },

  -- Un'Goro Crater
  ["Williden Marshal"] = {
    fact = "A human quest-giver at Marshal's Stand in Un'Goro Crater, leader of the Marshal's Expedition exploring the crater.",
    verified = "2026-12-06, WebSearch",
  },

  -- Felwood
  ["Greta Mosshoof"] = {
    fact = "A druidess of the Emerald Circle in Felwood, who sends players to root out the Shadow Council's demonic corruption at Jaedenar.",
    verified = "2026-12-06, WebSearch",
  },

  -- Silithus
  ["Mar'alith"] = {
    fact = "A night elf commander at Cenarion Hold in Silithus, leading the Cenarion Circle's forces there against the silithid.",
    verified = "2026-12-06, WebSearch",
  },

  -- Winterspring
  ["Salfa"] = {
    fact = "A furbolg of the Timbermaw tribe stationed just outside the Timbermaw Hold tunnel entrance in Winterspring, handling reputation with the Timbermaw.",
    verified = "2026-12-06, WebSearch",
  },

  -- Moonglade
  ["Keeper Remulos"] = {
    fact = "The guardian of Moonglade, found at the Shrine of Remulos a short walk west of Nighthaven, overseeing the druids' sacred grove.",
    verified = "2026-12-06, WebSearch",
  },

  -- Redridge Mountains
  ["Marshal Marris"] = {
    fact = "The Stormwind Guard officer in charge of Lakeshire in the Redridge Mountains, giving quests against the Blackrock orcs.",
    verified = "2026-12-06, WebSearch",
  },

  -- Loch Modan
  ["Prospector Ironband"] = {
    fact = "A dwarf running Ironband's Excavation Site in Loch Modan, sending players to deal with troggs disturbing the dig.",
    verified = "2026-12-06, WebSearch",
  },

  -- Wetlands
  ["Glorin Steelbrow"] = {
    fact = "A dwarf quest-giver at Menethil Harbor in the Wetlands, who sends players after a wrecked fleet's cargo.",
    verified = "2026-12-06, WebSearch",
  },

  -- Arathi Highlands
  ["Captain Nials"] = {
    fact = "An Alliance officer at Refuge Pointe in the Arathi Highlands, rallying soldiers against the Syndicate and local bandits.",
    verified = "2026-12-06, WebSearch",
  },

  -- Silverpine Forest
  ["Rane Yorick"] = {
    fact = "A Forsaken rogue of the Deathstalkers found at the Ivar Patch in Silverpine Forest, part of the 'Lost Deathstalkers' quest chain with her sibling Quinn.",
    verified = "2026-12-06, WebSearch",
  },

  -- Tirisfal Glades
  ["Magistrate Sevren"] = {
    fact = "An official in Brill, Tirisfal Glades, tied to the undead-investigation quest chain that starts with the recovery of the Agamand family's remains.",
    verified = "2026-12-06, WebSearch",
  },

  -- The Hinterlands
  ["Primal Torntusk"] = {
    fact = "A forest troll of the Revantusk tribe at Revantusk Village in the Hinterlands, who sends players to rescue her mate Elder Torntusk from the Vilebranch at Jintha'Alor.",
    verified = "2026-12-06, WebSearch",
  },

  -- Burning Steppes
  ["Mayara Brightwing"] = {
    fact = "An Alliance quest-giver at Morgan's Vigil in the Burning Steppes, helping Count Remington Ridgewell track down a lost art object from Blackrock Mountain.",
    verified = "2026-12-06, WebSearch",
  },

  -- Searing Gorge
  ["Master Smith Burninate"] = {
    fact = "A Dark Iron dwarf of the Thorium Brotherhood at Thorium Point in Searing Gorge, giving quests to earn the Brotherhood's trust.",
    verified = "2026-12-06, WebSearch",
  },

  -- Swamp of Sorrows
  ["Fel'zerul"] = {
    fact = "An orc warlock sent by Thrall to the outpost of Stonard in the Swamp of Sorrows, investigating the renegade Atal'ai troll cult at the Temple of Atal'Hakkar.",
    verified = "2026-12-06, WebSearch",
  },

  -- Eastern Plaguelands
  ["Captain Redpath"] = {
    fact = "A human ghost encountered in the Darrowshire event in Eastern Plaguelands, corrupted by the death knight Marduk during the Second War and fought as 'Redpath the Corrupted'.",
    verified = "2026-12-06, WebSearch",
  },

  -- Western Plaguelands
  ["Commander Ashlam Valorfist"] = {
    fact = "The commander of Chillwind Camp in the Western Plaguelands, a key figure in the paladin-only 'Forging the Mightstone' quest chain.",
    verified = "2026-12-06, WebSearch",
  },

  -- Tanaris
  ["Marin Noggenfogger"] = {
    fact = "A goblin in Gadgetzan, Tanaris, creator of the famous Noggenfogger Elixir and giver of the short fetch-quest chain to brew it.",
    verified = "2026-12-06, WebSearch",
  },

  -- Dun Morogh
  ["Grelin Whitebeard"] = {
    fact = "A dwarf at Whitebeard's Encampment in Coldridge Valley, Dun Morogh, whose stolen journal quest chain leads to his brother Senir in Kharanos.",
    verified = "2026-12-06, WebSearch",
  },
}

-- Built once from the table above (not hand-duplicated) so a quest-chain lookup by the ACCEPTED
-- quest's own title (what QuestLoreCommentary.lua actually has at hand) can find the real,
-- confirmed previous quest in the chain, when one was verified above - never a guess, exactly the
-- same "only if actually confirmed" discipline as the rest of this file.
local QUEST_TITLE_TO_PREVIOUS = {}
for _, entry in pairs(ns.NPC_LORE_FACTS) do
    if entry.questTitle and entry.previousQuestInChain then
        QUEST_TITLE_TO_PREVIOUS[entry.questTitle] = entry.previousQuestInChain
    end
end

function ns.PreviousQuestInChain(questTitle)
    if type(questTitle) ~= "string" then return nil end
    return QUEST_TITLE_TO_PREVIOUS[questTitle]
end
