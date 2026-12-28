local _, ns = ...

-- Flags a newly-arrived bag item that teaches an uncollected mount or battle pet. Separate small
-- bag-diff timer, matching this addon's one-ticker-per-file pattern.
--
-- Mount check: C_MountJournal.GetMountFromItem(itemID) -> mountID, then
-- GetMountInfoByID(mountID)'s 11th return value is isCollected. Pet check is weaker -
-- C_PetJournal.GetPetInfoByItemID(itemID) returns the species an item teaches if it's a pet-
-- teaching item, but there is no documented "is this a pet cage" check and no documented collected
-- flag from that call; collection status is a second call,
-- C_PetJournal.GetNumCollectedInfo(speciesId) -> numCollected. Calling GetPetInfoByItemID on an
-- item that doesn't teach a pet is assumed to fail/return nil rather than throw - wrapped in pcall
-- either way.

local POLL_SECONDS = 2

local function mountAlert(itemId)
    if type(C_MountJournal) ~= "table" or type(C_MountJournal.GetMountFromItem) ~= "function"
        or type(C_MountJournal.GetMountInfoByID) ~= "function" then return nil end
    local okMount, mountId = pcall(C_MountJournal.GetMountFromItem, itemId)
    if not okMount or type(mountId) ~= "number" then return nil end
    local okInfo, name, _, _, _, _, _, _, _, _, isCollected = pcall(C_MountJournal.GetMountInfoByID, mountId)
    if not okInfo or type(name) ~= "string" then return nil end
    if isCollected then return nil end
    return "new mount: " .. name
end

local function petAlert(itemId)
    if type(C_PetJournal) ~= "table" or type(C_PetJournal.GetPetInfoByItemID) ~= "function"
        or type(C_PetJournal.GetNumCollectedInfo) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, _, speciesId = pcall(C_PetJournal.GetPetInfoByItemID, itemId)
    if not ok or type(name) ~= "string" or type(speciesId) ~= "number" then return nil end
    local okCount, numCollected = pcall(C_PetJournal.GetNumCollectedInfo, speciesId)
    if not okCount or type(numCollected) ~= "number" or numCollected > 0 then return nil end
    return "new pet: " .. name
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Collection", message)
    else print("|cff66ccffSophie (collection):|r " .. message) end
end

local function currentBagItemIds()
    local ids = {}
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    if type(getNumSlots) ~= "function" or type(getItemId) ~= "function" then return ids end
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okId, itemId = pcall(getItemId, bag, slot)
                if okId and type(itemId) == "number" then ids[itemId] = true end
            end
        end
    end
    return ids
end

local knownItemIds

local function checkBags()
    if not ns.FeatureEnabled("durabilityWatcher") then knownItemIds = nil; return end
    local current = currentBagItemIds()
    if knownItemIds then
        for itemId in pairs(current) do
            if not knownItemIds[itemId] then
                local note = mountAlert(itemId) or petAlert(itemId)
                if note then say(note) end
            end
        end
    end
    knownItemIds = current
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("collectionAlert", checkBags, nil) end)
