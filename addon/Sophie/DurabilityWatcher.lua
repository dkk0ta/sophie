local _, ns = ...

-- Toasts once when any equipped item's durability drops below WARN_PERCENT, so a repair need
-- doesn't go unnoticed until something breaks mid-fight. Timer-polled (GetInventoryItemDurability
-- is plain, always-public API - no RegisterEvent needed or used here).

local POLL_SECONDS = 30
local WARN_PERCENT = 25

-- Standard equippable slot IDs (1-18ish); durability-bearing slots only (weapons/armor), skipping
-- the non-durability slots (Shirt/Tabard/rings/trinkets/neck/back have no durability at all -
-- GetInventoryItemDurability already returns nil for those, so this list is a minor optimization,
-- not a correctness requirement).
local SLOT_NAMES = { "HeadSlot", "ShoulderSlot", "ChestSlot", "WaistSlot", "LegsSlot", "FeetSlot",
    "WristSlot", "HandsSlot", "BackSlot", "MainHandSlot", "SecondaryHandSlot", "RangedSlot" }

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Durability", message)
    else print("|cff66ccffSophie (durability):|r " .. message) end
end

-- Warned-this-dip state per slot, so this fires once when crossing the threshold going down, not
-- every single poll while it stays low, and resets once durability goes back up (repaired).
local warned = {}

local function check()
    if not ns.FeatureEnabled("durabilityWatcher") then return end
    for _, slotName in ipairs(SLOT_NAMES) do
        local okSlot, slotId = pcall(GetInventorySlotInfo, slotName)
        if okSlot and type(slotId) == "number" then
            local okDur, current, maximum = pcall(GetInventoryItemDurability, slotId)
            if okDur and type(current) == "number" and type(maximum) == "number" and maximum > 0 then
                local percent = (current / maximum) * 100
                if percent < WARN_PERCENT then
                    if not warned[slotId] then
                        warned[slotId] = true
                        say(string.format("%s is at %d%% durability - might be worth a repair soon.", slotName, math.floor(percent)))
                    end
                else
                    warned[slotId] = nil
                end
            end
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("durabilityWatcher", check, nil) end)
