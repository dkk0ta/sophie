local _, ns = ...

-- "Could Sophie scan and tell me when enemy players (horde or alliance) near me?" - practical PvP
-- awareness, not flavor, so this is LOCAL/instant like NearbyQuestNpc.lua/GatheringNodePing.lua -
-- faction comparison is mechanical data, no judgment call, so no AI round trip and no dependency
-- on the (sometimes backlogged) AI session. Reuses the nameplate1..40 token scan already proven to
-- work live on this server.
--
-- Skipped entirely inside a battleground/arena (IsInInstance() returns "pvp"/"arena") - constant
-- alerts there would be pure noise, the enemy team is already the whole point of being there.
--
-- Reports ANY opposing-faction player seen nearby, not just ones currently PvP-flagged/hostile -
-- on a PvP-enabled realm every opposing-faction player is a potential threat regardless of flag
-- state. If this turns out too noisy in shared neutral hub areas, tighten to UnitIsPVP(unit) as a
-- follow-up - not done yet since it's untested live.
--
-- A stealthed enemy only gets a real nameplate unit token while you're within the client's own
-- stealth-detection radius, which can be a very brief window. Tightened to a 1s poll - still cheap
-- (40 UnitExists checks), and maximizes the odds of a poll landing inside a short detection
-- window. Not a guarantee - same honest limitation as every other polled feature in this addon.
--
-- EnemyNemesis.lua needs this file's sighting data, so every scan records EVERY opposing-faction
-- player seen (not just the ones that clear the chat-ping cooldown) into ns.RecentEnemySightings,
-- and flags simultaneous combat (both you and them fighting at the same moment - a much stronger
-- "this might be a PvP fight" signal than just standing nearby) via ns.RecordNemesisContact.
--
-- Class included in the alert and in recentSightings/nemesis records - "Thrallkiller (Horde
-- Warlock) is nearby" instead of just faction.
--
-- Level is included in the alert - UnitLevel(unit) works on any visible nameplate unit, same as
-- faction/class above, no extra scan needed. -1 (a sufficiently-higher-level unit masks its exact
-- level as -1, e.g. a much-higher-level world boss/rare) is excluded, same reasoning as the
-- existing okLevel guards elsewhere in this project - never print a level that isn't real.

local POLL_SECONDS = 1
local REPING_COOLDOWN = 120 -- re-announce the same player after this long if still nearby
local MAX_NAMEPLATE_UNITS = 40

-- Neutral goblin hub cities where opposing-faction players are the norm, not a threat signal -
-- constant alerts there would be pure noise, same reasoning inPvpInstance() below already
-- applies to battlegrounds/arenas. Moonglade is a real sanctuary, not a goblin hub like the
-- others, but has the same practical effect: PvP combat is disabled there entirely, so an alert
-- is pure noise regardless of why opposing-faction players are standing around.
--
-- Gadgetzan/Ratchet/Booty Bay are sub-areas inside larger zones (Tanaris/the Barrens/
-- Stranglethorn Vale), and GetZoneText() vs GetSubZoneText() disagree on which of those returns
-- the sub-area name - this project's own WorldPvpZoneFlavor.lua treats GetZoneText() as the
-- top-level zone (its WORLD_PVP_ZONES table holds names like "Stranglethorn Vale"/"Arathi
-- Highlands"). Rather than guess which API call actually returns these specific names on this
-- server, check both - whichever one holds the city name, suppression still works.
local NEUTRAL_HUB_ZONES = {
    ["Gadgetzan"] = true,
    ["Ratchet"] = true,
    ["Booty Bay"] = true,
    ["Moonglade"] = true,
}

local function inNeutralHubZone()
    local okZone, zone = pcall(GetZoneText)
    if okZone and type(zone) == "string" and NEUTRAL_HUB_ZONES[zone] == true then return true end
    local okSubZone, subZone = pcall(GetSubZoneText)
    return okSubZone and type(subZone) == "string" and NEUTRAL_HUB_ZONES[subZone] == true
end

local lastPinged = {} -- guid -> GetTime() of last alert
-- Every opposing-faction player seen, EVERY scan, regardless of the chat-ping cooldown above -
-- guid -> { name, faction, lastSeenAt }. Read by EnemyNemesis.lua to guess who was nearby around
-- a death; not gated by REPING_COOLDOWN since that cooldown is about chat spam, not data freshness.
ns.RecentEnemySightings = ns.RecentEnemySightings or {}
local recentSightings = ns.RecentEnemySightings

-- EnemyPlayersSeenThisSession() (below) needs to survive a /reload like every other session
-- counter, but recentSightings itself has to stay in-memory (EnemyNemesis.lua's SIGHTING_WINDOW
-- death-cause lookup needs its lastSeenAt freshness, which a reload SHOULD reset) - so this tracks
-- the session-wide distinct-guid count separately, persisted.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.enemyPlayerAlert = type(db.enemyPlayerAlert) == "table" and db.enemyPlayerAlert or {}
    local s = db.enemyPlayerAlert
    s.seenGuidsThisSession = type(s.seenGuidsThisSession) == "table" and s.seenGuidsThisSession or {}
    return s
end

-- Running this at bare file-load time would not work reliably: store() -> ns.CharacterStore() ->
-- UnitName("player") isn't reliably populated that early (same issue SessionRecap.lua's own
-- baseline has), so a one-shot reset at load time could silently no-op for an entire play
-- session, letting seenGuidsThisSession accumulate across many logins. Waiting for
-- PLAYER_ENTERING_WORLD instead, exactly like SessionRecap.lua does, avoids that.
local function resetSeenGuidsIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then return end
    s.seenGuidsThisSession = {}
end
do
    local initFrame = CreateFrame("Frame")
    initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    initFrame:SetScript("OnEvent", function(self, event)
        if event ~= "PLAYER_ENTERING_WORLD" then return end
        resetSeenGuidsIfFreshLogin()
        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
    end)
end

-- %s order: name, descriptor ("a Horde Warlock" / "an Alliance Rogue", or just the bare faction
-- as a fallback if the class couldn't be read for some reason).
local ENEMY_LINES = {
    "%s, %s, is nearby - heads up.",
    "Watch out - %s, %s, is close.",
    "%s spotted nearby. They're %s.",
    "Careful, %s (%s) is nearby.",
    "Heads up - %s (%s) just showed up nearby.",
}

local function withArticle(word)
    if type(word) ~= "string" or word == "" then return word end
    local firstLetter = word:sub(1, 1):lower()
    local article = firstLetter:match("[aeiou]") and "an" or "a"
    return article .. " " .. word
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Enemy Nearby", message)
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

local function inPvpInstance()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "pvp" or instanceType == "arena")
end

-- UnitName's FIRST return only captures part of the name on this server specifically - player
-- characters can have a two-word name, and the client's own display logic reads it as
-- "local name, surname = UnitName(unit)". The surname "may be secret" - but only in the context of
-- COMPARING it; here it's only ever concatenated into a display string and never compared, so it's
-- gated with issecretvalue before the concat rather than skipped outright.
-- `first` itself can come through secret-protected during tainted moments, same as the boss-name
-- gap guarded in DungeonBossBriefing.lua - type() alone doesn't catch that, and this is
-- nameplate-driven (enemy-player scan), exactly the circumstance where that happens.
local function fullUnitName(unit)
    local okName, first, surname = pcall(UnitName, unit)
    if not okName or type(first) ~= "string" or first == "" then return false, nil end
    if issecretvalue and issecretvalue(first) then return false, nil end
    if type(surname) == "string" and surname ~= "" and not (issecretvalue and issecretvalue(surname)) then
        return true, first .. " " .. surname
    end
    return true, first
end

local lastScanFound = 0

local function scan()
    if not ns.FeatureEnabled("elitePresenceWarning") then return end
    if inPvpInstance() then return end
    -- Returning here entirely would also skip recording recentSightings/seenGuidsThisSession/
    -- RecordNemesisContact - EnemyNemesis.lua and the session recap depend on that data
    -- continuing to be collected. The intent is only to silence the player-facing ping in these
    -- zones, not to go blind to who's around - so the gate below only suppresses the "say(...)"
    -- ping further down, not the sighting bookkeeping above it.
    local suppressPing = inNeutralHubZone()
    local okMyFaction, myFaction = pcall(UnitFactionGroup, "player")
    if not okMyFaction or type(myFaction) ~= "string" or myFaction == "" then return end
    local okSelfCombat, selfInCombat = pcall(UnitAffectingCombat, "player")
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if okPlayer and isPlayer then
            local okFaction, faction = pcall(UnitFactionGroup, unit)
            if okFaction and type(faction) == "string" and faction ~= "" and faction ~= myFaction then
                local okGuid, guid = pcall(UnitGUID, unit)
                -- guid is used as a table key below (recentSightings/seenGuidsThisSession/
                -- lastPinged) and passed on to RecordNemesisContact's own table-key use - a secret
                -- GUID used as a table key throws, same crash class as everywhere else in this
                -- sweep.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                    local okName, name = fullUnitName(unit)
                    if okName and type(name) == "string" then
                        local okClass, className = pcall(UnitClass, unit)
                        className = (okClass and type(className) == "string" and className ~= "") and className or nil
                        local okLevel, unitLevel = pcall(UnitLevel, unit)
                        local levelPart = (okLevel and type(unitLevel) == "number" and unitLevel > 0)
                            and ("level " .. unitLevel .. " ") or ""
                        local descriptor = className and (withArticle(faction) .. " " .. levelPart .. className) or faction
                        recentSightings[guid] = { name = name, faction = faction, class = className, lastSeenAt = GetTime() }
                        local s = store()
                        if s then s.seenGuidsThisSession[guid] = true end
                        -- Both you and them fighting at the same moment, nearby - a meaningfully
                        -- stronger "this might be a PvP fight" signal than just standing close.
                        local okEnemyCombat, enemyInCombat = pcall(UnitAffectingCombat, unit)
                        if okSelfCombat and selfInCombat and okEnemyCombat and enemyInCombat
                            and type(ns.RecordNemesisContact) == "function" then
                            ns.RecordNemesisContact(guid, name, faction, "fight", className)
                        end
                        if not suppressPing then
                            local last = lastPinged[guid]
                            if not last or (GetTime() - last) >= REPING_COOLDOWN then
                                lastPinged[guid] = GetTime()
                                lastScanFound = GetTime()
                                local line = ENEMY_LINES[math.random(#ENEMY_LINES)]
                                say(string.format(line, name, descriptor))
                            end
                        end
                    end
                end
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("enemyPlayerAlert", scan, nil) end)

-- Exposed for SessionRecap.lua - backed by the persisted seenGuidsThisSession set rather than
-- recentSightings directly - recentSightings is intentionally reset by a reload (its freshness
-- matters for EnemyNemesis.lua's death-cause lookup), but the session-wide distinct-player count
-- should survive a reload like every other session counter.
ns.EnemyPlayersSeenThisSession = function()
    local s = store()
    local count = 0
    if s then for _ in pairs(s.seenGuidsThisSession) do count = count + 1 end end
    return count
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local known = 0
        for _ in pairs(lastPinged) do known = known + 1 end
        return string.format("Enemy player alert: %s | tracked recently: %d | last seen: %s",
            tostring(ns.FeatureEnabled("elitePresenceWarning")), known,
            lastScanFound > 0 and string.format("%.0fs ago", GetTime() - lastScanFound) or "never")
    end)
end

-- This fires silently and automatically by design, so a no-op is otherwise indistinguishable from
-- "nobody enemy nearby" vs "something's actually broken" - same diagnostic-first pattern as every
-- other automatic feature's debug command in this addon.
SlashCmdList.SOPHIENEMYDEBUG = function()
    local okMyFaction, myFaction = pcall(UnitFactionGroup, "player")
    local known = 0
    for _ in pairs(lastPinged) do known = known + 1 end
    print(string.format(
        "|cff66ccffSophie (enemy debug):|r feature=%s myFaction=%s inPvpInstance=%s inNeutralHubZone=%s",
        tostring(ns.FeatureEnabled("elitePresenceWarning")), tostring(okMyFaction and myFaction),
        tostring(inPvpInstance()), tostring(inNeutralHubZone())))
    print(string.format("  players tracked (cooldown table): %d | last alert: %s",
        known, lastScanFound > 0 and string.format("%.0fs ago", GetTime() - lastScanFound) or "never"))
    local nearbyCount = #visibleNameplateUnits()
    print(string.format("  nameplate units currently visible: %d", nearbyCount))
    -- "0 nameplate units visible" can happen even with a known enemy player actually nearby when
    -- Blizzard isn't drawing ANY nameplate to scan - the scan logic itself isn't the problem.
    -- These CVars are the two settings that gate that entirely, so print them directly instead of
    -- asking the player to go hunt through Options blind.
    if nearbyCount == 0 then
        local okShowEnemies, showEnemies = pcall(GetCVar, "nameplateShowEnemies")
        local okMaxDist, maxDist = pcall(GetCVar, "nameplateMaxDistance")
        print(string.format(
            "  0 visible - check Esc > Options > Names > Nameplates: nameplateShowEnemies=%s (want \"1\"), nameplateMaxDistance=%s yards",
            tostring(okShowEnemies and showEnemies or "?"), tostring(okMaxDist and maxDist or "?")))
    end
end
