local _, ns = ...

-- Toasts once when rested XP is approaching its cap, since the rested bonus stops accumulating
-- usefully once full - a nudge to go use it rather than let it sit capped. Timer-polled
-- (GetXPExhaustion/UnitXPMax are plain, long-stable public API).
--
-- Blizzard doesn't expose the exact rested cap as a simple API value, so this uses a documented
-- community-known approximation (rested bonus caps around 1.5x a level's own XP requirement) via
-- a conservative warn ratio below that cap, rather than claiming to know the exact threshold.

local POLL_SECONDS = 60
local WARN_RATIO = 1.3

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Rested", message)
    else print("|cff66ccffSophie (rested):|r " .. message) end
end

-- "already warned for the current peak" persisted into SophieDB so a /reload can't re-trigger
-- it (reloading while still sitting above WARN_RATIO is common - rested XP only drains by actually
-- gaining XP). Naturally clears itself once rested XP actually drops back under the ratio.
-- Rested-XP state is per-character - account-wide storage would suppress a genuine rested-peak
-- nudge on one alt because a DIFFERENT alt already saw one.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.restedNudge = type(db.restedNudge) == "table" and db.restedNudge or {}
    return db.restedNudge
end

local function check()
    if not ns.FeatureEnabled("durabilityWatcher") then return end
    local okRested, rested = pcall(GetXPExhaustion)
    local okMax, xpMax = pcall(UnitXPMax, "player")
    if not okRested or type(rested) ~= "number" or not okMax or type(xpMax) ~= "number" or xpMax <= 0 then
        return
    end
    local saved = store()
    if not saved then return end
    if rested >= xpMax * WARN_RATIO then
        if not saved.warnedThisPeak then
            saved.warnedThisPeak = true
            say("Your rested XP bonus is nearly maxed out - worth using it up before it caps.")
        end
    else
        saved.warnedThisPeak = false
    end
end

C_Timer.NewTicker(POLL_SECONDS, check)
