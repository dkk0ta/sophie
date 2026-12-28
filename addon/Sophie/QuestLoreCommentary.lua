local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 32) - reacts to the SPECIFIC
-- content of a quest you just accepted with a genuine lore fact/reaction, instead of a canned
-- string. Needs a live AI turn - there's no local data file of WoW lore to pattern-match against,
-- and that's the point.
--
-- Detection re-uses the whole-quest-log scan pattern shared with QuestGroupWarning.lua - fires for
-- anything accepted, tracked or not - but does NOT treat the first scan after a /reload as "new
-- everything": the first scan only builds the baseline; only quests accepted AFTER that baseline
-- exists count as new (a real bridge round-trip, unlike a canned local string, so firing once per
-- already-logged quest on login would queue up one AI call per quest already in the log).
--
-- Reacts immediately with a short local line the instant the ask goes out ("react now, elaborate
-- later") - the real lore follows later via the normal reply pipeline, which can take a while
-- under a backlog.

local QUEST_REACTION_LINES = {
    "Ooh, \"%s\" - let me think on that.",
    "\"%s\", huh. Give me a second.",
    "Accepted \"%s\" - thinking...",
    "\"%s\" - interesting. One moment.",
}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Quest", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local POLL_SECONDS = 5
local MAX_LOG_ENTRIES = 100
-- Flavor, not a log - if several quests get accepted in one quick burst (a hub handing out a
-- chain), only comment on the first and skip the rest rather than queuing several AI asks back
-- to back for quests the player has likely already moved past by the time they'd all answer.
local MIN_SECONDS_BETWEEN_ASKS = 25

local seenQuestIds = {}
local haveBaseline = false
local lastAskAt = 0
-- Visible state for the debug command - this fires silently (by design), which means a failure
-- would ALSO be silent with no way to tell "nothing happened because nothing new was accepted"
-- apart from "nothing happened because it's broken".
local lastAttempt = { title = nil, result = "none yet" }
-- When THIS file's own last ask was sent, cleared only once a reply has genuinely arrived since
-- then - ns.IsReplyPending()'s own timeout is shorter than this file's own cooldown-plus-whenever-
-- the-next-quest-comes cadence can span, so it was never reliably catching "my own prior ask never
-- got answered" on the original build - tracked separately here for the same reason.
local pendingLoreAskAt
local askedThisSession = 0

local function askAbout(title)
    if type(title) ~= "string" or title == "" then return end
    if pendingLoreAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingLoreAskAt then
            pendingLoreAskAt = nil
        else
            lastAttempt = { title = title, result = "skipped (my own last ask is still unanswered)" }
            return
        end
    end
    if GetTime() - lastAskAt < MIN_SECONDS_BETWEEN_ASKS then
        lastAttempt = { title = title, result = "skipped (cooldown)" }
        return
    end
    -- Deliberately does NOT check ns.IsReplyPending() here - this file and QuestSummary.lua both
    -- fire on the exact same "quest accepted" trigger and are meant to coexist (lore + practical
    -- summary); each file's own pending-ask tracking already stops EITHER from duplicating
    -- ITSELF, they just don't block each other directly. Both go through the shared automatic-ask
    -- queue, so in practice they still end up answered one after the other (fairly, FIFO).
    local okZone, zone = pcall(GetZoneText)
    local suffix = (okZone and type(zone) == "string" and zone ~= "") and (" in " .. zone) or ""
    -- A real, hand-verified "this quest follows X" fact (NpcLoreData.lua's quest-chain research)
    -- beats asking the model to guess "if you know this starts a longer chain" - when one exists,
    -- it's handed to the model directly as a confirmed fact rather than left to recall.
    local priorQuest = type(ns.PreviousQuestInChain) == "function" and ns.PreviousQuestInChain(title)
    -- Asking the model to guess "if you know this starts a longer chain, mention roughly how
    -- long" for any quest without curated chain data is the exact specific-claim invitation
    -- already proven unreliable in CompanionReactions.lua's own fact-ask (see that file's
    -- header). With no verified chain data, this prompt asks for nothing about chain length at
    -- all, same "nothing to invent" posture.
    local chainClause = priorQuest and string.format(
        ' This quest is confirmed to follow directly after "%s" in its quest chain - '
        .. 'mention that real fact naturally.', priorQuest) or ''
    -- An honesty-wording-only instruction (e.g. "no Wrath of the Lich King/later content") is not
    -- reliable enough on its own to stop a fabricated lore answer - a quest with no curated lore
    -- data can still get an answer inventing a specific-sounding connection to later-expansion
    -- content, directly violating that same prompt line. Same root-cause fix as
    -- CompanionReactions.lua's sibling creature-sighting ask and ZoneHistoryRecap.lua: stop
    -- inviting ANY specific lore fact when there's no curated data to ground on - nothing left to
    -- invent. `priorQuest` (a real, hand-verified fact from NpcLoreData.lua) is still the one
    -- exception that's safe to mention, since it's handed to the model directly, never guessed.
    local prompt = string.format(
        'I just accepted the quest "%s"%s. Give a brief, warm 1-2 sentence reaction to having '
        .. 'accepted it - react to the ACT of taking on this quest, not its story. Do NOT state '
        .. 'any specific lore fact, plot detail, villain, faction, or storyline about it (even '
        .. 'one you think you recognize) - you have no verified source for what this quest is '
        .. 'actually about beyond its name, and this is vanilla/Classic-era WoW ONLY (no Outland, '
        .. 'Burning Crusade, Wrath of the Lich King, or any later-expansion content or retcons).%s',
        title, suffix, chainClause)
    lastAskAt = GetTime()
    pendingLoreAskAt = lastAskAt
    lastAttempt = { title = title, result = "asked" }
    local line = QUEST_REACTION_LINES[math.random(#QUEST_REACTION_LINES)]
    say(string.format(line, title))
    ns.EnqueueAutomaticAsk(prompt, function(ok, reason)
        if ok then
            askedThisSession = askedThisSession + 1
        else
            pendingLoreAskAt = nil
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
                freshlyAccepted[#freshlyAccepted + 1] = info.title
            end
        end
    end
    if not haveBaseline then haveBaseline = true; return end
    for _, title in ipairs(freshlyAccepted) do
        askAbout(title)
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("questLoreCommentary", scan, nil) end)

ns.QuestLoreAskedThisSession = function() return askedThisSession end -- exposed for SessionRecap.lua

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Quest lore: %s | last: %s (%s)",
            tostring(ns.FeatureEnabled("questSummary")), tostring(lastAttempt.title), lastAttempt.result)
    end)
end

SlashCmdList.SOPHIELOREDEBUG = function()
    local seenCount = 0
    for _ in pairs(seenQuestIds) do seenCount = seenCount + 1 end
    print(string.format(
        "|cff66ccffSophie (lore debug):|r feature=%s haveBaseline=%s seenQuests=%d",
        tostring(ns.FeatureEnabled("questSummary")), tostring(haveBaseline), seenCount))
    print(string.format("  last attempt: %s - %s", tostring(lastAttempt.title), tostring(lastAttempt.result)))
    print(string.format("  seconds since last successful ask: %.0f (cooldown is %d)",
        GetTime() - lastAskAt, MIN_SECONDS_BETWEEN_ASKS))
    print(string.format("  reply pending (any source)?: %s",
        tostring(type(ns.IsReplyPending) == "function" and ns.IsReplyPending())))
    print(string.format("  own ask still unanswered?: %s", tostring(pendingLoreAskAt ~= nil)))
end
