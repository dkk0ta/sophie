local _, ns = ...

-- Broader damage-taken-by-class tracking (not just confirmed kills): after EVERY fight (survived
-- or not - DeathFlavorReaction.lua/EnemyNemesis.lua already cover the death case specifically),
-- reads the player's Damage Taken breakdown and attributes any of it that came from a currently-
-- known enemy player (via EnemyPlayerAlert.lua's ns.RecentEnemySightings, the same name-based
-- cross-reference DeathFlavorReaction.lua's attackerPlayerInfo and EnemyNemesis.lua's
-- ConfirmNemesisKill already use) to PvpSummary.lua's running class log.
--
-- Same architecture as every other post-fight C_DamageMeter read in this addon: values are secret
-- while in combat, so this waits for combat to truly end (with the same flicker-debounce
-- HighestHitTracker.lua needed) before reading anything.

local POLL_SECONDS = 1
local DEBOUNCE_SECONDS = 3

local wasInCombat = false
local combatEndedAt

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function safePlain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

local function attackerPlayerInfo(name)
    if type(name) ~= "string" or name == "" then return nil end
    local sightings = ns.RecentEnemySightings
    if type(sightings) ~= "table" then return nil end
    for _, info in pairs(sightings) do
        if type(info) == "table" and info.name == name then return info end
    end
    return nil
end

-- Sums this fight's damage taken, grouped by attacker name, from the player's Damage Taken source
-- - mirrors DeathFlavorReaction.lua's deathRecap() reading, just summing EVERY attacker instead of
-- picking only the single hardest one.
local function thisFightDamageByAttacker()
    if type(C_DamageMeter) ~= "table" or type(Enum) ~= "table" then return nil end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType.DamageTaken
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not metric or not sessionType then return nil end
    if type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then return nil end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return nil end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" then return nil end
    local spells = source.combatSpells
    if type(spells) ~= "table" then return nil end
    local byAttacker = {}
    for i = 1, #spells do
        local sp = spells[i]
        local amt = sp.totalAmount
        local details = sp.combatSpellDetails
        local attacker = (type(details) == "table" and safePlain(details.unitName) and details.unitName) or nil
        if attacker and safePlain(amt) and type(amt) == "number" and amt > 0 then
            byAttacker[attacker] = (byAttacker[attacker] or 0) + amt
        end
    end
    return byAttacker
end

local function recordFightDamage()
    if not ns.FeatureEnabled("pvpRatingAdvisor") then return end
    local byAttacker = thisFightDamageByAttacker()
    if not byAttacker then return end
    for attacker, amount in pairs(byAttacker) do
        local info = attackerPlayerInfo(attacker)
        if info and type(ns.RecordDamageTakenFromPlayer) == "function" then
            ns.RecordDamageTakenFromPlayer(info.class, info.faction, amount)
        end
    end
end

local function check()
    local inCombat = inCombatNow()
    if inCombat then
        combatEndedAt = nil
    elseif wasInCombat and not inCombat then
        combatEndedAt = GetTime()
    elseif combatEndedAt and (GetTime() - combatEndedAt) >= DEBOUNCE_SECONDS then
        combatEndedAt = nil
        recordFightDamage()
    end
    wasInCombat = inCombat
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("pvpSummary", check, nil) end)
