local _, ns = ...

-- Gathering node ping: resource nodes don't get a floating nameplate the way mobs do, so this
-- can't reuse NearbyQuestNpc.lua's nameplate1..40 unit-token scan. Instead it leans on the fact
-- that WoW resolves a herb/ore node through the "mouseover" unit token exactly like an NPC (you
-- can tab-target an ore vein and get a real UnitName/UnitGUID back) - so this hooks GameTooltip's
-- OnTooltipSetUnit, which fires whenever your cursor passes over the node's world model. That
-- happens often during normal movement/camera panning near one, but this is NOT a distance-
-- independent radar - Blizzard doesn't expose unharvested node positions to addons at all, so
-- there is no way to detect one you haven't looked toward.
--
-- Profession check matches GetProfessionInfo's returned *name* string ("Herbalism"/"Mining"), not
-- a skill-line ID - fewer ways to get a positional API argument wrong, at the cost of only working
-- on an English client. HookScript (not RegisterEvent) on an already-existing Blizzard frame is
-- standard, widely-used addon practice, unrelated to any RegisterEvent-based ADDON_ACTION_FORBIDDEN
-- risk.
--
-- Name lists below are a seed (common classic-era herbs/ores), not exhaustive - expand them if a
-- node you have the profession for doesn't get picked up.

local PING_COOLDOWN = 300

local HERB_NAMES = {
    ["Peacebloom"] = true, ["Silverleaf"] = true, ["Earthroot"] = true, ["Mageroyal"] = true,
    ["Briarthorn"] = true, ["Bruiseweed"] = true, ["Stranglekelp"] = true, ["Swiftthistle"] = true,
    ["Wild Steelbloom"] = true, ["Grave Moss"] = true, ["Kingsblood"] = true, ["Liferoot"] = true,
    ["Fadeleaf"] = true, ["Goldthorn"] = true, ["Khadgar's Whisker"] = true, ["Wintersbite"] = true,
    ["Firebloom"] = true, ["Purple Lotus"] = true, ["Arthas' Tears"] = true, ["Sungrass"] = true,
    ["Blindweed"] = true, ["Ghost Mushroom"] = true, ["Gromsblood"] = true, ["Golden Sansam"] = true,
    ["Dreamfoil"] = true, ["Mountain Silversage"] = true, ["Sorrowmoss"] = true, ["Icecap"] = true,
    ["Black Lotus"] = true,
}

local ORE_NAMES = {
    ["Copper Vein"] = true, ["Tin Vein"] = true, ["Silver Vein"] = true, ["Iron Vein"] = true,
    ["Gold Vein"] = true, ["Mithril Deposit"] = true, ["Truesilver Deposit"] = true,
    ["Small Thorium Vein"] = true, ["Rich Thorium Vein"] = true, ["Dark Iron Deposit"] = true,
}

local lastPinged = {} -- guid -> GetTime() of last ping

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Gathering", message)
    else print("|cff66ccffSophie (gathering):|r " .. message) end
end

local function hasProfession(professionName)
    if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return false end
    local okList, prof1, prof2 = pcall(GetProfessions)
    if not okList then return false end
    for _, index in ipairs({ prof1, prof2 }) do
        if index then
            local okInfo, name = pcall(GetProfessionInfo, index)
            if okInfo and name == professionName then return true end
        end
    end
    return false
end

local function relevantNode(name)
    if type(name) ~= "string" then return false end
    if HERB_NAMES[name] and hasProfession("Herbalism") then return true end
    if ORE_NAMES[name] and hasProfession("Mining") then return true end
    return false
end

local function pingIfRelevant()
    if not ns.FeatureEnabled("gatheringNodePing") then return end
    local okName, name = pcall(UnitName, "mouseover")
    -- UnitName("mouseover") can return a "secret" string during tainted moments too, same as
    -- UnitGUID below - name is used as a table key in relevantNode() and concatenated in say(),
    -- both of which throw on a secret value.
    if not okName or type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return end
    if not relevantNode(name) then return end
    local okGuid, guid = pcall(UnitGUID, "mouseover")
    -- UnitGUID can return a "secret" string during tainted moments - using it as a table key
    -- needs to read its real content, which throws for a secret value.
    if not okGuid or type(guid) ~= "string" or (issecretvalue and issecretvalue(guid)) then return end
    local lastPing = lastPinged[guid]
    if lastPing and (GetTime() - lastPing) < PING_COOLDOWN then return end
    lastPinged[guid] = GetTime()
    say(name .. " is nearby.")
end

if GameTooltip and type(GameTooltip.HookScript) == "function" then
    pcall(function()
        GameTooltip:HookScript("OnTooltipSetUnit", function() pcall(pingIfRelevant) end)
    end)
end

-- Whatever is currently under your cursor, regardless of whether it matches a known node name or
-- profession - run it while hovering a herb/ore node to see what Sophie actually resolves it as.
local function debugDump()
    local okExists, exists = pcall(UnitExists, "mouseover")
    if not okExists or not exists then
        print("|cff66ccffSophie (gathering debug):|r Nothing under your cursor right now.")
        return
    end
    local okName, name = pcall(UnitName, "mouseover")
    local okGuid, guid = pcall(UnitGUID, "mouseover")
    print(string.format("|cff66ccffSophie (gathering debug):|r feature=%s name=%s guid=%s herbalism=%s mining=%s",
        tostring(ns.FeatureEnabled("gatheringNodePing")),
        (okName and type(name) == "string" and not (issecretvalue and issecretvalue(name))) and name or "?",
        (okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid))) and guid or "?",
        tostring(hasProfession("Herbalism")),
        tostring(hasProfession("Mining"))))
end

SlashCmdList.SOPHIENODEDEBUG = function()
    local ok, err = pcall(debugDump)
    if not ok then print("|cff66ccffSophie (gathering debug) ERROR:|r " .. tostring(err)) end
end
