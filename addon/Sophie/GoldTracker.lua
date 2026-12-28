local _, ns = ...

-- A running earned/spent tally for the current play session. Polled via timer rather than the
-- PLAYER_MONEY event - this build follows the original build's standing caution around new
-- event registration (see ErrorCapture.lua's self-heal design - a feature that keeps throwing
-- gets disabled rather than risking a forbidden-action error from an event this sandbox dislikes).

local POLL_SECONDS = 5
local lastMoney, earned, spent

-- Persisted in SavedVariables so a /reload doesn't silently restart "this session"'s earned/spent
-- tally from zero even though the real play session continued uninterrupted - only a genuine
-- fresh login should reset the tally, not a /reload.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.goldTracker = type(db.goldTracker) == "table" and db.goldTracker or {}
    return db.goldTracker
end

local function loadOrResetBaseline()
    local s = store()
    local current = GetMoney()
    if type(current) ~= "number" then return end
    if s and type(IsReloadingUi) == "function" and IsReloadingUi()
        and type(s.lastMoney) == "number" and type(s.earned) == "number" and type(s.spent) == "number" then
        lastMoney, earned, spent = s.lastMoney, s.earned, s.spent
        -- Account for any money that changed hands in the brief gap while reloading (rare, but
        -- cheap to handle correctly rather than silently drop).
        local delta = current - lastMoney
        if delta > 0 then earned = earned + delta
        elseif delta < 0 then spent = spent - delta end
        lastMoney = current
    else
        lastMoney, earned, spent = current, 0, 0
    end
    if s then s.lastMoney, s.earned, s.spent = lastMoney, earned, spent end
end

local function formatMoney(copper)
    local sign = copper < 0 and "-" or ""
    copper = math.abs(copper)
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%s%dg %ds %dc", sign, gold, silver, bronze) end
    if silver > 0 then return string.format("%s%ds %dc", sign, silver, bronze) end
    return string.format("%s%dc", sign, bronze)
end

local function poll()
    if not ns.FeatureEnabled("goldTracker") then return end
    if lastMoney == nil then
        loadOrResetBaseline()
        return
    end
    local current = GetMoney()
    if type(current) ~= "number" then return end
    local delta = current - lastMoney
    if delta > 0 then earned = earned + delta
    elseif delta < 0 then spent = spent - delta end
    lastMoney = current
    local s = store()
    if s then s.lastMoney, s.earned, s.spent = lastMoney, earned, spent end
end

C_Timer.NewTicker(POLL_SECONDS, poll)

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Gold", message)
    else print("|cff66ccffSophie (gold):|r " .. message) end
end

local function report()
    if not ns.FeatureEnabled("goldTracker") then return end
    if lastMoney == nil then say("Still getting a baseline - try again in a few seconds."); return end
    local net = earned - spent
    say(string.format("This session: earned %s, spent %s, net %s%s. Current gold: %s.",
        formatMoney(earned), formatMoney(spent), net >= 0 and "+" or "", formatMoney(net), formatMoney(lastMoney)))
end

SLASH_SOPHIEGOLD1 = "/sophiegold"
SlashCmdList.SOPHIEGOLD = function() pcall(report) end
