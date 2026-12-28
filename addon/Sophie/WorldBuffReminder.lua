local _, ns = ...

-- GENUINELY UNVERIFIED whether this server even HAS classic-style "world buffs" at all, let alone
-- under these specific names - this is a small, honestly-labeled guess list of the most commonly
-- known ones. Run /sophiedebug worldbuff to check your own current buffs; if none of these
-- ever match anything here, this feature just never fires, which is the correct honest behavior,
-- not a bug.

local KNOWN_WORLD_BUFF_NAMES = {
    "rallying cry of the dragonslayer", "warchief's blessing", "spirit of zandalar",
    "songflower serenade", "sayge's dark fortune", "fengus' ferocity", "mol'dar's moxie",
    "slip'kik's savvy", "traces of silithyst",
}

local MAX_BUFFS = 32

local currentInstanceId
local nudgedThisInstance = false

-- currentInstanceId/nudgedThisInstance are persisted into SophieDB - a /reload while still
-- inside the same raid instance would otherwise see currentInstanceId as nil (not matching the
-- real instance ID), reset nudgedThisInstance to false again, and re-nudge about missing world
-- buffs even though it already had for this exact raid lockout. Low stakes (a repeated toast, no
-- wasted AI call) but persisted for consistency with the same fix applied elsewhere.
-- Whether THIS character was already reminded about world buffs for an instance is naturally
-- per-character, even when several alts raid the same lockout.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.worldBuffReminder = type(db.worldBuffReminder) == "table" and db.worldBuffReminder or {}
    return db.worldBuffReminder
end

local restoredNudgeState = false
local function restoreNudgeState()
    local saved = store()
    if not saved then return end
    if saved.nudgedInstanceId ~= nil then
        currentInstanceId = saved.nudgedInstanceId
        nudgedThisInstance = true
    end
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: World Buffs", message)
    else print("|cff66ccffSophie:|r " .. message) end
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

local function hasAnyKnownWorldBuff()
    for _, name in ipairs(currentBuffNames()) do
        local lowered = name:lower()
        for _, known in ipairs(KNOWN_WORLD_BUFF_NAMES) do
            if lowered:find(known, 1, true) then return true end
        end
    end
    return false
end

local function inRaid()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and instanceType == "raid"
end

local function resetIfNewInstance()
    -- GetInstanceInfo returns name, instanceType, difficultyID, difficultyName, maxPlayers,
    -- dynamicDifficulty, isDynamic, instanceID, ... - instanceID is the 8th return value.
    local okInfo, _, _, _, _, _, _, _, instanceId = pcall(GetInstanceInfo)
    if okInfo and instanceId and instanceId ~= currentInstanceId then
        currentInstanceId = instanceId
        nudgedThisInstance = false
    end
end

local function check()
    if not restoredNudgeState then restoredNudgeState = true; restoreNudgeState() end
    if not ns.FeatureEnabled("professionCooldownReminder") then return end
    if not inRaid() then return end
    resetIfNewInstance()
    if nudgedThisInstance then return end
    nudgedThisInstance = true
    local saved = store()
    if saved then saved.nudgedInstanceId = currentInstanceId end
    if not hasAnyKnownWorldBuff() then
        say("You don't seem to have any world buffs active - might be worth grabbing some before this raid, if this server has them.")
    end
end

C_Timer.NewTicker(5, function() ns.SafeCall("worldBuffReminder", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("World buff reminder: %s | in raid: %s | has known world buff: %s",
            tostring(ns.FeatureEnabled("professionCooldownReminder")), tostring(inRaid()), tostring(hasAnyKnownWorldBuff()))
    end)
end

SlashCmdList.SOPHIEWORLDBUFFDEBUG = function()
    print(string.format("|cff66ccffSophie (world buff debug):|r feature=%s inRaid=%s hasKnownWorldBuff=%s",
        tostring(ns.FeatureEnabled("professionCooldownReminder")), tostring(inRaid()), tostring(hasAnyKnownWorldBuff())))
    print("  current buffs: " .. table.concat(currentBuffNames(), ", "))
end
