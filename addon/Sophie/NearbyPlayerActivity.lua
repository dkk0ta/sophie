local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 32) - notices PLAYER DENSITY
-- around you rather than any one specific unit, the way a companion actually standing there would
-- notice "huh, a lot of people here". Reuses the nameplate1..40 scan already proven to work live
-- on this server. LOCAL only, no AI - headcount/faction comparison is mechanical data, not a
-- judgment call.
--
-- Two distinct conditions, each its own cooldown so they don't fight for the same announce slot:
--   - "cluster": 3+ players of YOUR OWN faction nearby, none of them in your own group/raid.
--   - "crowd": 5+ players total nearby (any faction combined) - pure density regardless of who.
-- Skipped entirely in instances/battlegrounds/arenas - everyone there is already "nearby" by
-- definition, this would just be constant noise.

local POLL_SECONDS = 5
local ANNOUNCE_COOLDOWN = 600 -- 10 minutes before re-announcing the SAME condition
local MAX_NAMEPLATE_UNITS = 40
local CLUSTER_THRESHOLD = 3
local CROWD_THRESHOLD = 5

local lastAnnounced = {} -- condition name -> GetTime()

local CLUSTER_LINES = {
    "A few other %s players are clustered up near here.",
    "Looks like a %s group's gathering nearby.",
    "There's a small crowd of %s nearby - might be worth a look.",
}
local CROWD_LINES = {
    "Quite a few players around here right now - something going on?",
    "This spot's busy all of a sudden. Might be worth a look around.",
    "A lot of people nearby right now.",
}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Nearby", message)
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

local function inExcludedInstance()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance
        and (instanceType == "party" or instanceType == "raid" or instanceType == "scenario"
            or instanceType == "pvp" or instanceType == "arena")
end

local function canAnnounce(name)
    local last = lastAnnounced[name]
    return not last or (GetTime() - last) >= ANNOUNCE_COOLDOWN
end

local function scan()
    if not ns.FeatureEnabled("elitePresenceWarning") then return end
    if inExcludedInstance() then return end
    local okMyFaction, myFaction = pcall(UnitFactionGroup, "player")
    if not okMyFaction or type(myFaction) ~= "string" or myFaction == "" then return end
    local totalPlayers, sameFactionUngrouped = 0, 0
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if okPlayer and isPlayer then
            totalPlayers = totalPlayers + 1
            local okFaction, faction = pcall(UnitFactionGroup, unit)
            local okGroup, inGroup = pcall(UnitInParty, unit)
            local okRaid, inRaid = pcall(UnitInRaid, unit)
            if okFaction and faction == myFaction
                and not (okGroup and inGroup) and not (okRaid and inRaid) then
                sameFactionUngrouped = sameFactionUngrouped + 1
            end
        end
    end
    if sameFactionUngrouped >= CLUSTER_THRESHOLD and canAnnounce("cluster") then
        lastAnnounced["cluster"] = GetTime()
        say(string.format(CLUSTER_LINES[math.random(#CLUSTER_LINES)], myFaction))
    elseif totalPlayers >= CROWD_THRESHOLD and canAnnounce("crowd") then
        lastAnnounced["crowd"] = GetTime()
        say(CROWD_LINES[math.random(#CROWD_LINES)])
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("nearbyPlayerActivity", scan, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Nearby player activity: %s | in excluded instance: %s",
            tostring(ns.FeatureEnabled("elitePresenceWarning")), tostring(inExcludedInstance()))
    end)
end

SlashCmdList.SOPHIECLUSTERDEBUG = function()
    print(string.format("|cff66ccffSophie (cluster debug):|r feature=%s inExcludedInstance=%s",
        tostring(ns.FeatureEnabled("elitePresenceWarning")), tostring(inExcludedInstance())))
    print(string.format("  nameplate units currently visible: %d", #visibleNameplateUnits()))
end
