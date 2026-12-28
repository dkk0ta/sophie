local _, ns = ...

-- Not invented lore-blending, but a genuine retrospective grounded in what the player ACTUALLY did
-- in a zone before - quests completed there, tracked going forward from today. There's no API to
-- retroactively know PAST completions from before this file existed, so history only starts
-- accumulating from now on - a zone visited only before this shipped won't have anything to recall
-- yet, an honest limitation, not a bug.
--
-- QUEST_TURNED_IN is a real, standard, long-used addon event (quest completion) - nowhere near the
-- COMBAT_LOG_EVENT_UNFILTERED/PLAYER_DEAD risk category that has caused ADDON_ACTION_FORBIDDEN
-- incidents elsewhere in this project, safe to register directly, unlike every polling-only
-- feature elsewhere in this addon.
--
-- Fires the actual reflection once per zone-visit (not on every tiny border-cross), only when
-- there's real recorded history to draw on - skips entirely for a zone with nothing logged yet.

local MIN_RETURN_GAP = 1800 -- don't reflect again on the same zone within 30 real minutes
local MAX_QUESTS_PER_ZONE = 25 -- bounded, oldest dropped first

local currentZone
-- GetTime() itself survives a /reload (only a full client relaunch resets it), but currentZone
-- (in-memory) gets wiped - without persisting pendingAskAt, the very next poll after a reload
-- would see "entering" the zone you're already standing in, find real quest history for it, and
-- fire an immediate, real AI ask and reflection line even if one was just shown minutes ago.
-- Persisted into the same zoneHistory SavedVariables table this file already uses for quest
-- history.
local pendingAskAt

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.zoneHistory = type(db.zoneHistory) == "table" and db.zoneHistory or {}
    return db.zoneHistory
end

-- zone name -> time() of last reflection (mirrors persisted copy). time(), not GetTime() -
-- this cooldown is meant to survive a full relog (30 real minutes can easily span one), and
-- GetTime() resets to ~0 on a real relog, letting a previous session's stored value read as
-- AHEAD of the new session's clock and silently block re-reflecting on a zone for hours.
-- (pendingAskAt below
-- deliberately stays GetTime()-based - it's compared against ns.LastReplyAt, a non-persisted,
-- same-session-only, GetTime()-based signal from AskQueue.lua.)
local lastReflectedZoneAt = {}
local restoredReflectState = false
local function restoreReflectState()
    local saved = store()
    if not saved then return end
    if type(saved.lastReflectedZoneAt) == "table" then
        for zone, at in pairs(saved.lastReflectedZoneAt) do
            if type(zone) == "string" and type(at) == "number" then lastReflectedZoneAt[zone] = at end
        end
    end
end

local questFrame = CreateFrame("Frame")
questFrame:RegisterEvent("QUEST_TURNED_IN")
questFrame:SetScript("OnEvent", function(_, _, questId)
    if not ns.FeatureEnabled("zoneOverview") then return end
    local history = store()
    if not history then return end
    local okZone, zone = pcall(GetZoneText)
    if not okZone or type(zone) ~= "string" or zone == "" then return end
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetTitleForQuestID) ~= "function" then return end
    local okTitle, title = pcall(C_QuestLog.GetTitleForQuestID, questId)
    if not okTitle or type(title) ~= "string" or title == "" then return end
    history[zone] = type(history[zone]) == "table" and history[zone] or { quests = {} }
    local quests = history[zone].quests
    if #quests >= MAX_QUESTS_PER_ZONE then table.remove(quests, 1) end
    quests[#quests + 1] = title
end)

-- This prompt only ever hands the model bare quest TITLES (no objective/story text - there's no
-- API to retroactively know a PAST quest's full text, see this file's own header note). Simply
-- telling it to be "grounded in those real quests - not invented lore" is not enough: an 8B local
-- model cannot actually follow that instruction when it has no real content to ground on, so it
-- fills the gap with a plausible-sounding but fabricated specific story instead (e.g. inventing a
-- named villain or faction plot that has nothing to do with the real quest). "Don't guess" cannot
-- make a small local model know facts it was never given.
--
-- Fix: stop asking for anything "grounded in" quests the model has no real content for at all -
-- explicitly forbid inventing ANY specific plot detail (no named villains, factions, enemies, or
-- story outcomes) beyond the quest names themselves. A vague-but-true reaction to "I did these
-- quests" is honest; a specific-but-invented plot is not, even when it sounds plausible.
local function askReflection(zone, quests)
    local prompt = string.format(
        'I just walked back into "%s". I actually completed these real quests here before: %s - '
        .. 'but I only have their NAMES here, not their real objectives or story. Give me a '
        .. 'genuine, brief "look back" reflection on having completed them - react warmly/proudly, '
        .. 'referencing the quest names themselves if it feels natural, but do NOT invent any '
        .. 'specific plot detail (no named villains, factions, enemies, or story outcomes) since '
        .. "you don't actually know what happened in them beyond their titles. 1-2 short sentences "
        .. 'for my speech bubble.',
        zone, table.concat(quests, ", "))
    pendingAskAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingAskAt = nil end end)
end

local function checkZone()
    if not restoredReflectState then restoredReflectState = true; restoreReflectState() end
    if not ns.FeatureEnabled("zoneOverview") then return end
    if pendingAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingAskAt then pendingAskAt = nil
        else return end
    end
    local okZone, zone = pcall(GetZoneText)
    if not okZone or type(zone) ~= "string" or zone == "" then return end
    if zone == currentZone then return end
    currentZone = zone
    local history = store()
    local entry = history and history[zone]
    if not entry or type(entry.quests) ~= "table" or #entry.quests == 0 then return end
    local last = lastReflectedZoneAt[zone]
    if last and (time() - last) < MIN_RETURN_GAP then return end
    lastReflectedZoneAt[zone] = time()
    history.lastReflectedZoneAt = type(history.lastReflectedZoneAt) == "table" and history.lastReflectedZoneAt or {}
    history.lastReflectedZoneAt[zone] = lastReflectedZoneAt[zone]
    askReflection(zone, entry.quests)
end

C_Timer.NewTicker(5, function() ns.SafeCall("zoneHistoryRecap", checkZone, nil) end)

-- "lastReflectedZoneAt" is a reserved bookkeeping key living alongside real zone-name keys in the
-- same table - excluded here so it doesn't inflate the zone count by one.
local function countZones(history)
    local count = 0
    if history then
        for zone in pairs(history) do
            if zone ~= "lastReflectedZoneAt" then count = count + 1 end
        end
    end
    return count
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Zone history recap: %s | zones with real history: %d",
            tostring(ns.FeatureEnabled("zoneOverview")), countZones(store()))
    end)
end

-- Reachable via /sophiedebug zonehistory (see DebugDispatcher.lua).
SlashCmdList.SOPHIEZONEHISTORYDEBUG = function()
    local history = store()
    local zonesTracked = countZones(history)
    print(string.format("|cff66ccffSophie (zone history debug):|r feature=%s currentZone=%s zonesWithHistory=%d",
        tostring(ns.FeatureEnabled("zoneOverview")), tostring(currentZone), zonesTracked))
    local entry = history and currentZone and history[currentZone]
    if entry and #entry.quests > 0 then
        print("  recorded quests here: " .. table.concat(entry.quests, ", "))
    else
        print("  no recorded quests for the current zone yet.")
    end
end
