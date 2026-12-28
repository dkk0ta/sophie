local _, ns = ...

-- Reacts the first time this character's real PvP rank title (UnitPVPName, the classic-era
-- Private-through-Grand-Marshal/High Warlord ladder - see PvpRatingAdvisor.lua's own header for
-- why this is the real API for THIS era, distinct from retail honor currency/rated brackets) is
-- seen to CHANGE from the last known value - a genuine rank-up (or rank-down, decay exists on this
-- ladder too), never guessed, since the title string itself is the real client-reported value.
--
-- GENUINELY UNVERIFIED on this server, same honest caveat PvpRatingAdvisor.lua already carries:
-- if UnitPVPName never returns a real title here, this feature simply never fires (a safe no-op,
-- not a crash) - run /sophiedebug pvprank to check what's actually available.

local POLL_SECONDS = 30 -- a rank title changes rarely; no need to poll quickly

-- Real, WebSearch-verified rank 1-14 order for the classic-era PvP rank ladder (confirmed against
-- two independent sources, AND confirmed Forever-specific via a datamined-strings article that
-- calls these "the vanilla PvP ranks" with no renames - both faction lists are unchanged from
-- standard vanilla on this server). Needed because UnitPVPName returns a bare title STRING, and
-- comparing two titles with plain string ">" would do alphabetical comparison, not rank order
-- (e.g. "Corporal" < "Private" alphabetically despite being a HIGHER rank) - a real bug caught and
-- fixed before this ever shipped. An unrecognized title (API drift, a renamed rank this table
-- hasn't been updated for) simply isn't in this table - direction is left unknown rather than
-- guessed, see checkDirection below.
local RANK_ORDER = {
    ["Private"] = 1, ["Scout"] = 1,
    ["Corporal"] = 2, ["Grunt"] = 2,
    ["Sergeant"] = 3, -- shared name, same rank, both factions
    ["Master Sergeant"] = 4, ["Senior Sergeant"] = 4,
    ["Sergeant Major"] = 5, ["First Sergeant"] = 5,
    ["Knight"] = 6, ["Stone Guard"] = 6,
    ["Knight-Lieutenant"] = 7, ["Blood Guard"] = 7,
    ["Knight-Captain"] = 8, ["Legionnaire"] = 8,
    ["Knight-Champion"] = 9, ["Centurion"] = 9,
    ["Lieutenant Commander"] = 10, ["Champion"] = 10,
    ["Commander"] = 11, ["Lieutenant General"] = 11,
    ["Marshal"] = 12, ["General"] = 12,
    ["Field Marshal"] = 13, ["Warlord"] = 13,
    ["Grand Marshal"] = 14, ["High Warlord"] = 14,
}

-- Returns "up", "down", or nil (unknown/unrecognized title on either side - never guessed).
local function rankDirection(previousRank, newRank)
    local previousOrder, newOrder = RANK_ORDER[previousRank], RANK_ORDER[newRank]
    if not previousOrder or not newOrder or previousOrder == newOrder then return nil end
    return (newOrder > previousOrder) and "up" or "down"
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.pvpRankReaction = type(db.pvpRankReaction) == "table" and db.pvpRankReaction or {}
    return db.pvpRankReaction
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: PvP Rank", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Not read at file-load time (CharacterStore may not be populated yet this early) - lazily pulled
-- on first real use below, same convention as HolidayLore.lua's loadPersistedOnce.
local lastKnownRank
local haveBaseline = false
local loadedFromStore = false

local function loadPersistedOnce()
    if loadedFromStore then return end
    local s = store()
    if not s then return end
    loadedFromStore = true
    lastKnownRank = s.lastKnownRank
    haveBaseline = s.haveBaseline == true
end

-- On this server, UnitPVPName("player") does NOT return a real PvP rank title at all - it returns
-- the player's own character name and realm (same shape as CharacterStore.lua's CharacterKey()),
-- not anything resembling "Private"/"Scout"/etc. Same family of API quirk as GetRealmName()'s own
-- empty-string bug on this client - the API exists and doesn't error, it just doesn't return what
-- its name promises here. A real PvP rank title is never the player's own character name, so that
-- specific shape is treated as "no real rank data available here" (the same honest no-op this
-- file already has for "API missing entirely"), rather than trusted blindly and used to drive a
-- fabricated "rank changed" reaction later.
local function pvpRankTitle()
    if type(UnitPVPName) ~= "function" then return nil end
    local ok, name = pcall(UnitPVPName, "player")
    if not (ok and type(name) == "string" and name ~= "") then return nil end
    local okOwnName, ownName = pcall(UnitName, "player")
    if okOwnName and type(ownName) == "string" and ownName ~= "" and name:find(ownName, 1, true) then
        return nil
    end
    return name
end

local function check()
    if not ns.FeatureEnabled("pvpRatingAdvisor") then return end
    loadPersistedOnce()
    local rank = pvpRankTitle()
    if not rank then
        -- Cleans up a baseline persisted BEFORE this filter existed (from UnitPVPName returning
        -- the player's own name) - once contaminated data is detected, reset so the debug
        -- command/StatusProviders line no longer shows a stale fake "rank".
        if haveBaseline and type(lastKnownRank) == "string" then
            local okOwnName, ownName = pcall(UnitName, "player")
            if okOwnName and type(ownName) == "string" and ownName ~= "" and lastKnownRank:find(ownName, 1, true) then
                haveBaseline = false
                lastKnownRank = nil
                local s = store()
                if s then
                    s.haveBaseline = false
                    s.lastKnownRank = nil
                end
            end
        end
        return -- API not returning anything real on this server - never guessed
    end
    if not haveBaseline then
        haveBaseline = true
        lastKnownRank = rank
        local s = store()
        if s then
            s.haveBaseline = true
            s.lastKnownRank = rank
        end
        return
    end
    if rank == lastKnownRank then return end
    local previousRank = lastKnownRank
    local direction = rankDirection(previousRank, rank)
    lastKnownRank = rank
    local s = store()
    if s then s.lastKnownRank = rank end
    local directionClause
    if direction == "up" then
        directionClause = "treat it as a step up, it's good news"
    elseif direction == "down" then
        directionClause = "it's a step down, keep the tone light/encouraging rather than discouraging"
    else
        -- Neither title matched the known rank-order table - don't guess which direction this is,
        -- just react to the change itself honestly.
        directionClause = "I'm not telling you whether this is higher or lower, just react to the change itself"
    end
    local prompt = string.format(
        'My real PvP rank title just changed from "%s" to "%s" (this is the actual client-reported '
        .. 'title, not a guess). Give me a genuine, short reaction to this specific change - %s - '
        .. 'for my speech bubble. 1-2 sentences, don\'t invent any specific numeric detail I '
        .. "haven't given you.",
        previousRank, rank, directionClause)
    ns.EnqueueAutomaticAsk(prompt)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("pvpRankReaction", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("PvP rank reaction: %s | last known rank: %s",
            tostring(ns.FeatureEnabled("pvpRatingAdvisor")), tostring(lastKnownRank))
    end)
end

SlashCmdList.SOPHIEPVPRANKDEBUG = function()
    loadPersistedOnce()
    print(string.format(
        "|cff66ccffSophie (PvP rank debug):|r feature=%s UnitPVPName available=%s haveBaseline=%s",
        tostring(ns.FeatureEnabled("pvpRatingAdvisor")), tostring(type(UnitPVPName) == "function"),
        tostring(haveBaseline)))
    local okRaw, rawTitle = pcall(UnitPVPName, "player")
    print("  raw UnitPVPName() return: " .. tostring(okRaw and rawTitle or "(call failed)"))
    print("  filtered rank title (nil if it looked like your own name, not a real rank): " .. tostring(pvpRankTitle()))
    print("  last known (persisted) rank: " .. tostring(lastKnownRank))
end
