local _, ns = ...

-- AI-drafted trade chat ads ("Selling Leather for 4g", linking an enchant service). Full
-- auto-post, not draft-only review - but with real guardrails, since unlike every other feature
-- in this "AI writes real content" family (macro/keybind/petname - all private, all reversible),
-- a chat message is PUBLIC, visible to potentially hundreds of players, and not retractable once
-- sent:
--   - Manual command only - never ambient/automatic, never tied to any timer or proactive trigger.
--   - A real cooldown between sends (SEND_COOLDOWN) - trade-ad spam is both against most servers'
--     etiquette and risks Blizzard's own chat-spam throttle silently dropping it.
--   - Only ever targets a channel whose name contains "trade" - never general/world/say/yell.
--   - Reports clearly whether it actually sent or failed - never silently does nothing.

local SEND_COOLDOWN = 120
local MAX_MESSAGE_LENGTH = 255 -- real WoW chat message limit

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Trade", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local lastSentAt = 0

-- GetChannelList's shape (classic-style global, confirmed long-standing API): a flat varargs
-- list of index, "name", isInstance, repeated per joined channel.
local function tradeChannelIndex()
    local results = { pcall(GetChannelList) }
    if not results[1] then return nil end
    for i = 2, #results, 3 do
        local index, name = results[i], results[i + 1]
        if type(index) == "number" and type(name) == "string" and name:lower():find("trade", 1, true) then
            return index
        end
    end
    return nil
end

-- Parses [[SOPHIE_TRADEAD text="X"]] out of a reply. Exposed for UI.lua's reply pipeline.
function ns.ExtractTradeAdMarker(text)
    if type(text) ~= "string" then return text, nil end
    local adText = text:match('%[%[SOPHIE_TRADEAD text="([^"]*)"%]%]')
    if not adText then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_TRADEAD.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, adText
end

-- Called from UI.lua's reply pipeline - actually sends it.
function ns.PostSophieTradeAd(adText)
    if type(adText) ~= "string" or adText == "" then return end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        say("Held back - already sent a trade ad too recently.")
        return
    end
    local channelIndex = tradeChannelIndex()
    if not channelIndex then
        say("Couldn't post - you're not in a Trade channel right now.")
        return
    end
    local text = adText:sub(1, MAX_MESSAGE_LENGTH)
    local ok = pcall(SendChatMessage, text, "CHANNEL", nil, channelIndex)
    if ok then
        lastSentAt = GetTime()
        say("Posted to Trade: " .. text)
    else
        say("Couldn't post - something went wrong sending it.")
    end
end

local function requestTradeAd(input)
    if not ns.FeatureEnabled("tradeChatAdvisor") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophietrade <what you're selling, e.g. \"20 Linen Cloth, 2g\">")
        return
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        print(string.format("|cff66ccffSophie:|r one trade ad every %ds - wait a bit before the next one.", SEND_COOLDOWN))
        return
    end
    if not tradeChannelIndex() then
        print("|cff66ccffSophie:|r you're not in a Trade channel right now - usually automatic in a capital city.")
        return
    end
    local prompt = string.format(
        'Write a short, real trade-chat-style advertisement for: "%s". Sound like an actual '
        .. 'player, not an ad-bot - brief and plain, no excessive punctuation or caps. Reply '
        .. 'with ONLY this marker, nothing else: [[SOPHIE_TRADEAD text="THE AD TEXT"]]. The text '
        .. 'must be 255 characters or fewer and contain no line breaks.', request)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIETRADE1 = "/sophietrade"
SlashCmdList.SOPHIETRADE = function(input) pcall(requestTradeAd, input) end

-- /sophiedebug trade: confirms a Trade channel is actually joined and reachable before
-- trusting this - same diagnostic-first pattern as every other feature touching an uncertain live
-- state.
SlashCmdList.SOPHIETRADEDEBUG = function()
    local index = tradeChannelIndex()
    print(string.format("|cff66ccffSophie (trade debug):|r feature=%s tradeChannelIndex=%s secondsSinceLastSend=%.0f (cooldown %ds)",
        tostring(ns.FeatureEnabled("tradeChatAdvisor")), tostring(index), GetTime() - lastSentAt, SEND_COOLDOWN))
end
