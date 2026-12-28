local _, ns = ...

-- "Welcome-back greeting" - proactive, no player input. Detects "away a while" by comparing real
-- wall-clock time() (not GetTime(), which is session-relative) against a persisted last-seen
-- stamp - a big gap means a genuine logout/relog or long AFK, not just a /reload (which takes
-- seconds). Fires once per addon load, a bit in.
--
-- Deliberately a plain local line shown in the speech bubble - text, not voice, no AI round-trip
-- at all. An earlier version that referenced remembered history/facts over an AI round-trip read
-- as intrusive ("every time i log in or reload, sophie talks about past questions") - the AI
-- round-trip itself was the problem, not the 30-minute threshold, so this stays a quiet local line.

local WELCOME_BACK_GAP_SECONDS = 1800

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.welcomeBack = type(db.welcomeBack) == "table" and db.welcomeBack or {}
    return db.welcomeBack
end

local GREETING_LINES = {
    "Hey, welcome back.",
    "Good to see you again.",
    "Welcome back - let's go.",
    "Hey, you're back.",
}

local function checkWelcomeBack()
    if not ns.FeatureEnabled("welcomeBack") then return end
    local remembered = store()
    if not remembered then return end
    local now = time()
    local last = remembered.lastSeenAt
    remembered.lastSeenAt = now
    if not last or (now - last) < WELCOME_BACK_GAP_SECONDS then return end
    -- ShowToast puts this in the speech bubble (text) - deliberately not EnqueueAutomaticAsk, so
    -- there's no AI round-trip and so no voice.
    if type(ns.ShowToast) == "function" then
        ns.ShowToast("Sophie", GREETING_LINES[math.random(#GREETING_LINES)])
    end
end

-- A short delay (e.g. 20s) still feels instant/part of the login flood, not a companion actually
-- noticing the player, so this uses the shared ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS (Core.lua, 90s)
-- used by every other automatic first-after-login feature.
C_Timer.After(ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS or 90, function() ns.SafeCall("welcomeBack", checkWelcomeBack, nil) end)
-- Keeps lastSeenAt fresh while actually playing, so the NEXT load's gap check is accurate.
C_Timer.NewTicker(60, function()
    local remembered = store()
    if remembered then remembered.lastSeenAt = time() end
end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        return string.format("Welcome back: %s | last seen stamp: %s",
            tostring(ns.FeatureEnabled("welcomeBack")), tostring(remembered and remembered.lastSeenAt))
    end)
end
