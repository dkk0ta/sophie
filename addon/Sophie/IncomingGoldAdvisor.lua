local _, ns = ...

-- "How much gold is incoming" - sums the player's OWN posted auctions into one honest total,
-- split into gold already SOLD (on its way via mail) and gold still POSSIBLE (still listed, not
-- yet sold or expired). Deliberately just a total, not a full item-by-item mailbox-style
-- overview like some other addons show - see /sophieincoming's output below.
--
-- Uses C_AuctionHouse.GetOwnedAuctions()/QueryOwnedAuctions() - the real, documented retail-style
-- API this server's Auction House already runs on (confirmed by AuctionScan.lua's own use of
-- C_AuctionHouse/Enum.AuctionHouseSortOrder elsewhere in this addon; this is NOT the old Classic
-- GetAuctionItemInfo("owner", i) API, which this server doesn't use). Fields verified against
-- warcraft.wiki.gg: each entry is {auctionID, itemKey, itemLink, status (Enum.AuctionStatus:
-- 0=Active, 1=Sold), quantity, timeLeftSeconds, timeLeft, bidAmount, buyoutAmount, bidder}.
--
-- "How much gold is incoming" should answer while AWAY from the Auction House, not only while
-- it's open. The live AH query itself genuinely needs the AH open (the server only answers
-- owned-auction queries during an active AH session with an auctioneer) - so this can't just
-- remove that check. Instead: automatically re-query and CACHE the result (per character, via
-- ns.CharacterStore()) every time the player visits the AH (AUCTION_HOUSE_SHOW, registered
-- passively at load time - an ordinary non-combat UI event, same pattern GuildBankScanner.lua
-- already uses for CHAT_MSG_ADDON), and answer an away-from-AH question from that cache with an
-- honest "as of X ago" age note - same idea as AuctionScan.lua's own FormatAge()/"last scanned"
-- convention, reused directly rather than duplicated.
--
-- QueryOwnedAuctions() is documented as a "restricted" function that can't be called from /run or
-- WeakAuras custom code - fine here, this is a real addon file, not a macro.

local QUERY_TIMEOUT_SECONDS = 8
local listenFrame
local pending -- { printLine, silent, token } while a query is in flight, nil otherwise

local function auctionHouseOpen()
    return type(AuctionHouseFrame) == "table" and type(AuctionHouseFrame.IsShown) == "function" and AuctionHouseFrame:IsShown()
end

local function formatMoney(copper)
    if type(copper) ~= "number" or copper <= 0 then return "0g" end
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%dg %ds %dc", gold, silver, bronze) end
    if silver > 0 then return string.format("%ds %dc", silver, bronze) end
    return string.format("%dc", bronze)
end

-- Best-effort "what this sold for" - a sold auction's winning price is its bid amount if it had
-- bids, otherwise its buyout amount (the normal case for a straight buyout sale). There's no
-- separate "final sale price" field documented on GetOwnedAuctions - this is the same inference
-- Blizzard's own Auction House UI makes for a sold row.
local function soldAmount(entry)
    if type(entry.bidAmount) == "number" and entry.bidAmount > 0 then return entry.bidAmount end
    if type(entry.buyoutAmount) == "number" and entry.buyoutAmount > 0 then return entry.buyoutAmount end
    return 0
end

local SOLD_STATUS = (type(Enum) == "table" and type(Enum.AuctionStatus) == "table" and Enum.AuctionStatus.Sold) or 1

local function summarize(entries)
    local soldTotal, activeTotal, soldCount, activeCount = 0, 0, 0, 0
    for _, entry in ipairs(entries) do
        if type(entry) == "table" then
            if entry.status == SOLD_STATUS then
                soldTotal = soldTotal + soldAmount(entry)
                soldCount = soldCount + 1
            else
                activeCount = activeCount + 1
                if type(entry.buyoutAmount) == "number" and entry.buyoutAmount > 0 then
                    activeTotal = activeTotal + entry.buyoutAmount
                end
            end
        end
    end
    return soldTotal, soldCount, activeTotal, activeCount
end

local function cacheStore()
    local char = ns.CharacterStore()
    if type(char) ~= "table" then return nil end
    char.incomingGoldCache = type(char.incomingGoldCache) == "table" and char.incomingGoldCache or {}
    return char.incomingGoldCache
end

local function saveCache(soldTotal, soldCount, activeTotal, activeCount)
    local cache = cacheStore()
    if not cache then return end
    cache.soldTotal, cache.soldCount, cache.activeTotal, cache.activeCount = soldTotal, soldCount, activeTotal, activeCount
    cache.updatedAt = time()
end

-- Shared by both the live (at-the-AH) answer and the cached (away-from-AH) answer, so the two
-- never phrase a count/total differently.
local function summaryLine(soldTotal, soldCount, activeTotal, activeCount)
    if soldCount == 0 and activeCount == 0 then return "no auctions up right now - nothing incoming" end
    local parts = {}
    if soldCount > 0 then
        parts[#parts + 1] = string.format("%s already sold and on the way to your mailbox (%d auction%s)",
            formatMoney(soldTotal), soldCount, soldCount == 1 and "" or "s")
    end
    if activeCount > 0 then
        parts[#parts + 1] = string.format("up to %s more if your remaining %d listing%s all sell",
            formatMoney(activeTotal), activeCount, activeCount == 1 and "" or "s")
    end
    return table.concat(parts, ", and ")
end

local function finishPending()
    if not pending then return end
    local printLine, silent = pending.printLine, pending.silent
    pending = nil
    local ok, entries = pcall(C_AuctionHouse.GetOwnedAuctions)
    if not ok or type(entries) ~= "table" then
        if not silent then printLine("Sophie: couldn't read your auctions just now.") end
        return
    end
    local soldTotal, soldCount, activeTotal, activeCount = summarize(entries)
    saveCache(soldTotal, soldCount, activeTotal, activeCount)
    if not silent then printLine("Sophie: " .. summaryLine(soldTotal, soldCount, activeTotal, activeCount) .. ".") end
end

local function install()
    if listenFrame then return end
    listenFrame = CreateFrame("Frame")
    pcall(listenFrame.RegisterEvent, listenFrame, "OWNED_AUCTIONS_UPDATED")
    listenFrame:SetScript("OnEvent", function() finishPending() end)
end

-- The actual query, shared by the manual command (silent=false) and the passive AUCTION_HOUSE_SHOW
-- auto-refresh below (silent=true, just updates the cache, never prints anything).
local function query(printLine, silent)
    if pending then
        if not silent then printLine("Sophie: already checking your auctions - one moment.") end
        return
    end
    if type(C_AuctionHouse) ~= "table" or type(C_AuctionHouse.QueryOwnedAuctions) ~= "function"
        or type(C_AuctionHouse.GetOwnedAuctions) ~= "function" then
        if not silent then printLine("Sophie: this server's Auction House doesn't support checking owned auctions this way.") end
        return
    end
    install()
    local token = {} -- unique per call, so a stale timeout from an EARLIER call can never fire a now-unrelated pending query
    pending = { printLine = printLine, silent = silent, token = token }
    local ok = pcall(C_AuctionHouse.QueryOwnedAuctions, {})
    if not ok then
        pending = nil
        if not silent then printLine("Sophie: couldn't query your auctions just now.") end
        return
    end
    C_Timer.After(QUERY_TIMEOUT_SECONDS, function()
        if pending and pending.token == token then finishPending() end
    end)
end

local function reportFromCache(printLine)
    local cache = cacheStore()
    if not cache or cache.updatedAt == nil then
        printLine("Sophie: I don't have any auction data yet - visit the Auction House once and I'll start tracking this, even away from it afterward.")
        return
    end
    local age = type(ns.AuctionScan) == "table" and type(ns.AuctionScan.FormatAge) == "function"
        and ns.AuctionScan.FormatAge(cache.updatedAt) or "a while ago"
    printLine(string.format("Sophie: as of %s (last time you were at the Auction House) - %s.",
        age, summaryLine(cache.soldTotal or 0, cache.soldCount or 0, cache.activeTotal or 0, cache.activeCount or 0)))
end

function ns.ReportIncomingGold(printLine)
    printLine = printLine or print
    if not ns.FeatureEnabled("auctionScan") then return end
    if auctionHouseOpen() then
        query(printLine, false)
    else
        reportFromCache(printLine)
    end
end

-- Passive auto-refresh: every real visit to the Auction House quietly updates the cache above, so
-- an away-from-AH question always has the freshest data Sophie has actually seen, without the
-- player needing to remember to run a command while there. Ordinary non-combat UI event,
-- registered at load time - same pattern GuildBankScanner.lua already uses for CHAT_MSG_ADDON.
local autoFrame = CreateFrame("Frame")
pcall(autoFrame.RegisterEvent, autoFrame, "AUCTION_HOUSE_SHOW")
autoFrame:SetScript("OnEvent", function()
    if ns.FeatureEnabled("auctionScan") then query(nil, true) end
end)

SLASH_SOPHIEINCOMING1 = "/sophieincoming"
SlashCmdList.SOPHIEINCOMING = function() pcall(ns.ReportIncomingGold) end
