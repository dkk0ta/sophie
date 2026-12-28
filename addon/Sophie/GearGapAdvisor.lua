local _, ns = ...

-- /sophiegear: lists currently empty equip slots (no ring, no trinket, etc.) - easy to forget
-- about while leveling since nothing prompts you to fill them. On-demand only, plain
-- GetInventorySlotInfo/GetInventoryItemID - no hook, no timer.

-- Cosmetic-only slots (Shirt, Tabard) are deliberately excluded - leaving those empty is a normal
-- choice, not a gap worth flagging. RangedSlot is included even though most non-hunter classes
-- never fill it - a known false positive for them, not worth a class-detection table for.
local SLOTS = { "HeadSlot", "NeckSlot", "ShoulderSlot", "BackSlot", "ChestSlot", "WristSlot",
    "HandsSlot", "WaistSlot", "LegsSlot", "FeetSlot", "Finger0Slot", "Finger1Slot",
    "Trinket0Slot", "Trinket1Slot", "MainHandSlot", "SecondaryHandSlot", "RangedSlot" }

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Gear Check", message)
    else print("|cff66ccffSophie (gear):|r " .. message) end
end

local function gearGapReport()
    if not ns.FeatureEnabled("gearGapAdvisor") then return end
    local empty = {}
    for _, slotName in ipairs(SLOTS) do
        local okSlot, slotId = pcall(GetInventorySlotInfo, slotName)
        if okSlot and type(slotId) == "number" then
            local okItem, itemId = pcall(GetInventoryItemID, "player", slotId)
            if okItem and itemId == nil then
                empty[#empty + 1] = slotName:gsub("Slot$", "")
            end
        end
    end
    if #empty == 0 then
        say("Every gear slot is filled.")
    else
        say("Empty slots: " .. table.concat(empty, ", "))
    end
end

SLASH_SOPHIEGEAR1 = "/sophiegear"
SlashCmdList.SOPHIEGEAR = function() pcall(gearGapReport) end
