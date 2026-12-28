local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 27) - talent-change critique:
-- reacts to a REAL change you actually made, not a timer. Uses the classic-style talent globals
-- TalentAdvisor.lua already lists as the likely candidates for this server (GetNumTalentTabs/
-- GetTalentTabInfo/GetNumTalents/GetTalentInfo) - everything here is pcall-guarded and degrades to
-- doing nothing if the API isn't actually present.
--
-- Change detection is a cheap signature (total points spent per tab) checked on a timer, not an
-- event - debounced with SETTLE_SECONDS so a multi-point allocation spree triggers ONE critique
-- after you're done, not one per point spent.

local POLL_SECONDS = 5
local SETTLE_SECONDS = 6
local CRITIQUE_COOLDOWN = 300 -- don't re-critique again within this long even if it changes again

local pendingSignature, pendingSince
local lastAnnouncedSignature
local lastCritiqueAt = 0

-- Persisted so a /reload right after a real, not-yet-critiqued (or already-critiqued-but-changed-
-- again) talent change doesn't get silently re-baselined as if it were the player's starting
-- build - same reload-wipes-plain-locals bug class fixed elsewhere in this build.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.talentCritique = type(db.talentCritique) == "table" and db.talentCritique or {}
    return db.talentCritique
end

local restoredCritiqueState = false
local function restoreCritiqueState()
    local saved = store()
    if not saved then return end
    if type(saved.lastAnnouncedSignature) == "string" then lastAnnouncedSignature = saved.lastAnnouncedSignature end
    if type(saved.lastCritiqueAt) == "number" then lastCritiqueAt = saved.lastCritiqueAt end
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Talents", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function hasTalentApi()
    return type(GetNumTalentTabs) == "function" and type(GetTalentTabInfo) == "function"
        and type(GetNumTalents) == "function" and type(GetTalentInfo) == "function"
end

-- These globals are defined inside Blizzard_TalentUI, a load-on-demand addon this classic-era
-- client only loads once the player actually opens their talent pane - never having opened it
-- since the last /reload means hasTalentApi() is silently false forever otherwise. Load it
-- ourselves instead of requiring a frame to be opened first.
local function ensureTalentApiLoaded()
    if hasTalentApi() then return true end
    local loader = (type(C_AddOns) == "table" and C_AddOns.LoadAddOn) or LoadAddOn
    if type(loader) == "function" then pcall(loader, "Blizzard_TalentUI") end
    return hasTalentApi()
end

local function buildSignatureAndDetail()
    local okTabs, numTabs = pcall(GetNumTalentTabs)
    if not okTabs or type(numTabs) ~= "number" then return nil end
    local sigParts, detailParts = {}, {}
    for tabIndex = 1, numTabs do
        local okTabInfo, tabName, _, pointsSpent = pcall(GetTalentTabInfo, tabIndex)
        sigParts[#sigParts + 1] = tostring(okTabInfo and pointsSpent or 0)
        if okTabInfo and type(pointsSpent) == "number" and pointsSpent > 0 then
            local okCount, numTalents = pcall(GetNumTalents, tabIndex)
            local picks = {}
            if okCount and type(numTalents) == "number" then
                for talentIndex = 1, numTalents do
                    local okInfo, name, _, _, _, rank = pcall(GetTalentInfo, tabIndex, talentIndex)
                    if okInfo and type(rank) == "number" and rank > 0 then
                        picks[#picks + 1] = string.format("%s %d", tostring(name), rank)
                    end
                end
            end
            if #picks > 0 then
                detailParts[#detailParts + 1] = string.format("%s: %s", tostring(tabName), table.concat(picks, ", "))
            end
        end
    end
    return table.concat(sigParts, "/"), table.concat(detailParts, "; ")
end

local function checkTalents()
    if not restoredCritiqueState then restoredCritiqueState = true; restoreCritiqueState() end
    if not ns.FeatureEnabled("talentCritique") then return end
    if not ensureTalentApiLoaded() then return end
    local signature, detail = buildSignatureAndDetail()
    if not signature then return end
    if signature == pendingSignature then
        if (GetTime() - pendingSince) < SETTLE_SECONDS then return end
    else
        pendingSignature, pendingSince = signature, GetTime()
        return -- just changed - wait for it to settle before acting
    end
    if signature == lastAnnouncedSignature then return end
    if lastAnnouncedSignature == nil then
        -- First ever read establishes the baseline silently - don't critique whatever build the
        -- player already had before this feature existed.
        lastAnnouncedSignature = signature
        local saved = store()
        if saved then saved.lastAnnouncedSignature = signature end
        return
    end
    -- time(), not GetTime(): lastCritiqueAt is PERSISTED and meant to survive a full relog, not
    -- just a /reload - GetTime() resets to ~0 on a real relog, which can leave a previous
    -- session's stored value reading as AHEAD of the new session's clock, silently blocking this
    -- for hours.
    if time() - lastCritiqueAt < CRITIQUE_COOLDOWN then return end
    lastAnnouncedSignature = signature
    do
        local saved = store()
        if saved then saved.lastAnnouncedSignature = signature end
    end
    if detail == "" then return end -- fully reset to no points - nothing to critique
    local okClass, _, classToken = pcall(UnitClass, "player")
    local okLevel, level = pcall(UnitLevel, "player")
    local prompt = string.format(
        'I just changed my talents. Current build: %s. I\'m a level %s %s. Give me a quick, '
        .. 'genuine take on this build - does it hang together, is anything an odd pick for my '
        .. 'level, anything you\'d swap? Be specific, not generic. 2-3 short sentences for my '
        .. 'speech bubble.', detail, okLevel and tostring(level) or "?", okClass and tostring(classToken) or "character")
    lastCritiqueAt = time()
    local saved = store()
    if saved then saved.lastCritiqueAt = lastCritiqueAt end
    ns.EnqueueAutomaticAsk(prompt)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("talentCritique", checkTalents, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Talent critique: %s | API present: %s | baseline set: %s",
            tostring(ns.FeatureEnabled("talentCritique")), tostring(hasTalentApi()), tostring(lastAnnouncedSignature ~= nil))
    end)
end
