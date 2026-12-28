local _, ns = ...

-- Sophie's own auction house scanner - /sophiescan. Own cache (SophieDB.auctionPrices,
-- flat) and own tooltip line, so bag items only ever get one price block, not two, and nothing
-- here depends on any other addon's SavedVariables.
--
-- Every C_AuctionHouse field/event name below is checked against Blizzard's real, documented API
-- (warcraft.wiki.gg).
--
-- Event registration (AUCTION_HOUSE_THROTTLED_SYSTEM_READY etc. in install() below) happens only
-- inside AuctionScan.Scan(), which only ever runs from the /sophiescan slash handler - i.e. in
-- response to the player's own action, well after the UI has finished loading. Never at this
-- file's main-chunk load time. That distinction matters: registering events directly in a file's
-- main chunk is what has thrown a genuine ADDON_ACTION_FORBIDDEN elsewhere in this project before.
local AuctionScan = {}
ns.AuctionScan = AuctionScan

-- a scan-complete hook so another feature file
-- (e.g. AuctionFriendWatch.lua) can react to EVERY real scan's results - slow or fast, whichever
-- path actually ran - without that file needing to call AuctionScan.Scan() a second time itself
-- just to see the same data. Listeners are called with the same results table shape {lowestUnitPrice,
-- quantityAtLowest, totalListings, scannedAt} any onDone callback already gets, AFTER persistResult/
-- persistAggregatedResults have already written it into the real cache.
local scanCompleteListeners = {}
function AuctionScan.AddScanCompleteListener(fn)
    if type(fn) == "function" then scanCompleteListeners[#scanCompleteListeners + 1] = fn end
end
local function notifyScanComplete(results)
    for _, fn in ipairs(scanCompleteListeners) do pcall(fn, results) end
end

local PER_ITEM_TIMEOUT_SECONDS = 8
-- a real live scan's own diagnostic showed 32
-- of 5837 items (about 0.5%) got no server response at all within PER_ITEM_TIMEOUT_SECONDS,
-- falsely finalizing as "0 listings" for an item that genuinely had real ones (confirmed directly
-- by the player in the AH browse UI). A single bounded retry pass, with a longer timeout, gives
-- just those few stragglers a real second chance without slowing down the other 99.5% of the scan.
local RETRY_TIMEOUT_SECONDS = 20
local POLL_INTERVAL_SECONDS = 0.2
local CONCURRENCY = 6
-- The fast bulk scan (ReplicateItems, below) can realistically return many thousands of distinct
-- items in one pass on a real AH - too low a cap would silently evict most of what it just
-- found, defeating the point of scanning comprehensively in the first place.
local MAX_CACHE_ENTRIES = 10000
local MAX_STAMP = 2147483647

local function integer(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

-- Set once UI.lua calls AuctionScan.Attach(SophieDB) at ADDON_LOADED.
local attachedGlobal

local function auctionHouseOpen()
    return type(AuctionHouseFrame) == "table" and type(AuctionHouseFrame.IsShown) == "function" and AuctionHouseFrame:IsShown()
end

local function distinctItemKeys()
    if type(C_AuctionHouse) ~= "table" or type(C_AuctionHouse.GetBrowseResults) ~= "function" then return {} end
    local ok, results = pcall(C_AuctionHouse.GetBrowseResults)
    if not ok or type(results) ~= "table" then return {} end
    local seen, keys = {}, {}
    for _, entry in ipairs(results) do
        local key = type(entry) == "table" and entry.itemKey
        local id = type(key) == "table" and key.itemID
        if type(id) == "number" and not seen[id] then
            seen[id] = true
            keys[#keys + 1] = key
        end
    end
    return keys
end

local state = { running = false, queue = {}, inFlight = {}, results = {}, total = 0, lastReportedDone = 0, timeoutStarvedItemIds = {}, timeoutStarvedDetails = {} }
local scanFrame
local tickerHandle

local function countInFlight()
    local count = 0
    for _ in pairs(state.inFlight) do count = count + 1 end
    return count
end

local function clearTicker()
    if tickerHandle then tickerHandle:Cancel(); tickerHandle = nil end
end

-- Forward-declared (not `local function`) because finish() below calls it before it's otherwise in
-- scope - same forward-reference lesson as requestMoreIfNeeded's own fix elsewhere in this file;
-- getting this wrong is exactly what a plain Lua-syntax check can never catch, only real execution.
local startWithKeys

-- Module-level (not reset every scan - meant to survive PAST the scan so a debug command can
-- inspect it afterward), overwritten by finish() each time a scan truly completes (not mid-retry).
-- Declared here, BEFORE finish() below, for the exact same forward-reference reason as
-- startWithKeys just above - assigning to it from inside finish() before this line would silently
-- create a brand-new GLOBAL instead of updating this local, a real bug this project has hit before
-- (see requestMoreIfNeeded's own history) and would have hit again here without this ordering.
local lastStarvedDetails = {}
function AuctionScan.LastStarvedDetails() return lastStarvedDetails end

-- A real item ("Mining Pick", 12 real listings) could finalize as "0 listings" -
-- tryFinalize's own diagnostic (see its comment) showed some items in a scan getting
-- no real server response at all within PER_ITEM_TIMEOUT_SECONDS. Fixed with ONE bounded retry
-- pass, longer-timeout, for exactly the starved items (not the whole scan) before finalizing for
-- real - gives real stragglers a second chance without slowing down the other 99.5% of a scan that
-- already got a real answer the first time.
local function finish()
    if not state.isRetryPass and #state.timeoutStarvedItemIds > 0 then
        local retryIds = state.timeoutStarvedItemIds
        state.timeoutStarvedItemIds, state.timeoutStarvedDetails = {}, {}
        state.isRetryPass = true
        state.currentTimeoutSeconds = RETRY_TIMEOUT_SECONDS
        local retryKeys = {}
        for _, itemId in ipairs(retryIds) do retryKeys[#retryKeys + 1] = { itemID = itemId } end
        startWithKeys(retryKeys)
        return
    end

    state.running = false
    clearTicker()
    lastStarvedDetails = state.timeoutStarvedDetails
    local onDone = state.onDone
    state.onDone = nil
    -- Second arg is diagnostic-only (see tryFinalize's own comment) - how many items STILL got no
    -- real server response after the retry pass above, not a confirmed-empty auction house.
    if onDone then onDone(state.results, #state.timeoutStarvedItemIds) end
    notifyScanComplete(state.results)
end

local function reportProgress()
    if not state.onProgress then return end
    local done = state.total - #state.queue - countInFlight()
    if done == state.lastReportedDone then return end
    state.lastReportedDone = done
    state.onProgress(done, state.total)
end

local function recordResult(itemId, entry)
    local lowestUnitPrice, quantityAtLowest, total = false, false, 0
    if entry.isCommodity then
        local ok, count = pcall(C_AuctionHouse.GetNumCommoditySearchResults, itemId)
        if ok and type(count) == "number" then
            total = count
            for index = 1, count do
                local rowOk, row = pcall(C_AuctionHouse.GetCommoditySearchResultInfo, itemId, index)
                if rowOk and type(row) == "table" and type(row.unitPrice) == "number" then
                    if lowestUnitPrice == false or row.unitPrice < lowestUnitPrice then
                        lowestUnitPrice, quantityAtLowest = row.unitPrice, type(row.quantity) == "number" and row.quantity or false
                    end
                end
            end
        end
    else
        local ok, count = pcall(C_AuctionHouse.GetNumItemSearchResults, entry.key)
        if ok and type(count) == "number" then
            total = count
            for index = 1, count do
                local rowOk, row = pcall(C_AuctionHouse.GetItemSearchResultInfo, entry.key, index)
                if rowOk and type(row) == "table" and type(row.buyoutAmount) == "number" and row.buyoutAmount > 0 then
                    local qty = (type(row.quantity) == "number" and row.quantity > 0) and row.quantity or 1
                    local perUnit = math.floor(row.buyoutAmount / qty)
                    if lowestUnitPrice == false or perUnit < lowestUnitPrice then
                        lowestUnitPrice, quantityAtLowest = perUnit, qty
                    end
                end
            end
        end
    end
    state.results[itemId] = { lowestUnitPrice = lowestUnitPrice, quantityAtLowest = quantityAtLowest,
        totalListings = total, scannedAt = time() }
end

local function validCacheEntry(entry)
    if type(entry) ~= "table" or getmetatable(entry) ~= nil then return false end
    if entry.lowestUnitPrice ~= false and not integer(entry.lowestUnitPrice, 0, MAX_STAMP) then return false end
    if entry.quantityAtLowest ~= false and not integer(entry.quantityAtLowest, 1, MAX_STAMP) then return false end
    return integer(entry.totalListings, 0, MAX_STAMP) and integer(entry.scannedAt, 0, MAX_STAMP)
end

-- Tracked instead of recomputed by iterating the cache - avoids O(items scanned x cache size) per
-- scan.
local cacheEntryCount = 0

local function trimCache(cache)
    if cacheEntryCount <= MAX_CACHE_ENTRIES then return end
    local byAge = {}
    for itemId, entry in pairs(cache) do byAge[#byAge + 1] = { itemId = itemId, scannedAt = entry.scannedAt } end
    table.sort(byAge, function(left, right) return left.scannedAt < right.scannedAt end)
    for index = 1, cacheEntryCount - MAX_CACHE_ENTRIES do cache[byAge[index].itemId] = nil end
    cacheEntryCount = MAX_CACHE_ENTRIES
end

-- global here is SophieDB itself (flat), no AceDB .global wrapper.
function AuctionScan.Attach(global)
    local saved, clean = global.auctionPrices, {}
    local count = 0
    if type(saved) == "table" then
        for itemId, entry in pairs(saved) do
            if integer(itemId, 1, 2147483647) and validCacheEntry(entry) then clean[itemId] = entry; count = count + 1 end
        end
    end
    global.auctionPrices = clean
    attachedGlobal = global
    cacheEntryCount = count
end

local function persistResult(itemId)
    if not attachedGlobal then return end
    local info = state.results[itemId]
    if not info then return end
    local cache = attachedGlobal.auctionPrices
    if cache[itemId] == nil then cacheEntryCount = cacheEntryCount + 1 end
    cache[itemId] = { lowestUnitPrice = info.lowestUnitPrice, quantityAtLowest = info.quantityAtLowest,
        totalListings = info.totalListings, scannedAt = info.scannedAt }
    trimCache(cache)
end

function AuctionScan.Cached(itemId)
    return attachedGlobal and attachedGlobal.auctionPrices[itemId] or nil
end

function AuctionScan.Progress()
    if not state.running then return { running = false } end
    if state.fastScanRunning then return { running = true, fast = true } end
    -- `gathering = true` while still paging through browse-result batches (requestMoreIfNeeded
    -- above) - state.total is still 0 then, which would otherwise read as a nonsensical "0/0".
    if state.total == 0 and state.awaitingBrowseToken then
        return { running = true, gathering = true, browseBatchesRequested = state.browseBatchesRequested or 0 }
    end
    return { running = true, done = state.total - #state.queue - countInFlight(), total = state.total }
end

function AuctionScan.FormatAge(scannedAt)
    if not integer(scannedAt, 0, MAX_STAMP) then return "unknown time" end
    local delta = math.max(0, time() - scannedAt)
    local function plural(count, unit) return string.format("%d %s%s ago", count, unit, count == 1 and "" or "s") end
    if delta < 60 then return "just now" end
    if delta < 3600 then return plural(math.floor(delta / 60), "minute") end
    if delta < 86400 then return plural(math.floor(delta / 3600), "hour") end
    return plural(math.floor(delta / 86400), "day")
end

-- A currently-listed item can come back with totalListings=0 from a slow scan even though the
-- same item scanned correctly earlier. To diagnose rather than guess, this
-- tracks WHETHER a real ITEM_SEARCH_RESULTS_UPDATED/COMMODITY_SEARCH_RESULTS_UPDATED event for this
-- itemId ever arrived at all (entry.gotEvent, set in install()'s OnEvent handler below) before this
-- item finalized. An item can only finalize at totalListings==0 via the PER_ITEM_TIMEOUT_SECONDS
-- deadline (a genuinely-empty item ALSO always waits the full deadline - GetNumItemSearchResults
-- returning 0 can't be told apart from "no response processed yet" by this API alone, so that part
-- is by design, not a bug). What CAN distinguish a real miss from a real empty result is whether the
-- server ever answered THIS item's query at all: if gotEvent is still false at the deadline, this
-- item's SendSearchQuery got no response whatsoever within 8 real seconds - a true starvation/
-- timeout, not a confirmed empty auction house. state.timeoutStarvedItemIds collects these (reset
-- per scan in AuctionScan.Scan below) so RunSlow's completion message can report the real count
-- honestly instead of silently trusting every 0 as confirmed-empty. state.timeoutStarvedDetails
-- parallels it with each item's isCommodity flag - an item can still finalize as timeout-starved
-- even after a longer retry pass, which a pure timing/throttle explanation doesn't fully account
-- for by itself. If this item is somehow misclassified by GetItemKeyInfo's own
-- isCommodity flag, recordResult would always query the WRONG API set
-- (GetNumItemSearchResults/GetItemSearchResultInfo vs GetNumCommoditySearchResults/
-- GetCommoditySearchResultInfo) and could never get real data back no matter how long it waits - a
-- classification bug would look EXACTLY like starvation from the outside. This isn't proof by
-- itself, but it's real go/no-go data (exposed via AuctionScan.LastStarvedDetails(), see finish()
-- above) instead of guessing further.
local function tryFinalize(itemId)
    local entry = state.inFlight[itemId]
    if not entry then return false end
    recordResult(itemId, entry)
    local recorded = state.results[itemId]
    local gotRealData = recorded and recorded.totalListings > 0
    if not (gotRealData or GetTime() >= entry.deadline) then return false end
    if not gotRealData and not entry.gotEvent then
        state.timeoutStarvedItemIds[#state.timeoutStarvedItemIds + 1] = itemId
        state.timeoutStarvedDetails[#state.timeoutStarvedDetails + 1] = { itemId = itemId, isCommodity = entry.isCommodity }
    end
    state.inFlight[itemId] = nil
    persistResult(itemId)
    return true
end

-- A mid-scan progress readout can show far more items processed than the FINAL "items checked"
-- count, even though `done` can only ever increase. Root
-- cause: this used to unconditionally `table.remove` an item off the queue, then only actually
-- track it (via state.inFlight -> eventually state.results) if BOTH GetItemKeyInfo and
-- SendSearchQuery succeeded for it - if either ever failed (plausible at this scale: thousands of
-- individual AH queries in a row, over several minutes), that item was
-- silently dropped: removed from the queue (so `done`, computed from queue/inFlight size, still
-- counted it as "processed") but NEVER added to state.results (so the FINAL count, computed by
-- counting state.results entries, silently excluded it). Fixed: a failed lookup/query now gets an
-- honest "no price found" entry recorded immediately, same shape recordResult writes for a real
-- item with zero listings - so `done` and the final results count can never diverge again,
-- whatever the real failure rate turns out to be.
local function recordNoData(itemId)
    state.results[itemId] = { lowestUnitPrice = false, quantityAtLowest = false, totalListings = 0, scannedAt = time() }
end

local function fillInFlight()
    if not state.running then return end
    while #state.queue > 0 and countInFlight() < CONCURRENCY do
        if type(C_AuctionHouse) ~= "table" or type(C_AuctionHouse.IsThrottledMessageSystemReady) ~= "function"
            or not C_AuctionHouse.IsThrottledMessageSystemReady() then break end
        local browseKey = table.remove(state.queue, 1)
        local key = { itemID = browseKey.itemID }
        local keyInfoOk, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, key)
        if keyInfoOk and type(keyInfo) == "table" and type(keyInfo.isCommodity) == "boolean" then
            if pcall(C_AuctionHouse.SendSearchQuery, key, {}, false) then
                state.inFlight[key.itemID] = { key = key, isCommodity = keyInfo.isCommodity, deadline = GetTime() + (state.currentTimeoutSeconds or PER_ITEM_TIMEOUT_SECONDS) }
            else
                recordNoData(key.itemID)
            end
        else
            recordNoData(key.itemID)
        end
    end
    reportProgress()
end

local function checkDone()
    if state.running and #state.queue == 0 and countInFlight() == 0 then finish() end
end

local function tick()
    if not state.running then clearTicker(); return end
    if not auctionHouseOpen() then finish(); return end
    for itemId in pairs(state.inFlight) do tryFinalize(itemId) end
    fillInFlight()
    checkDone()
end

-- Moved above install() (was originally defined further down, after sendBrowseQueryForEverything)
-- so install()'s OnEvent handler - which now calls this directly on a real browse-results event,
-- see the fix below - can actually see it as an already-declared local, not a global `startWithKeys`
-- that was always nil (a real runtime bug a syntax check alone could never have caught; caught
-- instead by test/characterStoreBehavior.test.js's sibling Lua-VM harness approach).
-- Assigned (not `local function`) - already forward-declared above finish(), which now also calls
-- this for its own one-shot starved-item retry pass.
startWithKeys = function(keys)
    if #keys == 0 then finish(); return end
    state.queue, state.total = keys, #keys
    clearTicker()
    tickerHandle = C_Timer.NewTicker(POLL_INTERVAL_SECONDS, tick)
    fillInFlight()
end

local BROWSE_WAIT_TIMEOUT_SECONDS = 10
-- The favorites-only shortcut above still only ever covers ONE page of browse results on its
-- own, which badly undercounts a real AH with thousands of listings. Blizzard's own documented
-- API (C_AuctionHouse.HasFullBrowseResults/RequestMoreBrowseResults, per warcraft.wiki.gg)
-- explains why: SendBrowseQuery() only ever loads one batch of up to 500 results at a time -
-- HasFullBrowseResults() reports whether MORE batches exist, and RequestMoreBrowseResults() asks
-- for the next one. Below: keep requesting more batches until HasFullBrowseResults() is true (or
-- this server/client doesn't support paging at all, or the safety cap is hit) before starting the
-- per-item price phase.
local MAX_BROWSE_BATCHES = 40 -- safety cap only (up to ~20,000 rows) - guards against ever looping forever on a genuinely unbounded AH, not an intended ceiling

-- Forward-declared (not `local function`) because awaitBrowseResponse's timeout fallback below
-- calls requestMoreIfNeeded before it's otherwise in scope - same forward-reference lesson as
-- startWithKeys's own fix above; getting this wrong is exactly what a plain Lua-syntax check can
-- never catch, only real execution (see test/auctionScanBrowseFix.test.js's Lua-VM approach).
local requestMoreIfNeeded

local function awaitBrowseResponse()
    local token = {}
    state.awaitingBrowseToken = token
    C_Timer.After(BROWSE_WAIT_TIMEOUT_SECONDS, function()
        if state.running and state.awaitingBrowseToken == token then
            state.awaitingBrowseToken = nil
            requestMoreIfNeeded()
        end
    end)
end

requestMoreIfNeeded = function()
    if state.browseBatchesRequested >= MAX_BROWSE_BATCHES
        or type(C_AuctionHouse.HasFullBrowseResults) ~= "function"
        or type(C_AuctionHouse.RequestMoreBrowseResults) ~= "function" then
        startWithKeys(distinctItemKeys())
        return
    end
    local ok, full = pcall(C_AuctionHouse.HasFullBrowseResults)
    if not ok or full then
        startWithKeys(distinctItemKeys())
        return
    end
    state.browseBatchesRequested = state.browseBatchesRequested + 1
    if state.onBrowsePage then state.onBrowsePage(state.browseBatchesRequested, #distinctItemKeys()) end
    local sendOk = pcall(C_AuctionHouse.RequestMoreBrowseResults)
    if not sendOk then
        startWithKeys(distinctItemKeys())
        return
    end
    awaitBrowseResponse()
end

local function install()
    if scanFrame then return end
    scanFrame = CreateFrame("Frame")
    -- AUCTION_HOUSE_BROWSE_RESULTS_UPDATED/_FAILURE (per warcraft.wiki.gg) are the real events
    -- for a SendBrowseQuery() result - distinct from
    -- ITEM_SEARCH_RESULTS_UPDATED/COMMODITY_SEARCH_RESULTS_UPDATED below, which are for a single
    -- ITEM's own SendSearchQuery() (the per-item price lookup this file does once it has a list of
    -- items to check). Added alongside the beginWithBrowseResults() fix below - the broad "scan
    -- everything" query now actually WAITS for its own results instead of being skipped whenever
    -- anything was already in GetBrowseResults() (even just the AH's own auto-shown favorites).
    for _, event in ipairs({ "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "ITEM_SEARCH_RESULTS_UPDATED",
        "COMMODITY_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_CLOSED",
        "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_FAILURE" }) do
        pcall(scanFrame.RegisterEvent, scanFrame, event)
    end
    scanFrame:SetScript("OnEvent", function(_, event, a)
        if not state.running then return end
        if event == "AUCTION_HOUSE_CLOSED" then finish(); return end
        if event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then fillInFlight(); return end
        if event == "AUCTION_HOUSE_BROWSE_FAILURE" and state.awaitingBrowseToken then
            -- A failure mid-paging: use whatever batches already arrived rather than keep asking.
            state.awaitingBrowseToken = nil
            startWithKeys(distinctItemKeys())
            return
        end
        if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" and state.awaitingBrowseToken then
            state.awaitingBrowseToken = nil
            requestMoreIfNeeded()
            return
        end
        local eventItemId = (type(a) == "table" and a.itemID) or (type(a) == "number" and a) or nil
        if eventItemId and (event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_UPDATED") then
            local entry = state.inFlight[eventItemId]
            if entry then entry.gotEvent = true end
            if tryFinalize(eventItemId) then fillInFlight(); checkDone() end
        end
    end)
end

local function sendBrowseQueryForEverything()
    if type(C_AuctionHouse) ~= "table" or type(C_AuctionHouse.SendBrowseQuery) ~= "function"
        or type(Enum) ~= "table" or type(Enum.AuctionHouseSortOrder) ~= "table" or type(Enum.AuctionHouseFilter) ~= "table" then
        return false
    end
    local filters = {}
    for _, name in ipairs({ "PoorQuality", "CommonQuality", "UncommonQuality", "RareQuality",
        "EpicQuality", "LegendaryQuality", "ArtifactQuality" }) do
        if Enum.AuctionHouseFilter[name] then filters[#filters + 1] = Enum.AuctionHouseFilter[name] end
    end
    if #filters == 0 then return false end
    local query = { searchString = "", filters = filters,
        sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false },
                  { sortOrder = Enum.AuctionHouseSortOrder.Name, reverseSort = false } } }
    return pcall(C_AuctionHouse.SendBrowseQuery, query)
end

-- this used to check distinctItemKeys() FIRST and
-- use whatever was already there instead of ever sending the broad query, whenever ANYTHING was
-- already in GetBrowseResults() - including the Auction House UI's own small, auto-shown
-- "favorites" list (confirmed live: a scan reported exactly 3 items, matching the 3 starred
-- favorites shown in the Browse tab). Fixed: always send the broad "everything" query first; only
-- fall back to whatever's already browsed if the broad query itself can't be sent at all (missing
-- API/Enum on this server) - better than scanning nothing. Paging through every available BATCH
-- of that query's results (not just the first) is requestMoreIfNeeded's job, above.
local function beginWithBrowseResults()
    if not sendBrowseQueryForEverything() then startWithKeys(distinctItemKeys()); return end
    state.browseBatchesRequested = 0
    awaitBrowseResponse()
end

-- onBrowsePage(batchNumber, itemsSoFar), optional: called once per extra page of browse results
-- requested (see requestMoreIfNeeded above) - lets a caller show progress DURING the "gathering
-- listings" phase, before the per-item price-check phase (onProgress) even starts.
function AuctionScan.Scan(onDone, onProgress, onBrowsePage)
    if not ns.FeatureEnabled("auctionScan") then return false, "Auction scanner is disabled in Sophie's options" end
    if state.running then return false, "Auction scan already running" end
    if not auctionHouseOpen() then return false, "Open the Auction House first" end
    install()
    state.queue, state.inFlight, state.results, state.total, state.lastReportedDone = {}, {}, {}, 0, 0
    state.timeoutStarvedItemIds, state.timeoutStarvedDetails = {}, {}
    state.isRetryPass, state.currentTimeoutSeconds = false, PER_ITEM_TIMEOUT_SECONDS
    state.running, state.onDone, state.onProgress, state.onBrowsePage = true, onDone, onProgress, onBrowsePage
    beginWithBrowseResults()
    return true
end

local function formatMoney(copper)
    if copper == false then return "unknown price" end
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local bronze = copper % 100
    return string.format("%dg %ds %dc", gold, silver, bronze)
end

-- "is there any way to know when Sophie is finished, or how far
-- along?"): re-running /sophiescan while one is ALREADY in progress now reports real live
-- progress instead of a flat "already running" message, and prints a throttled update on its own
-- (every 25 percentage points, via AuctionScan.Scan's existing onProgress hook) so the player
-- doesn't have to keep asking. Deliberately reuses the SAME command rather than adding a new one
-- - the standing rule for this project is to route new behavior through an existing command
-- where one already fits, not grow the command list.
local function percentOf(done, total)
    if type(total) ~= "number" or total <= 0 then return 0 end
    return math.floor((done / total) * 100 + 0.5)
end

-- ============================================================================================
-- FAST BULK SCAN (ReplicateItems): C_AuctionHouse.ReplicateItems and its two getters exist on
-- this real Blizzard WoW: Forever server (confirmed via /sophiedebug auctionapi). Documented
-- tradeoffs (per warcraft.wiki.gg): a single bulk call that returns every
-- current auction at once (Blizzard's own example: "Scanned 81338 auctions in 2644 milliseconds"
-- - dramatically faster than this file's existing one-item-at-a-time AuctionScan.Scan, which is
-- itself capped at 100 SendSearchQuery calls/minute) - but a real 15-minute ACCOUNT-WIDE cooldown
-- (one successful call per 15 minutes, full stop) and a documented history of disconnecting
-- players on servers with very large auction counts. This is the
-- DEFAULT path for /sophiescan, with ns.FeatureEnabled("auctionScanFast") as the off-switch
-- if it ever causes problems, automatically falling back to the existing slow scan otherwise
-- (cooldown active, feature off, or the API missing).
--
-- Deliberately a SEPARATE function from AuctionScan.Scan, not a mode flag on it - AuctionDealFinder.lua
-- already calls ns.AuctionScan.Scan(...) directly for its own, unrelated feature and must keep
-- getting the real per-item price data it depends on, regardless of what /sophiescan uses.
local REPLICATE_COOLDOWN_SECONDS = 15 * 60
local REPLICATE_WAIT_TIMEOUT_SECONDS = 20
local replicateFrame

local function replicateAvailable()
    return type(C_AuctionHouse) == "table" and type(C_AuctionHouse.ReplicateItems) == "function"
        and type(C_AuctionHouse.GetNumReplicateItems) == "function"
        and type(C_AuctionHouse.GetReplicateItemInfo) == "function"
end

-- Account-wide (NOT per-character, via ns.CharacterStore) - the real cooldown Blizzard enforces
-- is account-wide ("15 min account-wide throttle between each successful call", warcraft.wiki.gg),
-- so tracking it per-character would let alts bypass it, which isn't real.
local function replicateCooldownRemainingSeconds()
    local db = _G.SophieDB
    local lastUsedAt = type(db) == "table" and type(db.auctionReplicateLastUsedAt) == "number" and db.auctionReplicateLastUsedAt
    if not lastUsedAt then return 0 end
    return math.max(0, REPLICATE_COOLDOWN_SECONDS - (time() - lastUsedAt))
end

local function markReplicateUsed()
    local db = _G.SophieDB
    if type(db) == "table" then db.auctionReplicateLastUsedAt = time() end
end

-- Field order/positions per warcraft.wiki.gg: count=3, minBid=8, buyoutPrice=10, itemID=17 - the
-- 4 fields documented as available IMMEDIATELY (no need to wait
-- for an item's name/icon to lazy-load, which this never requests). Aggregates every individual
-- auction ROW into one entry per distinct itemID, same {lowestUnitPrice, quantityAtLowest,
-- totalListings} shape persistResult()/the tooltip code already expect - per-unit price, lowest
-- across all of that item's listings, same convention AuctionScan.Scan's own recordResult() uses.
local function aggregateReplicateItems()
    local aggregated = {}
    local countOk, numItems = pcall(C_AuctionHouse.GetNumReplicateItems)
    if not countOk or type(numItems) ~= "number" then return aggregated, 0 end
    local now = time()
    for index = 0, numItems - 1 do
        local rowOk, _name, _texture, count, _qualityID, _usable, _level, _levelType, _minBid, _minIncrement,
            buyoutPrice, _bidAmount, _highBidder, _bidderFullName, _owner, _ownerFullName, _saleStatus, itemID, _hasAllInfo
            = pcall(C_AuctionHouse.GetReplicateItemInfo, index)
        if rowOk and type(itemID) == "number" and type(count) == "number" and count > 0 then
            local entry = aggregated[itemID]
            if not entry then
                entry = { lowestUnitPrice = false, quantityAtLowest = false, totalListings = 0, scannedAt = now }
                aggregated[itemID] = entry
            end
            entry.totalListings = entry.totalListings + 1
            if type(buyoutPrice) == "number" and buyoutPrice > 0 then
                local perUnit = math.floor(buyoutPrice / count)
                if entry.lowestUnitPrice == false or perUnit < entry.lowestUnitPrice then
                    entry.lowestUnitPrice, entry.quantityAtLowest = perUnit, count
                end
            end
        end
    end
    return aggregated, numItems
end

local function persistAggregatedResults(aggregated)
    -- Reuses the existing per-item persistResult()/trimCache() machinery (same cache the slow
    -- scan and the tooltip both already read from) rather than duplicating its bookkeeping -
    -- state.results is safe to repoint here since a fast scan can't run concurrently with a slow
    -- one (both gate on the same state.running flag).
    state.results = aggregated
    for itemId in pairs(aggregated) do persistResult(itemId) end
end

local function installReplicate()
    if replicateFrame then return end
    replicateFrame = CreateFrame("Frame")
    pcall(replicateFrame.RegisterEvent, replicateFrame, "REPLICATE_ITEM_LIST_UPDATE")
    replicateFrame:SetScript("OnEvent", function()
        if not state.fastScanRunning then return end
        state.fastScanRunning = false
        local aggregated, numItems = aggregateReplicateItems()
        persistAggregatedResults(aggregated)
        state.running = false
        local onDone = state.onDone
        state.onDone = nil
        if onDone then onDone(aggregated, numItems) end
        notifyScanComplete(aggregated)
    end)
end

-- Returns true if a fast scan was actually started. onDone(aggregatedResults, totalAuctionRows).
local function runFastScan(onDone, printLine)
    installReplicate()
    state.running, state.fastScanRunning, state.onDone = true, true, onDone
    local sendOk = pcall(C_AuctionHouse.ReplicateItems)
    if not sendOk then
        state.running, state.fastScanRunning, state.onDone = false, false, nil
        return false, "couldn't start the fast scan just now"
    end
    markReplicateUsed()
    local token = {}
    state.replicateToken = token
    C_Timer.After(REPLICATE_WAIT_TIMEOUT_SECONDS, function()
        if state.fastScanRunning and state.replicateToken == token then
            -- No REPLICATE_ITEM_LIST_UPDATE arrived in time - honest, visible failure rather than
            -- silently hanging forever. The cooldown was already consumed above either way (the
            -- call was genuinely sent), so the caller falling back to the slow scan is correct,
            -- not a free retry.
            state.fastScanRunning, state.running = false, false
            printLine("Sophie: the fast scan didn't respond in time - falling back to the slower method.")
            if state.onDone then state.onDone = nil end
            local okSlow, reasonSlow = AuctionScan.RunSlow(printLine)
            if not okSlow then printLine("Sophie: " .. reasonSlow) end
        end
    end)
    return true
end

function AuctionScan.Run(printLine)
    printLine = printLine or print
    local progress = AuctionScan.Progress()
    if progress.running then
        if progress.fast then
            printLine("Sophie: still running the fast auction scan - this should only take a few seconds.")
        elseif progress.gathering then
            printLine(string.format("Sophie: still gathering auction listings - page %d so far...", progress.browseBatchesRequested))
        else
            printLine(string.format("Sophie: still scanning - %d/%d items checked (%d%%).",
                progress.done, progress.total, percentOf(progress.done, progress.total)))
        end
        return true, "already running"
    end
    if not ns.FeatureEnabled("auctionScan") then return false, "Auction scanner is disabled in Sophie's options" end
    if not auctionHouseOpen() then return false, "Open the Auction House first" end

    if ns.FeatureEnabled("auctionScanFast") and replicateAvailable() then
        local cooldownRemaining = replicateCooldownRemainingSeconds()
        if cooldownRemaining <= 0 then
            printLine("Sophie: running the fast auction scan...")
            local ok, reason = runFastScan(function(aggregated, numItems)
                local count = 0
                for _ in pairs(aggregated) do count = count + 1 end
                if count == 0 then
                    printLine("Sophie: fast scan found nothing to check - the auction house may be empty.")
                else
                    printLine(string.format("Sophie: fast scan complete - %d distinct item%s checked (%d total auction%s). Hover an item in your bag to see its price.",
                        count, count == 1 and "" or "s", numItems, numItems == 1 and "" or "s"))
                end
            end, printLine)
            if ok then return true end
            printLine("Sophie: " .. reason .. " - falling back to the slower method.")
            -- fall through to the slow scan below
        else
            printLine(string.format("Sophie: the fast scan is still cooling down (%dm remaining) - doing the slower full sweep instead.", math.ceil(cooldownRemaining / 60)))
        end
    end
    return AuctionScan.RunSlow(printLine)
end

-- The original slower full-sweep behavior, reachable both as the direct fallback above and
-- still exposed on ns.AuctionScan in case anything else ever wants it explicitly.
function AuctionScan.RunSlow(printLine)
    printLine = printLine or print
    local lastReportedPercent = 0
    local pagesSwept = 0
    local ok, reason = AuctionScan.Scan(function(results, timeoutStarvedCount)
        local count = 0
        for _ in pairs(results) do count = count + 1 end
        if count == 0 then
            printLine("Sophie: auction scan found nothing to check - the auction house may be empty, or this server doesn't answer a general listing the way retail does.")
        else
            printLine(string.format("Sophie: auction scan complete - %d item%s checked across %d listing page%s. Hover an item in your bag to see its price.",
                count, count == 1 and "" or "s", pagesSwept + 1, pagesSwept == 0 and "" or "s"))
        end
        -- An honest caveat for any item that STILL got zero real server response in time even after
        -- a second, longer-timeout try, which reports as 0 listings but isn't actually confirmed
        -- empty. Only prints when it actually happened, not on every scan.
        if type(timeoutStarvedCount) == "number" and timeoutStarvedCount > 0 then
            printLine(string.format("Sophie: heads up - %d item%s still got no response from the AH even after a retry, and show as 0 listings, but that's not confirmed empty, just unanswered.",
                timeoutStarvedCount, timeoutStarvedCount == 1 and "" or "s"))
        end
    end, function(done, total)
        local percent = percentOf(done, total)
        -- Throttled to every 25 points so a scan of hundreds of items doesn't spam chat - total
        -- can be 0 very briefly right after starting (before the broad query resolves), which
        -- percentOf already treats as 0% rather than dividing by zero.
        if percent >= lastReportedPercent + 25 and percent < 100 then
            lastReportedPercent = percent - (percent % 25)
            printLine(string.format("Sophie: scanning - %d/%d items checked (%d%%)...", done, total, percent))
        end
    end, function(batchNumber, itemsSoFar)
        pagesSwept = batchNumber
        -- An un-throttled print on EVERY page would be genuine spam on a real AH with 40+ pages.
        -- A page count alone has no natural "percent of total" (the total page count isn't known
        -- in advance), so this throttles by a plain page-count interval instead, matching the
        -- same spirit as the 25-point throttle above: automatic updates stay rare; asking
        -- directly (re-running /sophiescan) still always gives the real, un-throttled current
        -- count.
        if batchNumber % 10 == 0 then
            printLine(string.format("Sophie: still gathering auction listings - page %d (%d distinct items so far)...", batchNumber, itemsSoFar))
        end
    end)
    if not ok then printLine("Sophie: " .. reason) end
    return ok, reason
end

SLASH_SOPHIESCAN1 = "/sophiescan"
SlashCmdList.SOPHIESCAN = function() pcall(AuctionScan.Run) end

-- Checks which C_AuctionHouse functions this real Blizzard server's client actually exposes -
-- specifically whether C_AuctionHouse.ReplicateItems exists, the real "download the whole AH in
-- one bulk call" API TSM/Zygor-style scanners use for a much faster scan than this file's current
-- one-item-at-a-time SendSearchQuery approach (which is itself documented as capped at 100
-- calls/minute - the real reason a full sweep is slow, not a bug). ReplicateItems has a real
-- documented 15-minute account-wide cooldown and a history of disconnecting players on busy
-- servers (per warcraft.wiki.gg) - availability is checked here ONLY as information for a real
-- go/no-go decision before any attempt to use it, not a signal to switch to it automatically.
--
-- Requires its own SLASH_SOPHIEAUCTIONAPIDEBUG1 global to actually register as a real command -
-- a SlashCmdList handler alone without that global would leave WoW treating
-- /sophieauctionapidebug as unrecognized ("Type '/help' for a listing of a few commands" - WoW's
-- own unknown-command message).
SLASH_SOPHIEAUCTIONAPIDEBUG1 = "/sophieauctionapidebug"
SlashCmdList.SOPHIEAUCTIONAPIDEBUG = function(input)
    local function has(fn) return type(C_AuctionHouse) == "table" and type(C_AuctionHouse[fn]) == "function" end
    -- an optional itemId arg probes GetItemKeyInfo directly for that one item -
    -- real go/no-go data for the "is Mining Pick's isCommodity classification wrong" theory (see
    -- AuctionScan.LastStarvedDetails's own comment), without needing a full scan to check it.
    local probeItemId = tonumber((input or ""):match("^%s*(%d+)%s*$"))
    if probeItemId then
        local ok, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, { itemID = probeItemId })
        if ok and type(keyInfo) == "table" then
            print(string.format("|cff66ccffSophie:|r itemId %d - GetItemKeyInfo: isCommodity=%s",
                probeItemId, tostring(keyInfo.isCommodity)))
        else
            print(string.format("|cff66ccffSophie:|r itemId %d - GetItemKeyInfo failed or returned nothing usable.", probeItemId))
        end
    end
    local lastStarved = AuctionScan.LastStarvedDetails()
    if #lastStarved == 0 then
        print("|cff66ccffSophie:|r no items were still starved (after any retry) in the last completed slow scan.")
    else
        print(string.format("|cff66ccffSophie:|r %d item(s) were still starved after the last scan's retry pass:", #lastStarved))
        for _, detail in ipairs(lastStarved) do
            print(string.format("    itemId %d - isCommodity=%s", detail.itemId, tostring(detail.isCommodity)))
        end
    end
    print("|cff66ccffSophie (auction API check):|r")
    print("  ReplicateItems: " .. tostring(has("ReplicateItems")))
    print("  GetNumReplicateItems: " .. tostring(has("GetNumReplicateItems")))
    print("  GetReplicateItemInfo: " .. tostring(has("GetReplicateItemInfo")))
    print("  SendBrowseQuery: " .. tostring(has("SendBrowseQuery")))
    print("  HasFullBrowseResults: " .. tostring(has("HasFullBrowseResults")))
    print("  RequestMoreBrowseResults: " .. tostring(has("RequestMoreBrowseResults")))
    print("  SendSearchQuery: " .. tostring(has("SendSearchQuery")))
    if has("ReplicateItems") then
        print("|cff66ccffSophie:|r ReplicateItems exists here - a much faster bulk scan may be possible, but it has a real 15-minute cooldown and a documented history of disconnects on busy servers. Worth discussing before building on it.")
    else
        print("|cff66ccffSophie:|r ReplicateItems is NOT available here - the current one-item-at-a-time scan is the only option on this client.")
    end

    -- a real, currently-listed item - "Mining Pick" - never showed up
    -- anywhere in a completed scan's 7203-item persisted cache). The slow scan's browse query only
    -- ever asks for the quality tiers listed in sendBrowseQueryForEverything() above - if one of
    -- those Enum.AuctionHouseFilter names doesn't exist on this server (or an item's real quality
    -- isn't one of the seven checked), that item is silently never queued for a price check at all,
    -- with no error anywhere. Prints which of the seven actually resolved here, as real go/no-go
    -- data instead of guessing.
    print("  Enum.AuctionHouseFilter quality tiers used by the broad scan query:")
    for _, name in ipairs({ "PoorQuality", "CommonQuality", "UncommonQuality", "RareQuality",
        "EpicQuality", "LegendaryQuality", "ArtifactQuality" }) do
        local value = type(Enum) == "table" and type(Enum.AuctionHouseFilter) == "table" and Enum.AuctionHouseFilter[name]
        print(string.format("    %s: %s", name, tostring(value)))
    end
end

-- The one piece of UI this file owns directly: a bag/bank item's tooltip.
local function appendAuctionLine(tooltip, itemId)
    if not ns.FeatureEnabled("auctionScan") then return end
    local cached = AuctionScan.Cached(itemId)
    if not cached then return end
    tooltip:AddLine(" ")
    tooltip:AddLine("Sophie: Auction Price", 1, 0.82, 0)
    if cached.totalListings == 0 then
        tooltip:AddDoubleLine("Status:", "No listings", 1, 1, 1, 1, 1, 1)
    else
        tooltip:AddDoubleLine("Lowest price:", formatMoney(cached.lowestUnitPrice), 1, 1, 1, 1, 1, 1)
        tooltip:AddDoubleLine("Quantity:", tostring(cached.quantityAtLowest), 1, 1, 1, 1, 1, 1)
        tooltip:AddDoubleLine("Listings:", tostring(cached.totalListings), 1, 1, 1, 1, 1, 1)
    end
    tooltip:AddDoubleLine("Last scanned:", AuctionScan.FormatAge(cached.scannedAt), 1, 1, 1, 1, 1, 1)
    tooltip:Show()
end

if GameTooltip and type(GameTooltip.SetBagItem) == "function" and type(hooksecurefunc) == "function" then
    hooksecurefunc(GameTooltip, "SetBagItem", function(tooltip, bag, slot)
        pcall(function()
            local itemId = (C_Container and C_Container.GetContainerItemID and C_Container.GetContainerItemID(bag, slot))
                or (GetContainerItemID and GetContainerItemID(bag, slot))
            if type(itemId) == "number" then appendAuctionLine(tooltip, itemId) end
        end)
    end)
end
