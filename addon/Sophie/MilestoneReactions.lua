local _, ns = ...

-- Reacts to two real milestones Sophie can detect from local data alone, zero model-recall risk:
-- (1) every 10th character level reached (10, 20, 30...), and (2) the first time this character
-- sets foot on a continent different from the one they started on. Neither asks the model to
-- "remember" a fact that could be wrong - the level number and the zone/continent are both read
-- straight from the real client API, same discipline as every other grounded feature in this
-- addon. Both are persisted PER-CHARACTER and ONCE EVER (not once per session) - same baseline-
-- then-react pattern ZoneMapAutoDiscovery.lua/QuestLoreCommentary.lua already use, so a fresh
-- /reload never re-announces an old milestone or treats the starting continent as "new."

local POLL_SECONDS = 5

-- Hand-written vanilla/Classic-era continent membership - plain WoW geography, not a claim at risk
-- of hallucination the way NPC/quest lore is (this project's actual hallucination problem is the
-- model inventing SPECIFIC facts, not basic map geography). Covers the two standard continents;
-- deliberately only the commonly-leveled zones, including both major cities per continent - an
-- unlisted zone (an instance, a battleground, a zone this table simply hasn't been extended to
-- yet) is just never classified, never guessed at.
local ZONE_CONTINENT = {
    ["Elwynn Forest"] = "Eastern Kingdoms", ["Westfall"] = "Eastern Kingdoms",
    ["Redridge Mountains"] = "Eastern Kingdoms", ["Duskwood"] = "Eastern Kingdoms",
    ["Loch Modan"] = "Eastern Kingdoms", ["Wetlands"] = "Eastern Kingdoms",
    ["Arathi Highlands"] = "Eastern Kingdoms", ["Hillsbrad Foothills"] = "Eastern Kingdoms",
    ["Alterac Mountains"] = "Eastern Kingdoms", ["Silverpine Forest"] = "Eastern Kingdoms",
    ["Tirisfal Glades"] = "Eastern Kingdoms", ["The Hinterlands"] = "Eastern Kingdoms",
    ["Burning Steppes"] = "Eastern Kingdoms", ["Searing Gorge"] = "Eastern Kingdoms",
    ["Badlands"] = "Eastern Kingdoms", ["Swamp of Sorrows"] = "Eastern Kingdoms",
    ["Blasted Lands"] = "Eastern Kingdoms", ["Eastern Plaguelands"] = "Eastern Kingdoms",
    ["Western Plaguelands"] = "Eastern Kingdoms", ["Stranglethorn Vale"] = "Eastern Kingdoms",
    ["Northern Stranglethorn"] = "Eastern Kingdoms", ["Cape of Stranglethorn"] = "Eastern Kingdoms",
    ["Deadwind Pass"] = "Eastern Kingdoms", ["Dun Morogh"] = "Eastern Kingdoms",
    ["Stormwind City"] = "Eastern Kingdoms", ["Ironforge"] = "Eastern Kingdoms",
    ["Undercity"] = "Eastern Kingdoms",
    ["Darkshore"] = "Kalimdor", ["Teldrassil"] = "Kalimdor", ["Ashenvale"] = "Kalimdor",
    ["Durotar"] = "Kalimdor", ["The Barrens"] = "Kalimdor", ["Mulgore"] = "Kalimdor",
    ["Stonetalon Mountains"] = "Kalimdor", ["Desolace"] = "Kalimdor", ["Feralas"] = "Kalimdor",
    ["Dustwallow Marsh"] = "Kalimdor", ["Thousand Needles"] = "Kalimdor", ["Tanaris"] = "Kalimdor",
    ["Un'Goro Crater"] = "Kalimdor", ["Felwood"] = "Kalimdor", ["Silithus"] = "Kalimdor",
    ["Winterspring"] = "Kalimdor", ["Azshara"] = "Kalimdor", ["Moonglade"] = "Kalimdor",
    ["Orgrimmar"] = "Kalimdor", ["Thunder Bluff"] = "Kalimdor", ["Darnassus"] = "Kalimdor",
}

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.milestoneReactions = type(db.milestoneReactions) == "table" and db.milestoneReactions or {}
    return db.milestoneReactions
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Milestone", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Not read at file-load time (CharacterStore may not be populated yet this early) - lazily pulled
-- on first real use below, same convention as HolidayLore.lua's loadPersistedOnce.
local lastAnnouncedLevel10 = 0
local haveLevelBaseline = false
local continentsVisited = {}
local haveContinentBaseline = false
local loadedFromStore = false

local function loadPersistedOnce()
    if loadedFromStore then return end
    local s = store()
    if not s then return end
    loadedFromStore = true
    lastAnnouncedLevel10 = type(s.lastAnnouncedLevel10) == "number" and s.lastAnnouncedLevel10 or 0
    haveLevelBaseline = s.haveLevelBaseline == true
    continentsVisited = type(s.continentsVisited) == "table" and s.continentsVisited or {}
    haveContinentBaseline = s.haveContinentBaseline == true
end

local lastLevelMilestoneAnnounced -- for the debug command only
local lastContinentAnnounced -- for the debug command only

-- Treating "current milestone > 0" as "just crossed it" would falsely tell a character first
-- seen at level 23 "you just reached level 20," even though that happened long ago. Uses the same
-- baseline-then-react pattern checkContinentMilestone already uses below: the very first
-- observation silently records the CURRENT milestone as already-announced (nothing to react to,
-- since nothing was just crossed) - only a milestone crossed AFTER that baseline exists ever
-- triggers a reaction.
local function checkLevelMilestone()
    local okLevel, level = pcall(UnitLevel, "player")
    if not okLevel or type(level) ~= "number" then return end
    local milestone = math.floor(level / 10) * 10
    if not haveLevelBaseline then
        haveLevelBaseline = true
        lastAnnouncedLevel10 = milestone
        local s = store()
        if s then
            s.haveLevelBaseline = true
            s.lastAnnouncedLevel10 = milestone
        end
        return
    end
    if milestone < 10 or milestone <= lastAnnouncedLevel10 then return end
    lastAnnouncedLevel10 = milestone
    lastLevelMilestoneAnnounced = milestone
    local s = store()
    if s then s.lastAnnouncedLevel10 = milestone end
    local prompt = string.format(
        "I just reached level %d - a real milestone level. Give me a genuine, upbeat one-sentence "
        .. "reaction to hitting this level specifically, for my speech bubble. Don't invent any "
        .. "specific lore/zone/quest fact - just react to the achievement itself.", milestone)
    ns.EnqueueAutomaticAsk(prompt)
end

local function checkContinentMilestone()
    local okZone, zone = pcall(GetZoneText)
    if not okZone or type(zone) ~= "string" or zone == "" then return end
    local continent = ZONE_CONTINENT[zone]
    if not continent then return end -- not in the known table - never guessed
    if not haveContinentBaseline then
        haveContinentBaseline = true
        continentsVisited[continent] = true
        local s = store()
        if s then
            s.haveContinentBaseline = true
            s.continentsVisited = continentsVisited
        end
        return
    end
    if continentsVisited[continent] then return end
    continentsVisited[continent] = true
    lastContinentAnnounced = continent
    local s = store()
    if s then s.continentsVisited = continentsVisited end
    local prompt = string.format(
        "I just set foot on %s for the first time this character - a real milestone, a different "
        .. "continent than where I started. Give me a genuine, upbeat one-sentence reaction to "
        .. "this specific milestone, for my speech bubble. Don't invent any specific lore/zone/"
        .. "quest fact - just react to reaching a new continent.", continent)
    ns.EnqueueAutomaticAsk(prompt)
end

local function check()
    if not ns.FeatureEnabled("durabilityWatcher") then return end
    loadPersistedOnce()
    checkLevelMilestone()
    checkContinentMilestone()
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("milestoneReactions", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Milestone reactions: %s | last level milestone: %s | last continent: %s",
            tostring(ns.FeatureEnabled("durabilityWatcher")), tostring(lastAnnouncedLevel10),
            tostring(lastContinentAnnounced))
    end)
end

SlashCmdList.SOPHIEMILESTONEDEBUG = function()
    loadPersistedOnce()
    local okLevel, level = pcall(UnitLevel, "player")
    local okZone, zone = pcall(GetZoneText)
    print(string.format(
        "|cff66ccffSophie (milestone debug):|r feature=%s currentLevel=%s lastAnnouncedLevel10=%d haveLevelBaseline=%s",
        tostring(ns.FeatureEnabled("durabilityWatcher")), tostring(okLevel and level or "?"),
        lastAnnouncedLevel10, tostring(haveLevelBaseline)))
    print(string.format("  current zone=%s continent=%s haveBaseline=%s",
        tostring(okZone and zone or "?"), tostring(okZone and ZONE_CONTINENT[zone] or "unknown/unlisted"),
        tostring(haveContinentBaseline)))
    local visited = {}
    for name in pairs(continentsVisited) do visited[#visited + 1] = name end
    print("  continents visited this character: " .. (next(visited) and table.concat(visited, ", ") or "none yet"))
end
