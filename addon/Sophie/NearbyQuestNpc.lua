local _, ns = ...

-- Pings a toast when a nameplate-visible NPC is relevant to a quest in your log AND looks
-- important enough to be worth a heads-up. Scoped specifically to KILL objectives. Deliberately
-- not every kill-mob: farming "kill 10 boars" with 20 on screen would spam a ping per boar.
-- Either signal below is enough to call a target "important":
--   1. Blizzard's own UnitClassification tags it rare/rareelite/worldboss.
--   2. Blizzard's own UnitIsQuestBoss flag (added 4.0.1, used by Blizzard's own nameplate UI to
--      show a quest icon on designer-flagged "boss" targets, distinct from filler trash) - this is
--      making that existing-but-silent signal proactive, not inventing its own notion of
--      "important" from scratch.
-- An ordinary kill-quest mob (neither signal) is never pinged at all.
--
-- A third signal - "the objective needs very few of it (<=2), so it must be unique/boss-style" -
-- was tried and removed: a kill quest asking for only 1-2 of an entirely ordinary recurring forest
-- mob (several individuals around at once) pinged repeatedly - a low required count says nothing
-- about whether a mob is unique, only about how many the quest happens to need. Blizzard's own two
-- explicit markers above don't have that false-positive mode, since they're set per-NPC by the
-- quest designer, not inferred from the objective's count.
--
-- Built on confirmed APIs: C_QuestLog.IsUnitOnQuest(questId, unit), C_QuestLog.
-- GetQuestObjectives (type/numRequired/numFulfilled/finished fields), UnitClassification
-- (rare/rareelite/elite/worldboss/normal/trivial/minus), UnitIsQuestBoss. Polls on a timer rather
-- than a new RegisterEvent - no new event registration while this server's ADDON_ACTION_FORBIDDEN
-- risk on certain events stays undiagnosed.
--
-- Unit discovery: iterates the "nameplate1".."nameplateN" unit-token convention directly via
-- UnitExists(), NOT C_NamePlate.GetNamePlates()/.namePlateUnitToken. Found live: on this server,
-- GetNamePlates() returns the right plate count but every returned plate's .namePlateUnitToken
-- field came back non-string, so the unit-token gate silently rejected every nameplate - no error,
-- just nothing ever got past the first line of the per-plate check. The plain unit-ID convention
-- (pre-dates the 7.0.3 GetNamePlates() rework, still valid for UnitExists/UnitName/etc. on every
-- known client) sidesteps it entirely.
--
-- Scope note: friendly quest-giver nameplates are off by default for many players (an Interface
-- option, not guaranteed on), so this intentionally doesn't try to detect "talk to" NPCs via
-- nameplate scanning - that would silently never fire for players without that option enabled.
-- Hostile/neutral nameplates (what kill objectives need) are shown by default, no such gap.

local POLL_SECONDS = 3
local PING_COOLDOWN = 300 -- seconds; don't re-ping the same NPC while it's still around/respawns
local RARE_CLASSIFICATIONS = { rare = true, rareelite = true, worldboss = true }
local MAX_LOG_ENTRIES = 100
local MAX_NAMEPLATE_UNITS = 40

local function visibleNameplateUnits()
    local units = {}
    for index = 1, MAX_NAMEPLATE_UNITS do
        local unit = "nameplate" .. index
        local okExists, exists = pcall(UnitExists, unit)
        if okExists and exists then units[#units + 1] = unit end
    end
    return units
end

local lastPinged = {} -- guid -> GetTime() of last ping

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Nearby", message)
    else print("|cff66ccffSophie (nearby):|r " .. message) end
end

-- questId -> objectives array (C_QuestLog.GetQuestObjectives' raw return). Scans the WHOLE quest
-- log, not just watched/tracked quests - found live: a bounty-style quest-boss didn't ping because
-- it wasn't on the on-screen tracker at the time. A quest-boss target is worth flagging whether or
-- not the player bothered to pin it. C_QuestLog.GetNumQuestLogEntries's first return counts
-- headers too, so each entry is checked for isHeader before reading questID.
local function allQuestObjectives()
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetNumQuestLogEntries) ~= "function" then return {} end
    local okCount, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okCount or type(numEntries) ~= "number" then return {} end
    local quests = {}
    for index = 1, math.min(numEntries, MAX_LOG_ENTRIES) do
        local okInfo, info = pcall(C_QuestLog.GetInfo, index)
        if okInfo and type(info) == "table" and not info.isHeader and type(info.questID) == "number" then
            local okObjectives, raw = pcall(C_QuestLog.GetQuestObjectives, info.questID)
            if okObjectives and type(raw) == "table" then quests[info.questID] = raw end
        end
    end
    return quests
end

-- Fallback for when C_QuestLog.IsUnitOnQuest doesn't match - found live: a mob the player
-- confirmed was a real, current kill objective still came back onQuest=false for every nameplate
-- tested. Rather than trust that one API alone, also check whether the mob's own name appears in
-- an incomplete "monster" objective's text, which Blizzard already populates with wording like
-- "Mosshide Brute slain: 0/8" - a plain substring match (case-insensitive, tolerant of a trailing
-- plural "s") catches it independent of whatever IsUnitOnQuest is doing wrong on this server.
local function nameMatchesObjective(name, objective)
    if type(name) ~= "string" or type(objective) ~= "table" or type(objective.text) ~= "string" then
        return false
    end
    local lowerText, lowerName = objective.text:lower(), name:lower()
    if lowerText:find(lowerName, 1, true) then return true end
    if lowerName:sub(-1) ~= "s" and lowerText:find(lowerName .. "s", 1, true) then return true end
    return false
end

local function objectivesMatchUnit(questId, unit, name, objectives)
    local okOnQuest, onQuest = pcall(C_QuestLog.IsUnitOnQuest, questId, unit)
    if okOnQuest and onQuest then return true end
    if type(objectives) ~= "table" or type(name) ~= "string" then return false end
    for _, objective in ipairs(objectives) do
        if type(objective) == "table" and objective.type == "monster" and not objective.finished
            and nameMatchesObjective(name, objective) then
            return true
        end
    end
    return false
end

-- Reuses the same same-faction/ungrouped check other proximity-aware features use - if another
-- player who isn't in your group is also right next to the SAME rare/quest-boss target you're
-- pinging, that's a real, observable signal worth a one-line nudge, not a guess about what quest
-- they're actually on (no API exposes another player's quest log).
local function otherUngroupedPlayerNearby(myFaction, units)
    for _, otherUnit in ipairs(units) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, otherUnit)
        if okPlayer and isPlayer then
            local okFaction, faction = pcall(UnitFactionGroup, otherUnit)
            local okGroup, inGroup = pcall(UnitInParty, otherUnit)
            local okRaid, inRaid = pcall(UnitInRaid, otherUnit)
            if okFaction and faction == myFaction and not (okGroup and inGroup) and not (okRaid and inRaid) then
                return true
            end
        end
    end
    return false
end

local function checkUnit(unit, quests, units)
    local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
    if okPlayer and isPlayer then return end
    local okDead, dead = pcall(UnitIsDeadOrGhost, unit)
    if okDead and dead then return end
    local okGuid, guid = pcall(UnitGUID, unit)
    -- UnitGUID can return a "secret" string during tainted moments - using it as a table key needs
    -- to read its real content, which throws for a secret value.
    if not okGuid or type(guid) ~= "string" or (issecretvalue and issecretvalue(guid)) then return end
    local lastPing = lastPinged[guid]
    if lastPing and (GetTime() - lastPing) < PING_COOLDOWN then return end

    local okClass, classification = pcall(UnitClassification, unit)
    -- Using a secret classification as a table key, or a secret name in a concat/string.format,
    -- throws exactly like a secret GUID does (same crash class as everywhere else in this sweep).
    local isRare = okClass and type(classification) == "string"
        and not (issecretvalue and issecretvalue(classification)) and RARE_CLASSIFICATIONS[classification] == true
    local okBoss, isBoss = pcall(UnitIsQuestBoss, unit)
    isBoss = okBoss and isBoss == true
    local okName, name = pcall(UnitName, unit)
    name = (okName and type(name) == "string" and not (issecretvalue and issecretvalue(name))) and name or nil

    for questId, objectives in pairs(quests) do
        if objectivesMatchUnit(questId, unit, name, objectives) and (isRare or isBoss) then
            -- Shared with any future rare-spawn flavor-ping feature - both would scan the same
            -- nameplates for the same rare/boss classification, so without this the same mob could
            -- get pinged twice within moments by two different features.
            if name and (isRare and type(ns.WasRecentlyMentioned) == "function" and ns.WasRecentlyMentioned(guid)) then
                return
            end
            if name then
                lastPinged[guid] = GetTime()
                if isRare and type(ns.MarkMentioned) == "function" then ns.MarkMentioned(guid) end
                local okTitle, title = pcall(C_QuestLog.GetTitleForQuestID, questId)
                local label = (okTitle and type(title) == "string") and (' for "' .. title .. '"') or ""
                local tag = isBoss and " (quest boss)" or (isRare and " (rare)" or "")
                local okMyFaction, myFaction = pcall(UnitFactionGroup, "player")
                local groupHint = (okMyFaction and type(myFaction) == "string" and myFaction ~= ""
                    and otherUngroupedPlayerNearby(myFaction, units))
                    and " - another player's right here too, might be worth teaming up" or ""
                say(name .. tag .. " is nearby" .. label .. groupHint .. ".")
            end
            return
        end
    end
end

-- A free-text "what quests are nearby" AI question only ever sees quest LOG data over the bridge -
-- nameplate/proximity info (what this whole file already tracks) never reaches the AI at all, so
-- an honest answer from the AI alone would be correct but useless for what the player actually
-- wanted. This is purely local data; it needs a LOCAL on-demand report, not an AI round trip.
-- Deliberately reports EVERY quest-matching nameplate here, not just rare/boss - the passive ping
-- above filters to avoid spam on an unprompted push, but a player who explicitly asked wants the
-- full picture, not just the filtered highlights.
local function reportNearby()
    local units = visibleNameplateUnits()
    if #units == 0 then
        say("Nothing nearby right now - no nameplates visible.")
        return
    end
    local quests = allQuestObjectives()
    if not next(quests) then
        say("No quest objectives in your log to match against right now.")
        return
    end
    local found = {}
    for _, unit in ipairs(units) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        local okDead, dead = pcall(UnitIsDeadOrGhost, unit)
        if not (okPlayer and isPlayer) and not (okDead and dead) then
            local okName, name = pcall(UnitName, unit)
            name = (okName and type(name) == "string") and name or nil
            if name then
                for questId, objectives in pairs(quests) do
                    if objectivesMatchUnit(questId, unit, name, objectives) then
                        local okTitle, title = pcall(C_QuestLog.GetTitleForQuestID, questId)
                        local label = (okTitle and type(title) == "string") and title or nil
                        found[#found + 1] = label and (name .. ' ("' .. label .. '")') or name
                        break
                    end
                end
            end
        end
    end
    if #found == 0 then say("No current quest-kill targets visible right now.")
    else say("Nearby quest targets: " .. table.concat(found, ", ") .. ".") end
end
ns.ReportNearbyQuestTargets = reportNearby

local function scan()
    if not ns.FeatureEnabled("nearbyQuestNpc") then return end
    local units = visibleNameplateUnits()
    if #units == 0 then return end
    local quests = allQuestObjectives()
    if not next(quests) then return end
    for _, unit in ipairs(units) do
        checkUnit(unit, quests, units)
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("nearbyQuestNpc", scan, nil) end)

-- Dumps what the scan actually sees for every currently-visible nameplate - name, player/
-- classification/quest-boss flags, and which quest(s) C_QuestLog.IsUnitOnQuest matches it to,
-- regardless of the importance filter. Run it while standing next to the NPC in question.
local function debugDump()
    local units = visibleNameplateUnits()
    if #units == 0 then
        print("|cff66ccffSophie (nearby debug):|r No nameplates currently visible.")
        return
    end
    local quests = allQuestObjectives()
    local questCount = 0
    for _ in pairs(quests) do questCount = questCount + 1 end
    print(string.format("|cff66ccffSophie (nearby debug):|r feature=%s nameplates=%d questLogEntries=%d",
        tostring(ns.FeatureEnabled("nearbyQuestNpc")), #units, questCount))
    for _, unit in ipairs(units) do
        local okName, name = pcall(UnitName, unit)
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        local okClass, classification = pcall(UnitClassification, unit)
        local okBoss, isBoss = pcall(UnitIsQuestBoss, unit)
        local matchName = (okName and type(name) == "string" and not (issecretvalue and issecretvalue(name))) and name or nil
        local matches = {}
        for questId, objectives in pairs(quests) do
            local okOnQuest, onQuest = pcall(C_QuestLog.IsUnitOnQuest, questId, unit)
            local matchedByApi = okOnQuest and onQuest == true
            local matchedByText = not matchedByApi and objectivesMatchUnit(questId, unit, matchName, objectives)
            if matchedByApi or matchedByText then
                local okTitle, title = pcall(C_QuestLog.GetTitleForQuestID, questId)
                local via = matchedByApi and "[api]" or "[text]"
                matches[#matches + 1] = ((okTitle and type(title) == "string") and title or tostring(questId)) .. via
            end
        end
        print(string.format("  %s | player=%s class=%s questBoss=%s onQuest=%s",
            (okName and type(name) == "string" and not (issecretvalue and issecretvalue(name))) and name or "?",
            tostring(okPlayer and isPlayer == true),
            (okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification)))
                and classification or "?",
            tostring(okBoss and isBoss == true),
            #matches > 0 and table.concat(matches, ", ") or "none"))
    end
end

SlashCmdList.SOPHIENPCDEBUG = function()
    local ok, err = pcall(debugDump)
    -- A bare pcall() here would silently eat any Lua error, defeating the point of a debug
    -- command.
    if not ok then print("|cff66ccffSophie (nearby debug) ERROR:|r " .. tostring(err)) end
end
