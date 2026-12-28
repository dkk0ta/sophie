local _, ns = ...

-- Two small ideas, both triggered by watching bag contents: is this item worth more at the
-- auction house than at a vendor (and is its category currently in demand, per MarketAdvisor.lua),
-- and does it look like an upgrade over what's currently equipped.
--
-- Watches bags by polling (C_Timer.NewTicker), not CHAT_MSG_LOOT: registering that kind of event
-- has thrown a genuine ADDON_ACTION_FORBIDDEN elsewhere in this project. A timer isn't part of the
-- event/taint system at all, so this gets the same "tell me when something lands" behavior
-- without the risk - at the cost of only noticing a new item within POLL_SECONDS of it arriving,
-- not instantly. /sophiebags does an on-demand full sweep of everything currently in bags, not
-- just what's newly arrived, as a manual complement.
--
-- Reads Sophie's own AH cache (AuctionScan.lua's SophieDB.auctionPrices, filled by
-- /sophiescan). Everything else (item info, inventory slots, container slots) is plain
-- Blizzard API, checked against warcraft.wiki.gg, not guessed and not read from any third-party
-- addon.

local POLL_SECONDS = 2
local MAX_STAMP = 2147483647

local function integer(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

-- Reads, never writes, and never assumes the shape is trustworthy - same validation
-- AuctionScan.lua applies to its own data on load, duplicated here rather than calling a function
-- in that file.
local function cachedAuctionPrice(itemId)
    local db = _G.SophieDB
    local prices = type(db) == "table" and db.auctionPrices
    local entry = type(prices) == "table" and prices[itemId]
    if type(entry) ~= "table" then return nil end
    if not integer(entry.totalListings, 0, MAX_STAMP) or not integer(entry.scannedAt, 0, MAX_STAMP) then return nil end
    if entry.lowestUnitPrice ~= false and not integer(entry.lowestUnitPrice, 0, MAX_STAMP) then return nil end
    return entry
end

local function formatMoney(copper)
    if type(copper) ~= "number" or copper <= 0 then return "0c" end
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%dg %ds %dc", gold, silver, bronze) end
    if silver > 0 then return string.format("%ds %dc", silver, bronze) end
    return string.format("%dc", bronze)
end

-- Is this item's own trade-good category the single priciest one right now, per MarketAdvisor.
-- lua's ranking - "yes demand", not just a raw vendor-vs-AH gap. Takes the ranking as a parameter
-- rather than calling ns.MarketDemand() itself - that function rescans the whole price cache and
-- calls GetItemInfo on every entry, so computing it once per report (see checkBags/bagsReport)
-- instead of once per item avoids redoing that full scan for every single item in a full bag of
-- materials.
local function inDemandNote(itemId, ranked)
    if not ranked or not ranked[1] then return nil end
    local okInfo, _, _, _, _, _, itemType, itemSubType = pcall(ns.GetItemInfo, itemId)
    if not okInfo or itemType ~= "Trade Goods" or type(itemSubType) ~= "string" then return nil end
    if ranked[1].subType == itemSubType then return itemSubType .. " is in high demand right now" end
    return nil
end

-- EquipLoc -> the inventory slot name(s) (Blizzard's own GetInventorySlotInfo names) that item
-- could go into. Two entries for slots a character has a pair of (rings, trinkets, one-handers):
-- the item is compared against whichever of the two is currently weaker. Anything not listed here
-- (including non-equippable EquipLoc values like "") is skipped entirely rather than guessing a
-- slot - wrong slot would silently compare against the wrong item.
local SLOT_NAMES = {
    INVTYPE_HEAD = { "HeadSlot" }, INVTYPE_NECK = { "NeckSlot" }, INVTYPE_SHOULDER = { "ShoulderSlot" },
    INVTYPE_CLOAK = { "BackSlot" }, INVTYPE_CHEST = { "ChestSlot" }, INVTYPE_ROBE = { "ChestSlot" },
    INVTYPE_WAIST = { "WaistSlot" }, INVTYPE_LEGS = { "LegsSlot" }, INVTYPE_FEET = { "FeetSlot" },
    INVTYPE_WRIST = { "WristSlot" }, INVTYPE_HAND = { "HandsSlot" },
    INVTYPE_FINGER = { "Finger0Slot", "Finger1Slot" }, INVTYPE_TRINKET = { "Trinket0Slot", "Trinket1Slot" },
    INVTYPE_WEAPON = { "MainHandSlot", "SecondaryHandSlot" }, INVTYPE_2HWEAPON = { "MainHandSlot" },
    INVTYPE_WEAPONMAINHAND = { "MainHandSlot" }, INVTYPE_WEAPONOFFHAND = { "SecondaryHandSlot" },
    INVTYPE_SHIELD = { "SecondaryHandSlot" }, INVTYPE_HOLDABLE = { "SecondaryHandSlot" },
    INVTYPE_RANGED = { "RangedSlot" }, INVTYPE_RANGEDRIGHT = { "RangedSlot" },
}
-- Exposed so a future ItemAdvisor.lua can look up which slot(s) an item would go into too, without
-- duplicating this same equipLoc -> slot-name table.
ns.SLOT_NAMES = SLOT_NAMES

-- Flagging ANY higher-ilvl item in a matching slot as a "possible upgrade" regardless of armor
-- type would mean e.g. a plate item could be flagged as an upgrade for a leather-wearing class -
-- gear the player literally cannot equip at all. Armor type (Cloth/Leather/Mail/Plate) is a hard
-- class restriction, not a stat tradeoff, so it's checked before anything else here, reusing
-- DungeonLookup.lua's ns.PlayerArmorType() class table rather than a second copy of it.
local ARMOR_TYPES = { Cloth = true, Leather = true, Mail = true, Plate = true }
local function wrongArmorTypeForMe(itemSubType)
    if type(itemSubType) ~= "string" or not ARMOR_TYPES[itemSubType] then return false end -- not an armor item (weapon/jewelry/etc) - nothing to check
    if type(ns.PlayerArmorType) ~= "function" then return false end -- helper not loaded yet - fail open, same as every other optional cross-file lookup here
    local myArmor = ns.PlayerArmorType()
    return myArmor ~= nil and itemSubType ~= myArmor
end

-- the armor-type check above has no weapon
-- equivalent, so a weapon a class can't equip at all (e.g. a polearm for a Priest) could still get
-- flagged as a "possible upgrade". See DungeonLookup.lua's ns.ItemUnusableByMe for why this asks
-- the game client instead of hand-maintaining a weapon-proficiency table.
--
-- gating this to `itemType == "Weapon"` left the exact same hole
-- open for a SHIELD - a Priest (who cannot equip any shield at all) got a real shield drop flagged
-- "possible upgrade (ilvl 55 vs your 45)". A shield's itemType is "Armor" (subType "Shields"), so
-- it passed both this check (not a Weapon) AND wrongArmorTypeForMe above (not one of
-- Cloth/Leather/Mail/Plate) with nothing left to catch it. ns.ItemUnusableByMe's tooltip red-line
-- scan is completely generic - it reads whatever requirement the client itself enforces, never an
-- itemType-specific rule - so there's no reason to restrict it to weapons; broadened to run for
-- every item reaching this far (already confirmed equippable-by-slot via the SLOT_NAMES lookup in
-- possibleUpgrade, so this is never called on something with no equip location at all).
local function equipUnusableForMe(link)
    if type(ns.ItemUnusableByMe) ~= "function" then return false end -- helper not loaded yet - fail open
    return ns.ItemUnusableByMe(link) == true
end

-- Rough and honest on purpose: base item level only, no stat weighting, no spec awareness, no
-- set-bonus or trinket-proc judgement. A real upgrade calculator is a much bigger feature; this
-- just flags "probably worth a look."
local function possibleUpgrade(equipLoc, itemLevel, itemSubType, itemType, link)
    local slots = SLOT_NAMES[equipLoc]
    if not slots or type(itemLevel) ~= "number" then return nil end
    if wrongArmorTypeForMe(itemSubType) then return nil end
    if equipUnusableForMe(link) then return nil end
    local worstLevel, anySlot = nil, false
    for _, slotName in ipairs(slots) do
        local ok, slotId = pcall(GetInventorySlotInfo, slotName)
        if ok and type(slotId) == "number" then
            anySlot = true
            local equippedLink = GetInventoryItemLink("player", slotId)
            -- pcall-guarded - a malformed/stale equipped link should skip just this slot, not
            -- abort the whole scan.
            --
            -- this used to be one line,
            -- `local okInfo, _, _, _, equippedLevel = equippedLink and pcall(ns.GetItemInfo, equippedLink)`.
            -- Lua's `and`/`or` ALWAYS collapse to a single value, even when the right-hand side is
            -- a call that would otherwise return several - so whenever equippedLink was truthy
            -- (i.e. a real item WAS equipped), the whole expression evaluated to just pcall's first
            -- return (`true`), and every value after it (name, link, quality, itemLevel) silently
            -- became nil. That made `type(equippedLevel) == "number"` fail for every actually-
            -- equipped item, reporting ilvl 0 for real gear (confirmed live: a real ilvl-38 item
            -- showed as "ilvl 0"), as if every slot were empty - the opposite of this function's
            -- own intent (0 is meant only for a genuinely EMPTY slot). Fixed by only calling pcall
            -- at all once equippedLink is already known to be truthy, so its real multiple return
            -- values survive into the assignment.
            local level = 0
            if equippedLink then
                local okInfo, _, _, _, equippedLevel = pcall(ns.GetItemInfo, equippedLink)
                if okInfo and type(equippedLevel) == "number" then level = equippedLevel end
            end
            if not worstLevel or level < worstLevel then worstLevel = level end
        end
    end
    if not anySlot or not worstLevel then return nil end
    if itemLevel > worstLevel then return worstLevel end
    return nil
end

-- Exposed so a future QuestAdvisor.lua's quest-reward check can reuse the same upgrade check,
-- rather than duplicating the slot-table logic a third time.
ns.PossibleUpgrade = possibleUpgrade

-- LootRollAdvisor.lua's prompt needs a real comparison against the player's currently-equipped
-- gear, not just raw stats with no ground truth - judging "is this weak/worth it" without that
-- comparison can produce a self-contradictory reply ("Need... this gear is weak... don't waste
-- your roll on trash"). possibleUpgrade() above already computes the real matching-slot equipped
-- item level but only returns a value when it decides it IS an upgrade (collapsing the "not an
-- upgrade" and "no matching slot" cases into the same nil) - not enough to ground the model on a
-- genuine "this is NOT better than what you have" fact. Exposes the raw equipped level instead,
-- so a caller can do its own comparison and state either outcome as a real fact.
local function equippedLevelForEquipLoc(equipLoc)
    local slots = SLOT_NAMES[equipLoc]
    if not slots then return nil end
    local worstLevel, anySlot = nil, false
    for _, slotName in ipairs(slots) do
        local ok, slotId = pcall(GetInventorySlotInfo, slotName)
        if ok and type(slotId) == "number" then
            anySlot = true
            local equippedLink = GetInventoryItemLink("player", slotId)
            local level = 0
            if equippedLink then
                local okInfo, _, _, _, equippedLevel = pcall(ns.GetItemInfo, equippedLink)
                if okInfo and type(equippedLevel) == "number" then level = equippedLevel end
            end
            if not worstLevel or level < worstLevel then worstLevel = level end
        end
    end
    if not anySlot then return nil end
    return worstLevel
end
ns.EquippedLevelForEquipLoc = equippedLevelForEquipLoc

-- Builds the note list for one item (by itemId - no link needed once it's already in a bag slot),
-- or returns nil if there's nothing worth saying about it. ranked is this report's already-
-- computed ns.MarketDemand() result (see inDemandNote) - pass nil to skip demand notes. Gated on
-- item quality before doing any work at all - Rare (blue, 3) and above only, so this doesn't fire
-- for every single green/gray/white trash item landing in bags. Enum.ItemQuality.Rare is the
-- modern name for this; the plain number 3 is kept as the fallback since it's the actual wire
-- value and has never changed across client versions.
local MIN_QUALITY = (type(Enum) == "table" and type(Enum.ItemQuality) == "table" and Enum.ItemQuality.Rare) or 3

local function buildNotes(itemId, ranked)
    local name, link, quality, itemLevel, _, itemType, itemSubType, _, equipLoc, _, sellPrice = ns.GetItemInfo(itemId)
    if type(name) ~= "string" then return nil end
    if type(quality) ~= "number" or quality < MIN_QUALITY then return nil end
    local notes = {}
    local cached = cachedAuctionPrice(itemId)
    if cached and cached.totalListings > 0 and cached.lowestUnitPrice ~= false
        and cached.lowestUnitPrice > (type(sellPrice) == "number" and sellPrice or 0) then
        local demand = inDemandNote(itemId, ranked)
        notes[#notes + 1] = string.format("worth more at AH (%s vs vendor %s)%s",
            formatMoney(cached.lowestUnitPrice), formatMoney(sellPrice), demand and (" - " .. demand) or "")
    end
    local upgradeFrom = possibleUpgrade(equipLoc, itemLevel, itemSubType, itemType, link)
    if upgradeFrom then
        -- `upgradeFrom == 0` means the matching equip slot (for a dual-slot type like rings/
        -- trinkets/one-handers, the WORSE of the two - see SLOT_NAMES/possibleUpgrade) is
        -- genuinely empty, not "you have an ilvl-0 item equipped" - worded explicitly here so a
        -- player with one trinket filled and the second slot empty doesn't read this as
        -- misreading their actually-equipped gear.
        if upgradeFrom == 0 then
            notes[#notes + 1] = string.format("possible upgrade (ilvl %d) - looks like your matching slot is currently empty", itemLevel)
        else
            notes[#notes + 1] = string.format("possible upgrade (ilvl %d vs your %d)", itemLevel, upgradeFrom)
        end
    end
    if #notes == 0 then return nil end
    return name, notes
end

-- Every itemID currently sitting in the player's own bags (0-4; deliberately not the bank - "lands
-- in the bag"). Uses the modern C_Container namespace with the pre-10.0 global fallback, same
-- pattern already used elsewhere in this project.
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

-- Same bag walk as currentBagItemIds, but sums actual stack quantity per itemId rather than just
-- presence/absence - needed so itemsLootedThisSession (below) counts real quantity gained, not
-- just "is this itemId currently in my bags at all". Handles both the modern C_Container.
-- GetContainerItemInfo (returns one table with .stackCount) and the classic multi-return form
-- (texture, itemCount, ...) - falls back to counting the slot as 1 if neither shape is readable,
-- which only ever under- rather than over-counts.
local function currentBagItemQuantities()
    local totals = {}
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    local getItemInfo = (C_Container and C_Container.GetContainerItemInfo) or GetContainerItemInfo
    if type(getNumSlots) ~= "function" or type(getItemId) ~= "function" then return totals end
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okId, itemId = pcall(getItemId, bag, slot)
                if okId and type(itemId) == "number" then
                    local count = 1
                    if type(getItemInfo) == "function" then
                        local okInfo, a, b = pcall(getItemInfo, bag, slot)
                        if okInfo then
                            if type(a) == "table" and type(a.stackCount) == "number" then
                                count = a.stackCount
                            elseif type(b) == "number" then
                                count = b
                            end
                        end
                    end
                    totals[itemId] = (totals[itemId] or 0) + count
                end
            end
        end
    end
    return totals
end

-- nil until the first poll establishes a baseline, so whatever's already in your bags when this
-- loads/reloads never falsely reports as "just arrived".
local knownItemIds

-- The missing "how many items did I actually loot" session stat, exposed the same
-- ns.XThisSession() getter shape used elsewhere for every other stat (zones, deaths, etc). Counts
-- every genuinely-new bag arrival, not just the quality-gated ones that get a toast - a player
-- asking "how much did I loot" means everything, not just the rares.
-- "Items looted this session" is this character's own count, not an account-wide total - unlike
-- cachedAuctionPrice() above, which correctly stays account-wide since AH prices aren't tied to
-- any one character.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.lootAdvisor = type(db.lootAdvisor) == "table" and db.lootAdvisor or {}
    return db.lootAdvisor
end

local itemsLootedThisSession
local function loadSessionCount()
    local s = store()
    if s and type(IsReloadingUi) == "function" and IsReloadingUi() and type(s.itemsLootedThisSession) == "number" then
        itemsLootedThisSession = s.itemsLootedThisSession
    else
        itemsLootedThisSession = 0
        if s then s.itemsLootedThisSession = 0 end
    end
end
loadSessionCount()

ns.ItemsLootedThisSession = function() return itemsLootedThisSession or 0 end

-- nil until the first poll establishes a baseline, same reasoning as knownItemIds above but
-- tracking quantity instead of mere presence.
local knownItemQuantities

local function checkBags()
    if not ns.FeatureEnabled("gearGapAdvisor") then knownItemIds, knownItemQuantities = nil, nil; return end
    local current = currentBagItemIds()
    local currentQuantities = currentBagItemQuantities()
    if knownItemIds and knownItemQuantities then
        -- Computed at most once per tick, only when there's actually something new to check -
        -- most ticks have nothing new, and this call rescans the whole price cache.
        local ranked
        for itemId, count in pairs(currentQuantities) do
            -- itemsLootedThisSession used to increment once per
            -- itemId newly PRESENT in bags, compared against the previous tick's membership only.
            -- Using/consuming/vendoring every copy of an itemId (eating the last food item, using
            -- the last bandage, selling the last stack of ore) removed it from that membership set,
            -- so looting even one more of the SAME item later re-triggered "new" and recounted it -
            -- inflating the session total far past the real number of items actually looted (one
            -- user's 44-minute dungeon run reported 261). Fixed by tracking real stack quantity per
            -- itemId and only ever counting a genuine INCREASE over the last known quantity, so
            -- depleting and re-acquiring the same item no longer double-counts what was already
            -- counted the first time.
            local delta = count - (knownItemQuantities[itemId] or 0)
            if delta > 0 then
                itemsLootedThisSession = (itemsLootedThisSession or 0) + delta
                local s = store()
                if s then s.itemsLootedThisSession = itemsLootedThisSession end
            end
            -- Toast still fires only once per item TYPE newly entering bags (not per quantity tick) -
            -- unchanged from the original behavior.
            if not knownItemIds[itemId] then
                if not ranked then ranked = type(ns.MarketDemand) == "function" and ns.MarketDemand() or false end
                local ok, name, notes = pcall(buildNotes, itemId, ranked or nil)
                if ok and name and ns.ShowToast then ns.ShowToast("Sophie: Loot", name .. " - " .. table.concat(notes, "; ")) end
            end
        end
    end
    knownItemIds, knownItemQuantities = current, currentQuantities
end

C_Timer.NewTicker(POLL_SECONDS, checkBags)

-- On-demand full sweep: everything currently in bags worth a note, not just newly-arrived items -
-- printed as individual chat lines rather than the toast, which would otherwise overwrite itself
-- before more than one item could be read.
local function bagsReport()
    if not ns.FeatureEnabled("gearGapAdvisor") then return end
    local ranked = type(ns.MarketDemand) == "function" and ns.MarketDemand() or nil
    local any = false
    for itemId in pairs(currentBagItemIds()) do
        local ok, name, notes = pcall(buildNotes, itemId, ranked)
        if ok and name then
            any = true
            print("|cff66ccffSophie (bags):|r " .. name .. " - " .. table.concat(notes, "; "))
        end
    end
    if not any then print("|cff66ccffSophie (bags):|r Nothing in your bags worth flagging right now.") end
end

SLASH_SOPHIEBAGS1 = "/sophiebags"
SlashCmdList.SOPHIEBAGS = function() pcall(bagsReport) end
