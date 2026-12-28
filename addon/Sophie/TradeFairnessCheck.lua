local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 30) - reads the REAL items/gold
-- on both sides of an open player trade and asks for a genuine fairness read before you confirm.
-- Hands the AI the actual items on both sides and lets it reason about whether the trade looks
-- reasonable, same "real data in, genuine judgment out" shape as ItemAdvisor.lua. Fires on its own
-- once a trade is open, so it's routed through ns.EnqueueAutomaticAsk like every other proactive
-- asker.
--
-- Debounced: TRADE_PLAYER_ITEM_CHANGED/TRADE_TARGET_ITEM_CHANGED/TRADE_MONEY_CHANGED just mark
-- "something changed"; a ticker only actually asks once DEBOUNCE_SECONDS has passed with no
-- further change (so dragging several items in quick succession doesn't trigger an ask per item),
-- and never re-asks about the exact same resulting state twice.
--
-- Gold reading is best-effort - GetPlayerTradeMoney/GetTargetTradeMoney aren't guaranteed to
-- exist the way the item-link getters are (UNVERIFIED on this server, run
-- /sophiedebug tradecheck to see); if unavailable, gold is just left out of the prompt
-- entirely rather than guessed.

local DEBOUNCE_SECONDS = 2
local MAX_SLOTS = 6

local lastChangeAt
local lastAskedStateKey
local pendingAskAt

local function describeSlot(getLink, index)
    local okLink, link = pcall(getLink, index)
    if not okLink or not link then return nil end
    local okInfo, name, _, _, _, _, _, _, _, _, sellPrice = pcall(ns.GetItemInfo, link)
    if not okInfo or type(name) ~= "string" then return link end
    if type(sellPrice) == "number" and sellPrice > 0 then
        return string.format("%s (~%dc vendor)", name, sellPrice)
    end
    return name
end

local function readGold(getter)
    if type(getter) ~= "function" then return nil end
    local ok, amount = pcall(getter)
    return (ok and type(amount) == "number") and amount or nil
end

local function tradeSnapshot()
    local mySide, theirSide = {}, {}
    for index = 1, MAX_SLOTS do
        local mine = describeSlot(GetTradePlayerItemLink, index)
        if mine then mySide[#mySide + 1] = mine end
        local theirs = describeSlot(GetTradeTargetItemLink, index)
        if theirs then theirSide[#theirSide + 1] = theirs end
    end
    local myGold = readGold(_G.GetPlayerTradeMoney)
    local theirGold = readGold(_G.GetTargetTradeMoney)
    return mySide, theirSide, myGold, theirGold
end

local function stateKey(mySide, theirSide, myGold, theirGold)
    return table.concat(mySide, "|") .. "::" .. table.concat(theirSide, "|")
        .. "::" .. tostring(myGold) .. "::" .. tostring(theirGold)
end

local function isTradeOpen()
    local ok, shown = pcall(function() return _G.TradeFrame and TradeFrame:IsShown() end)
    return ok and shown or false
end

local function maybeAsk()
    if not ns.FeatureEnabled("tradeFairnessCheck") then return end
    if pendingAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingAskAt then pendingAskAt = nil
        else return end
    end
    if not lastChangeAt or (GetTime() - lastChangeAt) < DEBOUNCE_SECONDS then return end
    if not isTradeOpen() then return end
    local mySide, theirSide, myGold, theirGold = tradeSnapshot()
    if #mySide == 0 and #theirSide == 0 and not myGold and not theirGold then return end
    local key = stateKey(mySide, theirSide, myGold, theirGold)
    if key == lastAskedStateKey then return end
    lastAskedStateKey = key
    local prompt = string.format(
        "I'm in a live WoW player trade. My side: %s%s. Their side: %s%s. Vendor sell prices "
        .. "(where shown) are rough hints only, not real worth. Does this trade look roughly "
        .. "fair, or lopsided in someone's favor? One or two honest sentences for my speech "
        .. "bubble - a quick gut check, not a lecture.",
        #mySide > 0 and table.concat(mySide, ", ") or "nothing",
        myGold and string.format(" + %d copper", myGold) or "",
        #theirSide > 0 and table.concat(theirSide, ", ") or "nothing",
        theirGold and string.format(" + %d copper", theirGold) or "")
    pendingAskAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingAskAt = nil end end)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("TRADE_SHOW")
frame:RegisterEvent("TRADE_CLOSED")
frame:RegisterEvent("TRADE_PLAYER_ITEM_CHANGED")
frame:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
frame:RegisterEvent("TRADE_MONEY_CHANGED")
frame:SetScript("OnEvent", function(_, event)
    if event == "TRADE_CLOSED" then
        lastAskedStateKey, pendingAskAt, lastChangeAt = nil, nil, nil
    else
        if event == "TRADE_SHOW" then lastAskedStateKey = nil end
        lastChangeAt = GetTime()
    end
end)

C_Timer.NewTicker(1, function() ns.SafeCall("tradeFairnessCheck", maybeAsk, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Trade fairness check: %s | trade open: %s",
            tostring(ns.FeatureEnabled("tradeFairnessCheck")), tostring(isTradeOpen()))
    end)
end

-- /sophiedebug tradecheck: fires silently and automatically by design, same diagnostic-first
-- pattern as every other automatic feature's debug command in this addon.
SlashCmdList.SOPHIETRADECHECKDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (trade check debug):|r feature=%s tradeOpen=%s goldGettersAvailable=%s/%s",
        tostring(ns.FeatureEnabled("tradeFairnessCheck")), tostring(isTradeOpen()),
        tostring(type(_G.GetPlayerTradeMoney) == "function"), tostring(type(_G.GetTargetTradeMoney) == "function")))
end
