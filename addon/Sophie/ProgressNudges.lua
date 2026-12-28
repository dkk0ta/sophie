local _, ns = ...

-- Reputation milestones + "almost there" achievement nudges - both proactive, purely mechanical
-- (no AI needed), same polling-only pattern as every other passive feature. Reputation via the
-- classic-style GetNumFactions/GetFactionInfo globals (with a C_Reputation fallback - see below);
-- achievement progress only checks TRACKED/watched achievements (GetTrackedAchievements, if
-- present) rather than scanning the entire achievement database, which would be far too expensive
-- and mostly irrelevant to what the player actually cares about right now.

local POLL_SECONDS = 15
local NEAR_COMPLETE_RATIO = 0.8 -- 80%+ of the way to an achievement criterion counts as "close"

local lastStanding = {} -- faction name -> standingId

-- Persisted into SophieDB so a /reload can't un-flag an achievement already sitting at >=80%
-- progress and re-announce it every time the player reloads.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.progressNudges = type(db.progressNudges) == "table" and db.progressNudges or {}
    db.progressNudges.nearComplete = type(db.progressNudges.nearComplete) == "table" and db.progressNudges.nearComplete or {}
    return db.progressNudges
end
local lastNearComplete = setmetatable({}, {
    __index = function(_, achievementId) local s = store(); return s and s.nearComplete[achievementId] end,
    __newindex = function(_, achievementId, value) local s = store(); if s then s.nearComplete[achievementId] = value end end,
})

local function say(title, message)
    if type(ns.ShowToast) == "function" then ns.ShowToast(title, message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function integer(value)
    return type(value) == "number" and value == math.floor(value)
end

-- A bare GetNumFactions/GetFactionInfo pair is the same shape of assumption that turned out wrong
-- for several other bare globals on this client (GetItemInfo, GetSpellInfo, etc - only their C_*
-- namespaced form exists). Tries C_Reputation's modern, table-returning equivalent first
-- (GetNumFactions/GetFactionDataByIndex - `.reaction` is the standing number, `.isHeader` the
-- header flag, same field names Blizzard's own FrameXML uses), falls back to the bare globals.
local function getNumFactions()
    if type(C_Reputation) == "table" and type(C_Reputation.GetNumFactions) == "function" then
        local ok, num = pcall(C_Reputation.GetNumFactions)
        if ok and type(num) == "number" then return num end
    end
    if type(GetNumFactions) == "function" then
        local ok, num = pcall(GetNumFactions)
        if ok and type(num) == "number" then return num end
    end
    return nil
end

local function getFactionInfo(index)
    if type(C_Reputation) == "table" and type(C_Reputation.GetFactionDataByIndex) == "function" then
        local ok, info = pcall(C_Reputation.GetFactionDataByIndex, index)
        if ok and type(info) == "table" then
            return info.name, info.reaction, info.name ~= nil, info.isHeader
        end
    end
    if type(GetFactionInfo) == "function" then
        local ok, name, _, standingId, _, _, _, _, _, _, hasRep, _, isHeader = pcall(GetFactionInfo, index)
        if ok then return name, standingId, hasRep, isHeader end
    end
    return nil
end

local function checkReputation()
    if not ns.FeatureEnabled("durabilityWatcher") then return end
    local numFactions = getNumFactions()
    if not numFactions then return end
    for index = 1, numFactions do
        local name, standingId, hasRep, isHeader = getFactionInfo(index)
        if not isHeader and type(name) == "string" and hasRep and integer(standingId) then
            local last = lastStanding[name]
            if last and standingId > last then
                say("Sophie: Reputation", string.format("You're now %s with %s!",
                    _G["FACTION_STANDING_LABEL" .. standingId] or "a higher standing", name))
            end
            lastStanding[name] = standingId
        end
    end
end

local function checkTrackedAchievements()
    if not ns.FeatureEnabled("durabilityWatcher") then return end
    if type(GetTrackedAchievements) ~= "function" or type(GetAchievementNumCriteria) ~= "function"
        or type(GetAchievementCriteriaInfo) ~= "function" then return end
    local okTracked, tracked = pcall(GetTrackedAchievements)
    if not okTracked or type(tracked) ~= "table" then return end
    for _, achievementId in ipairs(tracked) do
        if not lastNearComplete[achievementId] then
            local okNum, numCriteria = pcall(GetAchievementNumCriteria, achievementId)
            if okNum and type(numCriteria) == "number" then
                for criteriaIndex = 1, numCriteria do
                    local okCrit, description, _, completed, quantity, reqQuantity = pcall(
                        GetAchievementCriteriaInfo, achievementId, criteriaIndex - 1)
                    if okCrit and not completed and integer(quantity) and integer(reqQuantity)
                        and reqQuantity > 0 and (quantity / reqQuantity) >= NEAR_COMPLETE_RATIO then
                        lastNearComplete[achievementId] = true
                        say("Sophie: Almost there", string.format(
                            "You're close on \"%s\" - %d/%d.", tostring(description), quantity, reqQuantity))
                        break
                    end
                end
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("progressNudges", checkReputation, nil) end)
C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("progressNudges", checkTrackedAchievements, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local factionsKnown, nearComplete = 0, 0
        for _ in pairs(lastStanding) do factionsKnown = factionsKnown + 1 end
        local persisted = store()
        if persisted then for _ in pairs(persisted.nearComplete) do nearComplete = nearComplete + 1 end end
        return string.format("Progress nudges: %s | factions tracked: %d | near-complete flagged: %d",
            tostring(ns.FeatureEnabled("durabilityWatcher")), factionsKnown, nearComplete)
    end)
end

-- GetTrackedAchievements is unverified on this server's client - this confirms it exists before
-- the achievement half is trusted.
SlashCmdList.SOPHIEPROGRESSDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (progress debug):|r feature=%s GetTrackedAchievements=%s bare GetNumFactions=%s C_Reputation.GetNumFactions=%s",
        tostring(ns.FeatureEnabled("durabilityWatcher")), tostring(type(GetTrackedAchievements) == "function"),
        tostring(type(GetNumFactions) == "function"),
        tostring(type(C_Reputation) == "table" and type(C_Reputation.GetNumFactions) == "function")))
    local numFactions = getNumFactions()
    print("  resolved faction count: " .. tostring(numFactions))
    if numFactions and numFactions > 0 then
        local name, standingId, hasRep, isHeader = getFactionInfo(1)
        print(string.format("  row 1: name=%s standingId=%s hasRep=%s isHeader=%s",
            tostring(name), tostring(standingId), tostring(hasRep), tostring(isHeader)))
    end
    if type(GetTrackedAchievements) == "function" then
        local ok, tracked = pcall(GetTrackedAchievements)
        print("  currently tracked achievement IDs: " .. (ok and type(tracked) == "table" and #tracked or 0))
    end
end
