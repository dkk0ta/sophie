local _, ns = ...

-- Points Sophie toward a destination and tracks it until arrival or /sophiecancel. The
-- destination itself comes from the live AI reply through /sophie - not a hardcoded
-- place-name table: figuring out what "Ironforge" or an NPC's location means is a judgment call,
-- not arithmetic, so it belongs to the AI side, not a rule table here. The reply embeds a
-- machine-readable marker in its text (see ExtractWaypointMarker below and UI.lua's reply
-- pipeline, which strips it out before showing the friendly text).
--
-- Two tracking paths, chosen automatically:
-- 1. Native Blizzard waypoint - C_Map.SetUserWaypoint/C_SuperTrack.SetSuperTrackedUserWaypoint/
--    C_Map.ClearUserWaypoint (added patch 9.0.1). If this client has it, Blizzard's own on-screen
--    arrow does the actual pointing - guarded with an existence check since this server's exact
--    client version isn't assumed to include it.
-- 2. Fallback for an older client: no custom drawn/rotating arrow graphic (real arrow art would be
--    a separate, later piece of work) - instead, a periodic spoken bearing ("to your left" /
--    "ahead" / etc.) via toast, using GetPlayerMapPosition + GetPlayerFacing. Same-map only:
--    normalized map coordinates from different uiMapIDs are not comparable, and both calls return
--    nil in instances/restricted areas - handled by just waiting for a valid read rather than
--    erroring.
--
-- Neither path has a documented "arrived" event (USER_WAYPOINT_UPDATED fires on set, not arrival)
-- so both use the same manual distance-check timer to detect arrival and auto-stop.

local POLL_SECONDS = 2
-- Normalized map-unit distance, not true yards (Blizzard doesn't expose a simple yards
-- conversion here) - rough on purpose. Good enough to notice "you're basically there."
local ARRIVE_DISTANCE = 0.01

local tracking = nil -- { mapId, x, y, label, usingNative }
local ticker = nil

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Direction", message)
    else print("|cff66ccffSophie (direction):|r " .. message) end
end

local function hasNativeWaypoint()
    return type(C_Map) == "table" and type(C_Map.SetUserWaypoint) == "function"
        and type(C_Map.ClearUserWaypoint) == "function"
        and type(C_SuperTrack) == "table" and type(C_SuperTrack.SetSuperTrackedUserWaypoint) == "function"
        and type(UiMapPoint) == "table" and type(UiMapPoint.CreateFromVector2D) == "function"
        and type(CreateVector2D) == "function"
end

local function stopTracking(silent)
    if ticker then ticker:Cancel(); ticker = nil end
    if tracking and tracking.usingNative then
        pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, false)
        pcall(C_Map.ClearUserWaypoint)
    end
    tracking = nil
    if not silent then say("Direction tracking cancelled.") end
end

local function distanceSquared(x1, y1, x2, y2)
    local dx, dy = x1 - x2, y1 - y2
    return dx * dx + dy * dy
end

local function checkArrival()
    if not tracking then return end
    if not ns.FeatureEnabled("directionArrow") then stopTracking(true); return end
    local okPos, pos = pcall(C_Map.GetPlayerMapPosition, tracking.mapId, "player")
    if not okPos or type(pos) ~= "table" or type(pos.x) ~= "number" then return end -- instance/out of range, just wait
    local dist2 = distanceSquared(pos.x, pos.y, tracking.x, tracking.y)
    if dist2 <= ARRIVE_DISTANCE * ARRIVE_DISTANCE then
        say("Arrived" .. (tracking.label and (" at " .. tracking.label) or "") .. ".")
        stopTracking(true)
        return
    end
    if not tracking.usingNative then
        local okFacing, facing = pcall(GetPlayerFacing)
        if okFacing and type(facing) == "number" then
            local dx, dy = tracking.x - pos.x, tracking.y - pos.y
            local bearing = math.atan2(dx, -dy)
            local relative = bearing - facing
            while relative > math.pi do relative = relative - 2 * math.pi end
            while relative < -math.pi do relative = relative + 2 * math.pi end
            local degrees = math.deg(relative)
            local turn
            if math.abs(degrees) < 15 then turn = "ahead"
            elseif degrees > 0 then turn = (degrees > 100) and "behind you, to the left" or "to your left"
            else turn = (degrees < -100) and "behind you, to the right" or "to your right" end
            say((tracking.label or "Destination") .. " is " .. turn .. ".")
        end
    end
end

-- Called from UI.lua's reply pipeline when a reply contains a waypoint marker.
function ns.StartDirectionTracking(mapId, x, y, label)
    if not ns.FeatureEnabled("directionArrow") then return end
    if type(mapId) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then return end
    stopTracking(true)
    local usingNative = false
    if hasNativeWaypoint() then
        local ok, point = pcall(UiMapPoint.CreateFromVector2D, mapId, CreateVector2D(x, y))
        if ok and point then
            ok = pcall(C_Map.SetUserWaypoint, point)
            if ok then pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true) end
            usingNative = ok
        end
    end
    tracking = { mapId = mapId, x = x, y = y, label = label, usingNative = usingNative }
    ticker = C_Timer.NewTicker(POLL_SECONDS, checkArrival)
    say("Heading to " .. (label or "destination")
        .. (usingNative and " - follow the waypoint arrow." or " - I'll call out the direction as you move."))
end

-- Exposed for a future auto-waypoint feature - so it never overwrites a destination the player is
-- already heading toward, whether that came from a manual ask or a previous auto-set.
function ns.HasActiveWaypointTracking() return tracking ~= nil end

local function cancelCommand()
    if not tracking then say("Nothing being tracked right now."); return end
    -- An explicit cancel means "not this, not right now" - recorded so a future auto-waypoint
    -- feature can back off for a while instead of immediately replacing it with its next guess.
    ns.LastManualWaypointCancelAt = GetTime()
    stopTracking()
end

SLASH_SOPHIECANCEL1 = "/sophiecancel"
SlashCmdList.SOPHIECANCEL = function() pcall(cancelCommand) end

-- /sophiewhereami: prints this exact spot's uiMapID + normalized x,y to chat. Not sent
-- anywhere - purely a manual tool for building up a verified location table by hand (stand
-- somewhere worth remembering, read the numbers) rather than trusting external wiki data, which
-- turned out unreliable for this server (conflicting ID numbering schemes, zero sourced
-- coordinates).
local function whereAmI()
    if type(C_Map) ~= "table" or type(C_Map.GetBestMapForUnit) ~= "function"
        or type(C_Map.GetPlayerMapPosition) ~= "function" then
        print("|cff66ccffSophie (location):|r Can't read map position on this client.")
        return
    end
    local okMap, mapId = pcall(C_Map.GetBestMapForUnit, "player")
    if not okMap or type(mapId) ~= "number" then
        print("|cff66ccffSophie (location):|r No map position available right now (maybe in an instance).")
        return
    end
    local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapId, "player")
    if not okPos or type(pos) ~= "table" or type(pos.x) ~= "number" then
        print("|cff66ccffSophie (location):|r No position available right now (maybe in an instance).")
        return
    end
    local okInfo, info = pcall(C_Map.GetMapInfo, mapId)
    local name = (okInfo and type(info) == "table" and type(info.name) == "string") and info.name or "unknown"
    print(string.format("|cff66ccffSophie (location):|r mapId=%d (%s) x=%.4f y=%.4f", mapId, name, pos.x, pos.y))
end

SLASH_SOPHIEWHEREAMI1 = "/sophiewhereami"
SlashCmdList.SOPHIEWHEREAMI = function() pcall(whereAmI) end

-- /sophiemapid: prints the uiMapID of whichever map is currently open in the World Map UI
-- (WorldMapFrame:GetMapID(), confirmed 8.0.1+ - distinct from C_Map.GetBestMapForUnit, which is
-- the player's actual position, not the map screen being looked at). Pair this command's output
-- with a cursor-coordinate addon's displayed x/y to fill in a location table without traveling.
local function mapId()
    if type(_G.WorldMapFrame) ~= "table" or type(WorldMapFrame.GetMapID) ~= "function" then
        print("|cff66ccffSophie (map):|r Can't read the world map on this client.")
        return
    end
    if not WorldMapFrame:IsShown() then
        print("|cff66ccffSophie (map):|r Open the world map first (default key: M).")
        return
    end
    local okId, id = pcall(WorldMapFrame.GetMapID, WorldMapFrame)
    if not okId or type(id) ~= "number" then
        print("|cff66ccffSophie (map):|r No map ID available right now.")
        return
    end
    local okInfo, info = pcall(C_Map.GetMapInfo, id)
    local name = (okInfo and type(info) == "table" and type(info.name) == "string") and info.name or "unknown"
    print(string.format("|cff66ccffSophie (map):|r mapId=%d (%s) - read x/y from your cursor coordinate addon", id, name))
end

SLASH_SOPHIEMAPID1 = "/sophiemapid"
SlashCmdList.SOPHIEMAPID = function() pcall(mapId) end

-- The AI reply embeds this exact marker when it resolves a destination, e.g.
-- [[SOPHIE_WAYPOINT mapId=87 x=0.452 y=0.618 label="Ironforge"]]. Returns the reply text with the
-- marker stripped out (for display) and the parsed waypoint table, or nil if there was no marker.
function ns.ExtractWaypointMarker(text)
    if type(text) ~= "string" then return text, nil end
    local mapId, x, y, label = text:match('%[%[SOPHIE_WAYPOINT mapId=(%d+) x=([%d%.]+) y=([%d%.]+) label="([^"]*)"%]%]')
    if not mapId then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_WAYPOINT.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, { mapId = tonumber(mapId), x = tonumber(x), y = tonumber(y), label = label ~= "" and label or nil }
end
