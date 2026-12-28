local _, ns = ...

-- PvE version of EnemyNemesis.lua's approximate death-correlation trick, applied to hostile mobs
-- instead of enemy players. No combat log needed, same polling-only safety convention as
-- everywhere else - tracks hostile NPC nameplate sightings (own scan, separate from
-- EnemyPlayerAlert.lua's player-only one), and on death, checks which were nearby. If the SAME NPC
-- ID (creature type, not individual spawn) causes repeated deaths, asks the AI for real practical
-- advice instead of generic encouragement - a genuine "smart judgment call" grounded in something
-- that actually happened, not flavor text.

local POLL_SECONDS = 2
local SIGHTING_WINDOW = 15
local DEATH_THRESHOLD = 2
local DEATH_WINDOW = 86400 -- deaths to the same mob type across a whole day still count, unlike
-- the much shorter PvP camping window - mob encounters recur more naturally
local ADVICE_COOLDOWN = 1800
local MAX_NAMEPLATE_UNITS = 40

local recentNpcSightings = {} -- guid -> { name, npcId, lastSeenAt }
-- Reads the real live state at load instead of assuming false - a /reload while still dead/ghost
-- (isDead stays true the whole time) would otherwise double-record the same unresolved death
-- against whatever mob was nearby.
local function currentlyDeadOrGhost()
    local ok, isDead = pcall(UnitIsDeadOrGhost, "player")
    return ok and isDead == true
end
local wasDead = currentlyDeadOrGhost()

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.pveNemesis = type(db.pveNemesis) == "table" and db.pveNemesis or {}
    db.pveNemesis.contacts = type(db.pveNemesis.contacts) == "table" and db.pveNemesis.contacts or {}
    return db.pveNemesis
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Tough Fight", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function visibleNameplateUnits()
    local units = {}
    for index = 1, MAX_NAMEPLATE_UNITS do
        local unit = "nameplate" .. index
        local okExists, exists = pcall(UnitExists, unit)
        if okExists and exists then units[#units + 1] = unit end
    end
    return units
end

local function scanHostileNpcs()
    if not ns.FeatureEnabled("enemyNemesis") then return end
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if not (okPlayer and isPlayer) then
            local okReact, reaction = pcall(UnitReaction, unit, "player")
            if okReact and type(reaction) == "number" and reaction <= 3 then -- hostile, not neutral critters
                local okGuid, guid = pcall(UnitGUID, unit)
                -- UnitGUID can return a "secret" string during certain tainted moments - strsplit
                -- (and using it as a table key below) both need to actually read the string's
                -- content, which throws for a secret value.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                    local unitType, _, _, _, _, npcId = strsplit("-", guid)
                    if (unitType == "Creature" or unitType == "Vehicle") and npcId then
                        local okName, name = pcall(UnitName, unit)
                        if okName and type(name) == "string" then
                            recentNpcSightings[guid] = { name = name, npcId = npcId, lastSeenAt = GetTime() }
                        end
                    end
                end
            end
        end
    end
end

local function recordDeath(npcId, name)
    local remembered = store()
    if not remembered then return end
    local entry = remembered.contacts[npcId]
    if not entry then entry = { deathTimes = {} }; remembered.contacts[npcId] = entry end
    entry.name = name
    -- entry.deathTimes/entry.lastAdviceAt are both PERSISTED (survive a relog via SophieDB),
    -- so they must use time() (wall-clock Unix time, safe across any relog), never GetTime()
    -- (resets to ~0 on every real relog, same class of bug already fixed in EnemyNemesis.lua -
    -- see its own "time(), not GetTime()" comment): a relog right after a death from a
    -- much-older session would otherwise make (now - deathAt) deeply NEGATIVE, which still
    -- passes "<= DEATH_WINDOW", so a stale death from days ago would never actually age out.
    local now = time()
    table.insert(entry.deathTimes, now)
    local trimmed = {}
    for _, deathAt in ipairs(entry.deathTimes) do
        if (now - deathAt) <= DEATH_WINDOW then trimmed[#trimmed + 1] = deathAt end
    end
    entry.deathTimes = trimmed
    if #entry.deathTimes < DEATH_THRESHOLD then return end
    if entry.lastAdviceAt and (now - entry.lastAdviceAt) < ADVICE_COOLDOWN then return end
    entry.lastAdviceAt = now
    local prompt = string.format(
        'I\'ve died to a "%s" %d time%s now. Give me real, practical advice for fighting one - '
        .. 'what actually matters here, not generic encouragement. 1-3 short sentences for my '
        .. 'speech bubble.', name, #entry.deathTimes, #entry.deathTimes == 1 and "" or "s")
    ns.EnqueueAutomaticAsk(prompt)
end

-- A death already confirmed as a PLAYER kill (EnemyNemesis.lua's ConfirmNemesisKill, via
-- ns.LastConfirmedKill) skips this file's own mob-based guesswork entirely - mixing mob-fighting
-- advice into an actual PvP death would be actively wrong, not just imprecise (a hostile NPC could
-- easily also be standing nearby at the moment a player actually killed you).
local DEATH_RESOLVE_TIMEOUT = 6
local COMBAT_END_BUFFER = 2
local CONFIRMED_KILL_FRESHNESS = DEATH_RESOLVE_TIMEOUT + COMBAT_END_BUFFER + 3

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function deathWasConfirmedPlayerKill()
    local kill = ns.LastConfirmedKill
    return type(kill) == "table" and (GetTime() - (kill.at or 0)) <= CONFIRMED_KILL_FRESHNESS
end

local deathPendingSince
local deathCombatEndedAt

local function checkDeath()
    if not ns.FeatureEnabled("enemyNemesis") then return end
    local okDead, isDead = pcall(UnitIsDeadOrGhost, "player")
    if not okDead then return end
    if isDead and not wasDead then
        deathPendingSince, deathCombatEndedAt = GetTime(), nil
    end
    if deathPendingSince then
        if inCombatNow() then
            deathCombatEndedAt = nil
        else
            deathCombatEndedAt = deathCombatEndedAt or GetTime()
        end
        local bufferSatisfied = deathCombatEndedAt and (GetTime() - deathCombatEndedAt) >= COMBAT_END_BUFFER
        local timedOut = (GetTime() - deathPendingSince) >= DEATH_RESOLVE_TIMEOUT
        if bufferSatisfied or timedOut then
            deathPendingSince, deathCombatEndedAt = nil, nil
            if not deathWasConfirmedPlayerKill() then
                local now = GetTime()
                for _, info in pairs(recentNpcSightings) do
                    if (now - (info.lastSeenAt or 0)) <= SIGHTING_WINDOW then
                        recordDeath(info.npcId, info.name)
                    end
                end
            end
        end
    end
    wasDead = isDead and true or false
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("pveNemesis", scanHostileNpcs, nil) end)
C_Timer.NewTicker(1, function() ns.SafeCall("pveNemesis", checkDeath, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local count = 0
        if remembered then for _ in pairs(remembered.contacts) do count = count + 1 end end
        return string.format("PvE nemesis: %s | mob types tracked: %d",
            tostring(ns.FeatureEnabled("enemyNemesis")), count)
    end)
end

-- /sophiepvenemesis: lists mobs that have beaten you more than once - recall, not a live
-- diagnostic, same naming convention as /sophienemesis.
SLASH_SOPHIEPVENEMESIS1 = "/sophiepvenemesis"
SlashCmdList.SOPHIEPVENEMESIS = function()
    local remembered = store()
    if not remembered or not next(remembered.contacts) then
        print("|cff66ccffSophie:|r no repeated PvE deaths remembered yet.")
        return
    end
    for npcId, entry in pairs(remembered.contacts) do
        if #(entry.deathTimes or {}) >= DEATH_THRESHOLD then
            print(string.format("  %s - %d death(s) (npcId %s)", tostring(entry.name), #entry.deathTimes, tostring(npcId)))
        end
    end
end
