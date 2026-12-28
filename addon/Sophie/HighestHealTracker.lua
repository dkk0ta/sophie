local _, ns = ...

-- Mirrors HighestHitTracker.lua exactly, reading Enum.DamageMeterType.HealingDone instead of
-- DamageDone. Same architecture, same honest limitations - see that file's header for the full
-- reasoning (secret-while-in-combat, no per-tick/per-cast field, only a cumulative total per
-- spell+target).
--
-- Real caveat specific to healing: there is NO "Healing Taken" metric exposed by this API at all -
-- so "who healed you the most" genuinely cannot be built from this API - only your OWN healing
-- output (HealingDone) is readable. This file is scoped to that: your personal best
-- single-cast-equivalent heal, same DoT-style exclusion applied to periodic HoTs (Rejuvenation,
-- Renew, Regrowth's HoT tick, Lifebloom, Riptide, Earth Shield) so a long-running HoT's whole-fight
-- tick total can't masquerade as one big heal the same way a DoT does for damage.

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

local function resolveSpellName(spellID)
    if not spellID then return false, nil end
    return pcall(function()
        return (GetSpellInfo and GetSpellInfo(spellID)) or (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
    end)
end

-- Manually maintained, same spirit as HighestHitTracker.lua's DOT list - common vanilla-era HoTs,
-- matched by resolved name fragment (spellIDs differ per rank).
local HOT_SPELL_NAME_FRAGMENTS = {
    "rejuvenation", "renew", "regrowth", "lifebloom", "riptide", "earth shield",
    "earthliving", "prayer of mending",
    -- Devouring Plague is a damage DoT that ALSO heals the caster per tick (its self-heal
    -- component), so its cumulative-fight healing total can masquerade as one big heal the same
    -- way a HoT's can - same bug class HighestHitTracker.lua guards against for the damage side
    -- of this same spell.
    "devouring plague",
}

local function isHotSpellName(name)
    if type(name) ~= "string" or name == "" then return false end
    local lowered = name:lower()
    for _, fragment in ipairs(HOT_SPELL_NAME_FRAGMENTS) do
        if lowered:find(fragment, 1, true) then return true end
    end
    return false
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.highestHealTracker = type(db.highestHealTracker) == "table" and db.highestHealTracker or {}
    return db.highestHealTracker
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: New Record", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function highestThisFight()
    if type(C_DamageMeter) ~= "table" then return nil, nil, "no C_DamageMeter global on this client" end
    if type(Enum) ~= "table" then return nil, nil, "no Enum global on this client" end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType.HealingDone
    if not metric then return nil, nil, "Enum.DamageMeterType.HealingDone missing" end
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not sessionType then return nil, nil, "Enum.DamageMeterSessionType.Current missing" end
    if type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then
        return nil, nil, "C_DamageMeter.GetCombatSessionSourceFromType missing"
    end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return nil, nil, "couldn't read player GUID" end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" then
        return nil, nil, "no Current-session Healing Done source for the player (no recent healing recorded)"
    end
    local spells = source.combatSpells
    if type(spells) ~= "table" or #spells == 0 then return nil, nil, "source has no combatSpells entries" end
    local bestAmount, bestSpellID = 0, nil
    for i = 1, #spells do
        local sp = spells[i]
        local amt = sp.totalAmount
        local spellID = sp.spellID
        if safePlain(amt) and type(amt) == "number" and amt > bestAmount then
            local plainSpellID = safePlain(spellID) and spellID or nil
            local okName, name = resolveSpellName(plainSpellID)
            if not (okName and isHotSpellName(name)) then
                bestAmount, bestSpellID = amt, plainSpellID
            end
        end
    end
    if bestAmount <= 0 then return nil, nil, "every combatSpells amount was secret, zero, or a HoT (still in combat?)" end
    return bestAmount, bestSpellID
end

-- Mirrors HighestHitTracker.lua's clearRecordIfContaminated - a record persisted BEFORE
-- Devouring Plague was added to HOT_SPELL_NAME_FRAGMENTS can still be sitting in SavedVariables
-- as a bogus "best" (e.g. "New record! Devouring Plague healed for 4856"). Excluding the spell
-- going forward only stops a NEW false record from being set; this checks (and clears if
-- contaminated) every time the record is read.
local function clearRecordIfContaminated(s)
    if not s or not s.best then return end
    local okName, name = resolveSpellName(s.best.spellID)
    if okName and isHotSpellName(name) then
        s.best = nil
    end
end

local function announceIfRecord(amount, spellID)
    local s = store()
    if not s then return end
    clearRecordIfContaminated(s)
    local record = s.best
    if not record then
        s.best = { amount = amount, spellID = spellID, at = time() }
        return
    end
    if amount <= record.amount then return end
    s.best = { amount = amount, spellID = spellID, at = time() }
    local okName, spellName = resolveSpellName(spellID)
    if okName and type(spellName) == "string" and spellName ~= "" then
        say(string.format("New record! %s healed for %d.", spellName, math.floor(amount)))
    else
        C_Timer.After(0.5, function()
            local okRetry, retryName = resolveSpellName(spellID)
            if okRetry and type(retryName) == "string" and retryName ~= "" then
                say(string.format("New record! %s healed for %d.", retryName, math.floor(amount)))
            else
                say(string.format("New record! %d healing in one spell.", math.floor(amount)))
            end
        end)
    end
end

-- Same debounce as HighestHitTracker.lua - InCombatLockdown can flicker mid-fight.
--
-- Gated on the SAME flag as HighestHitTracker.lua rather than its own separate toggle, since a
-- player experiences both as one feature ("personal-best tracker") - a class with no heals just
-- never triggers this half of it.
local function check()
    if not ns.FeatureEnabled("highestHitTracker") then return end
    local inCombat = inCombatNow()
    if inCombat then
        combatEndedAt = nil
    elseif wasInCombat and not inCombat then
        combatEndedAt = GetTime()
    elseif combatEndedAt and (GetTime() - combatEndedAt) >= DEBOUNCE_SECONDS then
        combatEndedAt = nil
        local amount, spellID = highestThisFight()
        if amount then announceIfRecord(amount, spellID) end
    end
    wasInCombat = inCombat
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("highestHealTracker", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        clearRecordIfContaminated(s)
        local record = s and s.best
        return string.format("Highest heal tracker: %s | personal best: %s",
            tostring(ns.FeatureEnabled("highestHitTracker")),
            record and string.format("%d healing", math.floor(record.amount)) or "none yet")
    end)
end

SlashCmdList.SOPHIEHEALDEBUG = function(msg)
    local s = store()
    clearRecordIfContaminated(s)
    local record = s and s.best
    if msg == "test" then
        local amount, spellID, reason = highestThisFight()
        local okName, spellName = resolveSpellName(spellID)
        print(string.format("|cff66ccffSophie (heal debug):|r highestThisFight amount=%s spell=%s(id %s)%s",
            tostring(amount), (okName and spellName) and spellName or "?", tostring(spellID),
            amount and "" or (" reason=" .. tostring(reason))))
        if amount then announceIfRecord(amount, spellID) end
        return
    end
    local recordSpellName
    if record and record.spellID then
        local okName, name = resolveSpellName(record.spellID)
        recordSpellName = (okName and type(name) == "string" and name ~= "") and name or nil
    end
    print(string.format("|cff66ccffSophie (heal debug):|r feature=%s inCombat=%s personalBest=%s (run '/sophiedebug heal test' to check now)",
        tostring(ns.FeatureEnabled("highestHitTracker")), tostring(inCombatNow()),
        record and string.format("%d healing (%s, id %s)", math.floor(record.amount), recordSpellName or "?", tostring(record.spellID)) or "none yet"))
end
