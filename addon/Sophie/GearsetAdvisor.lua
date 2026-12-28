local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 27) - GearGapAdvisor.lua already
-- checks for EMPTY slots; this reasons about the actual ITEMS in every slot together, an "is this
-- overall close to optimal for my level/class" read that only genuine judgment over real stats can
-- give (not a per-slot upgrade-or-not binary like a future ItemAdvisor.lua, the whole set at once).
-- Pulls the same ns.GetItemInfo seam GearGapAdvisor.lua/LootAdvisor.lua already use, just across
-- every equip slot instead of one item.

local SLOTS = {
    "HeadSlot", "NeckSlot", "ShoulderSlot", "BackSlot", "ChestSlot", "WristSlot",
    "HandsSlot", "WaistSlot", "LegsSlot", "FeetSlot", "Finger0Slot", "Finger1Slot",
    "Trinket0Slot", "Trinket1Slot", "MainHandSlot", "SecondaryHandSlot",
}

-- Name + ilvl only, not every stat - the original build found live that a full per-item
-- description across 16 equipped slots routinely blew past the transport's message budget.
local function describeSlot(slotName)
    local okId, slotId = pcall(GetInventorySlotInfo, slotName)
    if not okId or type(slotId) ~= "number" then return nil end
    local okLink, link = pcall(GetInventoryItemLink, "player", slotId)
    if not okLink or not link then return nil end
    local okInfo, name, _, _, ilvl = pcall(ns.GetItemInfo, link)
    if not okInfo or type(name) ~= "string" then return link end
    return string.format("%s (%s)", name, tostring(ilvl))
end

local function gearsetCheck()
    if not ns.FeatureEnabled("gearGapAdvisor") then return end
    local lines = {}
    for _, slotName in ipairs(SLOTS) do
        local description = describeSlot(slotName)
        if description then lines[#lines + 1] = description end
    end
    if #lines == 0 then
        print("|cff66ccffSophie:|r you don't have anything equipped to look at yet.")
        return
    end
    local okLevel, level = pcall(UnitLevel, "player")
    local okClass, _, classToken = pcall(UnitClass, "player")
    local okZone, zone = pcall(GetZoneText)
    local itemsText = table.concat(lines, " | ")
    local template = "My equipped gear: %s. Level %s %s near %s. Infer my likely spec from this "
        .. "gear, rate how close to optimal this is, and name ONLY the single weakest piece and "
        .. "what KIND of upgrade it needs (stat type or slot, e.g. 'more spellpower' or 'a trinket "
        .. "with haste'). Do NOT name a specific replacement item or where it drops unless you are "
        .. "certain it's real - naming a made-up item is worse than giving no suggestion. Keep your "
        .. "ENTIRE reply under 350 characters total - this is a hard limit, not a suggestion."
    local levelText, classText = okLevel and tostring(level) or "?", okClass and tostring(classToken) or "character"
    local zoneText = okZone and zone ~= "" and zone or "my zone"
    -- Same hard safety net as the original: truncate the item list rather than risk going over the
    -- transport's own message-size limit.
    local budget = 600 - #string.format(template, "", levelText, classText, zoneText)
    if #itemsText > budget then itemsText = itemsText:sub(1, budget - 3) .. "..." end
    local ok, reason = ns.Ask(string.format(template, itemsText, levelText, classText, zoneText))
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEGEARSET1 = "/sophiegearset"
SlashCmdList.SOPHIEGEARSET = function() pcall(gearsetCheck) end
