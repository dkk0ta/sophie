local _, ns = ...

-- "How'd that fight go" - not tied to a death or a personal record - just a plain recap of the
-- most recent fight's real numbers (your own total damage done/taken, rough duration), read via
-- C_DamageMeter the same way every other post-fight feature here does. On-demand only (ask
-- Sophie), deliberately not automatic for an ordinary fight - only a BOSS fight gets an automatic
-- recap (see below), to avoid an always-on comment after every single trash pull.
--
-- Boss detection reuses the real-signal check other files use: the boss1-boss5 unit tokens
-- Blizzard only populates while an actual instance boss encounter is active (what boss-mod addons
-- key off) - more reliable than UnitClassification, which doesn't reliably mark ordinary dungeon
-- bosses on this server.
--
-- Three separate issues with this feature, since fixed:
-- 1) This used to record EVERY fight that ended, anywhere - a random overworld mob kill or a
--    battleground skirmish got stored as "lastFight" just as readily as an actual dungeon/raid
--    boss, so an on-demand "how'd that fight go" could report numbers from a throwaway trash pull
--    nowhere near a real dungeon/raid. Gated to dungeon/raid instances only below
--    (isDungeonOrRaidInstance) - open-world NPC fights are no longer recorded at all.
-- 2) The model sometimes re-paraphrased a real number like 9321 as "9.321" (European-style
--    thousands-separator formatting) instead of leaving the plain digits alone - fixed with an
--    explicit instruction in both prompts below, not a code-side reformat (the number handed to
--    the model is already a correct plain integer; this is purely about how it chooses to WRITE
--    it back).
-- 3) PvP damage (another player hitting you, in open world/BG/arena - never a dungeon/raid boss)
--    was never distinguished from NPC damage at all, so there was no way to name the attacker's
--    actual skill the way DeathFlavorReaction.lua already does for a killing blow. Added a
--    separate "pvp" lastFight kind (bestHitFromKnownPlayer) specifically for that case, naming the
--    attacker and their skill, reusing the exact same C_DamageMeter-best-hit-by-attacker and
--    tooltip-era resolveSpellName technique DeathFlavorReaction.lua already uses.

local POLL_SECONDS = 1
local DEBOUNCE_SECONDS = 3
local BOSS_UNIT_TOKENS = { "boss1", "boss2", "boss3", "boss4", "boss5" }
local NO_LOCALE_NUMBER_INSTRUCTION = " Write any numbers plainly as digits with no thousands "
    .. "separator at all (for example 9321, not 9.321 or 9,321)."

local wasInCombat = false
local combatEndedAt
local combatStartedAt
local combatInvolvedBoss = false

-- { kind = "dungeon", damageDone, damageTaken, durationSeconds, at, wasBoss }, or
-- { kind = "pvp", pvpAttacker, pvpClass, pvpFaction, pvpSpellName, pvpAmount, durationSeconds, at }
-- - last completed fight, not persisted (recall is "the last one", not history).
local lastFight

local function fightInvolvesBoss()
    for _, token in ipairs(BOSS_UNIT_TOKENS) do
        local okExists, exists = pcall(UnitExists, token)
        if okExists and exists then return true end
    end
    return false
end

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

-- Dungeon/raid only - never arena/battleground (instanceType "pvp"/"arena") and never the open
-- world. The exact same party/raid gate KillTracker.lua-style features elsewhere in this project
-- use to tell "a real instance run" apart from everything else.
local function isDungeonOrRaidInstance()
    local ok, inInstance, instanceType = pcall(IsInInstance)
    return ok and inInstance == true and (instanceType == "party" or instanceType == "raid")
end

local function safePlain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

-- Same name-based cross-reference DeathFlavorReaction.lua/PvpDamageByClass.lua already use
-- (EnemyPlayerAlert.lua's ns.RecentEnemySightings) - duplicated here rather than threaded through
-- ns, same existing precedent as those two files.
local function attackerPlayerInfo(name)
    if type(name) ~= "string" or name == "" then return nil end
    local sightings = ns.RecentEnemySightings
    if type(sightings) ~= "table" then return nil end
    for _, info in pairs(sightings) do
        if type(info) == "table" and info.name == name then return info end
    end
    return nil
end

-- Classic-era client (Interface < 100000) - same GetSpellInfo-first fallback order
-- DeathFlavorReaction.lua's resolveSpellName already uses.
local function resolveSpellName(spellID)
    if not spellID then return false, nil end
    return pcall(function()
        return (GetSpellInfo and GetSpellInfo(spellID)) or (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
    end)
end

-- The single hardest hit THIS fight that came from a currently-known enemy player (never a trash
-- mob's number, even if it's bigger) - same C_DamageMeter DamageTaken reading as
-- DeathFlavorReaction.lua's deathRecap(), just filtered to a confirmed-player attacker and without
-- the death-specific framing (this fires on an ordinary survived fight, not a death).
local function bestHitFromKnownPlayer()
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
    local best, bestAmount = nil, 0
    for i = 1, #spells do
        local sp = spells[i]
        local amt = sp.totalAmount
        local details = sp.combatSpellDetails
        local attacker = (type(details) == "table" and safePlain(details.unitName) and details.unitName) or nil
        if attacker and attackerPlayerInfo(attacker) and safePlain(amt) and type(amt) == "number" and amt > bestAmount then
            bestAmount, best = amt, sp
        end
    end
    if not best then return nil end
    local details = best.combatSpellDetails
    local attacker = details.unitName
    local spellID = safePlain(best.spellID) and best.spellID
        or (type(details) == "table" and safePlain(details.spellID) and details.spellID)
        or (type(details) == "table" and safePlain(details.spellId) and details.spellId)
        or (safePlain(best.spellId) and best.spellId)
        or nil
    local directName = (safePlain(best.name) and type(best.name) == "string" and best.name ~= "" and best.name)
        or (type(details) == "table" and safePlain(details.spellName) and type(details.spellName) == "string" and details.spellName ~= "" and details.spellName)
        or nil
    local okName, spellName = directName ~= nil, directName
    if not spellName then okName, spellName = resolveSpellName(spellID) end
    local info = attackerPlayerInfo(attacker)
    return {
        attacker = attacker,
        class = info and info.class,
        faction = info and info.faction,
        spellName = okName and spellName or nil,
        amount = bestAmount,
    }
end

-- Reads the player's own source.totalAmount directly (the same aggregate field a real damage-
-- meter addon's bars read) rather than summing combatSpells by hand, since the API already gives
-- the aggregate.
local function ownTotal(metricName)
    if type(C_DamageMeter) ~= "table" or type(Enum) ~= "table" then return nil end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType[metricName]
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not metric or not sessionType then return nil end
    if type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then return nil end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return nil end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" then return nil end
    local total = source.totalAmount
    if not safePlain(total) or type(total) ~= "number" then return nil end
    return total
end

local function describeLastFight()
    if not lastFight then return "no recent fight on record" end
    local agoMinutes = math.max(0, (time() - lastFight.at) / 60)
    if lastFight.kind == "pvp" then
        local descriptor = lastFight.pvpClass and string.format(" (a %s %s player)", lastFight.pvpFaction or "enemy", lastFight.pvpClass)
            or (lastFight.pvpFaction and string.format(" (a %s player)", lastFight.pvpFaction) or "")
        local mechanism = lastFight.pvpSpellName or "an unidentified attack"
        return string.format("your last PvP exchange (%.0f minute(s) ago): %s%s hit you with %s for %d damage",
            agoMinutes, lastFight.pvpAttacker or "an enemy player", descriptor, mechanism, math.floor(lastFight.pvpAmount or 0))
    end
    local parts = {}
    if lastFight.damageDone then parts[#parts + 1] = string.format("%d damage done", math.floor(lastFight.damageDone)) end
    if lastFight.damageTaken then parts[#parts + 1] = string.format("%d damage taken", math.floor(lastFight.damageTaken)) end
    if lastFight.durationSeconds then parts[#parts + 1] = string.format("lasted about %ds", lastFight.durationSeconds) end
    if #parts == 0 then return "a recent fight with no readable numbers" end
    return string.format("your last fight (%.0f minute(s) ago): %s", agoMinutes, table.concat(parts, ", "))
end

-- Only meaningful for the "pvp" kind - a named skill exists to call out; the dungeon/raid totals
-- case has nothing comparable to name (see DeathFlavorReaction.lua's identical nameTheAttack gate).
local function hasNamedPvpSkill()
    return lastFight and lastFight.kind == "pvp" and lastFight.pvpSpellName ~= nil
end

-- Automatic boss recap is intentionally terser than the on-demand prompt below ("ONE short
-- sentence" vs "1-2 sentences") - this fires unasked, so it has to earn its place by being even
-- briefer than something the player explicitly requested. Dungeon/raid NPC fights only (see
-- isDungeonOrRaidInstance's call site below) - this never fires for a PvP exchange.
local function askAutomaticBossRecap()
    if not ns.FeatureEnabled("fightRecap") or type(ns.EnqueueAutomaticAsk) ~= "function" then return end
    local prompt = string.format(
        "That was a boss fight. Give me ONE short, honest sentence on how it went, in your own "
        .. "voice - use these exact real numbers, don't recompute or guess: %s.%s",
        describeLastFight(), NO_LOCALE_NUMBER_INSTRUCTION)
    ns.EnqueueAutomaticAsk(prompt)
end

-- Dungeon/raid NPC fights (wasBoss only ever true here - fightInvolvesBoss() can't trigger
-- outside a real instance encounter) get the plain totals recap. Everything else is only worth
-- recording at all if a currently-known enemy player actually landed the hardest hit on you -
-- random overworld trash with no player involvement is no longer stored as "lastFight".
--
-- Both early-returns below must clear `lastFight` rather than leave it untouched: leaving an
-- untracked fight (an open-world mob with no known player involved, or an instance fight with no
-- readable damage numbers) untouched would silently leave an OLDER qualifying fight in place as
-- "lastFight" - "how'd that fight go" could then describe a stale dungeon boss fight from way
-- earlier as if it were the player's actual most recent fight. This file's own docstring claims
-- "the most recent fight's real numbers", so a newer, real fight concluding - even one this
-- feature can't usefully report on - must retire the old record rather than let it masquerade as
-- current; describeLastFight() already handles a nil lastFight honestly ("no recent fight on
-- record" / "If there's nothing to go on, say so plainly").
local function recordFight(wasBoss)
    if isDungeonOrRaidInstance() then
        local damageDone = ownTotal("DamageDone")
        local damageTaken = ownTotal("DamageTaken")
        if not damageDone and not damageTaken then lastFight = nil; return end
        local duration = combatStartedAt and math.max(1, math.floor(GetTime() - combatStartedAt)) or nil
        lastFight = { kind = "dungeon", damageDone = damageDone, damageTaken = damageTaken,
            durationSeconds = duration, at = time(), wasBoss = wasBoss }
        if wasBoss then askAutomaticBossRecap() end
        return
    end
    local pvpHit = bestHitFromKnownPlayer()
    if not pvpHit then lastFight = nil; return end
    local duration = combatStartedAt and math.max(1, math.floor(GetTime() - combatStartedAt)) or nil
    lastFight = { kind = "pvp", pvpAttacker = pvpHit.attacker, pvpClass = pvpHit.class, pvpFaction = pvpHit.faction,
        pvpSpellName = pvpHit.spellName, pvpAmount = pvpHit.amount, durationSeconds = duration, at = time() }
end

local function check()
    local inCombat = inCombatNow()
    if inCombat and not wasInCombat then
        combatStartedAt = GetTime()
        combatEndedAt = nil
        combatInvolvedBoss = fightInvolvesBoss()
    elseif inCombat then
        combatEndedAt = nil
        if not combatInvolvedBoss then combatInvolvedBoss = fightInvolvesBoss() end
    elseif wasInCombat and not inCombat then
        combatEndedAt = GetTime()
    elseif combatEndedAt and (GetTime() - combatEndedAt) >= DEBOUNCE_SECONDS then
        combatEndedAt = nil
        recordFight(combatInvolvedBoss)
    end
    wasInCombat = inCombat
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("fightRecap", check, nil) end)

-- On-demand: "how'd that fight go" etc, routed through NaturalLanguageCommand.lua once ported.
function ns.AskFightRecap()
    if not ns.FeatureEnabled("fightRecap") then
        print("|cff66ccffSophie:|r fight recap is turned off (Esc > Options > AddOns > Sophie).")
        return
    end
    local nameTheAttack = hasNamedPvpSkill()
        and " Your reaction MUST name the actual attack/ability given above by name, not just the damage number."
        or ""
    local prompt = string.format(
        'Give me a short, honest take on how my last fight went, in your own voice. The REAL data '
        .. "(use these exact numbers, don't recompute or guess): %s. If there's nothing to go on, "
        .. "say so plainly. 1-2 sentences for my speech bubble.%s%s",
        describeLastFight(), nameTheAttack, NO_LOCALE_NUMBER_INSTRUCTION)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Fight recap: %s | last fight: %s",
            tostring(ns.FeatureEnabled("fightRecap")), lastFight and describeLastFight() or "none yet")
    end)
end

SlashCmdList.SOPHIEFIGHTRECAPDEBUG = function(msg)
    if msg == "test" then
        print("|cff66ccffSophie (fight recap debug):|r firing on-demand recap now")
        ns.AskFightRecap()
        return
    end
    print(string.format("|cff66ccffSophie (fight recap debug):|r feature=%s inCombat=%s %s",
        tostring(ns.FeatureEnabled("fightRecap")), tostring(inCombatNow()), describeLastFight()))
end
