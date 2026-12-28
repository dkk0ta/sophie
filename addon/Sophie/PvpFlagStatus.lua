local _, ns = ...

-- Notices when you become flagged for PvP or stop being flagged, since the rules for this can be
-- subtle (e.g. healing/buffing a flagged ally flags you too, even away from a contested zone).
-- Pure polling (UnitIsPVP("player")), no new RegisterEvent - same safe pattern as every other
-- feature here.
--
-- Skipped entirely inside a battleground/arena (IsInInstance() returns "pvp"/"arena") - you're
-- effectively always "flagged" there by the game mode itself, so transitions are meaningless noise.
--
-- Taking an automatic taxi flight causes the flag state to read differently mid-flight, then
-- "corrects" itself right at the landing instant - read naively, that reads as a real, announce-
-- worthy change. Fixed with UnitOnTaxi("player"): the whole flight is skipped entirely (no
-- reading, no comparing, no updating the baseline), and the moment you land, the baseline is
-- silently resynced to whatever the flag state actually is THEN - without announcing - so the
-- landing instant itself can never be seen as a "change". Only a genuine difference from THAT
-- point onward still announces.

local POLL_SECONDS = 2

local wasFlagged -- nil until the first real reading, so the very first poll never announces
local wasOnTaxi = false

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: PvP", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function inPvpInstance()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "pvp" or instanceType == "arena")
end

local function check()
    if not ns.FeatureEnabled("pvpFlagAlert") then return end
    if inPvpInstance() then return end
    local okTaxi, onTaxi = pcall(UnitOnTaxi, "player")
    onTaxi = okTaxi and onTaxi and true or false
    if onTaxi then
        wasOnTaxi = true
        return -- don't look at PvP flag state at all while on an automatic flight
    end
    local okFlag, isFlagged = pcall(UnitIsPVP, "player")
    if not okFlag then return end
    isFlagged = isFlagged and true or false
    if wasOnTaxi then
        -- Just landed - resync the baseline silently instead of comparing against whatever it
        -- was before takeoff, so the landing instant itself never counts as a "change".
        wasOnTaxi = false
        wasFlagged = isFlagged
        return
    end
    if wasFlagged ~= nil and isFlagged ~= wasFlagged then
        if isFlagged then
            say("You're flagged for PvP now.")
        else
            say("No longer flagged for PvP.")
        end
    end
    wasFlagged = isFlagged
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("pvpFlagAlert", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("PvP flag alert: %s | currently flagged: %s",
            tostring(ns.FeatureEnabled("pvpFlagAlert")), tostring(wasFlagged))
    end)
end

-- This fires silently and automatically by design, so a no-op is otherwise indistinguishable from
-- "flag hasn't changed" vs "something's actually broken" - same diagnostic-first pattern as every
-- other automatic feature's debug command in this addon.
SlashCmdList.SOPHIEPVPFLAGDEBUG = function()
    local okFlag, isFlagged = pcall(UnitIsPVP, "player")
    local okTaxi, onTaxi = pcall(UnitOnTaxi, "player")
    print(string.format(
        "|cff66ccffSophie (pvp flag debug):|r feature=%s currentlyFlagged=%s inPvpInstance=%s onTaxi=%s wasOnTaxi=%s",
        tostring(ns.FeatureEnabled("pvpFlagAlert")), tostring(okFlag and isFlagged), tostring(inPvpInstance()),
        tostring(okTaxi and onTaxi), tostring(wasOnTaxi)))
end
