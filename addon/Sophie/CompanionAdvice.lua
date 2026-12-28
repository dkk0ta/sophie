local _, ns = ...

-- Hands the AI a genuinely holistic snapshot (level, zone, your ACTUAL current quest log, how the
-- session's gone) and asks for a real judgment call - "what should I actually do next."
--
-- Manual command, not automatic/polled - a holistic "what should I do" question only makes sense
-- when asked, not on a timer, and keeping it manual adds zero backlog risk on top of everything
-- else already competing for the AI. Same immediate-send convention as every other manual command
-- here: goes straight through, just marks itself sent, no pending-ask gating.

local MAX_LOG_ENTRIES = 100
local MAX_QUESTS_LISTED = 10

local function currentQuestTitles()
    local titles = {}
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetNumQuestLogEntries) ~= "function" then return titles end
    local okCount, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okCount or type(numEntries) ~= "number" then return titles end
    for index = 1, math.min(numEntries, MAX_LOG_ENTRIES) do
        local okInfo, info = pcall(C_QuestLog.GetInfo, index)
        if okInfo and type(info) == "table" and not info.isHeader and type(info.title) == "string" then
            titles[#titles + 1] = info.title
            if #titles >= MAX_QUESTS_LISTED then break end
        end
    end
    return titles
end

local function advice()
    if not ns.FeatureEnabled("companionAdvice") then return end
    local okZone, zone = pcall(GetZoneText)
    local okLevel, level = pcall(UnitLevel, "player")
    local mood = type(ns.SessionMoodDescriptor) == "function" and ns.SessionMoodDescriptor() or "an ordinary session"
    local quests = currentQuestTitles()
    local questPart = #quests > 0 and table.concat(quests, "; ") or "nothing logged right now"
    local prompt = string.format(
        'Given everything you know about me right now - level %s, in "%s", currently working on: '
        .. '%s, and the session has been %s - what should I actually focus on doing next, and '
        .. 'why? Be practical and specific, not generic advice. 2-4 short sentences for my speech '
        .. 'bubble.', okLevel and tostring(level) or "?",
        (okZone and type(zone) == "string" and zone ~= "") and zone or "the field", questPart, mood)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEADVICE1 = "/sophieadvice"
SlashCmdList.SOPHIEADVICE = function() pcall(advice) end
