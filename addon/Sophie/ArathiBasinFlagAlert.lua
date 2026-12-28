local _, ns = ...

-- "Could Sophie see if someone taps the flag in Arathi Basin" - specifically the MOMENT the
-- ~8-10 second capture channel STARTS (not when it finishes). Blizzard already announces this via
-- plain chat system messages, no combat log and no polling needed:
--   CHAT_MSG_BG_SYSTEM_HORDE  fires for any battleground system message naming the HORDE
--   CHAT_MSG_BG_SYSTEM_ALLIANCE fires for any system message naming the ALLIANCE
-- (warcraft.wiki.gg's own event page gives "The Alliance has taken the Blacksmith!" as the
-- literal example text for the completion message on CHAT_MSG_BG_SYSTEM_ALLIANCE.) The START
-- message uses the word "assaulted" instead of "taken" ("The Horde has assaulted the Gold Mine!"
-- - confirmed via the community "AB Call" addon's own documented match text, since Blizzard's
-- actual client string isn't published anywhere searchable verbatim) - this file only reacts to
-- that "assaulted" wording, never the "taken"/completion one, matching exactly what was asked for:
-- the start of the cap, not the result.
--
-- Scoped specifically to Arathi Basin (GetInstanceInfo()'s real zone name, same convention this
-- project already uses for other real-zone-name gates - see WorldPvpZoneFlavor.lua/
-- EnemyPlayerAlert.lua's neutral-hub-zone check) because other node-based battlegrounds (Eye of
-- the Storm, Battle for Gilneas, Deepwind Gorge) very likely use the same "has assaulted the X!"
-- phrasing for their own towers/bases - without this gate, this file could fire for the wrong
-- battleground entirely.
--
-- Zero-AI-call, event-driven (not polled): these are real Blizzard chat events, not combat log, so
-- none of DeathRecap.lua's ADDON_ACTION_FORBIDDEN history applies here.

local function isInArathiBasin()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    if not okInstance or not inInstance or instanceType ~= "pvp" then return false end
    local okInfo, name = pcall(GetInstanceInfo)
    return okInfo and name == "Arathi Basin"
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Arathi Basin", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Lenient on leading wording ("The Horde has assaulted..." vs any other lead-in) - only requires
-- the real distinguishing phrase "has assaulted the <node>!" to be present, same tolerant-match
-- style NpcWatch.lua/other text-driven features already use rather than anchoring the whole
-- message, which would break on any client-text variation this project hasn't seen yet.
-- CHAT_MSG_BG_SYSTEM_*'s message arg can come through secret-protected during tainted moments -
-- same crash class guarded in SophieRelay.lua's CHAT_MSG_RAID handler: type() still reports
-- "string" for a secret value, so a plain type() check lets one through and :match() throws.
local function parseAssault(message)
    if type(message) ~= "string" or (issecretvalue and issecretvalue(message)) then return nil end
    return message:match("has assaulted the (.-)!")
end

local lastAlertAt = {} -- node name -> GetTime(), basic spam guard against a duplicate chat line
local REPEAT_GUARD_SECONDS = 5

local function handleAssaultMessage(faction, message)
    if not ns.FeatureEnabled("pvpFlagAlert") then return end
    if not isInArathiBasin() then return end
    local node = parseAssault(message)
    if not node then return end
    local now = GetTime()
    if lastAlertAt[node] and (now - lastAlertAt[node]) < REPEAT_GUARD_SECONDS then return end
    lastAlertAt[node] = now
    say(string.format("%s is capping %s!", faction, node))
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_BG_SYSTEM_HORDE")
frame:RegisterEvent("CHAT_MSG_BG_SYSTEM_ALLIANCE")
frame:SetScript("OnEvent", function(self, event, message)
    if event == "CHAT_MSG_BG_SYSTEM_HORDE" then
        handleAssaultMessage("Horde", message)
    elseif event == "CHAT_MSG_BG_SYSTEM_ALLIANCE" then
        handleAssaultMessage("Alliance", message)
    end
end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Arathi Basin flag alert: %s | in Arathi Basin: %s",
            tostring(ns.FeatureEnabled("pvpFlagAlert")), tostring(isInArathiBasin()))
    end)
end

SlashCmdList.SOPHIEABFLAGDEBUG = function(message)
    if type(message) == "string" and message ~= "" then
        print(string.format("|cff66ccffSophie (AB flag debug):|r simulating Horde message: %q", message))
        handleAssaultMessage("Horde", message)
        return
    end
    print(string.format("|cff66ccffSophie (AB flag debug):|r feature=%s inArathiBasin=%s",
        tostring(ns.FeatureEnabled("pvpFlagAlert")), tostring(isInArathiBasin())))
end
