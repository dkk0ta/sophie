local _, ns = ...

-- After an AH scan (/sophiescan, AuctionScan.lua), which trade-good category is pricey right
-- now vs cheap, as a rough signal for which profession's materials are in demand. Standalone:
-- reads Sophie's own SophieDB.auctionPrices read-only, no other addon's SavedVariables. No
-- event hooks at all - just a function plus a slash command, so none of the
-- ADDON_ACTION_FORBIDDEN risk from registering game events applies here.
--
-- Categories come from GetItemInfo's own itemType/itemSubType strings - Blizzard's own live,
-- localized names (the same text every item tooltip already shows) - rather than a hardcoded
-- item-class/subclass ID table: the Trade Goods subclass IDs are listed inconsistently across
-- sources and expansions, so asking the client directly for the name it already displays avoids
-- guessing one wrong.

local MAX_STAMP = 2147483647
-- GetItemInfo's localized itemType string, read as the player's own client reports it - matching
-- only works on an English-locale client; a non-English client still shows every real price, just
-- without the category grouping.
local TRADE_GOODS_TYPE = "Trade Goods"

local function integer(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

local function cachedAuctionPrice(itemId)
    local db = _G.SophieDB
    local prices = type(db) == "table" and db.auctionPrices
    local entry = type(prices) == "table" and prices[itemId]
    if type(entry) ~= "table" then return nil end
    if not integer(entry.totalListings, 0, MAX_STAMP) or not integer(entry.scannedAt, 0, MAX_STAMP) then return nil end
    if entry.lowestUnitPrice ~= false and not integer(entry.lowestUnitPrice, 0, MAX_STAMP) then return nil end
    return entry
end

-- Best-effort only: a subtype not listed here still shows up in the ranking, just without a named
-- profession attached.
local PROFESSION_HINTS = {
    Cloth = "Tailoring", Leather = "Leatherworking (and Skinning supply)",
    ["Metal & Stone"] = "Blacksmithing/Engineering/Jewelcrafting (and Mining supply)",
    Herb = "Alchemy (and Herbalism supply)", Elemental = "Alchemy/Engineering/Blacksmithing",
    Enchanting = "Enchanting", Jewelcrafting = "Jewelcrafting",
    Meat = "Cooking (and Skinning/Hunting supply)", Cooking = "Cooking",
    Parts = "Engineering", Devices = "Engineering", Explosives = "Engineering",
}

local function formatMoney(copper)
    if type(copper) ~= "number" or copper <= 0 then return "0c" end
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%dg %ds %dc", gold, silver, bronze) end
    if silver > 0 then return string.format("%ds %dc", silver, bronze) end
    return string.format("%dc", bronze)
end

-- Every Trade Goods item currently in the cache with real listings, averaged by subtype ("Cloth",
-- "Leather", ...), ranked priciest first. minItems (default 2) guards against a single scanned
-- item skewing a "category". Exposed on ns so a future ProfessionAdvisor.lua can reuse the same
-- ranking rather than duplicating this scan.
function ns.MarketDemand(minItems)
    minItems = minItems or 2
    local db = _G.SophieDB
    local prices = type(db) == "table" and db.auctionPrices
    if type(prices) ~= "table" then return {} end
    local totals = {}
    for itemId in pairs(prices) do
        if integer(itemId, 1, MAX_STAMP) then
            local entry = cachedAuctionPrice(itemId)
            if entry and entry.totalListings > 0 and entry.lowestUnitPrice ~= false then
                local okInfo, _, _, _, _, _, itemType, itemSubType = pcall(ns.GetItemInfo, itemId)
                if okInfo and itemType == TRADE_GOODS_TYPE and type(itemSubType) == "string" and itemSubType ~= "" then
                    local bucket = totals[itemSubType] or { sum = 0, count = 0 }
                    bucket.sum, bucket.count = bucket.sum + entry.lowestUnitPrice, bucket.count + 1
                    totals[itemSubType] = bucket
                end
            end
        end
    end
    local ranked = {}
    for subType, bucket in pairs(totals) do
        if bucket.count >= minItems then
            ranked[#ranked + 1] = { subType = subType, average = math.floor(bucket.sum / bucket.count),
                count = bucket.count, hint = PROFESSION_HINTS[subType] }
        end
    end
    table.sort(ranked, function(left, right) return left.average > right.average end)
    return ranked
end

-- A small time series per category, sampled periodically below, so /sophiemarket can say "up
-- 30% since earlier" instead of only a single snapshot. Lazy on purpose - SophieDB isn't
-- assigned yet at the moment this file first loads (that happens later, at ADDON_LOADED).
local HISTORY_INTERVAL_SECONDS = 300
local MAX_SAMPLES = 20

local function history()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.marketHistory = type(db.marketHistory) == "table" and db.marketHistory or {}
    return db.marketHistory
end

local function snapshotHistory()
    if not ns.FeatureEnabled("auctionScan") then return end
    local store = history()
    if not store then return end
    for _, entry in ipairs(ns.MarketDemand()) do
        local series = store[entry.subType]
        if type(series) ~= "table" then series = {}; store[entry.subType] = series end
        series[#series + 1] = { at = time(), average = entry.average }
        while #series > MAX_SAMPLES do table.remove(series, 1) end
    end
end

C_Timer.NewTicker(HISTORY_INTERVAL_SECONDS, snapshotHistory)

-- Compares the current average against the oldest sample still on record for this category (up to
-- MAX_SAMPLES * HISTORY_INTERVAL_SECONDS back, a little under two hours by default).
local function trendNote(subType, current)
    local store = history()
    local series = store and store[subType]
    if type(series) ~= "table" or #series == 0 then return nil end
    local oldest = series[1]
    if type(oldest) ~= "table" or type(oldest.average) ~= "number" or type(oldest.at) ~= "number"
        or oldest.average <= 0 then return nil end
    local percent = math.floor(((current - oldest.average) / oldest.average) * 100)
    if percent == 0 then return nil end
    local hours = math.floor((time() - oldest.at) / 3600)
    local span = hours >= 1 and (hours .. "h") or "a bit"
    return string.format("%s%d%% vs %s ago", percent > 0 and "up " or "down ", math.abs(percent), span)
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Market", message)
    else print("|cff66ccffSophie (market):|r " .. message) end
end

local function describe(entry)
    local trend = trendNote(entry.subType, entry.average)
    return string.format("%s averaging %s/unit (%d items)%s%s", entry.subType, formatMoney(entry.average),
        entry.count, entry.hint and (" - " .. entry.hint .. " materials") or "", trend and (" [" .. trend .. "]") or "")
end

local function marketReport()
    if not ns.FeatureEnabled("auctionScan") then return end
    local ranked = ns.MarketDemand()
    if #ranked == 0 then
        say("Not enough scanned auction data yet - run /sophiescan at the auction house first.")
    elseif #ranked == 1 then
        say(describe(ranked[1]) .. " is the only category with enough data.")
    else
        say("Priciest right now: " .. describe(ranked[1]) .. ". Cheapest: " .. describe(ranked[#ranked]) .. ".")
    end
end

SLASH_SOPHIEMARKET1 = "/sophiemarket"
SlashCmdList.SOPHIEMARKET = function() pcall(marketReport) end
