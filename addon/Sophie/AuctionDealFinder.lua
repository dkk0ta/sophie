local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 29) - a natural-language entry
-- point for AuctionScan.lua's own bulk scanning engine. Pure client-side Lua here, no AI turn
-- needed: comparing a listed price to another listed price is real math on real game data, the
-- same category of work GearGapAdvisor/LootAdvisor already do locally.
--
-- One real adaptation while porting: the original called witchcraft:RunAuctionScan(onDone) -
-- Witchcraft's own scan engine. This build's own AuctionScan.lua (ported earlier) exposes the
-- equivalent as ns.AuctionScan.Scan(onDone, onProgress) - same callback shape, this build's own
-- transport, no Witchcraft coupling.
--
-- "Find deals" is deliberately honest about what it actually is: the cheapest currently-listed
-- items by unit price, the same ordering Blizzard's own "browse all" button already returns - NOT
-- a verified-underpriced/market-average detector. This project has no historical price data to
-- judge "underpriced" against, so it never claims one; framed to the player as "worth a look,"
-- never as a confirmed bargain.
--
-- "Check specific items"/"search by name" both reuse the exact same scan - a name filter just
-- narrows the reported results to names containing the player's own words.

local MAX_LISTED = 8

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Auction Scan", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function auctionHouseOpen()
    return type(AuctionHouseFrame) == "table" and type(AuctionHouseFrame.IsShown) == "function" and AuctionHouseFrame:IsShown()
end

local function formatMoney(copper)
    if type(copper) ~= "number" then return "?" end
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    if gold > 0 then return string.format("%dg%ds", gold, silver) end
    return string.format("%ds", silver)
end

-- Builds a sorted-by-price list of { name, unitPrice, listings } from the engine's raw
-- itemId -> {lowestUnitPrice, quantityAtLowest, totalListings, scannedAt} results, optionally
-- restricted to names containing nameFilter (plain substring, case-insensitive).
local function summarize(results, nameFilter)
    local rows = {}
    for itemId, info in pairs(results) do
        if type(info) == "table" and type(info.lowestUnitPrice) == "number"
            and type(info.totalListings) == "number" and info.totalListings > 0 then
            local okInfo, name = pcall(ns.GetItemInfo, itemId)
            if okInfo and type(name) == "string" and (not nameFilter or name:lower():find(nameFilter, 1, true)) then
                rows[#rows + 1] = { name = name, unitPrice = info.lowestUnitPrice, listings = info.totalListings }
            end
        end
    end
    table.sort(rows, function(a, b) return a.unitPrice < b.unitPrice end)
    return rows
end

local function reportRows(rows, verb)
    if #rows == 0 then
        say("Nothing matching that in the current scan - try again, or check your search in the AH window.")
        return
    end
    local parts = {}
    for i = 1, math.min(#rows, MAX_LISTED) do
        local row = rows[i]
        parts[#parts + 1] = string.format("%s (%s, %d listed)", row.name, formatMoney(row.unitPrice), row.listings)
    end
    local extra = #rows > MAX_LISTED and string.format(" (+%d more)", #rows - MAX_LISTED) or ""
    say(string.format("%s: %s%s", verb, table.concat(parts, "; "), extra))
end

local function runScan(onDone)
    if not auctionHouseOpen() then
        say("I can only scan while you're standing at an open auction house.")
        return
    end
    if type(ns.AuctionScan) ~= "table" or type(ns.AuctionScan.Scan) ~= "function" then
        say("Can't reach the auction scan engine right now.")
        return
    end
    say("Scanning the auction house - one moment...")
    local ok, reason = ns.AuctionScan.Scan(function(results) onDone(results) end)
    if not ok then say(tostring(reason)) end
end

-- "scan the auction house" / "find auction deals" / "what's cheap at the ah"
function ns.FindAuctionDeals()
    runScan(function(results)
        reportRows(summarize(results), "Cheapest listed right now (worth a look, not a confirmed bargain)")
    end)
end

-- "check the auction house for <name>" / "look up <name> on the ah"
function ns.CheckAuctionItems(nameFilter)
    nameFilter = type(nameFilter) == "string" and nameFilter:match("^%s*(.-)%s*$"):lower() or ""
    if nameFilter == "" then say("Check the auction house for what, exactly?"); return end
    runScan(function(results)
        reportRows(summarize(results, nameFilter), string.format('Matching "%s"', nameFilter))
    end)
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Auction deal finder: AH open=%s", tostring(auctionHouseOpen()))
    end)
end

SlashCmdList.SOPHIEAUCTIONDEALSDEBUG = function(msg)
    if msg == "test" then ns.FindAuctionDeals(); return end
    print(string.format("|cff66ccffSophie (auction deals debug):|r AH open=%s (run '/sophiedebug auctiondeals test' to fire now)",
        tostring(auctionHouseOpen())))
end
