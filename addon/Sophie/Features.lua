local _, ns = ...

-- Central feature registry: per-feature on/off state (SophieDB.features[key], default on) so
-- every feature file can read its own flag via ns.FeatureEnabled("key") before doing its work.
-- Grows as each feature file gets its own flag registered here. Never list a feature here that
-- doesn't have a real file backing it yet - that would show a checkbox for something that
-- doesn't exist.

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.features = type(db.features) == "table" and db.features or {}
    return db.features
end

local function defaultsOff(key)
    if type(ns.FEATURES) ~= "table" then return false end
    for _, f in ipairs(ns.FEATURES) do
        if f.key == key then return f.defaultOff == true end
    end
    return false
end

function ns.FeatureEnabled(key)
    local features = store()
    if not features then return not defaultsOff(key) end
    local value = features[key]
    if value == nil then return not defaultsOff(key) end
    return value == true
end

function ns.SetFeatureEnabled(key, value)
    local features = store()
    if not features then return end
    features[key] = value == true
    if value == true then
        local db = _G.SophieDB
        if type(db) == "table" and type(db.autoDisabledFeatures) == "table" then
            db.autoDisabledFeatures[key] = nil
        end
    end
end

-- Nothing listed here refers to a file that doesn't exist. Many closely-related features are
-- folded under one checkbox apiece instead of one-checkbox-per-file, to keep the Options panel
-- manageable. Each merged-away feature's own .lua file is untouched and still does its own
-- thing - it just checks the SURVIVING entry's key instead of its own, so one toggle controls
-- the whole group. Kept separate anywhere turning one off without the other is a deliberate,
-- real choice (e.g. auctionScanFast's own disconnect-risk tradeoff, spotifyShareAutoplay's own
-- default behavior) rather than just visual clutter.
ns.FEATURES = {
    { key = "goldTracker", category = "Economy & Crafting", label = "Session gold tracker.", command = "/sophiegold" },
    { key = "durabilityWatcher", category = "Leveling & Quests", label = "Nudges you about gear durability, rested XP, new mounts/pets, reputation milestones, and other level/achievement milestones.", command = nil },
    { key = "selfBuffReminder", category = "Leveling & Quests", label = "Reminds you to reapply your class's long-duration self-buff when it's missing, out of combat.", command = "/sophiedebug selfbuff" },
    { key = "itemWatchlist", category = "Economy & Crafting", label = "Alerts you when a named item lands in your bags.", command = "say \"watch for <item>\" / \"stop watching <item>\" / \"my watchlist\", /sophiedebug watchlist list" },
    { key = "npcWatch", category = "Companion & Flavor", label = "Alerts you when a named NPC is nearby, and checks back in after an hour.", command = "say \"look out for <NPC>\" / \"stop looking out for <NPC>\", /sophiedebug npcwatch list" },
    { key = "killTracker", category = "Combat & PvP Awareness", label = "Tracks your kills (exact inside a battleground, approximate outside one) and makes a dry remark when you kill a much-lower-level enemy player.", command = "/sophiekills, /sophiedebug kills" },
    { key = "gearGapAdvisor", category = "Economy & Crafting", label = "Gear & loot advisor: checks empty slots, advises on bag loot upgrades and item stats, rates your whole gearset, and finds dungeon-drop weapons matching your level.", command = "/sophiegear, /sophiebags, /sophieitemcheck <item>, /sophiegearset, ask Sophie \"best sword for level 32\"" },
    { key = "bagJunkAdvisor", category = "Economy & Crafting", label = "Shows your bag junk's vendor value, and auto-sells/auto-repairs (if affordable) at an open merchant.", command = "/sophiejunk, /sophiedebug vendor" },
    { key = "highestHitTracker", category = "Combat & PvP Awareness", label = "Tracks your biggest hit and heal, and announces a new personal best.", command = "/sophiedebug hit, /sophiedebug heal" },
    { key = "closeCallDetector", category = "Combat & PvP Awareness", label = "In-character reaction when you survive a close call or when you die.", command = "/sophiedebug closecall, /sophiedebug death" },
    { key = "fightRecap", category = "Combat & PvP Awareness", label = "Recaps your last fight's damage done and taken, on request or automatically after a boss fight.", command = "/sophiedebug fightrecap" },
    { key = "pvpFlagAlert", category = "Combat & PvP Awareness", label = "Alerts you to PvP flag status changes, Arathi Basin flag caps, and entering a known world-PvP zone.", command = "/sophiedebug pvpflag, /sophiedebug abflag, /sophiedebug worldpvpzone" },
    { key = "elitePresenceWarning", category = "Combat & PvP Awareness", label = "Warns you about nearby danger: elite mobs, enemy-faction players, and large player gatherings.", command = "/sophiedebug lite, /sophiedebug nemy, /sophiedebug cluster" },
    { key = "directionArrow", category = "Leveling & Quests", label = "Shows a direction arrow to a place you ask for.", command = "/sophiecancel, /sophiewhereami, /sophiemapid" },
    { key = "trainerCheck", category = "Leveling & Quests", label = "Checks what you can train when a trainer window opens.", command = "/sophiedebug train" },
    { key = "nearbyQuestNpc", category = "Leveling & Quests", label = "Pings you when an important quest NPC (rare or boss kill target) is nearby.", command = "/sophiedebug npc" },
    { key = "naturalLanguageCommand", category = "Companion & Flavor", label = "Lets Sophie understand plain-language requests instead of only slash commands.", command = nil, hidden = true },
    { key = "gatheringNodePing", category = "Leveling & Quests", label = "Pings nearby herb/ore nodes that match your professions.", command = "/sophiedebug node" },
    { key = "professionCooldownReminder", category = "Endgame & Raiding", label = "Raid readiness: profession cooldowns, world buffs, raid lockouts, and a consumable check before a boss pull (the consumable check needs the AI).", command = "ask Sophie \"profession cooldowns\", /sophiedebug profcooldown [all], /sophiedebug worldbuff, /sophielockouts, /sophieprep <raid or dungeon>" },
    { key = "auctionScan", category = "Economy & Crafting", label = "Scans the Auction House, advises on market demand, and tracks gold already sold plus gold still on the way.", command = "/sophiescan, /sophiemarket, /sophieincoming" },
    { key = "auctionScanFast", category = "Economy & Crafting", label = "Uses the faster bulk Auction House scan when it's available (has its own 15-minute cooldown and can occasionally disconnect on busy servers); turn this off to always use the slower, safer scan instead.", command = "/sophiescan (automatic)" },
    { key = "professionAdvisor", category = "Economy & Crafting", label = "Advises on what to craft with your professions.", command = "/sophiecraft" },
    { key = "sessionGoal", category = "Companion & Flavor", label = "Sets a goal for the session and checks in on it.", command = "/sophiedebug goal", hidden = true },
    { key = "welcomeBack", category = "Leveling & Quests", label = "Greets you after a long absence.", command = nil, hidden = true },
    { key = "zoneOverview", category = "Leveling & Quests", label = "Gives a zone overview on first entry, ambient atmosphere while you're there, and a reflection when you revisit it later (needs the AI).", command = "/sophiedebug zone, /sophiezoneforget, /sophiedebug fact, /sophiedebug zonehistory" },
    { key = "questSummary", category = "Leveling & Quests", label = "Summarizes a quest's practical details and lore when you accept it, compares its reward to your gear, and mentions elite/group quests (needs the AI).", command = "/sophiedebug summary, /sophiedebug lore, /sophiequest" },
    { key = "companionOpinion", category = "Companion & Flavor", label = "Gives an honest opinion of your playstyle.", command = "/sophieopinion", hidden = true },
    { key = "companionDiary", category = "Companion & Flavor", label = "Writes a session diary entry from Sophie's perspective.", command = "/sophiediary", hidden = true },
    { key = "companionStory", category = "Companion & Flavor", label = "Writes a narrative chronicle spanning multiple sessions.", command = "/sophiestory", hidden = true },
    { key = "companionAdvice", category = "Companion & Flavor", label = "Gives overall advice on what to do next (needs the AI).", command = "/sophieadvice", hidden = true },
    { key = "sessionRecap", category = "Leveling & Quests", label = "Recaps the session.", command = "/sophierecap", hidden = true },
    { key = "companionChat", category = "Companion & Flavor", label = "Ambient companion chat: unprompted remarks, holiday/season comments, reactions to rare spawns and milestones, and invented flavor text for items that don't have any (needs the AI).", command = "/sophiedebug chat, /sophiedebug holiday, /sophiedebug creature, /sophieflavor <item link or name>" },
    { key = "enemyNemesis", category = "Combat & PvP Awareness", label = "Remembers rivals - enemy players and tough mobs - and can write a dramatic wanted-poster bounty for one (the poster needs the AI).", command = "/sophienemesis, /sophiepvenemesis, /sophiewanted [name]" },
    { key = "keybindAdvisor", category = "AI-Written Actions", label = "Writes a keybind layout for unbound action slots, suggests battle pet names, and writes /say or /emote lines for a moment you describe.", command = "/sophiekeybinds, /sophiepetname, /sophieemote <describe the moment>" },
    { key = "companionMacro", category = "AI-Written Actions", label = "Writes custom macros or a one-off script for you to review before running.", command = "/sophiemacro <what you want>, /sophiemacro undo, /sophierun <what you want>, confirm, cancel" },
    { key = "loreTriviaGame", category = "Companion & Flavor", label = "Plays a WoW lore trivia game, and times friendly bets on killing a nearby mob, both for bragging rights (the trivia needs the AI).", command = "/sophiequiz, /sophiequiz cancel, /sophiebet, /sophiedebug bet" },
    { key = "pvpRatingAdvisor", category = "Combat & PvP Awareness", label = "Comments on your PvP progress: rank changes, rated-PvP stats (Forever has none, so this says so honestly), and a long-term summary (needs the AI).", command = "/sophiepvpstats, /sophiedebug pvprank, ask Sophie for a pvp summary" },
    { key = "factIndex", category = "Companion & Flavor", label = "Keeps track of facts about your character (class, race, faction, level, professions, rested XP) for \"what do you know about me\" questions.", command = "/sophiedebug facts, /sophiedebug facts removealt <name>", hidden = true },
    { key = "feedbackCorrection", category = "Companion & Flavor", label = "Logs feedback on Sophie's last reply when you say \"good tip\" or \"bad tip\".", command = "say \"good tip\"/\"bad tip\", /sophiedebug feedback", hidden = true },
    { key = "implicitPreferenceLearning", category = "Economy & Crafting", label = "Learns your junk-disposal habit (sell/destroy/disenchant) from what you actually do.", command = "/sophiedebug preferences", hidden = true },
    { key = "sessionAnomalyWatcher", category = "Companion & Flavor", label = "Flags a session with unusually many or few deaths compared to your own average.", command = "/sophiedebug anomaly", hidden = true },
    { key = "guildBankScanner", category = "Economy & Crafting", label = "Remembers what you see in the guild bank and answers \"does the guild bank have X\".", command = "ask Sophie \"does the guild bank have X\", /sophiedebug guildbank" },
    { key = "uiLayoutSwitcher", category = "Companion & Flavor", label = "Switches to one of your saved Edit Mode HUD layouts by name.", command = "/sophieui <name>, /sophiedebug ui" },
    { key = "sophieRelay", category = "Companion & Flavor", label = "Experimental cross-player messaging with other Sophie users.", command = "/sophierelay add|remove|list|send", hidden = true },
    { key = "auctionFriendWatch", category = "Economy & Crafting", label = "Experimental: ask a relay contact to tell you when an item shows up at their Auction House.", command = "/sophierelay watchah <friend> <item> / auctionwatches", hidden = true },
    { key = "inventoryCheck", category = "Companion & Flavor", label = "Experimental: ask a relay contact how many of an item they have in their bags.", command = "/sophierelay checkbags <friend> <item>", hidden = true },
    { key = "dungeonBossBriefing", category = "Endgame & Raiding", label = "Dungeon & raid info: boss readiness reactions, quest breakdowns, dungeon suggestions, group loot roll advice, and leave-recaps with a world boss sighting alert.", command = "/sophiedebug boss, /sophiedebug dungeonquests, /sophiedungeon, /sophiedebug lootroll, /sophiedebug instance, /sophiedebug worldboss" },
    { key = "historyControl", category = "Companion & Flavor", label = "Lets you inspect, clear, export, or turn off your conversation history with Sophie.", command = "/sophiehistory show|clear|export|off|on" },
    { key = "spotifyControl", category = "Companion & Flavor", label = "Controls Spotify: now-playing, play/pause/skip, sharing with a connected friend, and (after one-time setup) searching and queueing songs and playlists.", command = "/sophiespotify nowplaying|playpause|next|previous|share <name>|clientid <id>|setup|searchplay <song>|searchqueue <song>|playlists|playplaylist <name>" },
    { key = "sophieConnections", category = "Companion & Flavor", label = "Lets you connect with other Sophie users so features like Spotify sharing can message each other.", command = "/sophieconnect connect|remove|list <name>, /sophiedebug connections" },
    -- KEPT SEPARATE from spotifyControl on purpose: lets a player turn off just the
    -- auto-play-on-share behavior without losing manual Spotify control.
    { key = "spotifyShareAutoplay", category = "Companion & Flavor", label = "When a connected friend shares what they're playing, automatically plays it on your own Spotify too.", command = "(automatic - see sophieConnections)" },
    { key = "threatMeter", category = "Combat & PvP Awareness", label = "Shows a small draggable threat meter for your current target.", command = "/sophiedebug threat" },
}

ns.FEATURE_GROUPS = {}
