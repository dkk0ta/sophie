local _, ns = ...

-- Personal-best outgoing-hit tracker - "you broke the record with Mind Blast for 600 damage."
-- Reads the real C_DamageMeter API (Enum.DamageMeterType.DamageDone).
--
-- Honest limitation, confirmed by reading a real damage-meter addon's own C_DamageMeter
-- integration end to end: there is no single-hit/peak/crit field anywhere in this API - every
-- amount it exposes (source.combatSpells[i].totalAmount) is a CUMULATIVE running total for one
-- (spellID, target) pairing across the whole fight, not one cast's damage. For a spell cast once
-- per fight against a given target (Mind Blast fits this well - long cooldown/high cost, rarely
-- recast on the same target in one pull) that total IS effectively the single hit. For something
-- recast repeatedly on the same target in one fight (a spammed Fireball, a DoT), this reads as the
-- WHOLE FIGHT's total for that spell, not one cast - genuinely a different number, not "the
-- record" in the way a player would mean it. No attempt is made to paper over that with a guessed
-- delta-sampling scheme; see the rejected approach noted below.
--
-- Also can't be read LIVE as the hit lands, unlike a true combat-log-based tracker: these amounts
-- are secret-while-in-combat, and any arithmetic/comparison on a secret value taints the whole
-- execution. A delta-polling scheme (track each spell+target's total every second, treat the
-- increase since the last poll as "one hit") was considered and rejected: the delta itself would
-- have to be computed FROM a secret value while still in combat, which is exactly the forbidden
-- operation - gating it with issecretvalue just means every in-combat poll gets skipped outright,
-- so there's nothing to delta against once combat ends anyway. This instead waits for combat to
-- fully end and takes ONE clean read of the just-finished fight.

local POLL_SECONDS = 1

local wasInCombat = false

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function safePlain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

-- GetSpellInfo first: Forever is a Classic-era client build (Interface < 100000), so the
-- long-standing Classic global is the one actually likely to exist here, not the newer C_Spell
-- table.
local function resolveSpellName(spellID)
    if not spellID then return false, nil end
    return pcall(function()
        return (GetSpellInfo and GetSpellInfo(spellID)) or (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
    end)
end

-- C_DamageMeter has no hit-count/per-tick field anywhere - there is no way to ask the API "was
-- this one hit or several ticks/casts summed." This is a manually maintained judgment call, not
-- derived from anything the API tells us: common vanilla-era abilities whose cumulative fight-total
-- is NOT a meaningful "single hit" - periodic/DoT damage (ticks repeatedly on its own) AND
-- CHANNELED damage (several ticks per cast, often recast more than once per target in a fight, e.g.
-- Mind Flay) share the exact same problem, so both belong on this one list. Matched
-- case-insensitively against the WHOLE resolved spell name (covers every rank, e.g. "Rend (Rank 6)"
-- still contains "rend"). Not exhaustive - a spell this list doesn't know about can still slip
-- through and read as an inflated "record."
--
-- "New record! Mind Flay hit for 5595 damage" -
-- Mind Flay is a channeled priest spell (3 ticks per cast in vanilla), and 5595 is the WHOLE
-- FIGHT's cumulative total for repeated Mind Flay casts/ticks against that target, not one hit.
-- Added Mind Flay plus the other well-known vanilla channeled damage spells sharing this exact
-- failure mode (none of them were on this list before, since the list previously only covered
-- traditional DoTs).
local DOT_SPELL_NAME_FRAGMENTS = {
    "shadow word: pain", "corruption", "immolate", "curse of agony", "siphon life",
    "moonfire", "insect swarm", "rake", "rip", "serpent sting", "rupture", "garrote",
    "deadly poison", "rend", "deep wounds", "flame shock", "consecration", "hemorrhage",
    "mind flay", "drain life", "drain soul", "hurricane", "blizzard", "rain of fire",
    -- Devouring Plague is a real vanilla priest DoT subject to the same cumulative-fight-total
    -- bug this list exists to prevent.
    "devouring plague",
}

local function isDotSpellName(name)
    if type(name) ~= "string" or name == "" then return false end
    local lowered = name:lower()
    for _, fragment in ipairs(DOT_SPELL_NAME_FRAGMENTS) do
        if lowered:find(fragment, 1, true) then return true end
    end
    return false
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.highestHitTracker = type(db.highestHitTracker) == "table" and db.highestHitTracker or {}
    return db.highestHitTracker
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: New Record", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Shared by highestThisFight() and the debug dump below, so both read the exact same real data
-- through one code path - no risk of the debug view and the real decision ever disagreeing about
-- what the client actually returned.
local function currentFightSpells()
    if type(C_DamageMeter) ~= "table" then return nil, "no C_DamageMeter global on this client" end
    if type(Enum) ~= "table" then return nil, "no Enum global on this client" end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType.DamageDone
    if not metric then return nil, "Enum.DamageMeterType.DamageDone missing" end
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not sessionType then return nil, "Enum.DamageMeterSessionType.Current missing" end
    if type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then
        return nil, "C_DamageMeter.GetCombatSessionSourceFromType missing"
    end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return nil, "couldn't read player GUID" end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" then
        return nil, "no Current-session Damage Done source for the player (no recent fight recorded)"
    end
    local spells = source.combatSpells
    if type(spells) ~= "table" or #spells == 0 then return nil, "source has no combatSpells entries" end
    return spells
end

-- Returns (bestAmount, spellID) for the just-finished fight's single highest (spell, target)
-- cumulative total, or (nil, nil, reasonString) if nothing readable was found.
local function highestThisFight()
    local spells, reason = currentFightSpells()
    if not spells then return nil, nil, reason end
    local bestAmount, bestSpellID = 0, nil
    for i = 1, #spells do
        local sp = spells[i]
        local amt = sp.totalAmount
        local spellID = sp.spellID
        if safePlain(amt) and type(amt) == "number" and amt > bestAmount then
            local plainSpellID = safePlain(spellID) and spellID or nil
            local okName, name = resolveSpellName(plainSpellID)
            if not (okName and isDotSpellName(name)) then
                bestAmount, bestSpellID = amt, plainSpellID
            end
        end
    end
    if bestAmount <= 0 then return nil, nil, "every combatSpells amount was secret or zero (still in combat?)" end
    return bestAmount, bestSpellID
end

-- A record persisted BEFORE Mind Flay (and the other channeled spells) were added to
-- DOT_SPELL_NAME_FRAGMENTS can still be sitting in SavedVariables as a bogus "best" - excluding
-- the spell going forward only stops a NEW false record from being set; it can't retroactively
-- un-set one already saved. Checked (and cleared if contaminated) every time the record is read -
-- cheap (one resolveSpellName call), and idempotent, so there's no need to gate it to "once."
local function clearRecordIfContaminated(s)
    if not s or not s.best then return end
    local okName, name = resolveSpellName(s.best.spellID)
    if okName and isDotSpellName(name) then
        s.best = nil
    end
end

local function announceIfRecord(amount, spellID)
    local s = store()
    if not s then return end
    clearRecordIfContaminated(s)
    local record = s.best
    -- First-ever reading establishes the baseline silently so the very first fight ever doesn't
    -- read as a hollow "new record!" with nothing to compare against.
    if not record then
        s.best = { amount = amount, spellID = spellID, at = time() }
        return
    end
    if amount <= record.amount then return end
    s.best = { amount = amount, spellID = spellID, at = time() }
    local okName, spellName = resolveSpellName(spellID)
    if okName and type(spellName) == "string" and spellName ~= "" then
        say(string.format("New record! %s hit for %d damage.", spellName, math.floor(amount)))
    else
        -- spellID itself, not just its name, can still be secret at the instant
        -- highestThisFight() reads it, even after the combat-end debounce - safePlain() then
        -- discards it to nil right there in highestThisFight() (producing a nameless "New record!
        -- 431 damage" for a spell, e.g. Eviscerate, that resolves its name fine on every other
        -- read). Retrying resolveSpellName() on that SAME already-nil spellID would bail out
        -- instantly (see resolveSpellName's first line) and could never succeed no matter how
        -- long it waits. Re-deriving spellID from a fresh currentFightSpells() read on retry
        -- instead, in case the taint has cleared for it by then even though it hadn't a moment
        -- earlier.
        local retrySpellID = spellID
        if not spellID then
            local freshAmount, freshSpellID = highestThisFight()
            if freshAmount == amount then retrySpellID = freshSpellID end
        end
        C_Timer.After(0.5, function()
            local okRetry, retryName = resolveSpellName(retrySpellID)
            if okRetry and type(retryName) == "string" and retryName ~= "" then
                if s.best and s.best.amount == amount then s.best.spellID = retrySpellID end
                say(string.format("New record! %s hit for %d damage.", retryName, math.floor(amount)))
            else
                say(string.format("New record! %d damage in one hit.", math.floor(amount)))
            end
        end)
    end
end

-- InCombatLockdown() isn't a reliable "the fight is truly over" signal by itself - it tracks YOUR
-- OWN combat-affecting actions, and a player who's just standing there letting a DoT tick on a
-- target with no other action can fall out of "affecting combat" for a moment and back in on the
-- next GCD, even though the target hasn't died and the fight never really stopped. Without
-- debouncing, each flicker reads as a genuine fight-end, so the same still-growing DoT total gets
-- treated as a fresh reading multiple times over. Requires combat to have stayed OFF continuously
-- for DEBOUNCE_SECONDS before trusting the read.
local DEBOUNCE_SECONDS = 3
local combatEndedAt

local function check()
    if not ns.FeatureEnabled("highestHitTracker") then return end
    local inCombat = inCombatNow()
    if inCombat then
        combatEndedAt = nil -- back in combat - whatever ended a moment ago wasn't real
    elseif wasInCombat and not inCombat then
        combatEndedAt = GetTime()
    elseif combatEndedAt and (GetTime() - combatEndedAt) >= DEBOUNCE_SECONDS then
        combatEndedAt = nil
        local amount, spellID = highestThisFight()
        if amount then announceIfRecord(amount, spellID) end
    end
    wasInCombat = inCombat
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("highestHitTracker", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        clearRecordIfContaminated(s)
        local record = s and s.best
        return string.format("Highest hit tracker: %s | personal best: %s",
            tostring(ns.FeatureEnabled("highestHitTracker")),
            record and string.format("%d damage", math.floor(record.amount)) or "none yet")
    end)
end

-- "/sophiedebug hit" - diagnostic-first. "/sophiedebug hit test" fires the check against
-- whatever fight data is currently readable, without needing to be mid-combat-end right now.
-- "/sophiedebug hit list" dumps EVERY spell C_DamageMeter currently has for the just-finished
-- fight, with its real cumulative amount and whether it's excluded as a channeled/DoT spell and
-- why - lets a false-record case (e.g. does the real spell list show a channeled spell present
-- but excluded?) be diagnosed without needing to reproduce the exact fight that triggered it.
SlashCmdList.SOPHIEHITDEBUG = function(msg)
    local s = store()
    clearRecordIfContaminated(s)
    local record = s and s.best
    if msg == "test" then
        local amount, spellID, reason = highestThisFight()
        local okName, spellName = resolveSpellName(spellID)
        print(string.format("|cff66ccffSophie (hit debug):|r highestThisFight amount=%s spell=%s(id %s)%s",
            tostring(amount), (okName and spellName) and spellName or "?", tostring(spellID),
            amount and "" or (" reason=" .. tostring(reason))))
        if amount then announceIfRecord(amount, spellID) end
        return
    end
    if msg == "list" then
        local spells, reason = currentFightSpells()
        if not spells then
            print("|cff66ccffSophie (hit debug):|r no fight data to list - " .. tostring(reason))
            return
        end
        print(string.format("|cff66ccffSophie (hit debug):|r %d spell(s) in the just-finished fight's data:", #spells))
        for i = 1, #spells do
            local sp = spells[i]
            local amt = sp.totalAmount
            local spellID = sp.spellID
            local plainAmt = safePlain(amt) and amt or nil
            local plainSpellID = safePlain(spellID) and spellID or nil
            local okName, name = resolveSpellName(plainSpellID)
            local displayName = (okName and name) and name or "?"
            local excludedReason
            if not plainAmt then
                excludedReason = "amount is secret (still in combat?)"
            elseif okName and isDotSpellName(name) then
                excludedReason = "excluded: channeled/DoT spell, fight-total isn't a real single hit"
            end
            print(string.format("  spellID=%s name=%s totalAmount=%s%s",
                tostring(plainSpellID), displayName, tostring(plainAmt),
                excludedReason and (" -> " .. excludedReason) or " -> eligible as a single-hit candidate"))
        end
        return
    end
    local recordSpellName
    if record and record.spellID then
        local okName, name = resolveSpellName(record.spellID)
        recordSpellName = (okName and type(name) == "string" and name ~= "") and name or nil
    end
    print(string.format("|cff66ccffSophie (hit debug):|r feature=%s inCombat=%s personalBest=%s (run '/sophiedebug hit test' to check now)",
        tostring(ns.FeatureEnabled("highestHitTracker")), tostring(inCombatNow()),
        record and string.format("%d damage (%s, id %s)", math.floor(record.amount), recordSpellName or "?", tostring(record.spellID)) or "none yet"))
end
