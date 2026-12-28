local _, ns = ...

-- GetNumSavedInstances/GetSavedInstanceInfo are real, long-standing Blizzard APIs, but the exact
-- return shape and whether per-boss encounter info (GetSavedInstanceEncounterInfo) is available at
-- all varies by client version - UNVERIFIED on this server, run /sophiedebug lockouts first.
-- Pure local/mechanical display, no AI judgment needed.
--
-- Beyond ask-only (/sophielockouts or "my lockouts"), PROACTIVE_WINDOW_SECONDS below adds a
-- one-time-per-reset-window nudge when a locked/extended instance is close to expiring AND still
-- has unfinished bosses, so a lockout doesn't silently reset unused. Deliberately does NOT nudge
-- about a fully-cleared instance (nothing left to do there) or one with plenty of time left (that
-- would just be noise).

local PROACTIVE_POLL_SECONDS = 600 -- 10 minutes
local PROACTIVE_WINDOW_SECONDS = 6 * 3600 -- nudge once a lockout has 6h or less left
-- A reset EPOCH recomputed fresh each poll (time() + the API's own remaining-seconds reading) can
-- drift by a few seconds between polls even for the SAME still-open lockout - this tolerance keeps
-- that from being misread as "a new lockout cycle" and nudging again every 10 minutes.
local SAME_RESET_TOLERANCE_SECONDS = 120

local function encounterLines(instanceIndex, numEncounters)
    if type(numEncounters) ~= "number" or numEncounters <= 0
        or type(GetSavedInstanceEncounterInfo) ~= "function" then
        return nil
    end
    local lines = {}
    for encounterIndex = 1, numEncounters do
        local okEnc, bossName, _, isKilled = pcall(GetSavedInstanceEncounterInfo, instanceIndex, encounterIndex)
        if okEnc and type(bossName) == "string" then
            lines[#lines + 1] = bossName .. (isKilled and " (down)" or "")
        end
    end
    return #lines > 0 and lines or nil
end

local function formatReset(seconds)
    if type(seconds) ~= "number" or seconds <= 0 then return "resets soon" end
    local hours = math.floor(seconds / 3600)
    if hours >= 24 then return string.format("resets in %dd %dh", math.floor(hours / 24), hours % 24) end
    return string.format("resets in %dh %dm", hours, math.floor((seconds % 3600) / 60))
end

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.raidLockoutTracker = type(db.raidLockoutTracker) == "table" and db.raidLockoutTracker or {}
    -- Keyed by "name|difficultyName", value = the absolute reset epoch (time() + reset) this
    -- instance was last nudged for - time()-based so it survives a real relog, never GetTime().
    db.raidLockoutTracker.remindedResetAt = type(db.raidLockoutTracker.remindedResetAt) == "table"
        and db.raidLockoutTracker.remindedResetAt or {}
    return db.raidLockoutTracker
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Lockout", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

SLASH_SOPHIELOCKOUTS1 = "/sophielockouts"
SlashCmdList.SOPHIELOCKOUTS = function()
    if not ns.FeatureEnabled("professionCooldownReminder") then
        print("|cff66ccffSophie:|r raid lockout tracking is turned off (Esc > Options > AddOns > Sophie).")
        return
    end
    if type(GetNumSavedInstances) ~= "function" or type(GetSavedInstanceInfo) ~= "function" then
        print("|cff66ccffSophie:|r this server's client doesn't expose saved-instance info.")
        return
    end
    local okCount, count = pcall(GetNumSavedInstances)
    if not okCount or type(count) ~= "number" or count == 0 then
        print("|cff66ccffSophie:|r no saved instances right now - you're clear everywhere.")
        return
    end
    print("|cff66ccffSophie (saved instances):|r")
    local shown = 0
    for index = 1, count do
        -- GetSavedInstanceInfo: name, id, reset, difficulty, locked, extended,
        -- instanceIDMostSig, isRaid, maxPlayers, difficultyName, numEncounters, encounterProgress.
        local okInfo, name, _, reset, _, locked, extended, _, _, _, difficultyName, numEncounters, encounterProgress
            = pcall(GetSavedInstanceInfo, index)
        if okInfo and type(name) == "string" and (locked or extended) then
            shown = shown + 1
            print(string.format("  %s%s - %s%s", name,
                (type(difficultyName) == "string" and difficultyName ~= "") and (" (" .. difficultyName .. ")") or "",
                formatReset(reset), extended and " [extended]" or ""))
            local lines = encounterLines(index, numEncounters)
            if lines then
                print("    " .. table.concat(lines, ", "))
            elseif type(encounterProgress) == "number" and type(numEncounters) == "number" and numEncounters > 0 then
                print(string.format("    %d/%d bosses down", encounterProgress, numEncounters))
            end
        end
    end
    if shown == 0 then print("  none currently locked/extended.") end
end

local function proactiveScan()
    if not ns.FeatureEnabled("professionCooldownReminder") then return end
    if type(GetNumSavedInstances) ~= "function" or type(GetSavedInstanceInfo) ~= "function" then return end
    local s = store()
    if not s then return end
    local okCount, count = pcall(GetNumSavedInstances)
    if not okCount or type(count) ~= "number" or count == 0 then return end
    local now = time()
    for index = 1, count do
        local okInfo, name, _, reset, _, locked, extended, _, _, _, difficultyName, numEncounters, encounterProgress
            = pcall(GetSavedInstanceInfo, index)
        if okInfo and type(name) == "string" and (locked or extended)
            and type(reset) == "number" and reset > 0 and reset <= PROACTIVE_WINDOW_SECONDS then
            -- Nothing left to finish here - a fully-cleared lockout expiring is not worth a nudge.
            local allBossesDown = type(encounterProgress) == "number" and type(numEncounters) == "number"
                and numEncounters > 0 and encounterProgress >= numEncounters
            if not allBossesDown then
                local key = name .. "|" .. tostring(difficultyName or "")
                local resetEpoch = now + reset
                local lastReminded = s.remindedResetAt[key]
                if not lastReminded or math.abs(resetEpoch - lastReminded) > SAME_RESET_TOLERANCE_SECONDS then
                    s.remindedResetAt[key] = resetEpoch
                    local progressPart = (type(encounterProgress) == "number" and type(numEncounters) == "number" and numEncounters > 0)
                        and string.format(" (%d/%d bosses down)", encounterProgress, numEncounters) or ""
                    say(string.format("%s%s %s%s - still time to finish it.", name,
                        (type(difficultyName) == "string" and difficultyName ~= "") and (" (" .. difficultyName .. ")") or "",
                        formatReset(reset), progressPart))
                end
            end
        end
    end
end

C_Timer.NewTicker(PROACTIVE_POLL_SECONDS, function() ns.SafeCall("raidLockoutTracker", proactiveScan, nil) end)

SlashCmdList.SOPHIELOCKOUTSDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (lockouts debug):|r feature=%s GetNumSavedInstances=%s GetSavedInstanceInfo=%s GetSavedInstanceEncounterInfo=%s",
        tostring(ns.FeatureEnabled("professionCooldownReminder")), tostring(type(GetNumSavedInstances) == "function"),
        tostring(type(GetSavedInstanceInfo) == "function"), tostring(type(GetSavedInstanceEncounterInfo) == "function")))
    local s = store()
    local remindedCount = 0
    if s then for _ in pairs(s.remindedResetAt) do remindedCount = remindedCount + 1 end end
    print(string.format("  proactive reminder window: %dh | already nudged this reset for: %d instance(s)",
        PROACTIVE_WINDOW_SECONDS / 3600, remindedCount))
end
