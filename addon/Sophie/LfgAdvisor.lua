local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 28) - same pattern/guardrails as
-- TradeChatAdvisor.lua, an LFG-channel ad instead of a Trade-channel ad. Manual only, cooldown,
-- only ever targets a channel whose name looks like LookingForGroup/LFG, reports clearly whether
-- it actually sent.

local SEND_COOLDOWN = 120
local MAX_MESSAGE_LENGTH = 255

local lastSentAt = 0

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: LFG", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function lfgChannelIndex()
    local results = { pcall(GetChannelList) }
    if not results[1] then return nil end
    for i = 2, #results, 3 do
        local index, name = results[i], results[i + 1]
        if type(index) == "number" and type(name) == "string" then
            local lowered = name:lower()
            if lowered:find("lookingforgroup", 1, true) or lowered:find("lfg", 1, true) then
                return index
            end
        end
    end
    return nil
end

-- Parses [[SOPHIE_LFGAD text="X"]] out of a reply. Exposed for UI.lua's reply pipeline.
function ns.ExtractLfgAdMarker(text)
    if type(text) ~= "string" then return text, nil end
    local adText = text:match('%[%[SOPHIE_LFGAD text="([^"]*)"%]%]')
    if not adText then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_LFGAD.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, adText
end

-- Called from UI.lua's reply pipeline - actually sends it.
function ns.PostSophieLfgAd(adText)
    if type(adText) ~= "string" or adText == "" then return end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        say("Held back - already sent an LFG ad too recently.")
        return
    end
    local channelIndex = lfgChannelIndex()
    if not channelIndex then
        say("Couldn't post - you're not in a LookingForGroup channel right now.")
        return
    end
    local text = adText:sub(1, MAX_MESSAGE_LENGTH)
    local ok = pcall(SendChatMessage, text, "CHANNEL", nil, channelIndex)
    if ok then
        lastSentAt = GetTime()
        say("Posted to LFG: " .. text)
    else
        say("Couldn't post - something went wrong sending it.")
    end
end

local function requestLfgAd(input)
    if not ns.FeatureEnabled("lfgAdvisor") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophielfg <what you need, e.g. \"tank+heal for Deadmines\">")
        return
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        print(string.format("|cff66ccffSophie:|r one LFG ad every %ds - wait a bit before the next one.", SEND_COOLDOWN))
        return
    end
    if not lfgChannelIndex() then
        print("|cff66ccffSophie:|r you're not in a LookingForGroup channel right now.")
        return
    end
    local prompt = string.format(
        'Write a short, real LookingForGroup-channel-style ad for: "%s". Sound like an actual '
        .. 'player, not an ad-bot - brief and plain. Reply with ONLY this marker, nothing else: '
        .. '[[SOPHIE_LFGAD text="THE AD TEXT"]]. The text must be 255 characters or fewer and '
        .. 'contain no line breaks.', request)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIELFG1 = "/sophielfg"
SlashCmdList.SOPHIELFG = function(input) pcall(requestLfgAd, input) end

SlashCmdList.SOPHIELFGDEBUG = function()
    local index = lfgChannelIndex()
    print(string.format("|cff66ccffSophie (LFG debug):|r feature=%s lfgChannelIndex=%s secondsSinceLastSend=%.0f (cooldown %ds)",
        tostring(ns.FeatureEnabled("lfgAdvisor")), tostring(index), GetTime() - lastSentAt, SEND_COOLDOWN))
end
