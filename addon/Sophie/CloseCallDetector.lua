local _, ns = ...

-- Notices when you SURVIVE a fight after dropping to dangerously low health, instead of only ever
-- reacting when you actually die (DeathFlavorReaction.lua). No C_DamageMeter needed here at all -
-- plain UnitHealth/UnitHealthMax polling, same safety class as every other polled feature in this
-- addon.

local POLL_SECONDS = 0.5 -- tighter than most pollers here - a real near-death dip can be brief
local CLOSE_CALL_THRESHOLD = 0.15 -- dropped below this fraction of max health during the fight
local ANNOUNCE_COOLDOWN = 120 -- don't repeat for back-to-back close calls more often than this

local wasInCombat = false
local minHealthFraction = 1

-- A near-death "close call" timestamp belongs to whichever character's health actually dropped -
-- account-wide storage would mix close-call cooldowns across alts.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.closeCallDetector = type(db.closeCallDetector) == "table" and db.closeCallDetector or {}
    local s = db.closeCallDetector
    s.lastAnnouncedAt = type(s.lastAnnouncedAt) == "number" and s.lastAnnouncedAt or 0
    return s
end

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

-- UnitHealth/UnitHealthMax can return a "secret" number during tainted execution - type() still
-- reports "number", but the division itself throws ("attempt to perform arithmetic on ... a
-- secret number value"). Treat a secret value as unavailable, same guard used elsewhere.
local function safePlain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

local function healthFraction()
    local okHealth, health = pcall(UnitHealth, "player")
    local okMax, maxHealth = pcall(UnitHealthMax, "player")
    if not (okHealth and okMax and type(health) == "number" and type(maxHealth) == "number" and maxHealth > 0
        and safePlain(health) and safePlain(maxHealth)) then
        return nil
    end
    return health / maxHealth
end

local function checkMinHealth()
    if not ns.FeatureEnabled("closeCallDetector") then return end
    local fraction = healthFraction()
    if fraction and fraction < minHealthFraction then minHealthFraction = fraction end
end

local function askForReaction()
    local pct = math.floor(minHealthFraction * 100 + 0.5)
    local okZone, zone = pcall(GetZoneText)
    local prompt = string.format(
        'I just survived a fight in "%s" after dropping to %d%% health - a genuine close call, not a '
        .. "death. Write ONE short, relieved or darkly amused in-character line as my companion Sophie "
        .. "reacting to how close that was - 1 sentence, fits a small speech bubble. Don't lecture or "
        .. "give advice, just react to the moment.",
        (okZone and type(zone) == "string" and zone ~= "") and zone or "the field", pct)
    ns.EnqueueAutomaticAsk(prompt)
end

local function checkFightEnd()
    if not ns.FeatureEnabled("closeCallDetector") then return end
    local inCombat = inCombatNow()
    if inCombat and not wasInCombat then
        minHealthFraction = 1 -- fresh fight starting - reset the tracked low point
    elseif wasInCombat and not inCombat then
        local okDead, isDead = pcall(UnitIsDeadOrGhost, "player")
        -- If you died, DeathFlavorReaction.lua already covers that moment - this is specifically
        -- for the "scary but survived" case, so a real death here is intentionally skipped.
        if not (okDead and isDead) and minHealthFraction < CLOSE_CALL_THRESHOLD then
            local s = store()
            -- time(), not GetTime(): this cooldown is persisted and meant to survive a full
            -- relog, not just a /reload - GetTime() resets to ~0 on a real relog (new client
            -- process), so a previous session's stored value could end up AHEAD of the new
            -- session's clock, silently blocking this for hours.
            if s and (time() - s.lastAnnouncedAt) >= ANNOUNCE_COOLDOWN then
                s.lastAnnouncedAt = time()
                askForReaction()
            end
        end
        minHealthFraction = 1
    end
    wasInCombat = inCombat
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("closeCallDetector", checkMinHealth, nil) end)
C_Timer.NewTicker(1, function() ns.SafeCall("closeCallDetector", checkFightEnd, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Close call detector: %s | this fight's lowest health: %d%%",
            tostring(ns.FeatureEnabled("closeCallDetector")), math.floor(minHealthFraction * 100 + 0.5))
    end)
end

SlashCmdList.SOPHIECLOSECALLDEBUG = function(msg)
    if msg == "test" then
        print("|cff66ccffSophie (close call debug):|r firing test reaction now")
        askForReaction()
        return
    end
    local s = store()
    print(string.format(
        "|cff66ccffSophie (close call debug):|r feature=%s inCombat=%s thisFightMinHealth=%d%% secondsSinceLastAnnounce=%s",
        tostring(ns.FeatureEnabled("closeCallDetector")), tostring(inCombatNow()),
        math.floor(minHealthFraction * 100 + 0.5),
        s and string.format("%.0f", time() - s.lastAnnouncedAt) or "n/a"))
end
