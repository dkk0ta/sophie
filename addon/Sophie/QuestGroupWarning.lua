local _, ns = ...

-- Mentions, once per quest, when something newly in your quest log looks like it wants a group -
-- purely a line in Sophie's speech bubble, no popup/confirmation dialog.
--
-- Detection: C_QuestLog.GetQuestTagInfo(questID).isElite - Blizzard's own documented flag, the
-- same one the default quest log UI uses to prefix a quest "[Elite]" - using Blizzard's own
-- existing-but-silent marker, not a custom heuristic.
--
-- Polls the quest log on a timer rather than hooking QUEST_ACCEPTED or any other event - same
-- "no new RegisterEvent" caution as every other passive feature in this addon.
--
-- seenQuestIds starts empty each session/reload, so the FIRST scan after a /reload treats every
-- already-logged elite quest as "new" once - you'll get one bubble per already-elite-tagged quest
-- already in your log on login/reload, then only genuinely new quests trigger it after that. This
-- is intentional (catch-up on reload), not a bug.

local POLL_SECONDS = 5
local MAX_LOG_ENTRIES = 100

local seenQuestIds = {}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Heads Up", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function checkQuest(questId, title)
    local okTag, tag = pcall(C_QuestLog.GetQuestTagInfo, questId)
    if okTag and type(tag) == "table" and tag.isElite then
        say((type(title) == "string" and title or "A quest") .. " looks like it might need a group.")
    end
end

local function scan()
    if not ns.FeatureEnabled("questSummary") then return end
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetNumQuestLogEntries) ~= "function"
        or type(C_QuestLog.GetQuestTagInfo) ~= "function" then return end
    local okCount, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okCount or type(numEntries) ~= "number" then return end
    for index = 1, math.min(numEntries, MAX_LOG_ENTRIES) do
        local okInfo, info = pcall(C_QuestLog.GetInfo, index)
        if okInfo and type(info) == "table" and not info.isHeader and type(info.questID) == "number" then
            if not seenQuestIds[info.questID] then
                seenQuestIds[info.questID] = true
                checkQuest(info.questID, info.title)
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("groupQuestWarning", scan, nil) end)
