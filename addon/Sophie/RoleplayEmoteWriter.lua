local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 28) - writes a real /say or
-- /emote line in character for a described moment, the kind of improvised color only a genuine AI
-- could produce on demand. Unlike TradeChatAdvisor.lua's ad (mundane, low-stakes), this posts
-- PUBLIC text that reads as the PLAYER speaking/acting in character - closer in risk to
-- CompanionScript.lua's power level than TradeChatAdvisor's, so it gets the same guardrail
-- CompanionScript.lua uses: staged and shown in full, a separate /sophieemote confirm actually
-- sends it, /sophieemote cancel discards it. A pending emote expires sooner than a script
-- (EMOTE_CONFIRM_TIMEOUT, 2 min not 5) since a stale emote minutes after the moment it was written
-- for wouldn't fit anymore.

local EMOTE_CONFIRM_TIMEOUT = 120

local pendingEmote -- { kind = "say"/"emote", text = "..." }
local pendingAt = 0

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Emote", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Parses [[SOPHIE_EMOTE kind="say" text="X"]] (kind is "say" or "emote") out of a reply. Exposed
-- for UI.lua's reply pipeline.
function ns.ExtractEmoteMarker(text)
    if type(text) ~= "string" then return text, nil end
    local kind, body = text:match('%[%[SOPHIE_EMOTE kind="([^"]*)" text="([^"]*)"%]%]')
    if not kind then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_EMOTE.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, { kind = kind, text = body }
end

-- Called from UI.lua's reply pipeline - stages it, does NOT send it.
function ns.StageSophieEmote(emote)
    if type(emote) ~= "table" or type(emote.text) ~= "string" or emote.text == "" then return end
    if emote.kind ~= "say" and emote.kind ~= "emote" then emote.kind = "say" end
    pendingEmote, pendingAt = emote, GetTime()
    print(string.format("|cff66ccffSophie (pending /%s - review before sending):|r %s", emote.kind, emote.text))
    print("|cff66ccffSophie:|r type /sophieemote confirm to send this, or /sophieemote cancel to discard it.")
end

local function sendConfirmed()
    if not pendingEmote then
        print("|cff66ccffSophie:|r nothing pending - describe a moment first.")
        return
    end
    if GetTime() - pendingAt > EMOTE_CONFIRM_TIMEOUT then
        pendingEmote = nil
        print("|cff66ccffSophie:|r that pending emote expired - ask again if the moment still fits.")
        return
    end
    local emote = pendingEmote
    pendingEmote = nil
    local chatType = emote.kind == "emote" and "EMOTE" or "SAY"
    local ok = pcall(SendChatMessage, emote.text:sub(1, 255), chatType)
    if ok then say("Sent.") else say("Couldn't send that - something went wrong.") end
end

local function requestEmote(input)
    if not ns.FeatureEnabled("keybindAdvisor") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request:lower() == "confirm" then sendConfirmed(); return end
    if request:lower() == "cancel" then
        pendingEmote = nil
        print("|cff66ccffSophie:|r discarded.")
        return
    end
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophieemote <describe the moment, e.g. \"I just found a rare ore vein\">")
        return
    end
    local okRace, _, raceToken = pcall(UnitRace, "player")
    local okClass, _, classToken = pcall(UnitClass, "player")
    local prompt = string.format(
        'Write ONE short, in-character roleplay line for my %s %s for this moment: "%s". Pick '
        .. 'whichever fits better - a spoken line (/say) or a described action (/emote) - and '
        .. 'reply with ONLY this marker, nothing else: [[SOPHIE_EMOTE kind="say" text="THE LINE"]] '
        .. 'or [[SOPHIE_EMOTE kind="emote" text="THE ACTION"]]. For "emote" write it in third '
        .. "person as an action description (how WoW's own /emote text reads), not a spoken line. "
        .. "Keep it under 255 characters, no line breaks.",
        okRace and tostring(raceToken) or "character", okClass and tostring(classToken) or "", request)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEEMOTE1 = "/sophieemote"
SlashCmdList.SOPHIEEMOTE = function(input) pcall(requestEmote, input) end

SlashCmdList.SOPHIEEMOTEDEBUG = function()
    print(string.format("|cff66ccffSophie (emote debug):|r feature=%s pending=%s",
        tostring(ns.FeatureEnabled("keybindAdvisor")), tostring(pendingEmote ~= nil)))
end
