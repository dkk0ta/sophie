local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 31) - outlier detection against
-- your OWN rolling baseline, not a fixed generic threshold - "more deaths than usual FOR YOU"
-- means something different for a cautious player than a reckless one, so this compares tonight's
-- death rate against a continuously-updated average of this character's own past rate.
--
-- Deliberately approximate: the baseline is a continuously-updated exponential moving average
-- (EMA) of "deaths per hour so far this session," sampled every poll, drifting toward whatever's
-- typical over many sessions without ever needing a clean session boundary. Less precise than
-- true per-session history, but robust to reloads and load order.
--
-- Reuses ns.DeathsThisSession() (EnemyNemesis.lua on this build) rather than tracking its own
-- death counter. Flags at most once per session, each direction.

local POLL_SECONDS = 120
local MIN_SESSION_MINUTES = 15 -- don't judge a session that's barely started
local MIN_SAMPLES_BEFORE_FLAGGING = 5 -- need a real baseline before comparing against it
local EMA_ALPHA = 0.15

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Check-in", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.anomalyWatcher = type(db.anomalyWatcher) == "table" and db.anomalyWatcher or {}
    return db.anomalyWatcher
end

local sessionStartAt
local announcedThisSession = false

-- A /reload must NOT restart the session clock (it'd make every reload look like session start
-- again, invalidating the elapsed-time gate), only a genuine new login should - same fresh-login-
-- vs-reload distinction used elsewhere in this project.
local function resetIfFreshLogin()
    local remembered = store()
    if not remembered then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then
        sessionStartAt = type(remembered.sessionStartAt) == "number" and remembered.sessionStartAt or GetTime()
        announcedThisSession = remembered.announcedThisSession == true
        remembered.sessionStartAt = sessionStartAt
        return
    end
    sessionStartAt = GetTime()
    announcedThisSession = false
    remembered.sessionStartAt = sessionStartAt
    remembered.announcedThisSession = false
end
resetIfFreshLogin()

local function check()
    if not ns.FeatureEnabled("sessionAnomalyWatcher") then return end
    local remembered = store()
    if not remembered or not sessionStartAt then return end
    local elapsedMinutes = (GetTime() - sessionStartAt) / 60
    if elapsedMinutes < MIN_SESSION_MINUTES then return end
    local deaths = (type(ns.DeathsThisSession) == "function" and ns.DeathsThisSession()) or 0
    local currentRate = deaths / (elapsedMinutes / 60)

    local ema = remembered.emaDeathsPerHour
    local samples = type(remembered.emaSamples) == "number" and remembered.emaSamples or 0

    if not announcedThisSession and type(ema) == "number" and samples >= MIN_SAMPLES_BEFORE_FLAGGING then
        if currentRate > ema * 1.8 and deaths >= 2 then
            say(string.format(
                "Tougher session than usual tonight - %d deaths so far, well above your normal "
                .. "pace. Everything okay out there?", deaths))
            announcedThisSession = true
            remembered.announcedThisSession = true
        elseif ema > 0 and currentRate < ema * 0.3 and elapsedMinutes >= 30 then
            say("Smooth session - way fewer deaths than you usually have by now. Nice run.")
            announcedThisSession = true
            remembered.announcedThisSession = true
        end
    end

    remembered.emaDeathsPerHour = (not ema) and currentRate or (EMA_ALPHA * currentRate + (1 - EMA_ALPHA) * ema)
    remembered.emaSamples = samples + 1
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("sessionAnomalyWatcher", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        return string.format("Anomaly watcher: %s | baseline deaths/hr: %s (samples: %s) | flagged this session: %s",
            tostring(ns.FeatureEnabled("sessionAnomalyWatcher")),
            remembered and remembered.emaDeathsPerHour and string.format("%.2f", remembered.emaDeathsPerHour) or "none yet",
            tostring(remembered and remembered.emaSamples or 0), tostring(announcedThisSession))
    end)
end

SlashCmdList.SOPHIEANOMALYDEBUG = function()
    local remembered = store()
    local elapsedMinutes = sessionStartAt and (GetTime() - sessionStartAt) / 60 or 0
    print(string.format(
        "|cff66ccffSophie (anomaly debug):|r feature=%s elapsedMinutes=%.1f deathsThisSession=%d",
        tostring(ns.FeatureEnabled("sessionAnomalyWatcher")), elapsedMinutes,
        (type(ns.DeathsThisSession) == "function" and ns.DeathsThisSession()) or 0))
    print(string.format("  baseline deaths/hr: %s | samples: %s | flagged this session: %s",
        remembered and remembered.emaDeathsPerHour and string.format("%.2f", remembered.emaDeathsPerHour) or "none yet",
        tostring(remembered and remembered.emaSamples or 0), tostring(announcedThisSession)))
end
