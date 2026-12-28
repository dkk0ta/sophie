local _, ns = ...

-- "What do you think of me" - a normal addon can show a stat, never form and voice an actual
-- opinion. This feeds real tracked session data (session counters, SessionMood.lua's descriptor)
-- plus an explicit invitation to also draw on this character's persisted memory for the longer
-- view, and asks for an honest, reasoned take - a genuine relational judgment call grounded in
-- real numbers, not a canned compliment.
--
-- Manual command, not automatic - an opinion only makes sense when actually asked for.

local function getCount(fnName)
    local fn = ns[fnName]
    if type(fn) ~= "function" then return 0 end
    local ok, value = pcall(fn)
    return (ok and type(value) == "number") and value or 0
end

-- Never frame this as "also draw on anything you remember about me from this character's memory
-- files" - the model is never actually given any memory file to read (qwenClient.js sends one
-- fixed system+user message, nothing else), so that framing would invite it to invent
-- plausible-sounding but fabricated personal history instead of grounding its opinion in the real
-- numbers above. Feeds the model ns.FactSummaryText()'s REAL stored facts (PlayerFactIndex.lua)
-- when any exist, and is honest when there are none, instead of claiming an inaccessible file.
local function opinion()
    if not ns.FeatureEnabled("companionOpinion") then return end
    local mood = type(ns.SessionMoodDescriptor) == "function" and ns.SessionMoodDescriptor() or "an ordinary session"
    local facts = type(ns.FactSummaryText) == "function" and ns.FactSummaryText()
    local factsClause = facts and (" Real facts I've tracked about this character: " .. facts .. ".") or ""
    local prompt = string.format(
        'Give me your honest, reasoned opinion of how I play, based on real evidence - this '
        .. 'session alone: %d death%s, %d rare spawn%s found, %d new creature type%s met, %d '
        .. 'enemy player%s crossed paths with, %d achievement point%s gained, and it\'s been %s.%s '
        .. 'Be genuine, not a canned compliment - if something stands out as reckless, '
        .. 'cautious, or notably good, say so and why. Base this ONLY on the numbers/facts actually '
        .. 'given above, never on any assumed history. 2-4 short sentences for my speech bubble.',
        getCount("DeathsThisSession"), getCount("DeathsThisSession") == 1 and "" or "s",
        getCount("RareSpawnsThisSession"), getCount("RareSpawnsThisSession") == 1 and "" or "s",
        getCount("NewCreaturesThisSession"), getCount("NewCreaturesThisSession") == 1 and "" or "s",
        getCount("EnemyPlayersSeenThisSession"), getCount("EnemyPlayersSeenThisSession") == 1 and "" or "s",
        getCount("AchievementPointsGainedThisSession"), getCount("AchievementPointsGainedThisSession") == 1 and "" or "s",
        mood, factsClause)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEOPINION1 = "/sophieopinion"
SlashCmdList.SOPHIEOPINION = function() pcall(opinion) end
