local _, ns = ...

-- Player-facing controls for the per-character conversation history the bridge keeps
-- (bridge/src/history.js). The history itself lives bridge-side, not in WoW SavedVariables (see
-- history.js's own header), so there's no local table this file can read/clear directly - every
-- command here sends one exact, unmistakable control string through the normal ask pipeline
-- (ns.Ask, same single-flight transport as any other question) and main.js's handleHistoryControl
-- intercepts it BEFORE the LLM/grounding, so these are instant, free, and never themselves get
-- recorded as a real exchange in the history they're controlling.
--
-- The control strings below ("[[sophiehistory:show]]" etc.) are a closed, fixed set a real player
-- would never type by accident while asking Sophie something - main.js's HISTORY_CONTROL_RE only
-- ever matches these exact forms.

local function sendControl(command, confirmText)
    if not ns.FeatureEnabled("historyControl") then return end
    local ok, reason = ns.Ask("[[sophiehistory:" .. command .. "]]")
    if not ok and reason then
        print("|cff66ccffSophie:|r " .. tostring(reason))
    elseif confirmText then
        print("|cff66ccffSophie:|r " .. confirmText)
    end
end

SLASH_SOPHIEHISTORY1 = "/sophiehistory"
SlashCmdList.SOPHIEHISTORY = function(input)
    local sub = (input or ""):lower():match("^%s*(%S*)")
    if sub == "show" or sub == "" then
        sendControl("show")
    elseif sub == "clear" then
        sendControl("clear")
    elseif sub == "export" then
        sendControl("export")
    elseif sub == "off" then
        sendControl("off")
    elseif sub == "on" then
        sendControl("on")
    else
        print("|cff66ccffSophie:|r usage: /sophiehistory show|clear|export|off|on")
    end
end
