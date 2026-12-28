local _, ns = ...

-- Ambient flavor only: a one-line nudge the first time this character ever enters one of a
-- handful of zones well-known for open-world PvP skirmishes.
-- Deliberately LOCAL, not an AI ask - there's no real per-moment threat data to react to (nothing
-- tells us a fight is actually happening right now), so there's nothing genuine for the model to
-- add beyond "this zone has a PvP reputation," a plain geography-adjacent fact already known here -
-- same reasoning MilestoneReactions.lua's header gives for its own zero-model-recall design. Kept
-- to a short, well-established list (quality over quantity, same discipline as NpcLoreData.lua) -
-- not every zone with occasional PvP, just the handful genuinely famous for it in vanilla/Classic.

local WORLD_PVP_ZONES = {
    ["Stranglethorn Vale"] = true, ["Northern Stranglethorn"] = true, ["Cape of Stranglethorn"] = true,
    ["Hillsbrad Foothills"] = true,
    ["Arathi Highlands"] = true,
}

local FLAVOR_LINES = {
    "Heads up - %s sees a lot of world PvP skirmishes. Keep an eye out.",
    "%s has a real reputation for faction fights breaking out. Stay sharp.",
    "Fair warning: %s is a classic world-PvP hotspot. Don't let your guard down.",
    "This is %s - expect the occasional ambush from the other faction here.",
}

local POLL_SECONDS = 5

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.worldPvpZoneFlavor = type(db.worldPvpZoneFlavor) == "table" and db.worldPvpZoneFlavor or {}
    db.worldPvpZoneFlavor.nudgedZones = type(db.worldPvpZoneFlavor.nudgedZones) == "table"
        and db.worldPvpZoneFlavor.nudgedZones or {}
    return db.worldPvpZoneFlavor
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: World PvP", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local lastNudgedZone -- for the debug command only

local function check()
    if not ns.FeatureEnabled("pvpFlagAlert") then return end
    local okZone, zone = pcall(GetZoneText)
    if not okZone or type(zone) ~= "string" or zone == "" then return end
    if not WORLD_PVP_ZONES[zone] then return end
    local remembered = store()
    if not remembered then return end
    if remembered.nudgedZones[zone] then return end -- already nudged, ever - this character
    remembered.nudgedZones[zone] = true
    lastNudgedZone = zone
    local line = FLAVOR_LINES[math.random(#FLAVOR_LINES)]
    say(string.format(line, zone))
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("worldPvpZoneFlavor", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local count = 0
        if remembered then for _ in pairs(remembered.nudgedZones) do count = count + 1 end end
        return string.format("World PvP zone flavor: %s | zones nudged: %d | last: %s",
            tostring(ns.FeatureEnabled("pvpFlagAlert")), count, tostring(lastNudgedZone))
    end)
end

SlashCmdList.SOPHIEWORLDPVPZONEDEBUG = function()
    local okZone, zone = pcall(GetZoneText)
    local remembered = store()
    print(string.format(
        "|cff66ccffSophie (world PvP zone debug):|r feature=%s currentZone=%s isKnownHotspot=%s",
        tostring(ns.FeatureEnabled("pvpFlagAlert")), tostring(okZone and zone or "?"),
        tostring(okZone and WORLD_PVP_ZONES[zone] == true)))
    print(string.format("  already nudged for this zone (this character)?: %s",
        tostring(remembered and okZone and remembered.nudgedZones[zone] == true)))
    print("  last zone ever nudged: " .. tostring(lastNudgedZone))
end
