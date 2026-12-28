local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 28) - drafts a guild Message of
-- the Day. Same escalating-guardrail family as TradeChatAdvisor.lua: PUBLIC (guild-wide visible)
-- and not quietly retractable, so real guardrails apply - but unlike Trade chat, there's already a
-- hard permission gate (CanEditMOTD(), a real guild officer rank requirement) doing a lot of the
-- safety work, so this auto-applies like the trade ad rather than needing a separate staged-
-- confirm step.

local SEND_COOLDOWN = 300
local MAX_MESSAGE_LENGTH = 255

local lastSentAt = 0

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Guild", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Parses [[SOPHIE_MOTD text="X"]] out of a reply. Exposed for UI.lua's reply pipeline.
function ns.ExtractMotdMarker(text)
    if type(text) ~= "string" then return text, nil end
    local motdText = text:match('%[%[SOPHIE_MOTD text="([^"]*)"%]%]')
    if not motdText then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_MOTD.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, motdText
end

-- Called from UI.lua's reply pipeline - actually sets it.
function ns.ApplySophieMotd(motdText)
    if type(motdText) ~= "string" or motdText == "" then return end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        say("Held back - already changed the MOTD too recently.")
        return
    end
    local okCan, canEdit = pcall(CanEditMOTD)
    if not okCan or not canEdit then
        say("Can't set the guild MOTD - you don't have officer permission for that right now.")
        return
    end
    local text = motdText:sub(1, MAX_MESSAGE_LENGTH)
    local ok = pcall(GuildSetMOTD, text)
    if ok then
        lastSentAt = GetTime()
        say("Updated the guild MOTD: " .. text)
    else
        say("Couldn't update the MOTD - something went wrong.")
    end
end

local function requestMotd(input)
    if not ns.FeatureEnabled("guildMotdAdvisor") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophiemotd <what you want it to say>")
        return
    end
    local okCan, canEdit = pcall(CanEditMOTD)
    if not okCan or not canEdit then
        print("|cff66ccffSophie:|r you don't have permission to edit the guild MOTD right now.")
        return
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        print(string.format("|cff66ccffSophie:|r one MOTD change every %ds - wait a bit before the next one.", SEND_COOLDOWN))
        return
    end
    local prompt = string.format(
        'Write a short, real guild Message of the Day for: "%s". Sound like an actual officer '
        .. 'wrote it, not an ad-bot - brief and plain. Reply with ONLY this marker, nothing else: '
        .. '[[SOPHIE_MOTD text="THE MOTD TEXT"]]. The text must be 255 characters or fewer and '
        .. 'contain no line breaks.', request)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEMOTD1 = "/sophiemotd"
SlashCmdList.SOPHIEMOTD = function(input) pcall(requestMotd, input) end

SlashCmdList.SOPHIEMOTDDEBUG = function()
    local okCan, canEdit = pcall(CanEditMOTD)
    print(string.format("|cff66ccffSophie (MOTD debug):|r feature=%s canEditMotd=%s secondsSinceLastSend=%.0f (cooldown %ds)",
        tostring(ns.FeatureEnabled("guildMotdAdvisor")), tostring(okCan and canEdit), GetTime() - lastSentAt, SEND_COOLDOWN))
end
