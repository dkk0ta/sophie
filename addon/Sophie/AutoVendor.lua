local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 32) - a genuine autonomous
-- ACTION, not just talk - deliberately bounded to low-stakes, already-identified-as-trash items
-- so nothing valuable is ever at risk:
--   - auto-sell: reuses BagJunkAdvisor.lua's exact identification (poor/"gray" quality with a
--     positive vendor sell price) - nothing else is ever touched.
--   - auto-repair: only fires if GetMoney() already covers the full cost - never goes into debt.
--
-- Detected by polling MerchantFrame:IsShown() on a timer rather than registering MERCHANT_SHOW -
-- same "no new RegisterEvent" caution as every other passive feature here. Fires once per
-- merchant-window-open transition, not on every poll while the window stays open.

local POLL_SECONDS = 1
local POOR_QUALITY = 0

local wasMerchantOpen = false

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Vendor", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function formatMoney(copper)
    if type(copper) ~= "number" or copper <= 0 then return "0c" end
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%dg %ds %dc", gold, silver, bronze) end
    if silver > 0 then return string.format("%ds %dc", silver, bronze) end
    return string.format("%dc", bronze)
end

-- GetContainerItemInfo's own `.quality` field is reliable and synchronous (confirmed live on the
-- original build: gray/poor items show quality=0 immediately, no GetItemInfo wait needed). Selling
-- a slot sells the item's ENTIRE stack in that slot, so the reported total multiplies sellPrice by
-- the slot's own stackCount rather than assuming 1.
local function sellJunk(onDone)
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getContainerInfo = (C_Container and C_Container.GetContainerItemInfo) or GetContainerItemInfo
    local getItemLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local useItem = (C_Container and C_Container.UseContainerItem) or UseContainerItem
    if type(getNumSlots) ~= "function" or type(getContainerInfo) ~= "function" or type(useItem) ~= "function" then
        onDone(0, 0)
        return
    end
    local poorSlots, pendingIds = {}, {}
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okInfo, info = pcall(getContainerInfo, bag, slot)
                if okInfo and type(info) == "table" and info.quality == POOR_QUALITY then
                    local link = info.hyperlink
                    if not link then
                        local okLink, fetchedLink = pcall(getItemLink, bag, slot)
                        link = okLink and fetchedLink or nil
                    end
                    poorSlots[#poorSlots + 1] = {
                        bag = bag, slot = slot, link = link,
                        stackCount = type(info.stackCount) == "number" and info.stackCount or 1,
                    }
                    if link and type(info.itemID) == "number" then pendingIds[#pendingIds + 1] = info.itemID end
                end
            end
        end
    end
    if #poorSlots == 0 then onDone(0, 0) return end
    ns.AwaitItemInfo(pendingIds, function()
        local total, count = 0, 0
        for _, entry in ipairs(poorSlots) do
            local okPrice, _n, _l, _q, _il, _ml, _t, _st, _sc, _eq, _ic, sellPrice = false
            if entry.link then
                okPrice, _n, _l, _q, _il, _ml, _t, _st, _sc, _eq, _ic, sellPrice = pcall(ns.GetItemInfo, entry.link)
            end
            if okPrice and type(sellPrice) == "number" and sellPrice > 0 then
                pcall(useItem, entry.bag, entry.slot)
                total = total + sellPrice * entry.stackCount
                count = count + 1
                -- "Implicit preference learning" hook - see ImplicitPreferenceLearning.lua. One-
                -- line observation, no behavior change.
                if type(ns.RecordJunkDisposal) == "function" then ns.RecordJunkDisposal("sell") end
            end
        end
        onDone(count, total)
    end)
end

local function repairIfAffordable()
    if type(CanMerchantRepair) ~= "function" or type(GetRepairAllCost) ~= "function"
        or type(RepairAllItems) ~= "function" then
        return false, 0
    end
    local okCan, canRepair = pcall(CanMerchantRepair)
    if not okCan or not canRepair then return false, 0 end
    local okCost, cost = pcall(GetRepairAllCost)
    if not okCost or type(cost) ~= "number" or cost <= 0 then return false, 0 end
    local okMoney, money = pcall(GetMoney)
    if not okMoney or type(money) ~= "number" or money < cost then return false, cost end
    pcall(RepairAllItems)
    return true, cost
end

local function handleMerchantOpen()
    if not ns.FeatureEnabled("bagJunkAdvisor") then return end
    sellJunk(function(soldCount, soldTotal)
        local repaired, repairCost = repairIfAffordable()
        local parts = {}
        if soldCount > 0 then
            parts[#parts + 1] = string.format("sold %d junk item%s for %s",
                soldCount, soldCount == 1 and "" or "s", formatMoney(soldTotal))
        end
        if repaired then
            parts[#parts + 1] = string.format("repaired your gear for %s", formatMoney(repairCost))
        end
        if #parts > 0 then
            say("Took care of some things while you're here: " .. table.concat(parts, " and ") .. ".")
        end
    end)
end

local function check()
    local isOpen = type(MerchantFrame) == "table" and MerchantFrame.IsShown and MerchantFrame:IsShown()
    if isOpen and not wasMerchantOpen then
        pcall(handleMerchantOpen)
    end
    wasMerchantOpen = isOpen and true or false
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("autoVendor", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Auto-vendor: %s | merchant open: %s",
            tostring(ns.FeatureEnabled("bagJunkAdvisor")), tostring(wasMerchantOpen))
    end)
end

SlashCmdList.SOPHIEVENDORDEBUG = function()
    local merchantExists = type(MerchantFrame) == "table"
    print(string.format(
        "|cff66ccffSophie (vendor debug):|r feature=%s merchantFrameExists=%s currentlyOpen=%s",
        tostring(ns.FeatureEnabled("bagJunkAdvisor")), tostring(merchantExists), tostring(wasMerchantOpen)))
    print(string.format("  UseContainerItem available: %s | CanMerchantRepair available: %s",
        tostring(((C_Container and C_Container.UseContainerItem) or UseContainerItem) ~= nil),
        tostring(type(CanMerchantRepair) == "function")))
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getContainerInfo = C_Container and C_Container.GetContainerItemInfo
    local getItemLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    if type(getNumSlots) == "function" then
        print("  Bag contents (bag:slot quality hyperlink):")
        local any = false
        for bag = 0, 4 do
            local okSlots, slots = pcall(getNumSlots, bag)
            if okSlots and type(slots) == "number" then
                for slot = 1, slots do
                    local okInfo, info = false, nil
                    if type(getContainerInfo) == "function" then
                        okInfo, info = pcall(getContainerInfo, bag, slot)
                    end
                    local okLink, link = pcall(getItemLink, bag, slot)
                    if (okInfo and type(info) == "table" and info.itemID) or (okLink and link) then
                        any = true
                        local isPoor = okInfo and type(info) == "table" and info.quality == POOR_QUALITY
                        local priceText = ""
                        if isPoor and okLink and link then
                            local okPrice, _n, _l, _q, _il, _ml, _t, _st, _sc, _eq, _ic, sellPrice
                                = pcall(ns.GetItemInfo, link)
                            priceText = string.format(" GetItemInfo(link)=ok:%s,sellPrice:%s",
                                tostring(okPrice), tostring(sellPrice))
                        end
                        print(string.format("    %d:%d quality=%s%s %s", bag, slot,
                            (okInfo and type(info) == "table") and tostring(info.quality) or "?",
                            priceText, okLink and tostring(link) or "(no link)"))
                    end
                end
            end
        end
        if not any then print("    (bags appear empty)") end
    end
end
