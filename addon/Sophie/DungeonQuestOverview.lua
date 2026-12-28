local _, ns = ...

-- The ForeverDungeonJournal addon's own data (ported into DungeonFallback/*.lua, same source
-- DungeonLookup.lua already reads for loot) lists every dungeon's own real quests directly, each
-- with a real `faction` field and, where one genuinely exists, a `note` field stating its real
-- prerequisite in plain English (e.g. The Stockade's "The Fury Runs Deep" carries
-- `note = "Requires The Dark Iron War before this quest becomes available."`).
--
-- Asking the AI to recall these same facts from training data ("if you genuinely know its real
-- dungeon-specific quests... roughly how many for my faction...") is the exact hallucination-bait
-- pattern root-caused and removed elsewhere in this project (CompanionReactions.lua,
-- ZoneFactDropper.lua, QuestLoreCommentary.lua, ZoneOverview.lua, DungeonBossBriefing.lua):
-- qwen3:8b runs think:false, so it cannot actually judge its own confidence, and an "only if you
-- know" instruction always eventually produces a confidently wrong number.
--
-- This is a ZERO-AI-CALL local lookup instead, same shape as DungeonLookup.lua's own loot answers:
-- counts the
-- real quests directly instead of ever asking anyone to guess, and says NOTHING at all (never a
-- guess) when this dungeon isn't in the real data - "check if real data exists before asking the
-- model to guess," applied by skipping the model entirely once the real data covers the question.
--
-- Fires ONCE EVER per dungeon name per character (persisted, survives /reload) - same "once ever"
-- philosophy as ZoneOverview.lua's first-zone-overview.

local POLL_SECONDS = 5
local CONFIRM_POLLS = 2 -- same border-flicker guard as ZoneOverview.lua

local lastInstanceName
local pendingInstanceName
local pendingCount = 0
local sessionDescribedCount = 0 -- exposed for SessionRecap.lua; counts real announcements only

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Dungeon Quests", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.dungeonQuestOverview = type(db.dungeonQuestOverview) == "table" and db.dungeonQuestOverview or {}
    db.dungeonQuestOverview.seenDungeons = type(db.dungeonQuestOverview.seenDungeons) == "table"
        and db.dungeonQuestOverview.seenDungeons or {}
    return db.dungeonQuestOverview
end

local function inDungeonOrRaid()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "party" or instanceType == "raid")
end

-- True for a quest this faction can actually see. A quest with no faction field at all is
-- neutral/available to both - same convention the real data already uses elsewhere in this
-- project (e.g. DungeonLookup.lua treats a missing field as "no restriction").
local function factionMatches(questFaction, myFaction)
    if type(questFaction) ~= "string" or questFaction == "" then return true end
    return type(myFaction) == "string" and questFaction == myFaction
end

-- Pure real-data lookup, zero AI involved. Returns nil (say nothing) when this dungeon has no
-- real quest data at all, rather than ever falling back to a guess.
local function summarize(name)
    local source = type(ns.DungeonActiveSource) == "function" and ns.DungeonActiveSource()
    if not source then return nil end
    local resolved = type(ns.ResolveDungeonName) == "function" and ns.ResolveDungeonName(source, name)
    if not resolved then return nil end
    local info = source.DB[resolved]
    local quests = type(info) == "table" and info.quests
    if type(quests) ~= "table" or #quests == 0 then return nil end
    local okFaction, myFaction = pcall(UnitFactionGroup, "player")
    myFaction = okFaction and myFaction or nil
    local total, withPrereq = 0, 0
    for _, quest in ipairs(quests) do
        if type(quest) == "table" and factionMatches(quest.faction, myFaction) then
            total = total + 1
            if type(quest.note) == "string" and quest.note ~= "" then withPrereq = withPrereq + 1 end
        end
    end
    if total == 0 then return nil end
    return resolved, total, withPrereq
end
ns.SummarizeDungeonQuests = summarize -- exposed for the debug command and tests

-- Builds and announces the real summary for one dungeon - returns true if it actually said
-- something (real data existed), false if there was nothing grounded to say (never a guess).
local function announce(name)
    local resolved, total, withPrereq = summarize(name)
    if not resolved then return false end
    local prereqPart = withPrereq > 0
        and string.format(" (%d need%s something done first)", withPrereq, withPrereq == 1 and "s" or "")
        or ""
    say(string.format("%s has %d real quest%s on record for you%s.",
        resolved, total, total == 1 and "" or "s", prereqPart))
    return true
end

local function onEnterDungeon(name)
    local remembered = store()
    if not remembered or remembered.seenDungeons[name] then return end
    remembered.seenDungeons[name] = true
    if announce(name) then sessionDescribedCount = sessionDescribedCount + 1 end
end
ns.DungeonQuestOverviewOnEnter = onEnterDungeon -- exposed for tests (bypasses the poll/debounce timer)

local function check()
    if not ns.FeatureEnabled("dungeonBossBriefing") then
        lastInstanceName, pendingInstanceName, pendingCount = nil, nil, 0
        return
    end
    if not inDungeonOrRaid() then
        lastInstanceName, pendingInstanceName, pendingCount = nil, nil, 0
        return
    end
    local okInfo, name = pcall(GetInstanceInfo)
    if not okInfo or type(name) ~= "string" or name == "" then return end
    if lastInstanceName == nil then
        lastInstanceName, pendingInstanceName, pendingCount = name, nil, 0
        onEnterDungeon(name)
        return
    end
    if name == lastInstanceName then pendingInstanceName, pendingCount = nil, 0; return end

    if name == pendingInstanceName then
        pendingCount = pendingCount + 1
    else
        pendingInstanceName, pendingCount = name, 1
    end
    if pendingCount < CONFIRM_POLLS then return end

    lastInstanceName, pendingInstanceName, pendingCount = name, nil, 0
    onEnterDungeon(name)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("dungeonQuestOverview", check, nil) end)

ns.DungeonQuestOverviewsThisSession = function() return sessionDescribedCount end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local seenCount = 0
        if remembered then for _ in pairs(remembered.seenDungeons) do seenCount = seenCount + 1 end end
        return string.format("Dungeon quest overview: %s | dungeons checked: %d | described: %d",
            tostring(ns.FeatureEnabled("dungeonBossBriefing")), seenCount, sessionDescribedCount)
    end)
end

SlashCmdList.SOPHIEDUNGEONQUESTSDEBUG = function()
    local remembered = store()
    local seenCount = 0
    if remembered then for _ in pairs(remembered.seenDungeons) do seenCount = seenCount + 1 end end
    local okInfo, name = pcall(GetInstanceInfo)
    print(string.format(
        "|cff66ccffSophie (dungeon quest debug):|r feature=%s inDungeonOrRaid=%s instance=%s "
        .. "dungeonsCheckedSoFar=%d describedThisSession=%d",
        tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inDungeonOrRaid()),
        tostring(okInfo and name), seenCount, sessionDescribedCount))
    if okInfo and type(name) == "string" and name ~= "" then
        local resolved, total, withPrereq = summarize(name)
        if resolved then
            print(string.format("  real data: %s -> %d quest(s), %d with a prerequisite", resolved, total, withPrereq))
        else
            print("  real data: none on record for this instance")
        end
    end
end
