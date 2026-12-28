local _, ns = ...

-- Automatically learns a zone's uiMapID the first time the player enters it, instead of requiring
-- a manual /sophiewhereami + a ZoneMapIds.lua edit per zone. Uses the exact same real,
-- non-guessed client API (C_Map.GetBestMapForUnit/GetMapInfo) the manual command already uses -
-- just run on a timer instead of typed by a person. External wiki sources turned out unreliable
-- for this server (conflicting ID schemes, no sourced coordinates) - that distrust was
-- about outside data, never about this client API itself.
--
-- Discovered zones are persisted (SophieDB.zoneMapIdsDiscovered) and merged directly into
-- ns.ZONE_MAP_IDS at runtime. ZoneMapIds.lua's own hand-verified table is never overwritten - it's
-- checked first and always wins if a zone somehow ends up in both.

local POLL_SECONDS = 3

local lastZoneName

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.zoneMapIdsDiscovered = type(db.zoneMapIdsDiscovered) == "table" and db.zoneMapIdsDiscovered or {}
    return db.zoneMapIdsDiscovered
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: New Zone", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Merges any previously-discovered zones back into ns.ZONE_MAP_IDS on load, so a /reload doesn't
-- lose zones found in an earlier session.
local function restoreDiscovered()
    local saved = store()
    if not saved or type(ns.ZONE_MAP_IDS) ~= "table" then return end
    for name, mapId in pairs(saved) do
        if type(name) == "string" and type(mapId) == "number" and ns.ZONE_MAP_IDS[name] == nil then
            ns.ZONE_MAP_IDS[name] = mapId
        end
    end
end
restoreDiscovered()

local function checkZone()
    if type(ns.ZONE_MAP_IDS) ~= "table" then return end
    if type(C_Map) ~= "table" or type(C_Map.GetBestMapForUnit) ~= "function" or type(C_Map.GetMapInfo) ~= "function" then return end
    local okMap, mapId = pcall(C_Map.GetBestMapForUnit, "player")
    if not okMap or type(mapId) ~= "number" then return end
    local okInfo, info = pcall(C_Map.GetMapInfo, mapId)
    if not okInfo or type(info) ~= "table" or type(info.name) ~= "string" or info.name == "" then return end
    local name = info.name
    if name == lastZoneName then return end -- same zone as last poll, nothing to do
    lastZoneName = name
    if ns.ZONE_MAP_IDS[name] ~= nil then return end -- already known (hand-verified or previously discovered)
    -- Checking the persisted table directly here, every time (not relying on restoreDiscovered's
    -- one-shot merge at load time staying perfectly in sync) prevents a real reload-repeat bug
    -- class this project has hit before: if the one-shot merge timing is even slightly off, the
    -- in-memory check above has nothing to catch and announces the "discovery" all over again on
    -- every subsequent /reload for the same zone.
    local saved = store()
    if saved and saved[name] ~= nil then
        ns.ZONE_MAP_IDS[name] = saved[name]
        return
    end
    ns.ZONE_MAP_IDS[name] = mapId
    if saved then saved[name] = mapId end
    say(string.format('Learned "%s" (mapId %d) just now - waypoints will work here from now on.', name, mapId))
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("zoneMapAutoDiscovery", checkZone, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local count = 0
        if type(ns.ZONE_MAP_IDS) == "table" then for _ in pairs(ns.ZONE_MAP_IDS) do count = count + 1 end end
        return string.format("Zone map auto-discovery: %d zone(s) known total", count)
    end)
end

SlashCmdList.SOPHIEZONEMAPDEBUG = function()
    local count, names = 0, {}
    if type(ns.ZONE_MAP_IDS) == "table" then
        for name in pairs(ns.ZONE_MAP_IDS) do count = count + 1; names[#names + 1] = name end
    end
    print(string.format("|cff66ccffSophie (zone map debug):|r %d zone(s) known: %s", count, table.concat(names, ", ")))
end
