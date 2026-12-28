local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 31) - diagnostic ONLY, not a real
-- feature: checks whether an opposing-faction CHAT_MSG_SAY/CHAT_MSG_YELL's raw text is still
-- readable at the DATA level, or already server-side scrambled into gibberish before it ever
-- reaches this client. This directly answers whether "translate Orcish into Common" is even
-- possible for any addon at all: if the server already replaced the real text with placeholder
-- characters before sending it, no amount of client-side cleverness can ever recover the original
-- message. Armed for a short window via /sophiedebug langcheck rather than always running.

local armedUntil = 0

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_SAY")
frame:RegisterEvent("CHAT_MSG_YELL")
-- tostring() throws on a secret value exactly like indexing one does (same crash class guarded
-- in SophieRelay.lua's CHAT_MSG_RAID handler) - gate each field first so a secret-protected
-- text/sender/language just prints as a placeholder instead of crashing this diagnostic.
local function safe(value)
    if value == nil then return "nil" end
    if issecretvalue and issecretvalue(value) then return "?(secret)" end
    return tostring(value)
end

frame:SetScript("OnEvent", function(_, event, text, sender, languageName)
    if GetTime() > armedUntil then return end
    print(string.format("|cff66ccffSophie (lang check):|r %s from %s (language=%s): %s",
        event, safe(sender), safe(languageName), safe(text)))
end)

SlashCmdList.SOPHIELANGCHECKDEBUG = function()
    armedUntil = GetTime() + 30
    print("|cff66ccffSophie:|r listening for the next 30s - get near an opposing-faction player "
        .. "saying/yelling something (or ask a friend to) and watch what prints here. If it "
        .. "reads as real words, the text is reaching this client; if it's already gibberish, "
        .. "it's server-scrambled and this idea is a dead end for any addon.")
end
