local _, ns = ...

-- "Mark an item, alert me when it drops" - no new slash command, routed entirely through
-- NaturalLanguageCommand.lua's passthrough pattern ("watch for X" / "stop watching X" / "my
-- watchlist") once that file is ported. Same bag-diff polling trick as LootAdvisor.lua uses
-- elsewhere (not a CHAT_MSG_LOOT event registration - this project avoids new combat/loot event
-- registration after past ADDON_ACTION_FORBIDDEN trouble).

local POLL_SECONDS = 2

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.itemWatchlist = type(db.itemWatchlist) == "table" and db.itemWatchlist or {}
    db.itemWatchlist.items = type(db.itemWatchlist.items) == "table" and db.itemWatchlist.items or {}
    return db.itemWatchlist
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Watchlist", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Exposed on ns so NaturalLanguageCommand.lua's passthrough entries can call these directly, once
-- that file is ported.
function ns.AddItemWatch(name)
    name = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
    if name == "" then say("Watch for what, exactly?"); return end
    local s = store()
    if not s then return end
    s.items[name:lower()] = name
    say(string.format('Watching for "%s" - I\'ll say something when it lands in your bags.', name))
end

function ns.RemoveItemWatch(name)
    name = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
    local s = store()
    if not s then return end
    if name == "" then
        s.items = {}
        say("Cleared the whole watchlist.")
        return
    end
    if s.items[name:lower()] then
        s.items[name:lower()] = nil
        say(string.format('Stopped watching for "%s".', name))
    else
        say(string.format('"%s" wasn\'t on the watchlist.', name))
    end
end

function ns.ListItemWatch()
    local s = store()
    local names = {}
    if s then for _, display in pairs(s.items) do names[#names + 1] = display end end
    if #names == 0 then
        print("|cff66ccffSophie:|r watchlist is empty - say \"watch for <item>\" to add one.")
        return
    end
    print("|cff66ccffSophie:|r watching for: " .. table.concat(names, ", "))
end

-- Tracks total stack COUNT per itemId (not plain presence) and fires on any increase - covers the
-- case where you already own at least one of the watched item before setting the watch (a plain
-- presence check would never fire again for an itemId already "known" from the first poll).
local function currentBagItemCounts()
    local counts = {}
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    local getItemInfo = (C_Container and C_Container.GetContainerItemInfo) or GetContainerItemInfo
    if type(getNumSlots) ~= "function" or type(getItemId) ~= "function" then return counts end
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okId, itemId = pcall(getItemId, bag, slot)
                if okId and type(itemId) == "number" then
                    local stackCount = 1
                    if type(getItemInfo) == "function" then
                        -- modern C_Container.GetContainerItemInfo returns one info table
                        -- (info.stackCount); the legacy global returns a positional list whose
                        -- 2nd value is the stack count - pcall catches either shape here.
                        local okInfo, info, legacyCount = pcall(getItemInfo, bag, slot)
                        if okInfo then
                            if type(info) == "table" and type(info.stackCount) == "number" then
                                stackCount = info.stackCount
                            elseif type(legacyCount) == "number" then
                                stackCount = legacyCount
                            end
                        end
                    end
                    counts[itemId] = (counts[itemId] or 0) + stackCount
                end
            end
        end
    end
    return counts
end

-- nil until the first poll establishes a baseline - whatever is already in your bags when this
-- loads/reloads never falsely reports as "just dropped".
local knownItemCounts

local function checkBags()
    if not ns.FeatureEnabled("itemWatchlist") then knownItemCounts = nil; return end
    local s = store()
    if not s or not next(s.items) then knownItemCounts = nil; return end
    local current = currentBagItemCounts()
    if knownItemCounts then
        local increased = {}
        for itemId, count in pairs(current) do
            if count > (knownItemCounts[itemId] or 0) then increased[#increased + 1] = itemId end
        end
        -- A freshly-crafted/looted item's name can be uncached for a tick (ns.GetItemInfo returns
        -- nil the instant it first appears) - ns.AwaitItemInfo (BagItemCache.lua) waits for the
        -- real data instead of silently giving up forever.
        if #increased > 0 and type(ns.AwaitItemInfo) == "function" then
            ns.AwaitItemInfo(increased, function()
                for _, itemId in ipairs(increased) do
                    local okInfo, name = pcall(ns.GetItemInfo, itemId)
                    if okInfo and type(name) == "string" then
                        local display = s.items[name:lower()]
                        if display then say(string.format('"%s" just landed in your bags.', display)) end
                    end
                end
            end)
        end
    end
    knownItemCounts = current
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("itemWatchlist", checkBags, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        local count = 0
        if s then for _ in pairs(s.items) do count = count + 1 end end
        return string.format("Item watchlist: %s | watching: %d item(s)",
            tostring(ns.FeatureEnabled("itemWatchlist")), count)
    end)
end

-- "/sophiedebug watchlist" (via DebugDispatcher.lua) - "/sophiedebug watchlist list"
-- doubles as the actual recall command, same diagnostic-first shape as every other debug entry.
SlashCmdList.SOPHIEWATCHLISTDEBUG = function(msg)
    if msg == "list" then ns.ListItemWatch(); return end
    print(string.format("|cff66ccffSophie (watchlist debug):|r feature=%s (run '/sophiedebug watchlist list' to see tracked items)",
        tostring(ns.FeatureEnabled("itemWatchlist"))))
end
