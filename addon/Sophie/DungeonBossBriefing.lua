local _, ns = ...

-- Sophie recognizes an instance's boss and gives a SHORT briefing that fits the speech bubble,
-- when she's near/scans the boss or the boss gets pulled - not a full strategy dump on zone
-- entry. Reuses the nameplate1..40 scan already proven to work.
--
-- Boss detection heuristic: UnitClassification == "worldboss" - the same strongest-signal
-- classification ElitePresenceWarning.lua already relies on. Not every custom dungeon boss on this
-- server is guaranteed to carry it - if a boss never classifies as worldboss, this honestly just
-- never fires for it.
--
-- Three detection paths, whichever happens first per boss per instance-visit: boss1-boss5 unit
-- tokens (the real, long-standing convention Blizzard populates only while an actual instance
-- boss encounter is active), the player's own "target" (sidesteps a known old-client quirk where
-- some large boss models don't spawn a scannable nameplate at all), and the nameplate scan as a
-- fallback for "am near" (not yet engaged) sightings.
--
-- This is a purely local, zero-AI readiness line - a "don't invent a mechanic" instruction to the
-- model is not reliable enough on its own (see askBriefing()'s own comment below), so no boss
-- mechanic can be hallucinated because nothing here generates text.

local POLL_SECONDS = 2
local MAX_NAMEPLATE_UNITS = 40

local briefedNpcIds = {} -- npcId -> true, reset when instanceId changes
local currentInstanceId

-- Persisted via SophieDB, keyed by instanceId so a genuinely new instance (or a new lockout
-- of the same dungeon) still starts fresh - same reload-wipe bug class fixed elsewhere in this
-- project.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.dungeonBossBriefing = type(db.dungeonBossBriefing) == "table" and db.dungeonBossBriefing or {}
    return db.dungeonBossBriefing
end

local restored = false
local function restoreIfNeeded()
    if restored then return end
    restored = true
    local saved = store()
    if not saved then return end
    if saved.instanceId ~= nil then currentInstanceId = saved.instanceId end
    if type(saved.briefedNpcIds) == "table" then
        briefedNpcIds = {}
        for npcId, v in pairs(saved.briefedNpcIds) do briefedNpcIds[npcId] = v end
    end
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

local function inDungeonOrRaid()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "party" or instanceType == "raid")
end

local function resetIfNewInstance()
    restoreIfNeeded()
    local okInfo, name, _, _, _, _, _, _, instanceId = pcall(GetInstanceInfo)
    if okInfo and instanceId and instanceId ~= currentInstanceId then
        currentInstanceId = instanceId
        briefedNpcIds = {}
        local saved = store()
        if saved then saved.instanceId, saved.briefedNpcIds = instanceId, {} end
    end
    return okInfo and name or nil
end

-- "Only state a mechanic if you genuinely know... and are confident it's accurate" is a
-- wording-only instruction with no real self-check behind it: qwen3:8b runs think:false for
-- every call, so a model can and does ignore an explicit "do NOT state or guess ANY specific boss
-- mechanic" instruction (e.g. inventing "focus fire on the leader, don't waste time on fodder"
-- for an NPC with no adds at all, or "dodge their AoE... their shield is their only real
-- defense"). An instruction cannot out-argue a model that will not follow it. The only fix that
-- actually can't fail this way is removing the AI call entirely: this is a purely LOCAL, zero-AI
-- readiness line (same posture as WeaponDropFinder.lua's/DungeonQuestOverview.lua's own all-local
-- design), picked from a small fixed set that structurally cannot mention a mechanic, because
-- none of them are written to ever contain one. No ns.EnqueueAutomaticAsk, no pendingBriefAt
-- wait, no bridge round-trip - this can't hallucinate because nothing here generates text.
local GENERIC_READINESS_LINES = {
    "Stay sharp against %s - I don't know their tricks, so don't get greedy.",
    "Here we go - %s. Watch your health and play it safe.",
    "%s is up. Could be anything - stay alert and don't take unnecessary risks.",
    "Eyes open for %s. No real intel on this one, so keep it cautious.",
    "%s engaged. Stick to the basics and watch each other's backs.",
}

local function askBriefing(bossName, instanceName, reason)
    local line = string.format(GENERIC_READINESS_LINES[math.random(#GENERIC_READINESS_LINES)], bossName)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Boss", line)
    else print("|cff66ccffSophie:|r " .. line) end
    return true
end

local BOSS_UNIT_TOKENS = { "boss1", "boss2", "boss3", "boss4", "boss5" }

-- Some bosses (e.g. Onyxia) have UnitName("target") permanently secret-protected even in
-- combat, while UnitClassification/UnitGUID/UnitAffectingCombat all resolve fine mid-fight -
-- requiring a real, readable name to fire at all would mean the briefing structurally could
-- never trigger for them. The line never actually needs the real name (it's a generic "stay
-- sharp" reaction, not lore or a mechanic), so falling back to this fixed, non-specific
-- placeholder instead of requiring isUsableString(name) unblocks the feature without ever
-- guessing a name - same "never invent, degrade honestly" posture as everywhere else in this
-- file, just applied to the subject noun instead of to mechanics.
local GENERIC_BOSS_NAME = "this boss"

-- UnitGUID's secret-value risk is guarded everywhere in this file, and UnitName/
-- UnitClassification need the same guard - type() reports "string" for a secret value exactly
-- like it does for a secret GUID, so a plain `type(name) == "string"` check would silently let a
-- secret name/classification through, and the string.format inside askBriefing() would then
-- throw - caught by the scan() ticker's SafeCall wrapper, so a real boss encounter could fail
-- completely silently, with the briefing simply never firing and no visible error anywhere.
local function isUsableString(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value))
end

local function checkBossTokens(instanceName)
    for _, token in ipairs(BOSS_UNIT_TOKENS) do
        local okExists, exists = pcall(UnitExists, token)
        if okExists and exists then
            local okGuid, guid = pcall(UnitGUID, token)
            if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                local _, _, _, _, _, npcId = strsplit("-", guid)
                if npcId and not briefedNpcIds[npcId] then
                    local okName, name = pcall(UnitName, token)
                    local displayName = (okName and isUsableString(name)) and name or GENERIC_BOSS_NAME
                    if askBriefing(displayName, instanceName, "just engaged") then
                        briefedNpcIds[npcId] = true
                        local saved = store()
                        if saved then
                            saved.briefedNpcIds = type(saved.briefedNpcIds) == "table" and saved.briefedNpcIds or {}
                            saved.briefedNpcIds[npcId] = true
                        end
                    end
                    return true
                end
            end
        end
    end
    return false
end

-- Some boss models don't spawn a scannable nameplate at all (a known old quirk) - "target" is a
-- real unit token whenever anything is targeted/tabbed, entirely independent of nameplate
-- settings or the boss-token convention, sidestepping that dead end.
local function checkTargetBoss(instanceName)
    local okExists, exists = pcall(UnitExists, "target")
    if not okExists or not exists then return false end
    local okClass, classification = pcall(UnitClassification, "target")
    if not okClass or not isUsableString(classification) then return false end
    if not (classification == "elite" or classification == "worldboss" or classification == "rareelite") then
        return false
    end
    local okCombat, inCombat = pcall(UnitAffectingCombat, "target")
    if not okCombat or not inCombat then return false end
    local okPlayerCombat, playerInCombat = pcall(UnitAffectingCombat, "player")
    if not okPlayerCombat or not playerInCombat then return false end
    local okGuid, guid = pcall(UnitGUID, "target")
    if not okGuid or type(guid) ~= "string" or (issecretvalue and issecretvalue(guid)) then return false end
    local _, _, _, _, _, npcId = strsplit("-", guid)
    if not npcId or briefedNpcIds[npcId] then return false end
    local okName, name = pcall(UnitName, "target")
    local displayName = (okName and isUsableString(name)) and name or GENERIC_BOSS_NAME
    if askBriefing(displayName, instanceName, "just engaged") then
        briefedNpcIds[npcId] = true
        local saved = store()
        if saved then
            saved.briefedNpcIds = type(saved.briefedNpcIds) == "table" and saved.briefedNpcIds or {}
            saved.briefedNpcIds[npcId] = true
        end
    end
    return true
end

local function scan()
    if not ns.FeatureEnabled("dungeonBossBriefing") then return end
    if not inDungeonOrRaid() then return end
    local instanceName = resetIfNewInstance()
    if checkBossTokens(instanceName) then return end
    if checkTargetBoss(instanceName) then return end
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okClass, classification = pcall(UnitClassification, unit)
        if okClass and isUsableString(classification) and classification == "worldboss" then
            local okGuid, guid = pcall(UnitGUID, unit)
            if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                local _, _, _, _, _, npcId = strsplit("-", guid)
                if npcId and not briefedNpcIds[npcId] then
                    local okName, name = pcall(UnitName, unit)
                    local displayName = (okName and isUsableString(name)) and name or GENERIC_BOSS_NAME
                    local okCombat, inCombat = pcall(UnitAffectingCombat, unit)
                    local reason = (okCombat and inCombat) and "just engaged" or "am near"
                    if askBriefing(displayName, instanceName, reason) then
                        briefedNpcIds[npcId] = true
                        local saved = store()
                        if saved then
                            saved.briefedNpcIds = type(saved.briefedNpcIds) == "table" and saved.briefedNpcIds or {}
                            saved.briefedNpcIds[npcId] = true
                        end
                    end
                    return -- one briefing attempt per scan, never pile several asks at once
                end
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("dungeonBossBriefing", scan, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local known = 0
        for _ in pairs(briefedNpcIds) do known = known + 1 end
        return string.format("Dungeon boss briefing: %s | in dungeon/raid: %s | briefed this run: %d",
            tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inDungeonOrRaid()), known)
    end)
end

SlashCmdList.SOPHIEBOSSDEBUG = function()
    local instanceName = resetIfNewInstance()
    local known = 0
    for _ in pairs(briefedNpcIds) do known = known + 1 end
    print(string.format(
        "|cff66ccffSophie (boss debug):|r feature=%s inDungeonOrRaid=%s instance=%s briefedThisRun=%d",
        tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inDungeonOrRaid()),
        -- GetInstanceInfo's name return is the one UnitName/UnitClassification-shaped value in
        -- this file that could reach tostring() ungated without this - isUsableString exists
        -- for exactly this secret-value crash class.
        (isUsableString(instanceName) and instanceName or "?(secret or unavailable)"), known))
    print(string.format("  nameplate units currently visible: %d", #visibleNameplateUnits()))
    local tokenBits = {}
    for _, token in ipairs(BOSS_UNIT_TOKENS) do
        local okExists, exists = pcall(UnitExists, token)
        tokenBits[#tokenBits + 1] = token .. "=" .. tostring(okExists and exists or false)
    end
    print("  boss unit tokens: " .. table.concat(tokenBits, " "))
    -- boss1-5 can read false even in a real 5-man encounter, so checkTargetBoss (your own
    -- "target") is the most likely real detection path left for a dungeon boss - reported here
    -- too, so a check during an actual pull is conclusive either way.
    local okTargetExists, targetExists = pcall(UnitExists, "target")
    if okTargetExists and targetExists then
        local okClass, classification = pcall(UnitClassification, "target")
        local okTargetName, targetName = pcall(UnitName, "target")
        local okTargetCombat, targetInCombat = pcall(UnitAffectingCombat, "target")
        local okPlayerCombat, playerInCombat = pcall(UnitAffectingCombat, "player")
        -- tostring()/string.format() on a secret-protected name/classification throws ("invalid
        -- value (secret)"), same real class of bug guarded against in checkBossTokens/
        -- checkTargetBoss/the nameplate scan above. Guard with isUsableString() before ever
        -- handing these to string.format, same as everywhere else in this file.
        local safeName = (okTargetName and isUsableString(targetName)) and targetName or "?(secret or unavailable)"
        local safeClass = (okClass and isUsableString(classification)) and classification or "?(secret or unavailable)"
        print(string.format(
            "  your target: name=%s classification=%s targetInCombat=%s playerInCombat=%s",
            safeName, safeClass,
            tostring(okTargetCombat and targetInCombat or false), tostring(okPlayerCombat and playerInCombat or false)))
    else
        print("  your target: none (not targeting anything right now)")
    end
end
