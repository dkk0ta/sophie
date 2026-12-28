local _, ns = ...

-- If Player X has an item on the watchlist and their friend Player Y scans the AH, Sophie on
-- Player Y's client tells Player X's Sophie that the item is cheap.
--
-- Built entirely on top of SophieRelay.lua's generalized envelope API (ns.RelaySend/
-- ns.RelayRegisterHandler/ns.RelayRegisterCommand/ns.RelayMatchTrustedName) - no new transport, no
-- new trust list, reuses the exact same whisper+party/raid-fallback mechanism and trusted-contact
-- allowlist. Zero AI calls: this is real client-side math over real AH scan results, same
-- category of work AuctionDealFinder.lua already does.
--
-- Two-sided, both directions through the same /sophierelay command (no brand-new slash
-- command, per this project's standing "minimize new commands" rule):
--   /sophierelay watchah <trusted friend> <item name>   - ask a friend to watch for an item
--   /sophierelay auctionwatches                          - list both directions
-- The receiving side needs no command at all - any future AH scan that friend runs (slow or fast,
-- via AuctionScan.lua's own AddScanCompleteListener hook) is automatically checked against every
-- item anyone trusted has asked them to watch for, and a match relays a result back.
--
-- Honesty, same framing as AuctionDealFinder.lua: a match is "the cheapest currently listed price
-- right now," never a verified-underpriced/market-average bargain, since this project has no
-- historical price data to judge "cheap" against.

local NOTIFY_COOLDOWN_SECONDS = 30 * 60 -- don't re-ping the same friend about the same item more than once per 30 minutes

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: AH Watch", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.auctionFriendWatch = type(db.auctionFriendWatch) == "table" and db.auctionFriendWatch or {}
    local s = db.auctionFriendWatch
    -- myRequests[friendNameLower] = { displayName = "Jane Doe", items = { [itemNameLower] = itemDisplayName } }
    s.myRequests = type(s.myRequests) == "table" and s.myRequests or {}
    -- friendRequests[friendNameLower] = { displayName = "Jane Doe", items = { [itemNameLower] = { display=.., lastNotifiedAt=nil } } }
    s.friendRequests = type(s.friendRequests) == "table" and s.friendRequests or {}
    return s
end

local function formatMoney(copper)
    if type(copper) ~= "number" then return "an unknown price" end
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    if gold > 0 then return string.format("%dg%ds", gold, silver) end
    return string.format("%ds", silver)
end

-- "watchah <trusted friend> <item name>" - the friend must already be a trusted relay contact
-- (added via /sophierelay add) since this reuses that exact same allowlist, both for sending
-- and for which incoming requests are even looked at.
local function cmdWatchAh(rest)
    local friendName, itemName = ns.RelayMatchTrustedName(rest)
    itemName = type(itemName) == "string" and itemName:match("^%s*(.-)%s*$") or ""
    if not friendName or itemName == "" then
        say("usage: /sophierelay watchah <trusted friend> <item name> - add them first with /sophierelay add <name>")
        return
    end
    local s = store()
    if not s then return end
    local key = friendName:lower()
    s.myRequests[key] = s.myRequests[key] or { displayName = friendName, items = {} }
    s.myRequests[key].displayName = friendName
    s.myRequests[key].items[itemName:lower()] = itemName
    -- RelaySendAny, not RelaySend: a plain whisper can be silently blocked (e.g. a Free Trial
    -- account whispering a non-friend) with no detectable error, so this also broadcasts to the
    -- party/raid when grouped - see ns.RelaySendAny's own comment in SophieRelay.lua.
    local ok, reason = ns.RelaySendAny(friendName, "AHWATCH_REQ", itemName)
    if ok then
        say(string.format('Asked %s to let me know if "%s" shows up at the AH - no way to confirm they got it, same as any relay.', friendName, itemName))
    else
        say(string.format('Saved "%s" to ask %s, but the relay itself failed: %s', itemName, friendName, tostring(reason)))
    end
end

local function cmdAuctionWatches()
    local s = store()
    local lines = {}
    if s then
        for _, entry in pairs(s.myRequests) do
            local items = {}
            for _, display in pairs(entry.items) do items[#items + 1] = display end
            if #items > 0 then
                table.sort(items)
                lines[#lines + 1] = string.format("asked %s to watch for: %s", entry.displayName, table.concat(items, ", "))
            end
        end
        for _, entry in pairs(s.friendRequests) do
            local items = {}
            for _, itemData in pairs(entry.items) do items[#items + 1] = itemData.display end
            if #items > 0 then
                table.sort(items)
                lines[#lines + 1] = string.format("watching for %s: %s", entry.displayName, table.concat(items, ", "))
            end
        end
    end
    if #lines == 0 then
        print("|cff66ccffSophie:|r no auction-house friend watches yet - try /sophierelay watchah <friend> <item>.")
        return
    end
    table.sort(lines)
    print("|cff66ccffSophie:|r " .. table.concat(lines, " | "))
end

ns.RelayRegisterCommand("watchah", cmdWatchAh)
ns.RelayRegisterCommand("auctionwatches", cmdAuctionWatches)

-- Incoming request: a trusted friend wants to know when an item shows up at MY auction house.
ns.RelayRegisterHandler("AHWATCH_REQ", function(sender, itemName)
    itemName = type(itemName) == "string" and itemName:match("^%s*(.-)%s*$") or ""
    if itemName == "" then return end
    local s = store()
    if not s then return end
    local key = sender:lower()
    s.friendRequests[key] = s.friendRequests[key] or { displayName = sender, items = {} }
    s.friendRequests[key].displayName = sender
    s.friendRequests[key].items[itemName:lower()] = { display = itemName, lastNotifiedAt = nil }
    say(string.format('%s asked me to watch for "%s" at the AH - I\'ll let them know next time I scan.', sender, itemName))
end)

-- Incoming result: a trusted friend found something I asked them to watch for.
-- REAL BUG (caught before live-testing, found during the laptop's own review of the TYPE_SEP fix):
-- this used to join itemName and priceText with a bare "|". WoW's chat system treats "|" as its own
-- escape character (used for color codes/hyperlinks), and SendChatMessage rejects a "|" that isn't
-- followed by a recognized escape sequence - a real digit or letter right after "|" (as a gold/
-- silver amount always would be) is exactly that case. Switched to "~", which real WoW item names
-- and formatMoney()'s own output never contain.
ns.RelayRegisterHandler("AHWATCH_FOUND", function(sender, data)
    local itemName, priceText = (type(data) == "string" and data or ""):match("^(.-)~(.*)$")
    if not itemName or itemName == "" then return end
    say(string.format('%s found "%s" at the AH for about %s - worth a look, not a confirmed bargain.',
        sender, itemName, priceText ~= "" and priceText or "an unknown price"))
end)

-- Builds a lowercase-name -> real itemId index out of one scan's raw results, once per scan, so
-- checking N watched items against a scan with thousands of entries is O(results) + O(watched),
-- not O(results x watched) - same real-name-lookup cost AuctionDealFinder.lua's own summarize()
-- already pays once per scan, not duplicated per watched item here.
local function buildNameIndex(results)
    local index = {}
    for itemId, info in pairs(results) do
        if type(info) == "table" and type(info.lowestUnitPrice) == "number"
            and type(info.totalListings) == "number" and info.totalListings > 0 then
            local ok, name = pcall(ns.GetItemInfo, itemId)
            if ok and type(name) == "string" then
                index[name:lower()] = { name = name, unitPrice = info.lowestUnitPrice }
            end
        end
    end
    return index
end

-- a genuine match (Mining Pick, 12 real listings, confirmed moments
-- later via /sophiedebug ahwatch -> "FOUND in the persisted cache") never notified the
-- watching friend - no error, no toast, nothing. Live-diagnosed by checking the real
-- SavedVariables file directly: itemData.lastNotifiedAt was completely absent, which can only
-- happen if `found` was nil below - lastNotifiedAt is set UNCONDITIONALLY once a match is found,
-- before the relay send even runs, so this ruled out a RelaySendAny failure and pointed straight at
-- buildNameIndex() instead. Root cause: buildNameIndex() called ns.GetItemInfo(itemId)
-- synchronously right as the scan finished - a real, documented WoW client quirk is that
-- GetItemInfo returns nil for an item whose name isn't ALREADY cached client-side (the per-item
-- price check via SendSearchQuery/GetItemSearchResultInfo needs no name data at all, so a
-- never-looked-at item's name plausibly isn't cached yet at that exact moment), firing
-- GET_ITEM_INFO_RECEIVED asynchronously once the server actually answers - which is why the SAME
-- lookup succeeded later when the debug command happened to run after that. Fixed using this
-- project's own existing ns.AwaitItemInfo helper (BagItemCache.lua, already built for exactly this
-- race) instead of reinventing a retry: wait for every candidate item's real name to resolve (or a
-- real timeout) before matching at all, so a slow-to-cache name can no longer cause a silent miss.
local function checkFriendRequestsAgainstScan(results)
    if not ns.FeatureEnabled("sophieRelay") or not ns.FeatureEnabled("auctionFriendWatch") then return end
    local s = store()
    if not s or not next(s.friendRequests) then return end

    local itemIds = {}
    for itemId, info in pairs(results) do
        if type(info) == "table" and type(info.lowestUnitPrice) == "number"
            and type(info.totalListings) == "number" and info.totalListings > 0 then
            itemIds[#itemIds + 1] = itemId
        end
    end
    if #itemIds == 0 then return end

    ns.AwaitItemInfo(itemIds, function()
        local index = buildNameIndex(results)
        if not next(index) then return end
        local now = time()
        for _, entry in pairs(s.friendRequests) do
            for itemNameLower, itemData in pairs(entry.items) do
                local found = index[itemNameLower]
                if found and (not itemData.lastNotifiedAt or (now - itemData.lastNotifiedAt) >= NOTIFY_COOLDOWN_SECONDS) then
                    itemData.lastNotifiedAt = now
                    local ok = ns.RelaySendAny(entry.displayName, "AHWATCH_FOUND", found.name .. "~" .. formatMoney(found.unitPrice))
                    if ok then
                        say(string.format('Told %s that "%s" showed up at the AH.', entry.displayName, found.name))
                    end
                end
            end
        end
    end, 5)
end

if type(ns.AuctionScan) == "table" and type(ns.AuctionScan.AddScanCompleteListener) == "function" then
    ns.AuctionScan.AddScanCompleteListener(function(results)
        ns.SafeCall("auctionFriendWatch", checkFriendRequestsAgainstScan, nil, results)
    end)
end

-- a friend watch request was stored correctly and the scan completed
-- successfully, but the watching friend never got notified about a real, currently-listed item).
--
-- FIRST VERSION OF THIS DIAGNOSTIC WAS ITSELF WRONG (live test immediately after adding it): it
-- tried ns.GetItemInfo(itemName) - looking an item up BY NAME - to reverse-engineer the itemId, but
-- GetItemInfo-by-name only works for a name the client has ALREADY cached from a previous itemID/
-- link lookup; it is not a real client-side item name search. Every watched item reported "did not
-- resolve", which only proves this reverse lookup doesn't work - it says nothing about whether the
-- SCAN itself (which always works itemId -> name, like buildNameIndex above, never name -> itemId)
-- found the item. Fixed to walk the real persisted cache (SophieDB.auctionPrices, keyed by
-- itemId - the exact same table ns.AuctionScan.Cached reads from) the same direction buildNameIndex
-- does: itemId -> ns.GetItemInfo(itemId) -> name, so it can honestly answer "is this watched item
-- actually in the scan's own results," by name, not by a method that was never going to work.
local function describeWatchedItemCacheStatus()
    local s = store()
    if not s then return {} end
    local watchedNamesLower = {}
    for _, entry in pairs(s.friendRequests) do
        for _, itemData in pairs(entry.items) do watchedNamesLower[itemData.display:lower()] = itemData.display end
    end
    for _, entry in pairs(s.myRequests) do
        for _, display in pairs(entry.items) do watchedNamesLower[display:lower()] = display end
    end
    if not next(watchedNamesLower) then return {} end

    local db = _G.SophieDB
    local cache = type(db) == "table" and type(db.auctionPrices) == "table" and db.auctionPrices
    if not cache then return { "  no persisted auction cache exists yet - run a scan first." } end

    local lines = {}
    local cacheSize, matched = 0, {}
    for itemId, info in pairs(cache) do
        cacheSize = cacheSize + 1
        if type(info) == "table" then
            local okName, name = pcall(ns.GetItemInfo, itemId)
            if okName and type(name) == "string" then
                local watchedDisplay = watchedNamesLower[name:lower()]
                if watchedDisplay then
                    matched[watchedDisplay] = string.format('  "%s" (itemId %d): FOUND in the persisted cache - totalListings=%s lowestUnitPrice=%s scannedAt=%s',
                        watchedDisplay, itemId, tostring(info.totalListings), tostring(info.lowestUnitPrice), tostring(info.scannedAt))
                end
            end
        end
    end
    for _, display in pairs(watchedNamesLower) do
        table.insert(lines, matched[display] or string.format('  "%s": NOT in the persisted cache (%d items cached total) - the scan never recorded an entry for this item at all.', display, cacheSize))
    end
    return lines
end

-- NOT a standalone slash command: this handler is deliberately dispatcher-routed only, like most
-- *DEBUG handlers in this project - DebugDispatcher.lua's ns.DEBUG_NAMES already maps ahwatch ->
-- SOPHIEAUCTIONFRIENDWATCHDEBUG, so the real command is "/sophiedebug ahwatch", not a long-form
-- standalone command ("/sophieauctionfriendwatchdebug" would just hit WoW's own unknown-command
-- message). No SLASH_ global belongs here - adding one would duplicate the dispatcher and go
-- against this project's standing "minimize new commands" rule.
SlashCmdList.SOPHIEAUCTIONFRIENDWATCHDEBUG = function()
    cmdAuctionWatches()
    print(string.format("|cff66ccffSophie (AH friend watch debug):|r feature=%s", tostring(ns.FeatureEnabled("auctionFriendWatch"))))
    for _, line in ipairs(describeWatchedItemCacheStatus()) do print(line) end
end
