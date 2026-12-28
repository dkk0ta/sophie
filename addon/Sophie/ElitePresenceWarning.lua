local _, ns = ...

-- General elite-nearby safety warning: watches nearby NAMEPLATES for elite-classified mobs
-- regardless of quest, a general "don't accidentally pull this" safety heads-up. Reuses the
-- nameplate1..40 scan already proven to work live on this server.
--
-- Anti-spam, per an explicit user constraint ("shouldn't end in spam if u do elite quest or
-- dungeon"):
--   - Skipped entirely inside a dungeon/raid/scenario - every mob there is effectively
--     elite-equivalent, constant warnings would be exactly the spam to avoid.
--   - Cooldown keyed by NPC ID (not GUID) - grinding the same elite quest mob type repeatedly (a
--     new spawn each kill, same NPC ID) still only warns once per PING_COOLDOWN window, not once
--     per individual spawn.
--   - Shares ns.WasRecentlyMentioned/ns.MarkMentioned (AskQueue.lua) with any future rare-spawn
--     flavor ping, since a rareelite/worldboss mob could otherwise trigger both that flavor ping
--     AND this safety warning for the same sighting.

local POLL_SECONDS = 3
local PING_COOLDOWN = 600 -- 10 minutes before warning again about the same elite NPC type
local MAX_NAMEPLATE_UNITS = 40
local ELITE_CLASSIFICATIONS = { elite = true, rareelite = true, worldboss = true }

local lastPingedNpcId = {} -- npcId -> GetTime() of last warning

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Careful", message)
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

local function inGroupInstance()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance
        and (instanceType == "party" or instanceType == "raid" or instanceType == "scenario")
end

local function scan()
    if not ns.FeatureEnabled("elitePresenceWarning") then return end
    if inGroupInstance() then return end
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if not (okPlayer and isPlayer) then
            local okClass, classification = pcall(UnitClassification, unit)
            -- Using a secret classification as a table key throws exactly like a secret GUID does
            -- (same crash class as everywhere else in this sweep).
            if okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification))
                and ELITE_CLASSIFICATIONS[classification] == true then
                local okGuid, guid = pcall(UnitGUID, unit)
                -- UnitGUID can return a "secret" string during tainted moments - strsplit needs
                -- to read its real content, which throws for a secret value.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                    local unitType, _, _, _, _, npcId = strsplit("-", guid)
                    if npcId then
                        local recentlyMentionedElsewhere = type(ns.WasRecentlyMentioned) == "function"
                            and ns.WasRecentlyMentioned(guid)
                        local last = lastPingedNpcId[npcId]
                        if not recentlyMentionedElsewhere and (not last or (GetTime() - last) >= PING_COOLDOWN) then
                            local okName, name = pcall(UnitName, unit)
                            if okName and type(name) == "string" then
                                lastPingedNpcId[npcId] = GetTime()
                                if type(ns.MarkMentioned) == "function" then ns.MarkMentioned(guid) end
                                say(string.format("%s is elite - careful.", name))
                            end
                        end
                    end
                end
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("elitePresenceWarning", scan, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local known = 0
        for _ in pairs(lastPingedNpcId) do known = known + 1 end
        return string.format("Elite presence warning: %s | tracked elite types: %d | in group instance: %s",
            tostring(ns.FeatureEnabled("elitePresenceWarning")), known, tostring(inGroupInstance()))
    end)
end

-- This fires silently and automatically by design, so a no-op is otherwise indistinguishable from
-- "no elites nearby" vs "something's actually broken" - same diagnostic-first pattern as every
-- other automatic feature's debug command in this addon.
SlashCmdList.SOPHIELITEDEBUG = function()
    local known = 0
    for _ in pairs(lastPingedNpcId) do known = known + 1 end
    print(string.format(
        "|cff66ccffSophie (elite debug):|r feature=%s inGroupInstance=%s trackedEliteTypes=%d",
        tostring(ns.FeatureEnabled("elitePresenceWarning")), tostring(inGroupInstance()), known))
    print(string.format("  nameplate units currently visible: %d", #visibleNameplateUnits()))
end
