local _, ns = ...

-- Food/water supply nudge: checks whether your bags have ANY food-type and water-type consumable
-- at all, and nudges once in a while if both are completely empty.

local POLL_SECONDS = 120
local NUDGE_COOLDOWN = 1800

local lastNudgeAt = 0

-- time() (real wall clock), not GetTime() - lastNudgeAt is PERSISTED into SophieDB and
-- restored across logins (specifically so a plain in-memory local wouldn't reset the elapsed
-- time to 0 and re-nag every /reload). But GetTime() only counts up from when the CURRENT client
-- process started - after a real relog (not just a /reload), a previous session's GetTime()-based
-- value can read as AHEAD of the new session's clock, silently blocking this nudge for hours.
-- time() (seconds since the Unix epoch) is stable across both reload AND relog.
-- Storage is per-character, not account-wide: account-wide storage could suppress a genuine
-- low-supply nudge on one alt because a DIFFERENT alt was nudged recently.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.supplyNudge = type(db.supplyNudge) == "table" and db.supplyNudge or {}
    return db.supplyNudge
end

local restoredNudgeState = false
local function restoreNudgeState()
    local saved = store()
    if saved and type(saved.lastNudgeAt) == "number" then lastNudgeAt = saved.lastNudgeAt end
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Supplies", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function hasConsumableTag(nameFragment)
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    if type(getNumSlots) ~= "function" or type(getItemId) ~= "function" then return true end -- unknown, don't nag
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okId, itemId = pcall(getItemId, bag, slot)
                if okId and type(itemId) == "number" then
                    local okInfo, name, _, _, _, _, itemType, subType = pcall(ns.GetItemInfo, itemId)
                    if okInfo and itemType == "Consumable" and subType == "Food & Drink"
                        and type(name) == "string" and name:lower():find(nameFragment, 1, true) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function checkSupplies()
    if not restoredNudgeState then restoredNudgeState = true; restoreNudgeState() end
    if not ns.FeatureEnabled("supplyNudge") then return end
    if time() - lastNudgeAt < NUDGE_COOLDOWN then return end
    local hasFood = hasConsumableTag("bread") or hasConsumableTag("meat") or hasConsumableTag("fish")
        or hasConsumableTag("fruit") or hasConsumableTag("cheese") or hasConsumableTag("ration")
    local hasWater = hasConsumableTag("water") or hasConsumableTag("juice") or hasConsumableTag("ale")
        or hasConsumableTag("wine") or hasConsumableTag("milk")
    if hasFood and hasWater then return end
    lastNudgeAt = time()
    local saved = store()
    if saved then saved.lastNudgeAt = lastNudgeAt end
    local missing = (not hasFood and not hasWater) and "food or water" or (not hasFood and "food" or "water")
    say(string.format("You're out of %s - might want to restock before you need it.", missing))
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("supplyNudge", checkSupplies, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Supply nudge: %s | last nudge: %s",
            tostring(ns.FeatureEnabled("supplyNudge")),
            lastNudgeAt > 0 and string.format("%.0fs ago", time() - lastNudgeAt) or "never")
    end)
end
