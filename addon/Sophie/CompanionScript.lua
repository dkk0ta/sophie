local _, ns = ...

-- Built with the guardrail: SHOW the AI-written script and require an explicit separate
-- confirmation before running it. Strictly more powerful than CompanionMacro.lua's trick (that one
-- only ever CREATES something for later manual use; this would RUN code immediately) - so it gets
-- a deliberate extra step the others don't: /sophierun <request> stages a script and prints it
-- in full, then /sophierun confirm actually runs it (or /sophierun cancel discards it). A
-- pending script expires on its own after CONFIRM_TIMEOUT so a forgotten one can't get run much
-- later out of context.
--
-- GENUINELY UNVERIFIED whether this works at all on this server: RunScript() is the real,
-- documented Blizzard global addons are meant to use for this (regular addon code is usually
-- barred from loadstring directly) - but whether this server's security/taint model treats
-- RunScript the same way as standard WoW is unknown, and a forbidden-action failure here would
-- look like every other ADDON_ACTION_FORBIDDEN incident this project has hit before.
-- /sophiedebug run reports whether RunScript even exists before ever trying it for real -
-- confirm that first.

local CONFIRM_TIMEOUT = 300 -- a pending script older than this is discarded, not run

local pendingScript
local pendingAt = 0

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Script", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Parses [[SOPHIE_SCRIPT]]...[[/SOPHIE_SCRIPT]] out of a reply. Exposed for UI.lua's reply
-- pipeline.
function ns.ExtractScriptMarker(text)
    if type(text) ~= "string" then return text, nil end
    local body = text:match('%[%[SOPHIE_SCRIPT%]%](.-)%[%[/SOPHIE_SCRIPT%]%]')
    if not body then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_SCRIPT%]%].-%[%[/SOPHIE_SCRIPT%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, body:gsub('^%s+', ''):gsub('%s+$', '')
end

-- Called from UI.lua's reply pipeline - stages it pending, does NOT run it.
function ns.StageSophieScript(body)
    if type(body) ~= "string" or body == "" then return end
    pendingScript, pendingAt = body, GetTime()
    print("|cff66ccffSophie (pending script - review before running):|r")
    print(body)
    print("|cff66ccffSophie:|r type /sophierun confirm to run this, or /sophierun cancel to discard it.")
end

local function runConfirmed()
    if not pendingScript then
        print("|cff66ccffSophie:|r nothing pending - ask for a script first.")
        return
    end
    if GetTime() - pendingAt > CONFIRM_TIMEOUT then
        pendingScript = nil
        print("|cff66ccffSophie:|r that pending script expired - ask again if you still want it.")
        return
    end
    if type(RunScript) ~= "function" then
        say("Can't run scripts on this client - RunScript isn't available.")
        pendingScript = nil
        return
    end
    local script = pendingScript
    pendingScript = nil
    local ok, err = pcall(RunScript, script)
    if ok then
        say("Ran it.")
    else
        say("That script failed to run: " .. tostring(err))
    end
end

local function requestScript(input)
    if not ns.FeatureEnabled("companionMacro") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request:lower() == "confirm" then runConfirmed(); return end
    if request:lower() == "cancel" then
        pendingScript = nil
        print("|cff66ccffSophie:|r discarded.")
        return
    end
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophierun <describe what you want it to do>")
        return
    end
    local prompt = string.format(
        'Write a real WoW Lua script for: "%s" - something a /script command could run. Reply '
        .. 'with ONLY this format, nothing else: the exact text [[SOPHIE_SCRIPT]] on its own '
        .. 'line, then the real Lua code, then on its own line the exact text '
        .. '[[/SOPHIE_SCRIPT]]. If this genuinely isn\'t possible or sensible as a script, say '
        .. 'so in plain text instead of using the marker.', request)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIERUN1 = "/sophierun"
SlashCmdList.SOPHIERUN = function(input) pcall(requestScript, input) end

-- Confirms RunScript actually exists on this client before ever trusting this for real - same
-- diagnostic-first pattern as every other unverified-API feature.
SlashCmdList.SOPHIERUNDEBUG = function()
    print(string.format("|cff66ccffSophie (run debug):|r feature=%s RunScript available=%s | pending script: %s",
        tostring(ns.FeatureEnabled("companionMacro")), tostring(type(RunScript) == "function"),
        tostring(pendingScript ~= nil)))
end
