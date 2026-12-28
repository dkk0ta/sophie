local _, ns = ...

-- Sophie's own session diary - a short entry written from HER perspective, not a stat recap and
-- not a dry log. Explicitly a diary in Sophie's own voice, about today.
--
-- Never frame this as "use this character's memory files for real detail" - qwenClient.js never
-- attaches any memory/history to the request, so that framing would only invite invented detail
-- dressed up as real recall. Feeds the real structured facts this character actually has instead
-- (ns.FactSummaryText(), PlayerFactIndex.lua).
--
-- Manual command - a diary entry only makes sense when actually asked for.

local function diary()
    if not ns.FeatureEnabled("companionDiary") then return end
    local mood = type(ns.SessionMoodDescriptor) == "function" and ns.SessionMoodDescriptor() or "an ordinary session"
    local facts = type(ns.FactSummaryText) == "function" and ns.FactSummaryText()
    local factsClause = facts and (" Real facts I've tracked about this character: " .. facts .. ".") or ""
    local prompt = string.format(
        'Write a short diary entry from YOUR OWN perspective (Sophie\'s), about today\'s session '
        .. 'with me - genuine voice, like you\'re actually reflecting on your day, not a report '
        .. 'to me. It\'s been %s.%s Only use what\'s actually given here, don\'t invent detail. '
        .. 'A short paragraph.', mood, factsClause)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEDIARY1 = "/sophiediary"
SlashCmdList.SOPHIEDIARY = function() pcall(diary) end
