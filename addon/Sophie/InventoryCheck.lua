local _, ns = ...

-- Cross-player inventory check: Player X can ask Player Y's Sophie how many of Item X Player Y
-- has in their bags, with Y's consent.
--
-- Deliberately the SIMPLE version: a one-shot question/answer, not a persistent watch like
-- AuctionFriendWatch.lua - no SavedVariables state, no cooldown, nothing to clean up. Built
-- entirely on top of SophieRelay.lua's same generalized envelope API (ns.RelaySendAny/
-- ns.RelayRegisterHandler/ns.RelayRegisterCommand/ns.RelayMatchTrustedName) - same trusted-contact
-- consent gate as every other relay feature, no new transport.
--
-- One command via the existing /sophierelay verb (no new top-level slash command, per this
-- project's standing "minimize new commands" rule): /sophierelay checkbags <trusted friend>
-- <item name>. The receiving side needs no command at all - any incoming request from a trusted
-- contact gets a real, honest bag-count answer automatically.

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Inventory Check", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- "checkbags <trusted friend> <item name>" - the friend must already be a trusted relay contact
-- (added via /sophierelay add), same allowlist every relay feature here already reuses.
local function cmdCheckBags(rest)
    local friendName, itemName = ns.RelayMatchTrustedName(rest)
    itemName = type(itemName) == "string" and itemName:match("^%s*(.-)%s*$") or ""
    if not friendName or itemName == "" then
        say("usage: /sophierelay checkbags <trusted friend> <item name> - add them first with /sophierelay add <name>")
        return
    end
    local ok, reason = ns.RelaySendAny(friendName, "INVCHECK_REQ", itemName)
    if ok then
        say(string.format('Asked %s how many "%s" they have - no way to confirm they got it, same as any relay.', friendName, itemName))
    else
        say(string.format('Couldn\'t ask %s: %s', friendName, tostring(reason)))
    end
end

ns.RelayRegisterCommand("checkbags", cmdCheckBags)

-- Totals a stack count per itemId across the player's own bags (0-4) - same real
-- C_Container.GetContainerNumSlots/GetContainerItemID/GetContainerItemInfo shape
-- ItemWatchlist.lua's own currentBagItemCounts() already uses, so this behaves identically to the
-- rest of this project's bag-reading code instead of reinventing it.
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

-- Incoming request: a trusted friend wants to know how many of an item I have in my bags.
-- Always replies, even at 0 - a real "you have none" answer is more honest and useful than
-- silence, and matches AuctionFriendWatch.lua's own "say so honestly, never guess" convention.
ns.RelayRegisterHandler("INVCHECK_REQ", function(sender, itemName)
    itemName = type(itemName) == "string" and itemName:match("^%s*(.-)%s*$") or ""
    if itemName == "" then return end
    if not ns.FeatureEnabled("sophieRelay") or not ns.FeatureEnabled("inventoryCheck") then return end

    local counts = currentBagItemCounts()
    local itemIds = {}
    for itemId in pairs(counts) do itemIds[#itemIds + 1] = itemId end

    -- Name resolution can race the same real WoW client "not cached yet" quirk
    -- AuctionFriendWatch.lua guards against - a bag item's name is USUALLY already cached (it
    -- renders in your own bag UI), but ns.AwaitItemInfo is cheap insurance against the rare case
    -- it genuinely isn't yet (e.g. right after login).
    ns.AwaitItemInfo(itemIds, function()
        local matchedCount = 0
        local wantedLower = itemName:lower()
        for itemId, count in pairs(counts) do
            local ok, name = pcall(ns.GetItemInfo, itemId)
            if ok and type(name) == "string" and name:lower() == wantedLower then
                matchedCount = matchedCount + count
            end
        end
        local sendOk = ns.RelaySendAny(sender, "INVCHECK_REPLY", itemName .. "~" .. tostring(matchedCount))
        if sendOk then
            say(string.format('Told %s I have %d of "%s".', sender, matchedCount, itemName))
        end
    end, 5)
end)

-- Incoming reply: the friend I asked answered.
ns.RelayRegisterHandler("INVCHECK_REPLY", function(sender, data)
    local itemName, countText = (type(data) == "string" and data or ""):match("^(.-)~(.*)$")
    if not itemName or itemName == "" then return end
    local count = tonumber(countText) or 0
    if count > 0 then
        say(string.format('%s has %d of "%s".', sender, count, itemName))
    else
        say(string.format('%s has none of "%s".', sender, itemName))
    end
end)
