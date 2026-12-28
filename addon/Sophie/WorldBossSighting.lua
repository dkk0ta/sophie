local _, ns = ...

-- Deliberately SCOPED DOWN from "spawn-window heads-up" to "sighting alert": there is no real
-- client API for a world boss's respawn timer on a server like this (that's server-side, secret,
-- not something an addon can query) - claiming to predict a "window" would mean fabricating data
-- this file doesn't actually have. What IS honestly buildable: the same worldboss-classification
-- nameplate heuristic other features use, applied OUTDOORS instead of inside instances - the
-- moment a worldboss-classified unit is actually visible and alive out in the world, that's real,
-- observable data, not a prediction.

local MAX_NAMEPLATE_UNITS = 40
local PING_COOLDOWN = 1800 -- 30 min before re-announcing the same NPC ID

local lastPingedNpcId = {} -- npcId -> GetTime()

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: World Boss", message)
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

local function inInstance()
    local okInstance, inInst = pcall(IsInInstance)
    return okInstance and inInst
end

local function scan()
    if not ns.FeatureEnabled("dungeonBossBriefing") then return end
    if inInstance() then return end
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okClass, classification = pcall(UnitClassification, unit)
        -- Comparing a secret classification with `==` throws exactly like a secret GUID does
        -- (same crash class as everywhere else in this sweep).
        if okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification))
            and classification == "worldboss" then
            local okDead, isDead = pcall(UnitIsDeadOrGhost, unit)
            if not (okDead and isDead) then
                local okGuid, guid = pcall(UnitGUID, unit)
                -- UnitGUID can return a "secret" string during tainted moments - strsplit needs
                -- to read its real content, which throws for a secret value.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                    local _, _, _, _, _, npcId = strsplit("-", guid)
                    if npcId then
                        local last = lastPingedNpcId[npcId]
                        if not last or (GetTime() - last) >= PING_COOLDOWN then
                            local okName, name = pcall(UnitName, unit)
                            local okZone, zone = pcall(GetZoneText)
                            if okName and type(name) == "string" and not (issecretvalue and issecretvalue(name)) then
                                lastPingedNpcId[npcId] = GetTime()
                                say(string.format("World boss spotted: %s%s!", name,
                                    (okZone and type(zone) == "string" and zone ~= "") and (" in " .. zone) or ""))
                            end
                        end
                    end
                end
            end
        end
    end
end

C_Timer.NewTicker(5, function() ns.SafeCall("worldBossSighting", scan, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local known = 0
        for _ in pairs(lastPingedNpcId) do known = known + 1 end
        return string.format("World boss sighting: %s | tracked NPCs: %d",
            tostring(ns.FeatureEnabled("dungeonBossBriefing")), known)
    end)
end

SlashCmdList.SOPHIEWORLDBOSSDEBUG = function()
    local known = 0
    for _ in pairs(lastPingedNpcId) do known = known + 1 end
    print(string.format("|cff66ccffSophie (world boss debug):|r feature=%s inInstance=%s trackedNpcs=%d",
        tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inInstance()), known))
    print(string.format("  nameplate units currently visible: %d", #visibleNameplateUnits()))
end
