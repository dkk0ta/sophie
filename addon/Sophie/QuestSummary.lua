local _, ns = ...

-- "If I accept a quest, Sophie would just summarize this quest for you" - deliberately explicit
-- about wanting PRACTICAL objectives (what to kill/collect/where to go/who to turn in to), no
-- lore, no reaction - a different, complementary feature from a future QuestLoreCommentary.lua,
-- not a replacement; both can run independently (each has its own toggle) if a double bubble per
-- quest feels like too much.
--
-- Skips the first scan's baseline (don't summarize every already-logged quest on login at once)
-- and tracks its OWN outstanding ask separately rather than relying only on a short-timeout shared
-- "anything pending" flag - a shorter re-fire interval than that shared flag's timeout could let
-- duplicate unanswered asks pile up otherwise.

local POLL_SECONDS = 5
local MAX_LOG_ENTRIES = 100
local MIN_SECONDS_BETWEEN_ASKS = 25

local seenQuestIds = {}
local haveBaseline = false
local lastAskAt = 0
local pendingSummaryAskAt
local lastAttempt = { title = nil, result = "none yet" }
local askedThisSession = 0

-- Reads the quest's real objectives straight from the quest log (already in memory from the
-- GetInfo scan above, no extra lookup needed) - without this, the AI session would only ever see
-- the bare title, with no data to work with, and would correctly refuse to guess. The whole point
-- of this feature is a PRACTICAL summary, and the practical steps are sitting right here in the
-- quest log, not behind a separate lookup call. Exposed on ns so NaturalLanguageCommand.lua can
-- reuse the exact same real-data read for a MANUAL free-text quest question, not just this file's
-- automatic on-accept scan.
local function formatObjectives(questID)
    if type(questID) ~= "number" then return nil end
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetQuestObjectives) ~= "function" then return nil end
    local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
    if not ok or type(objectives) ~= "table" then return nil end
    local lines = {}
    for _, objective in ipairs(objectives) do
        if type(objective) == "table" and type(objective.text) == "string" and objective.text ~= "" then
            lines[#lines + 1] = objective.text
        end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "; ")
end
ns.FormatQuestObjectives = formatObjectives

local function askAbout(title, questID)
    if type(title) ~= "string" or title == "" then return end
    if pendingSummaryAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingSummaryAskAt then
            pendingSummaryAskAt = nil
        else
            lastAttempt = { title = title, result = "skipped (my own last ask is still unanswered)" }
            return
        end
    end
    if GetTime() - lastAskAt < MIN_SECONDS_BETWEEN_ASKS then
        lastAttempt = { title = title, result = "skipped (cooldown)" }
        return
    end
    -- Deliberately does NOT check any shared "anything pending" flag here - a future
    -- QuestLoreCommentary.lua would fire on the exact same "quest accepted" trigger and is meant
    -- to coexist with this one (lore + practical summary). Each file's own pendingXAskAt tracking
    -- already stops it from duplicating ITSELF; both are routed through the shared automatic-ask
    -- QUEUE, so they take turns fairly instead of racing into the outbox together.
    local objectivesText = formatObjectives(questID)
    local prompt
    if objectivesText then
        prompt = string.format(
            'I just accepted the quest "%s". My quest log\'s real objectives for it are: %s. Using '
            .. 'ONLY that text (no lookup needed, you already have it), give me a quick PRACTICAL '
            .. 'summary for my speech bubble: what I actually need to do and roughly how many. Do NOT '
            .. 'add a turn-in NPC, level, elite/rarity status, faction, specific location, or HOW/WHERE '
            .. 'to obtain an item (e.g. which enemy drops it, whether it\'s a monster drop vs. a '
            .. 'gathered/vendor/quest-given item) unless that exact detail is literally present in the '
            .. 'objectives text above - if it is not there, leave it out rather than guessing or '
            .. 'inventing a plausible-sounding one, even a generic-sounding "defeat enemies that drop '
            .. 'it" guess. Skip lore and history entirely - just the practical steps, 1-2 short '
            .. 'sentences.', title, objectivesText)
    else
        -- the old wording here ("look it up by that quest ID if
        -- useful") invited a lookup this prompt has no actual data source for - there is no
        -- quest-ID-keyed database wired into this call at all, unlike DungeonLookup.lua's real
        -- structured data. The model took that as license to confidently INVENT specific
        -- objectives/NPCs/locations instead - confirmed live via bridge.log: "Cenarion Aid
        -- requires you to kill 10 adds in the Temple of Atal'Hakkar. Turn in the loot to the
        -- Cenarion Enclave near Ashenvale" - all fabricated, this server has no such quest data
        -- available to this prompt. Fixed: no more "look it up" invitation - explicitly tells it
        -- there is no real lookup available here, so an honest "I don't have the details yet" is
        -- the only acceptable answer, matching this project's "never guess, degrade honestly"
        -- posture everywhere else.
        prompt = string.format(
            'I just accepted the quest "%s" (quest ID %s) but my quest log has no objective text for '
            .. 'it yet, and you have NO other real data source for this quest\'s objectives, turn-in '
            .. 'NPC, or location - there is nothing to look up here. Give me a short, honest reaction '
            .. 'for my speech bubble that plainly says you don\'t have the practical details for this '
            .. 'one yet (the quest log hasn\'t populated them) - do NOT invent specific objectives, '
            .. 'kill/collect targets, NPC names, or locations, even plausible-sounding ones. 1-2 '
            .. 'short sentences.', title, tostring(questID))
    end
    lastAskAt = GetTime()
    pendingSummaryAskAt = lastAskAt
    lastAttempt = { title = title, result = "asked" }
    ns.EnqueueAutomaticAsk(prompt, function(ok, reason)
        if ok then
            askedThisSession = askedThisSession + 1
        else
            pendingSummaryAskAt = nil
            lastAttempt = { title = title, result = "failed: " .. tostring(reason) }
        end
    end)
end

local function scan()
    if not ns.FeatureEnabled("questSummary") then return end
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetNumQuestLogEntries) ~= "function" then return end
    local okCount, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okCount or type(numEntries) ~= "number" then return end
    local freshlyAccepted = {}
    for index = 1, math.min(numEntries, MAX_LOG_ENTRIES) do
        local okInfo, info = pcall(C_QuestLog.GetInfo, index)
        if okInfo and type(info) == "table" and not info.isHeader and type(info.questID) == "number" then
            if not seenQuestIds[info.questID] then
                seenQuestIds[info.questID] = true
                freshlyAccepted[#freshlyAccepted + 1] = { title = info.title, questID = info.questID }
            end
        end
    end
    if not haveBaseline then haveBaseline = true; return end
    for _, quest in ipairs(freshlyAccepted) do
        askAbout(quest.title, quest.questID)
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("questSummary", scan, nil) end)

ns.QuestSummaryAskedThisSession = function() return askedThisSession end -- exposed for a future SessionRecap.lua

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Quest summary: %s | last: %s (%s)",
            tostring(ns.FeatureEnabled("questSummary")), tostring(lastAttempt.title), lastAttempt.result)
    end)
end

-- Same diagnostic-first pattern as every other automatic feature's debug command in this addon -
-- fires silently by design, so a no-op is otherwise indistinguishable from "nothing new happened"
-- vs "something's actually broken".
SlashCmdList.SOPHIESUMMARYDEBUG = function()
    local seenCount = 0
    for _ in pairs(seenQuestIds) do seenCount = seenCount + 1 end
    print(string.format(
        "|cff66ccffSophie (summary debug):|r feature=%s haveBaseline=%s seenQuests=%d",
        tostring(ns.FeatureEnabled("questSummary")), tostring(haveBaseline), seenCount))
    print(string.format("  last attempt: %s - %s", tostring(lastAttempt.title), tostring(lastAttempt.result)))
    print(string.format("  own ask still unanswered?: %s", tostring(pendingSummaryAskAt ~= nil)))
end
