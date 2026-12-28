local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 33) - "hivemind" idea: "check if
-- the guild bank has item X because some other guild member went to the guild bank 10 minutes ago
-- and his Sophie scanned it." Two parts:
--   1. PASSIVE LOCAL SCAN (zero relay, works solo already): whenever you personally open the
--      guild bank and look at a tab, Sophie quietly records what's in the slots Blizzard's own UI
--      already queried for you.
--   2. CROSS-PLAYER QUERY (the actual hivemind part): asking "does the guild bank have X"
--      broadcasts a short query to the GUILD channel via WoW's own addon-message system. Any
--      online guildmate whose Sophie has a matching cached scan replies back via WHISPER. Guild-
--      wide broadcast (not allowlist-gated like SophieRelay.lua's personal relay) is appropriate
--      here specifically because guild bank contents are already guild-visible information.
--
-- GENUINELY UNVERIFIED: the exact guild bank API shape varies across client versions and this
-- server's own version is unconfirmed - run /sophiedebug guildbank next time the guild bank
-- is open to check what's there.
--
-- Same throwaway-by-design note as SophieRelay.lua: built on today's WoW-addon-message transport,
-- kept in its own file so it's easy to replace once Sophie has a real standalone backend.

local SCAN_PREFIX = "SOPHIEGBANK"
local MAX_SLOTS_PER_TAB = _G.MAX_GUILDBANK_SLOTS_PER_TAB or 98
local QUERY_LISTEN_SECONDS = 6
local FRESH_ENOUGH_SECONDS = 7200 -- 2 hours - older than this, still shown but flagged as stale
local REPLY_COOLDOWN_SECONDS = 30 -- per-sender; without this a repeated "Q:" broadcast is a free
                                   -- whisper-spam amplifier

local registered = false
local lastScannedTab
local lastRepliedTo = {} -- [senderName] = GetTime() of our last WHISPER reply to them
local nextQueryId = 0
local pendingQueries = {} -- [queryId] = { query = "...", replies = {} }

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.guildBankCache = type(db.guildBankCache) == "table" and db.guildBankCache or {}
    return db.guildBankCache
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Guild Bank", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function ensureRegistered()
    if registered then return true end
    if type(C_ChatInfo) ~= "table" or type(C_ChatInfo.RegisterAddonMessagePrefix) ~= "function" then return false end
    registered = pcall(C_ChatInfo.RegisterAddonMessagePrefix, SCAN_PREFIX) and true or false
    return registered
end

-- This server doesn't always use the standard 8-hex-digit color code - match the color segment
-- permissively instead of assuming a fixed hex format (same convention as
-- NaturalLanguageCommand.lua's own item-link extraction).
local function extractItemLink(text)
    return type(text) == "string" and text:match("(|c.-|Hitem:.-|h%[.-%]|h|r)") or nil
end

local function scanCurrentTab()
    if not ns.FeatureEnabled("guildBankScanner") then return end
    if type(_G.GuildBankFrame) ~= "table" or not _G.GuildBankFrame:IsShown() then lastScannedTab = nil; return end
    if type(GetCurrentGuildBankTab) ~= "function" or type(GetGuildBankItemLink) ~= "function" then return end
    local okTab, tab = pcall(GetCurrentGuildBankTab)
    if not okTab or type(tab) ~= "number" then return end
    if tab == lastScannedTab then return end -- already scanned this tab this viewing
    lastScannedTab = tab
    local cache = store()
    if not cache then return end
    local scannedCount = 0
    for slot = 1, MAX_SLOTS_PER_TAB do
        local okLink, link = pcall(GetGuildBankItemLink, tab, slot)
        if okLink and type(link) == "string" and link ~= "" then
            local okInfo, _, count = pcall(GetGuildBankItemInfo, tab, slot)
            local okName, name = pcall(ns.GetItemInfo, link)
            local key = (okName and type(name) == "string" and name ~= "") and name or link
            -- time(), not GetTime(): this cache is PERSISTED and explicitly meant to answer "how
            -- long ago was this scanned" across logins (the whole point of caching it at all) -
            -- GetTime() resets to ~0 on a real relog, which would make `GetTime() - scannedAt`
            -- go negative for anything scanned in a previous session, always reading as "fresh"
            -- (negative < FRESH_ENOUGH_SECONDS) no matter how old the data really is.
            cache[key] = { tab = tab, slot = slot, count = (okInfo and count) or 1, scannedAt = time() }
            scannedCount = scannedCount + 1
        end
    end
    if scannedCount > 0 then
        say(string.format("Noted %d item%s in guild bank tab %d.", scannedCount, scannedCount == 1 and "" or "s", tab))
    end
end

C_Timer.NewTicker(2, function() ns.SafeCall("guildBankScanner", scanCurrentTab, nil) end)

local function findLocal(query)
    local cache = store()
    if not cache then return nil, nil end
    local lowered = query:lower()
    for name, entry in pairs(cache) do
        if name:lower():find(lowered, 1, true) then return name, entry end
    end
    return nil, nil
end

local function formatHit(name, entry, source)
    local ago = time() - entry.scannedAt
    local staleNote = ago > FRESH_ENOUGH_SECONDS and " (a while ago, might be gone by now)" or ""
    return string.format("%s: %dx in tab %d slot %d - %s saw it %.0f min ago%s",
        name, entry.count or 1, entry.tab, entry.slot, source, ago / 60, staleNote)
end

-- CHAT_MSG_ADDON's args can come through secret-protected during tainted moments - same crash
-- class guarded in SophieRelay.lua's CHAT_MSG_RAID handler: type() still reports "string" for a
-- secret value, and even a plain `~=` comparison against one throws.
local function isUsableString(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value))
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:SetScript("OnEvent", function(_, _, prefix, text, channel, sender)
    if not isUsableString(prefix) or prefix ~= SCAN_PREFIX then return end
    if not isUsableString(text) then return end
    if not isUsableString(sender) then return end
    if not ns.FeatureEnabled("guildBankScanner") then return end
    if channel == "GUILD" and text:sub(1, 2) == "Q:" then
        local queryId, query = text:match("^Q:(%d+)|(.*)$")
        if not queryId then return end
        local now = GetTime()
        if lastRepliedTo[sender] and now - lastRepliedTo[sender] < REPLY_COOLDOWN_SECONDS then return end
        local name, entry = findLocal(query)
        if name and entry and ensureRegistered() then
            -- Name is the LAST field, unbounded to end-of-string, specifically so an item name
            -- containing "|" (WoW item links are full of them) can never break this parse - only
            -- numeric fields come before it.
            local reply = string.format("R:%s|%d|%d|%d|%s", queryId, entry.tab, entry.slot,
                math.floor(time() - entry.scannedAt), name)
            if pcall(C_ChatInfo.SendAddonMessage, SCAN_PREFIX, reply:sub(1, 200), "WHISPER", sender) then
                lastRepliedTo[sender] = now
            end
        end
    elseif channel == "WHISPER" and text:sub(1, 2) == "R:" then
        local queryId, tab, slot, agoSeconds, name = text:match("^R:(%d+)|(%d+)|(%d+)|(%d+)|(.*)$")
        local pending = queryId and pendingQueries[queryId]
        if pending and name then
            pending.replies[#pending.replies + 1] = {
                name = name, tab = tonumber(tab), slot = tonumber(slot),
                agoSeconds = tonumber(agoSeconds) or 0, from = sender,
            }
        end
    end
end)

-- Called from NaturalLanguageCommand.lua's passthrough ("does the guild bank have...", etc).
function ns.QueryGuildBank(input)
    local query = (type(input) == "string" and input or ""):match("^%s*(.-)%s*$")
    local link = extractItemLink(query)
    if link then
        local okName, linkedName = pcall(ns.GetItemInfo, link)
        if okName and type(linkedName) == "string" and linkedName ~= "" then query = linkedName end
    end
    if query == "" then
        print("|cff66ccffSophie:|r usage: /sophie does the guild bank have <item>")
        return
    end
    if not ns.FeatureEnabled("guildBankScanner") then
        print("|cff66ccffSophie:|r guild bank scanning is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    local localName, localEntry = findLocal(query)
    if localName then say(formatHit(localName, localEntry, "I"))
    else print(string.format("|cff66ccffSophie:|r I haven't personally seen \"%s\" in the guild bank - asking around.", query)) end
    if type(IsInGuild) ~= "function" or not IsInGuild() or not ensureRegistered() then return end
    nextQueryId = nextQueryId + 1
    local queryId = tostring(nextQueryId)
    pendingQueries[queryId] = { query = query, replies = {} }
    pcall(C_ChatInfo.SendAddonMessage, SCAN_PREFIX, ("Q:" .. queryId .. "|" .. query):sub(1, 200), "GUILD")
    C_Timer.After(QUERY_LISTEN_SECONDS, function()
        local pending = pendingQueries[queryId]
        pendingQueries[queryId] = nil
        if not pending then return end
        local replies = pending.replies
        if #replies == 0 then
            if not localName then say("Nobody in the guild has a recent scan of that either.") end
            return
        end
        for _, reply in ipairs(replies) do
            say(string.format("%s: tab %d slot %d - %s saw it %.0f min ago.",
                reply.name, reply.tab or 0, reply.slot or 0, reply.from, (reply.agoSeconds or 0) / 60))
        end
    end)
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local cache = store()
        local known = 0
        if cache then for _ in pairs(cache) do known = known + 1 end end
        return string.format("Guild bank scanner: %s | items cached locally: %d",
            tostring(ns.FeatureEnabled("guildBankScanner")), known)
    end)
end

SlashCmdList.SOPHIEGUILDBANKDEBUG = function()
    local cache = store()
    local known = 0
    if cache then for _ in pairs(cache) do known = known + 1 end end
    print(string.format(
        "|cff66ccffSophie (guild bank debug):|r feature=%s GetGuildBankItemLink=%s GetCurrentGuildBankTab=%s itemsCached=%d",
        tostring(ns.FeatureEnabled("guildBankScanner")), tostring(type(GetGuildBankItemLink) == "function"),
        tostring(type(GetCurrentGuildBankTab) == "function"), known))
end
