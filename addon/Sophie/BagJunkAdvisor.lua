local _, ns = ...

-- /sophiejunk: totals the vendor sell price of poor-quality ("gray"/junk) items currently in
-- bags, so there's a quick answer to "is a vendor run worth it" without opening every bag slot's
-- tooltip. On-demand only - no bag-watcher ticker needed for this one, it's a point-in-time total.

local function formatMoney(copper)
    if type(copper) ~= "number" or copper <= 0 then return "0c" end
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%dg %ds %dc", gold, silver, bronze) end
    if silver > 0 then return string.format("%ds %dc", silver, bronze) end
    return string.format("%dc", bronze)
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Bag Junk", message)
    else print("|cff66ccffSophie (junk):|r " .. message) end
end

local POOR_QUALITY = 0

-- GetItemInfo(itemId) never resolves on this client, even after waiting, even for long-
-- established classic item IDs - a bare numeric id would silently be treated as "not poor, skip",
-- so real junk never showed up. GetContainerItemInfo's own `.quality` field is reliable and
-- synchronous instead (confirmed live - gray items show quality=0 immediately). sellPrice still
-- needs GetItemInfo, but calling it with the already-resolved LINK string (not the bare numeric
-- id) succeeds where the bare id never did.
local function junkReport()
    if not ns.FeatureEnabled("bagJunkAdvisor") then return end
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getContainerInfo = (C_Container and C_Container.GetContainerItemInfo) or GetContainerItemInfo
    local getItemLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    if type(getNumSlots) ~= "function" or type(getContainerInfo) ~= "function" then
        say("Can't read bag contents on this client.")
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
                        link = link,
                        stackCount = type(info.stackCount) == "number" and info.stackCount or 1,
                    }
                    if link and type(info.itemID) == "number" then pendingIds[#pendingIds + 1] = info.itemID end
                end
            end
        end
    end
    if #poorSlots == 0 then
        say("No junk-quality items in your bags right now.")
        return
    end
    ns.AwaitItemInfo(pendingIds, function()
        local total, count = 0, 0
        for _, entry in ipairs(poorSlots) do
            -- A real off-by-one bug class elsewhere in the original build: one placeholder short
            -- before sellPrice would actually receive itemTexture instead - any gray item whose
            -- texture fileID happened to be a plausible-looking number would inflate the total
            -- with a bogus price. Kept the full positional list explicit here, same guard.
            local okPrice, _n, _l, _q, _il, _ml, _t, _st, _sc, _eq, _ic, sellPrice = false
            if entry.link then
                okPrice, _n, _l, _q, _il, _ml, _t, _st, _sc, _eq, _ic, sellPrice = pcall(ns.GetItemInfo, entry.link)
            end
            if okPrice and type(sellPrice) == "number" and sellPrice > 0 then
                total = total + sellPrice * entry.stackCount
                count = count + 1
            end
        end
        if count == 0 then
            say("No junk-quality items in your bags right now.")
        else
            say(string.format("%d junk item%s in your bags worth %s at a vendor.", count, count == 1 and "" or "s", formatMoney(total)))
        end
    end)
end

SLASH_SOPHIEJUNK1 = "/sophiejunk"
SlashCmdList.SOPHIEJUNK = function() pcall(junkReport) end
