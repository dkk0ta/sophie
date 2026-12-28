local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 29) - Sophie picks a nearby
-- hostile mob and bets you can't kill it inside a time budget, purely for bragging rights -
-- tracks an informal win/lose tally for the session. Deliberately mechanical/local, no AI round
-- trip needed for the core loop (the bet itself is flavor, not a judgment call) - keeps it
-- snappy. Resolution is approximate, same honest limitation as EnemyNemesis.lua/PveNemesis.lua:
-- it watches the targeted unit's GUID stop appearing alive on a nameplate within the deadline,
-- which could also mean it wandered off or despawned, not necessarily that you killed it. Good
-- enough for a friendly bet, not meant to be airtight.
--
-- Deliberately excludes elite/rare/worldboss targets (same classifications
-- ElitePresenceWarning.lua warns about) - a bet should be winnable, not a trick that baits a
-- dangerous pull.

local MAX_NAMEPLATE_UNITS = 40
local TIME_BUDGET_SECONDS = 15
local RESOLVE_POLL_SECONDS = 1

local pending -- { guid, name, deadline } - deliberately NOT persisted: an in-flight bet across a
-- /reload would have a stale nameplate scan anyway, so it's fine (if a little unlucky) to just
-- drop it rather than add bookkeeping for something that self-resolves in TIME_BUDGET_SECONDS.
local winCount, loseCount = 0, 0

-- Persisted so a /reload mid-session doesn't silently zero the "record this session" tally - same
-- reload-wipe bug class fixed elsewhere in this project. A real fresh login (not a /reload) still
-- starts the tally at 0, same distinction every other fix here makes.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.betChallenge = type(db.betChallenge) == "table" and db.betChallenge or {}
    return db.betChallenge
end

local function resetIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then
        if type(s.winCount) == "number" then winCount = s.winCount end
        if type(s.loseCount) == "number" then loseCount = s.loseCount end
        return
    end
    s.winCount, s.loseCount = 0, 0
end
resetIfFreshLogin()

local BET_LINES = {
    "Bet you can't kill %s in %d seconds. Go!",
    "I bet you can't take down %s before I count to %d. Prove me wrong.",
    "Challenge: %s, dead, in %d seconds or less. Starting now.",
}
local WIN_LINES = {
    "Okay, that counts! Nice work.",
    "Fine, you win that one.",
    "Not bad. I'm impressed.",
}
local LOSE_LINES = {
    "Ha! Time's up. I win this one.",
    "Too slow - that one's mine.",
    "Close, but no. Try again sometime?",
}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Bet", message)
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

local function pickTarget()
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        local okAttack, canAttack = pcall(UnitCanAttack, "player", unit)
        if not (okPlayer and isPlayer) and okAttack and canAttack then
            local okClass, classification = pcall(UnitClassification, unit)
            -- Comparing a secret classification with `==` throws exactly like a secret GUID does
            -- (same crash class as everywhere else in this sweep) - guard it before the compare,
            -- not just before using guid/name below.
            if okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification))
                and (classification == "normal" or classification == "minus") then
                local okGuid, guid = pcall(UnitGUID, unit)
                local okName, name = pcall(UnitName, unit)
                local okDead, isDead = pcall(UnitIsDeadOrGhost, unit)
                -- Never let a "secret" GUID (tainted moment) into pending.guid - it would make
                -- resolve()'s own comparison below throw later, same crash class found live in
                -- KillTracker.lua/PveNemesis.lua on this build. Same for name - it's concatenated/
                -- displayed later, which throws on a secret value too.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid))
                    and okName and type(name) == "string" and not (issecretvalue and issecretvalue(name))
                    and not (okDead and isDead) then
                    return guid, name
                end
            end
        end
    end
    return nil
end

SLASH_SOPHIEBET1 = "/sophiebet"
SlashCmdList.SOPHIEBET = function()
    if not ns.FeatureEnabled("loreTriviaGame") then
        print("|cff66ccffSophie:|r The bet challenge is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    if pending then
        print("|cff66ccffSophie:|r There's already a bet running - finish that one first.")
        return
    end
    local guid, name = pickTarget()
    if not guid then
        print("|cff66ccffSophie:|r I don't see a normal mob nearby to bet on right now.")
        return
    end
    pending = { guid = guid, name = name, deadline = GetTime() + TIME_BUDGET_SECONDS }
    say(string.format(BET_LINES[math.random(#BET_LINES)], name, TIME_BUDGET_SECONDS))
end

local function resolve()
    if not pending then return end
    local guid, deadline = pending.guid, pending.deadline
    local stillAlive = false
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okGuid, unitGuid = pcall(UnitGUID, unit)
        -- Comparing a "secret" GUID (tainted moment) throws, same crash class found live in
        -- KillTracker.lua - skip this unit this poll rather than crash.
        if okGuid and type(unitGuid) == "string" and not (issecretvalue and issecretvalue(unitGuid)) and unitGuid == guid then
            local okDead, isDead = pcall(UnitIsDeadOrGhost, unit)
            if not (okDead and isDead) then stillAlive = true end
            break
        end
    end
    if not stillAlive then
        pending = nil
        winCount = winCount + 1
        local s = store()
        if s then s.winCount = winCount end
        say(WIN_LINES[math.random(#WIN_LINES)])
    elseif GetTime() >= deadline then
        pending = nil
        loseCount = loseCount + 1
        local s = store()
        if s then s.loseCount = loseCount end
        say(LOSE_LINES[math.random(#LOSE_LINES)])
    end
end

C_Timer.NewTicker(RESOLVE_POLL_SECONDS, function() ns.SafeCall("betChallenge", resolve, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Bet challenge: %s | record this session: %d-%d | pending: %s",
            tostring(ns.FeatureEnabled("loreTriviaGame")), winCount, loseCount, tostring(pending ~= nil))
    end)
end

SlashCmdList.SOPHIEBETDEBUG = function()
    print(string.format("|cff66ccffSophie (bet debug):|r feature=%s pending=%s record=%d-%d",
        tostring(ns.FeatureEnabled("loreTriviaGame")), tostring(pending ~= nil), winCount, loseCount))
    print(string.format("  nameplate units currently visible: %d", #visibleNameplateUnits()))
end
