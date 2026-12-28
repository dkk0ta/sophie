local _, ns = ...

-- Exact kill CREDIT needs COMBAT_LOG_EVENT_UNFILTERED/PLAYER_DEAD, events this project avoids
-- registering after past ADDON_ACTION_FORBIDDEN trouble on this server. This is the same honest
-- trade made elsewhere in this build (approximate, not combat-log-confirmed) - pure polling, no
-- new RegisterEvent. Watches the player's own CURRENT TARGET (not a 40-slot nameplate scan) for
-- alive -> dead on the same GUID while you were in combat - simpler than a nameplate scan and
-- covers the common case (you have your kill targeted when it dies), at the cost of missing a
-- kill where the target was cleared/switched right before death.
--
-- Deliberately NOT gated on "not in a BG/arena" - kill tracking is exactly what's wanted there.
-- Counts both mob and enemy-player kills, kept as separate tallies since they mean different
-- things to the player (leveling progress vs PvP).

local POLL_SECONDS = 1
local RECOUNT_GUARD_SECONDS = 10 -- don't double-count the same GUID's corpse while still targeted
-- A level gap this big between killer and victim reads as a lopsided gank, not a fair fight.
-- UnitLevel is a plain, non-secret API - no new risk.
local GANK_LEVEL_GAP = 10

local wasTargetAlive = false
local lastTargetGuid
local lastCountedGuid, lastCountedAt = nil, 0

-- UnitName's second return is a surname on Forever specifically, not a realm - a killed enemy
-- player with a two-word name ("Panzer Tom") only ever got reported as "Panzer" without this.
-- Gated with issecretvalue before concatenating.
-- `first` itself can come through secret-protected during tainted moments, same as the boss-name
-- gap guarded in DungeonBossBriefing.lua - type() alone doesn't catch that, and this is called on
-- "target" during combat/kill tracking, exactly the circumstance where that happens (same risk as
-- EnemyPlayerAlert.lua/NpcWatch.lua's copies of this same helper).
local function fullUnitName(unit)
    local okName, first, surname = pcall(UnitName, unit)
    if not okName or type(first) ~= "string" or first == "" then return false, nil end
    if issecretvalue and issecretvalue(first) then return false, nil end
    if type(surname) == "string" and surname ~= "" and not (issecretvalue and issecretvalue(surname)) then
        return true, first .. " " .. surname
    end
    return true, first
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Kill", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- UnitGUID("target") can return a "secret" string during certain tainted moments - a secret GUID
-- can't even be COMPARED with ~=/== (not just used in arithmetic/string conversion), which is
-- exactly what this file's new-target detection does every poll.
local function isSecret(v)
    return v ~= nil and issecretvalue and issecretvalue(v)
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.killTracker = type(db.killTracker) == "table" and db.killTracker or {}
    local s = db.killTracker
    -- Persisted (survives /reload) - only a genuine fresh login resets these.
    s.mobKillsThisSession = type(s.mobKillsThisSession) == "number" and s.mobKillsThisSession or 0
    s.playerKillsThisSession = type(s.playerKillsThisSession) == "number" and s.playerKillsThisSession or 0
    s.recentKills = type(s.recentKills) == "table" and s.recentKills or {}
    return s
end

local function resetIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then return end
    s.mobKillsThisSession, s.playerKillsThisSession, s.recentKills = 0, 0, {}
end
resetIfFreshLogin()

-- targetLevel/levelGap are nil for a mob kill (not meaningful there) or when the level couldn't
-- be read for some reason - everything below tolerates either. class/faction are nil for a mob
-- kill too - only meaningful for a player kill.
local function recordKill(name, isPlayer, targetLevel, levelGap, class, faction)
    local s = store()
    if not s then return end
    if isPlayer then
        s.playerKillsThisSession = s.playerKillsThisSession + 1
        say(string.format("Looks like you took down %s. (%d this session)", name, s.playerKillsThisSession))
        -- The permanent, confirmed-only PvP kill log (if PvpSummary.lua is ported) lives separately
        -- from this file's own session-only recentKills (wiped on every fresh login, capped at 20).
        if type(ns.RecordConfirmedPvpKill) == "function" then
            local context = type(ns.CurrentPvpContext) == "function" and ns.CurrentPvpContext() or nil
            ns.RecordConfirmedPvpKill(class, faction, name, context)
        end
    else
        s.mobKillsThisSession = s.mobKillsThisSession + 1
    end
    table.insert(s.recentKills, 1, { name = name, isPlayer = isPlayer, at = time(), targetLevel = targetLevel, levelGap = levelGap })
    while #s.recentKills > 20 do table.remove(s.recentKills) end

    -- Gated on killTracker's own toggle rather than a separate options-menu checkbox, since this
    -- is part of killTracker's own check() and can never fire with killTracker off anyway.
    if isPlayer and type(levelGap) == "number" and levelGap >= GANK_LEVEL_GAP then
        local prompt = string.format(
            "I (level %d) just killed %s, a level %d enemy player - %d levels below me. Write ONE short, dry, "
            .. "darkly amused in-character line about this as my companion Sophie - gentle ribbing, not a "
            .. "lecture, 1 sentence, fits a small speech bubble.",
            targetLevel + levelGap, name, targetLevel, levelGap)
        ns.EnqueueAutomaticAsk(prompt)
    end
end

-- The player's actual BG scoreboard shows exact killing blows and honorable kills (Blizzard
-- tracks this precisely for the BG scoreboard, no combat log guess needed) - the target-polling
-- tracker above is the honest-approximate fallback for OUTSIDE a BG (no scoreboard exists there),
-- but inside one this real data should be preferred instead. GetBattlefieldScore's positional
-- signature (name, killingBlows, honorableKills, deaths) has been stable since vanilla, so those
-- four are read positionally; anything after is ignored rather than assumed.
local function inPvpInstance()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "pvp" or instanceType == "arena")
end

-- GetBattlefieldScore's own scoreboard lists full two-word names on this server (a real
-- Forever-specific naming convention). UnitName("player") only returns the first word, so an
-- exact-equality match against the scoreboard's full name never matched at all. Matches on the
-- first-name prefix (anchored, whole-word boundary) instead of exact equality so this works
-- regardless of whether the player has a second name word or not.
local function readMyScoreRow()
    local okNum, num = pcall(GetNumBattlefieldScores)
    if not okNum or type(num) ~= "number" then return nil end
    local okMyName, myName = pcall(UnitName, "player")
    if not okMyName or type(myName) ~= "string" then return nil end
    local escapedName = myName:gsub("(%W)", "%%%1")
    for i = 1, num do
        local okScore, name, killingBlows, honorableKills, deaths = pcall(GetBattlefieldScore, i)
        if okScore and type(name) == "string" and (name == myName or name:find("^" .. escapedName .. "%s")) then
            return killingBlows, honorableKills, deaths
        end
    end
    return nil
end

-- RequestBattlefieldScoreData() triggers a server round-trip - it does NOT refresh the scoreboard
-- synchronously. Reading GetBattlefieldScore() right after requesting can return the PREVIOUS
-- battleground's cached scores if the player already zoned into a new one. Waits for the real
-- UPDATE_BATTLEFIELD_SCORE event (bounded by a timeout) before reading.
local scoreListenerFrame
local pendingScoreCallbacks = {}

local function onScoreUpdated()
    local callbacks = pendingScoreCallbacks
    pendingScoreCallbacks = {}
    local killingBlows, honorableKills, deaths = readMyScoreRow()
    for _, cb in ipairs(callbacks) do pcall(cb, killingBlows, honorableKills, deaths) end
end

local function myBattlegroundScore(onReady, timeoutSeconds)
    if type(GetNumBattlefieldScores) ~= "function" or type(GetBattlefieldScore) ~= "function" then
        onReady(nil)
        return
    end
    if not scoreListenerFrame then
        scoreListenerFrame = CreateFrame("Frame")
        scoreListenerFrame:RegisterEvent("UPDATE_BATTLEFIELD_SCORE")
        scoreListenerFrame:SetScript("OnEvent", function() pcall(onScoreUpdated) end)
    end
    table.insert(pendingScoreCallbacks, onReady)
    if type(RequestBattlefieldScoreData) == "function" then pcall(RequestBattlefieldScoreData) end
    C_Timer.After(timeoutSeconds or 3, function()
        -- Timeout fallback: if the event never fired, report whatever's actually on hand now
        -- (possibly still stale, but at least not left hanging) rather than nothing at all.
        if #pendingScoreCallbacks > 0 then pcall(onScoreUpdated) end
    end)
end

local function check()
    if not ns.FeatureEnabled("killTracker") then return end
    local okExists, exists = pcall(UnitExists, "target")
    if not (okExists and exists) then
        wasTargetAlive, lastTargetGuid = false, nil
        return
    end
    local okGuid, guid = pcall(UnitGUID, "target")
    guid = okGuid and guid or nil
    -- Can't safely compare or store a secret GUID this tick - bail out entirely, leaving
    -- lastTargetGuid/wasTargetAlive/lastCountedGuid untouched, and just retry next poll.
    if isSecret(guid) then return end
    local okDead, isDead = pcall(UnitIsDeadOrGhost, "target")
    local isAlive = okDead and not isDead

    -- New target acquired (or the same corpse re-targeted) - just record its alive state, don't
    -- treat a freshly-targeted corpse as a kill you just scored.
    if guid ~= lastTargetGuid then
        lastTargetGuid, wasTargetAlive = guid, isAlive and true or false
        return
    end

    if wasTargetAlive and okDead and isDead and guid then
        local alreadyCounted = lastCountedGuid == guid and (GetTime() - lastCountedAt) < RECOUNT_GUARD_SECONDS
        if not alreadyCounted then
            local okSelfCombat, selfInCombat = pcall(UnitAffectingCombat, "player")
            if okSelfCombat and selfInCombat then
                local okPlayer, isPlayer = pcall(UnitIsPlayer, "target")
                local okName, name = fullUnitName("target")
                if okName and type(name) == "string" then
                    lastCountedGuid, lastCountedAt = guid, GetTime()
                    local targetLevel, levelGap
                    local class, faction
                    if okPlayer and isPlayer then
                        local okTargetLevel, tLevel = pcall(UnitLevel, "target")
                        local okMyLevel, myLevel = pcall(UnitLevel, "player")
                        if okTargetLevel and type(tLevel) == "number" and tLevel > 0
                            and okMyLevel and type(myLevel) == "number" then
                            targetLevel, levelGap = tLevel, myLevel - tLevel
                        end
                        local okClass, _, classToken = pcall(UnitClass, "target")
                        if okClass and type(classToken) == "string" then class = classToken end
                        local okFaction, factionGroup = pcall(UnitFactionGroup, "target")
                        if okFaction and type(factionGroup) == "string" and factionGroup ~= "" then faction = factionGroup end
                    end
                    recordKill(name, okPlayer and isPlayer or false, targetLevel, levelGap, class, faction)
                end
            end
        end
    end
    wasTargetAlive = isAlive and true or false
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("killTracker", check, nil) end)

-- Exposed for a future SessionRecap.lua-style reporting feature.
ns.MobKillsThisSession = function() local s = store(); return s and s.mobKillsThisSession or 0 end
ns.PlayerKillsThisSession = function() local s = store(); return s and s.playerKillsThisSession or 0 end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        return string.format("Kill tracker: %s | mobs: %d | enemy players: %d",
            tostring(ns.FeatureEnabled("killTracker")), (s and s.mobKillsThisSession) or 0,
            (s and s.playerKillsThisSession) or 0)
    end)
end

-- /sophiekills: this session's tally plus the last few remembered kills - recall, not a live
-- diagnostic.
SLASH_SOPHIEKILLS1 = "/sophiekills"
SlashCmdList.SOPHIEKILLS = function()
    if inPvpInstance() then
        myBattlegroundScore(function(killingBlows, honorableKills, deaths)
            if killingBlows then
                print(string.format(
                    "|cff66ccffSophie (kills):|r this battleground: %s killing blow%s, %s honorable kill%s, %s death%s - real scoreboard data.",
                    tostring(killingBlows), killingBlows == 1 and "" or "s",
                    tostring(honorableKills), honorableKills == 1 and "" or "s",
                    tostring(deaths), deaths == 1 and "" or "s"))
            else
                print("|cff66ccffSophie:|r couldn't read the battleground scoreboard - run /sophiedebug kills.")
            end
        end)
        return
    end
    local s = store()
    if not s then print("|cff66ccffSophie:|r no kill data yet."); return end
    print(string.format("|cff66ccffSophie (kills):|r %d mob kill%s, %d enemy player kill%s this session (approximate - no combat log).",
        s.mobKillsThisSession, s.mobKillsThisSession == 1 and "" or "s",
        s.playerKillsThisSession, s.playerKillsThisSession == 1 and "" or "s"))
    if #s.recentKills > 0 then
        local names = {}
        for i = 1, math.min(5, #s.recentKills) do
            local k = s.recentKills[i]
            if k.isPlayer and type(k.levelGap) == "number" and k.levelGap > 0 then
                names[#names + 1] = string.format("%s (level %d, %d below you)", k.name, k.targetLevel, k.levelGap)
            elseif k.isPlayer and type(k.levelGap) == "number" and k.levelGap < 0 then
                names[#names + 1] = string.format("%s (level %d, %d above you)", k.name, k.targetLevel, -k.levelGap)
            elseif k.isPlayer and type(k.targetLevel) == "number" then
                names[#names + 1] = string.format("%s (level %d)", k.name, k.targetLevel)
            else
                names[#names + 1] = k.name
            end
        end
        print("  Most recent: " .. table.concat(names, ", "))
    end
end

-- /sophiedebug kills: diagnostic-first, same pattern as every other automatic feature here.
SlashCmdList.SOPHIEKILLSDEBUG = function()
    local s = store()
    print(string.format("|cff66ccffSophie (kills debug):|r feature=%s currentTargetGuid=%s wasTargetAlive=%s inPvpInstance=%s",
        tostring(ns.FeatureEnabled("killTracker")), tostring(lastTargetGuid), tostring(wasTargetAlive), tostring(inPvpInstance())))
    print(string.format("  mobKillsThisSession=%s playerKillsThisSession=%s",
        tostring(s and s.mobKillsThisSession), tostring(s and s.playerKillsThisSession)))
    print(string.format("  gankLevelGap=%d", GANK_LEVEL_GAP))
    print(string.format("  RequestBattlefieldScoreData exists: %s | GetNumBattlefieldScores exists: %s | GetBattlefieldScore exists: %s",
        tostring(type(RequestBattlefieldScoreData) == "function"), tostring(type(GetNumBattlefieldScores) == "function"),
        tostring(type(GetBattlefieldScore) == "function")))
    myBattlegroundScore(function(killingBlows, honorableKills, deaths)
        print(string.format("  myBattlegroundScore(): killingBlows=%s honorableKills=%s deaths=%s",
            tostring(killingBlows), tostring(honorableKills), tostring(deaths)))
    end)
    local okNum, num = pcall(GetNumBattlefieldScores)
    local okMyName, myName = pcall(UnitName, "player")
    print(string.format("  raw GetNumBattlefieldScores()=%s | UnitName(player)=%s",
        tostring(okNum and num), tostring(okMyName and myName)))
    if okNum and type(num) == "number" and num > 0 then
        for i = 1, math.min(num, 10) do
            local okScore, name, killingBlows, honorableKills, deaths = pcall(GetBattlefieldScore, i)
            print(string.format("    row %d: ok=%s name=%s killingBlows=%s honorableKills=%s deaths=%s",
                i, tostring(okScore), tostring(name), tostring(killingBlows), tostring(honorableKills), tostring(deaths)))
        end
    end
end
