local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 32) - two related asks: an
-- AUTOMATIC pre-pull check (fires once per real boss per instance visit, same worldboss-
-- classification heuristic DungeonBossBriefing.lua uses - its own independent state, not shared)
-- plus a MANUAL /sophieprep <content> shopping list for before you even queue up.
--
-- The automatic check hands the AI your REAL current buff names (not a hardcoded "do you have
-- buff X" check, which would be brittle against whatever Forever's actual consumables
-- are called) and asks for an honest "does this look ready" read. UNVERIFIED whether "Well Fed"/
-- "Flask"/"Elixir"-style names say anything meaningful about THIS server's specific consumables -
-- if they don't, the AI just sees an unfamiliar buff list and can say so honestly.

local MAX_NAMEPLATE_UNITS = 40
local MAX_BUFFS = 32

local briefedNpcIds = {} -- npcId -> true, reset when instanceId changes
local currentInstanceId
local pendingCheckAt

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
    local okInfo, name, _, _, _, _, _, instanceId = pcall(GetInstanceInfo)
    if okInfo and instanceId and instanceId ~= currentInstanceId then
        currentInstanceId = instanceId
        briefedNpcIds = {}
    end
    return okInfo and name or nil
end

local function currentBuffNames()
    local names = {}
    for index = 1, MAX_BUFFS do
        local okBuff, name = pcall(UnitBuff, "player", index)
        if not okBuff or not name then break end
        if type(name) == "string" and name ~= "" then names[#names + 1] = name end
    end
    return names
end

local function askPrepCheck(bossName, instanceName)
    local buffNames = currentBuffNames()
    local okEnchant, hasMainHandEnchant = pcall(GetWeaponEnchantInfo)
    local prompt = string.format(
        'I\'m about to fight "%s" in "%s". My current buffs: %s. Weapon enchant on my main hand: '
        .. "%s. Do I look consumable-ready for this (food, flask/elixir, weapon enchant), or is "
        .. "something obviously missing? One short honest line for my speech bubble - don't be "
        .. "preachy if everything looks fine.",
        bossName, instanceName or "an instance",
        #buffNames > 0 and table.concat(buffNames, ", ") or "none active",
        (okEnchant and hasMainHandEnchant) and "yes" or "no/unknown")
    pendingCheckAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingCheckAt = nil end end)
end

local function scan()
    if not ns.FeatureEnabled("professionCooldownReminder") then return end
    if not inDungeonOrRaid() then return end
    if pendingCheckAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingCheckAt then pendingCheckAt = nil
        else return end
    end
    local instanceName = resetIfNewInstance()
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okClass, classification = pcall(UnitClassification, unit)
        -- Comparing a secret classification with `==` throws exactly like a secret GUID does
        -- (same crash class as everywhere else in this sweep).
        if okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification))
            and classification == "worldboss" then
            local okGuid, guid = pcall(UnitGUID, unit)
            if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                local _, _, _, _, _, npcId = strsplit("-", guid)
                if npcId and not briefedNpcIds[npcId] then
                    local okName, name = pcall(UnitName, unit)
                    if okName and type(name) == "string" and not (issecretvalue and issecretvalue(name)) then
                        briefedNpcIds[npcId] = true
                        askPrepCheck(name, instanceName)
                        return
                    end
                end
            end
        end
    end
end

C_Timer.NewTicker(2, function() ns.SafeCall("raidPrepAdvisor", scan, nil) end)

local function requestShoppingList(input)
    if not ns.FeatureEnabled("professionCooldownReminder") then return end
    local content = (input or ""):match("^%s*(.-)%s*$")
    if content == "" then
        print("|cff66ccffSophie:|r usage: /sophieprep <raid or dungeon name>")
        return
    end
    local okLevel, level = pcall(UnitLevel, "player")
    local okClass, _, classToken = pcall(UnitClass, "player")
    local prompt = string.format(
        'I\'m heading into "%s" at level %s as a %s. What consumables should I actually bring '
        .. "(flasks/potions, food, weapon oils/stones, relevant enchants)? Be specific and "
        .. "realistic for this content, not a generic list. 2-4 short lines for my speech bubble.",
        content, okLevel and tostring(level) or "?", okClass and tostring(classToken) or "character")
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEPREP1 = "/sophieprep"
SlashCmdList.SOPHIEPREP = function(input) pcall(requestShoppingList, input) end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local known = 0
        for _ in pairs(briefedNpcIds) do known = known + 1 end
        return string.format("Raid prep advisor: %s | in dungeon/raid: %s | checked this run: %d",
            tostring(ns.FeatureEnabled("professionCooldownReminder")), tostring(inDungeonOrRaid()), known)
    end)
end

SlashCmdList.SOPHIEPREPDEBUG = function()
    local instanceName = resetIfNewInstance()
    local okEnchant, hasMainHandEnchant = pcall(GetWeaponEnchantInfo)
    print(string.format(
        "|cff66ccffSophie (prep debug):|r feature=%s inDungeonOrRaid=%s instance=%s weaponEnchant=%s",
        tostring(ns.FeatureEnabled("professionCooldownReminder")), tostring(inDungeonOrRaid()),
        tostring(instanceName), tostring(okEnchant and hasMainHandEnchant)))
    print("  current buffs: " .. table.concat(currentBuffNames(), ", "))
end
