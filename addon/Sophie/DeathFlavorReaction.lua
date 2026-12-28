local _, ns = ...

-- A safe, much smaller version of a full death-recap idea: reuses the same safe polling trick
-- other files use to notice your own death (UnitIsDeadOrGhost polling, NOT the PLAYER_DEAD/
-- COMBAT_LOG_EVENT_UNFILTERED events that throw ADDON_ACTION_FORBIDDEN on this server) - no new
-- event registration at all, zero added risk. Does no real combat analysis - just one short
-- dramatic or darkly funny in-character reaction to the moment.

local DEATH_POLL_SECONDS = 1
local RECAP_TIMEOUT_SECONDS = 5

-- Reads the real live state at load instead of assuming false - a /reload while still dead/ghost
-- (isDead stays true the whole time) would otherwise fire this reaction again for the SAME
-- unresolved death.
local function currentlyDeadOrGhost()
    local ok, isDead = pcall(UnitIsDeadOrGhost, "player")
    return ok and isDead == true
end
local wasDead = currentlyDeadOrGhost()
local pendingReactAt
local deathPendingSince

local function safePlain(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

-- deathRecap() only ever hands the AI a bare name, with no sense of whether it's a player or a
-- mob, without this - EnemyPlayerAlert.lua's nameplate scan (once ported) tracks exactly this
-- (ns.RecentEnemySightings: name/faction/class for every opposing-faction player recently seen).
-- Matched by name only (not guid - we only have a name string here), so a name collision with a
-- different player could misattribute class/faction in principle, but that's flavor color on an
-- already-identified attacker, not the core fact, so the risk is low.
local function attackerPlayerInfo(name)
    if type(name) ~= "string" or name == "" then return nil end
    local sightings = ns.RecentEnemySightings
    if type(sightings) ~= "table" then return nil end
    for _, info in pairs(sightings) do
        if type(info) == "table" and info.name == name then return info end
    end
    return nil
end

-- Real "what killed you" data. A naive attempt to read this from COMBAT_LOG_EVENT_UNFILTERED
-- throws ADDON_ACTION_FORBIDDEN on this server - confirmed: Forever runs a client build that
-- removed addon access to that event entirely, for every addon, with no workaround. The sanctioned
-- replacement is C_DamageMeter - a real Blizzard global game API.
-- C_DamageMeter's fields are secret WHILE IN COMBAT (never computed on here without an
-- issecretvalue check first) but become plain Lua once combat ends - so checkDeath below waits for
-- combat to actually end before calling this, capped at RECAP_TIMEOUT_SECONDS so a slow fight (a
-- raid wipe, say) doesn't delay the reaction indefinitely; past that cap it just fires with no
-- recap data.
-- Reads the player's own "Damage Taken" source breakdown and picks the single hardest hit -
-- source.combatSpells[i].totalAmount, with .combatSpellDetails.unitName as the attacker. Requires
-- the player's own Options > Gameplay Enhancements > Damage Meter setting on, and is a no-op, not
-- an error, when it's off or the API shape doesn't match what's confirmed above.
-- GetSpellInfo first: this is a Classic-era client build (Interface < 100000), so the long-
-- standing Classic global is the one actually likely to exist here, not the newer C_Spell table.
local function resolveSpellName(spellID)
    if not spellID then return false, nil end
    return pcall(function()
        return (GetSpellInfo and GetSpellInfo(spellID)) or (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
    end)
end

-- Same manually-maintained DoT/periodic-ability list as HighestHitTracker.lua (duplicated, not
-- shared - this project's own existing precedent of duplicating small helpers rather than
-- threading them through ns). Moonfire's totalAmount here is the DoT's cumulative tick total over
-- the whole fight, same "C_DamageMeter has no per-tick field" limitation documented in
-- HighestHitTracker.lua. UNLIKE that file, this one does NOT exclude a recognized DoT from being
-- picked - if a DoT genuinely was the dominant source of damage in your death, hiding it would
-- misrepresent what actually killed you, which is worse than an honestly-framed total. Instead
-- this flags it so askReaction can phrase it as a running total, not a single hit.
local DOT_SPELL_NAME_FRAGMENTS = {
    "shadow word: pain", "corruption", "immolate", "curse of agony", "siphon life",
    "moonfire", "insect swarm", "rake", "rip", "serpent sting", "rupture", "garrote",
    "deadly poison", "rend", "deep wounds", "flame shock", "consecration", "hemorrhage",
}

local function isDotSpellName(name)
    if type(name) ~= "string" or name == "" then return false end
    local lowered = name:lower()
    for _, fragment in ipairs(DOT_SPELL_NAME_FRAGMENTS) do
        if lowered:find(fragment, 1, true) then return true end
    end
    return false
end

-- Returns (recapTable, nil) on success, or (nil, reasonString) on failure - the reason is for the
-- debug command's diagnostic print, so "nothing happened" can be told apart from "stopped at step N".
local function deathRecap()
    if type(C_DamageMeter) ~= "table" then return nil, "no C_DamageMeter global on this client" end
    if type(Enum) ~= "table" then return nil, "no Enum global on this client" end
    if type(C_DamageMeter.IsDamageMeterAvailable) == "function" then
        local okAvail, available = pcall(C_DamageMeter.IsDamageMeterAvailable)
        if okAvail and available == false then
            return nil, "damage meter is OFF (Options > Gameplay Enhancements > Damage Meter)"
        end
    end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType.DamageTaken
    if not metric then return nil, "Enum.DamageMeterType.DamageTaken missing - API shape differs from what's confirmed" end
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not sessionType then return nil, "Enum.DamageMeterSessionType.Current missing - API shape differs from what's confirmed" end
    if type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then
        return nil, "C_DamageMeter.GetCombatSessionSourceFromType missing"
    end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return nil, "couldn't read player GUID" end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" then
        return nil, "no Current-session Damage Taken source for the player (no recent fight recorded)"
    end
    local spells = source.combatSpells
    if type(spells) ~= "table" or #spells == 0 then return nil, "source has no combatSpells entries" end
    local best, bestAmount, total = nil, 0, 0
    for i = 1, #spells do
        local sp = spells[i]
        local amt = sp.totalAmount
        if safePlain(amt) and type(amt) == "number" then
            total = total + amt
            if amt > bestAmount then bestAmount, best = amt, sp end
        end
    end
    if not best then return nil, "every combatSpells amount was secret (still in combat?)" end
    local details = best.combatSpellDetails
    local attacker = (type(details) == "table" and safePlain(details.unitName) and details.unitName) or nil
    -- Same field, tried at every location this API shape has plausibly put it (top-level on the
    -- spell entry, same as HighestHitTracker.lua/HighestHealTracker.lua) PLUS a fallback into
    -- combatSpellDetails, since that's confirmed to be where unitName lives for this same entry -
    -- a top-level-only reading can miss an ability-based death's spellID entirely; trying the
    -- nested location too costs nothing and catches it if that's where this client actually puts
    -- it for DamageTaken entries.
    local spellID = safePlain(best.spellID) and best.spellID
        or (type(details) == "table" and safePlain(details.spellID) and details.spellID)
        or (type(details) == "table" and safePlain(details.spellId) and details.spellId)
        or (safePlain(best.spellId) and best.spellId)
        or nil
    -- If the API already hands back a plain name (no ID lookup needed), prefer it outright.
    local directName = (safePlain(best.name) and type(best.name) == "string" and best.name ~= "" and best.name)
        or (type(details) == "table" and safePlain(details.spellName) and type(details.spellName) == "string" and details.spellName ~= "" and details.spellName)
        or nil
    local okName, spellName = directName ~= nil, directName
    if not spellName then okName, spellName = resolveSpellName(spellID) end
    if not attacker and not (okName and spellName) then return nil, "found a hit but neither attacker name nor spell name resolved" end
    local resolvedSpellName = okName and spellName or nil
    return {
        attacker = attacker,
        spellName = resolvedSpellName,
        spellID = spellID,
        isDot = isDotSpellName(resolvedSpellName),
        hardestHit = bestAmount,
        totalTaken = total,
    }
end

-- Firing on every single death with no sense of context would, across a long BG (where dying
-- repeatedly is normal, expected respawn attrition, not a struggle), let the AI's own conversation
-- memory notice the same "I just died" prompt recurring and start an escalating dark-joke running
-- tally as if it were one continuous losing streak - the player never asked for a death counter,
-- and it shouldn't distinguish between battlegrounds at all. Tells the AI explicitly when a death
-- happens inside a BG/arena so it can react to each one as its own moment instead of building a
-- cross-session tally.
local function askReaction(recap)
    local okZone, zone = pcall(GetZoneText)
    local okLevel, level = pcall(UnitLevel, "player")
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    local inBg = okInstance and inInstance and (instanceType == "pvp" or instanceType == "arena")
    -- Always names SOMETHING: the real spell name when resolved, a plain "weapon attack" when
    -- there genuinely was no spellID at all (a basic melee swing, not a named ability), or the raw
    -- numeric spell ID as a last resort when a spellID exists but GetSpellInfo never resolved a
    -- name for it even after the retry.
    local recapLine = ""
    if recap then
        local mechanism
        if recap.spellName then
            mechanism = recap.spellName
        elseif recap.spellID then
            mechanism = string.format("an unidentified attack (spell #%s)", tostring(recap.spellID))
        else
            mechanism = "a weapon attack"
        end
        local amountPhrase = recap.isDot
            and string.format("%d total damage from that effect over the fight (a damage-over-time tick total, NOT one single hit - don't describe it as one devastating blow)", math.floor(recap.hardestHit))
            or string.format("%d damage", math.floor(recap.hardestHit))
        if recap.attacker then
            local playerInfo = attackerPlayerInfo(recap.attacker)
            local descriptor = ""
            if playerInfo then
                descriptor = playerInfo.class and string.format(" (a %s %s player)", playerInfo.faction, playerInfo.class)
                    or string.format(" (a %s player)", playerInfo.faction)
            end
            recapLine = string.format(" The killing blow was %s%s's %s, for %s.",
                recap.attacker, descriptor, mechanism, amountPhrase)
        else
            recapLine = string.format(" The killing blow was %s, for %s.", mechanism, amountPhrase)
        end
    end
    -- recapLine already states the attack name as fact; this makes it an explicit instruction
    -- instead of hoping the AI picks it up on its own, since leaning on the raw number instead of
    -- the named mechanism was a real observed failure mode. Skipped when the mechanism is a plain
    -- "a weapon attack" - there's no actual ability name to name in that case.
    local hasNamedMechanism = recapLine ~= "" and not recapLine:find("a weapon attack", 1, true)
    local nameTheAttack = hasNamedMechanism
        and " Your reaction MUST name the actual attack/ability given above by name, not just the damage number - don't just say \"X damage from Y\"."
        or ""
    local prompt = string.format(
        "I just died in WoW - level %s, in \"%s\".%s%s%s Write ONE short, darkly funny or dramatically "
        .. "in-character reaction as my companion Sophie would actually say right as it happens - "
        .. "1-2 sentences, fits a small speech bubble. React to the MOMENT, don't give real advice "
        .. "or a lecture here. Don't keep a running death tally across reactions (no \"that's "
        .. "your Nth death\") - dying repeatedly in a battleground is normal respawn attrition, "
        .. "not an ongoing streak worth counting.",
        okLevel and tostring(level) or "?", (okZone and type(zone) == "string" and zone ~= "") and zone or "the field",
        inBg and " I'm in a battleground/arena right now, so this is a normal PvP death, not a dangerous setback." or "",
        recapLine, nameTheAttack)
    pendingReactAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingReactAt = nil end end)
end

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function checkDeath()
    if not ns.FeatureEnabled("closeCallDetector") then return end
    if pendingReactAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingReactAt then pendingReactAt = nil
        else return end
    end
    local okDead, isDead = pcall(UnitIsDeadOrGhost, "player")
    if not okDead then return end
    if isDead and not wasDead then
        deathPendingSince = GetTime()
    end
    if deathPendingSince then
        local timedOut = (GetTime() - deathPendingSince) > RECAP_TIMEOUT_SECONDS
        if not inCombatNow() or timedOut then
            deathPendingSince = nil
            local recap = deathRecap()
            -- A known general WoW quirk: GetSpellInfo can come back nil for a spellID the client
            -- hasn't cached name/icon info for yet, even with a correct ID. One retry, half a
            -- second later, costs nothing and fixes the common "just hadn't loaded yet" case; past
            -- that, fire with whatever's known rather than delaying the reaction further.
            if recap and recap.attacker and type(ns.ConfirmNemesisKill) == "function" then
                ns.ConfirmNemesisKill(recap.attacker)
            end
            if recap and not recap.spellName and recap.spellID then
                C_Timer.After(0.5, function()
                    local okName, spellName = resolveSpellName(recap.spellID)
                    if okName and type(spellName) == "string" and spellName ~= "" then
                        recap.spellName = spellName
                        recap.isDot = isDotSpellName(spellName)
                    end
                    askReaction(recap)
                end)
            else
                askReaction(recap)
            end
        end
    end
    wasDead = isDead and true or false
end

C_Timer.NewTicker(DEATH_POLL_SECONDS, function() ns.SafeCall("deathFlavorReaction", checkDeath, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Death flavor reaction: %s | pending: %s",
            tostring(ns.FeatureEnabled("closeCallDetector")), tostring(pendingReactAt ~= nil))
    end)
end

-- "/sophiedebug death test" fires the real AI reaction on demand, using whatever Damage Taken
-- data the meter currently has (no real death required), so this can be verified without the
-- player having to go die on purpose. Still a real AI call and a real chat/bubble line, same as a
-- genuine death would produce; just skips the UnitIsDeadOrGhost gate and the combat-end wait (so
-- it reads whatever recap data is available RIGHT NOW, stale old fight or not, rather than waiting
-- for a fresh one).
local function describeRecap(recap, reason)
    if recap then
        return string.format("attacker=%s spell=%s(id %s) hardestHit=%s",
            tostring(recap.attacker), tostring(recap.spellName), tostring(recap.spellID), tostring(recap.hardestHit))
    end
    return "none (" .. tostring(reason) .. ")"
end
-- Dumps the raw keys on the best hit's top-level entry and its combatSpellDetails sub-table, so
-- if spell-name resolution ever comes back empty again, "/sophiedebug death test" shows
-- exactly what field names this client's C_DamageMeter actually used instead of requiring another
-- blind guess.
local function dumpBestHitShape()
    if type(C_DamageMeter) ~= "table" or type(Enum) ~= "table" then return "no C_DamageMeter/Enum" end
    local metric = Enum.DamageMeterType and Enum.DamageMeterType.DamageTaken
    local sessionType = Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current
    if not metric or not sessionType or type(C_DamageMeter.GetCombatSessionSourceFromType) ~= "function" then
        return "API shape missing"
    end
    local okGUID, playerGUID = pcall(UnitGUID, "player")
    if not okGUID or not safePlain(playerGUID) then return "no player GUID" end
    local okSrc, source = pcall(C_DamageMeter.GetCombatSessionSourceFromType, sessionType, metric, playerGUID, nil)
    if not okSrc or type(source) ~= "table" or type(source.combatSpells) ~= "table" or #source.combatSpells == 0 then
        return "no combatSpells"
    end
    local best, bestAmount = nil, -1
    for i = 1, #source.combatSpells do
        local sp = source.combatSpells[i]
        if safePlain(sp.totalAmount) and type(sp.totalAmount) == "number" and sp.totalAmount > bestAmount then
            bestAmount, best = sp.totalAmount, sp
        end
    end
    if not best then return "every amount secret" end
    local topKeys, detailKeys = {}, {}
    for k in pairs(best) do topKeys[#topKeys + 1] = tostring(k) end
    if type(best.combatSpellDetails) == "table" then
        for k in pairs(best.combatSpellDetails) do detailKeys[#detailKeys + 1] = tostring(k) end
    end
    return string.format("top-level keys: %s | combatSpellDetails keys: %s",
        table.concat(topKeys, ","), table.concat(detailKeys, ","))
end
SlashCmdList.SOPHIEDEATHDEBUG = function(msg)
    if msg == "test" then
        local recap, reason = deathRecap()
        print(string.format("|cff66ccffSophie (death debug):|r firing test reaction, recap=%s",
            describeRecap(recap, reason)))
        if recap and not recap.spellName then
            print("|cff66ccffSophie (death debug):|r no spell name resolved - raw shape: " .. dumpBestHitShape())
        end
        if recap and not recap.spellName and recap.spellID then
            C_Timer.After(0.5, function()
                local okName, spellName = resolveSpellName(recap.spellID)
                if okName and type(spellName) == "string" and spellName ~= "" then
                    recap.spellName = spellName
                    recap.isDot = isDotSpellName(spellName)
                end
                askReaction(recap)
            end)
        else
            askReaction(recap)
        end
        return
    end
    local okDead, isDead = pcall(UnitIsDeadOrGhost, "player")
    local recap, reason = deathRecap()
    print(string.format(
        "|cff66ccffSophie (death debug):|r feature=%s isDeadOrGhost=%s pending=%s waitingForCombatEnd=%s recap=%s "
        .. "(run '/sophiedebug death test' to fire a real reaction without dying)",
        tostring(ns.FeatureEnabled("closeCallDetector")), tostring(okDead and isDead), tostring(pendingReactAt ~= nil),
        tostring(deathPendingSince ~= nil), describeRecap(recap, reason)))
end
