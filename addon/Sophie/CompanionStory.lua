local _, ns = ...

-- Cross-session narrative chronicle - a normal addon has no memory of "last time" beyond whatever
-- SavedVariables counters it was built to track - it can show you a number, never tell you a STORY
-- with real callbacks.
--
-- Never claim the AI "keeps per-character memory files" and ask it to use them - qwenClient.js
-- sends one fixed system+user message per call with no history/memory attached at all, so that
-- framing would invite invented ("hallucinated") detail that sounds like a callback but isn't
-- real. Feeds the REAL structured facts this character actually has instead
-- (ns.FactSummaryText(), PlayerFactIndex.lua), and is honest when there's nothing stored yet,
-- instead of claiming a file that was never actually given to the model.
--
-- Manual command, not automatic - a "tell me our story" question only makes sense when asked.

local function story()
    if not ns.FeatureEnabled("companionStory") then return end
    local facts = type(ns.FactSummaryText) == "function" and ns.FactSummaryText()
    local factsClause = facts and (" Real facts I've tracked about this character so far: " .. facts .. ".")
        or " I don't have much tracked about this character yet."
    local prompt = "Tell me the story of our adventures together so far - a genuine narrative "
        .. "with real callbacks, not a dry log or a list." .. factsClause .. " Only use what's "
        .. "actually given above - if there isn't much real history yet, say so honestly rather "
        .. "than inventing detail. A short paragraph for my speech bubble."
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIESTORY1 = "/sophiestory"
SlashCmdList.SOPHIESTORY = function() pcall(story) end
