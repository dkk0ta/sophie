local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 30) - an honest need/greed/pass/
-- disenchant READ when a group loot roll starts, never an automatic click. Advisory only, same
-- conservative stance as every other feature here that touches real itemization decisions - a
-- wrong click here has real consequences for other players in the group, so this NEVER rolls for
-- you.
--
-- GENUINELY UNVERIFIED on this server: START_LOOT_ROLL/GetLootRollItemInfo are real, long-
-- standing Blizzard group-loot APIs, but the exact GetLootRollItemInfo return signature has
-- drifted across client versions - run /sophiedebug lootroll next time a roll actually
-- happens to confirm this server's shape before trusting the advice's framing of
-- canNeed/canGreed/canDisenchant.
--
-- A roll window is short-lived (usually under 2 minutes) and this is routed through the SHARED
-- automatic-ask queue like every other proactive asker - if the queue is backed up, advice could
-- genuinely arrive too late to matter. Honest limitation, not silently hidden.

local lastRollId

-- Classic-era API has no single "active spec" flag (retail-only concept) - same heuristic
-- TalentCritique.lua already uses: whichever talent tab has the most points spent is the de facto
-- current spec. Returns nil (not a guess) if the talent API isn't loaded or nothing's been spent
-- yet - advisory context, not worth force-loading Blizzard_TalentUI for.
local function currentSpecName()
    if type(GetNumTalentTabs) ~= "function" or type(GetTalentTabInfo) ~= "function" then return nil end
    local okTabs, numTabs = pcall(GetNumTalentTabs)
    if not okTabs or type(numTabs) ~= "number" then return nil end
    local bestName, bestPoints = nil, 0
    for tabIndex = 1, numTabs do
        local okInfo, tabName, _, pointsSpent = pcall(GetTalentTabInfo, tabIndex)
        if okInfo and type(pointsSpent) == "number" and pointsSpent > bestPoints then
            bestName, bestPoints = tabName, pointsSpent
        end
    end
    return bestName
end

local function currentInstanceName()
    local okIn, inInstance = pcall(IsInInstance)
    if not okIn or not inInstance then return nil end
    local okInfo, name = pcall(GetInstanceInfo)
    if okInfo and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- Gate on quality before even building a prompt - Rare (blue) and above only, same threshold and
-- reasoning as LootAdvisor.lua's bag-watcher: a plain green/white crafting-material roll isn't
-- worth spending a live AI ask on.
local MIN_QUALITY = (type(Enum) == "table" and type(Enum.ItemQuality) == "table" and Enum.ItemQuality.Rare) or 3

local function askRollAdvice(rollId)
    if type(GetLootRollItemInfo) ~= "function" then return end
    local okInfo, _, name, _, quality, _, canNeed, canGreed, canDisenchant = pcall(GetLootRollItemInfo, rollId)
    if not okInfo or type(name) ~= "string" or name == "" then return end
    if type(quality) ~= "number" or quality < MIN_QUALITY then return end
    local okClass, _, classToken = pcall(UnitClass, "player")
    -- Sends the item's real link/ID, not just its name, so real stats can actually be read.
    local okLink, link = pcall(GetLootRollItemLink, rollId)
    local hasLink = okLink and type(link) == "string" and link ~= ""
    -- A freshly-dropped, never-before-seen item genuinely isn't cached client-side yet - calling
    -- this as early as possible (right as the roll starts) gives the server fetch the most
    -- possible head start to land before it's needed. Real, documented Blizzard API
    -- (RequestLoadItemDataByID), same one used by addons like TSM/Auctionator for this purpose.
    if hasLink and type(C_Item) == "table" and type(C_Item.RequestLoadItemDataByID) == "function"
        and type(ns.GetItemInfoInstant) == "function" then
        local okId, itemId = pcall(ns.GetItemInfoInstant, link)
        if okId and type(itemId) == "number" then pcall(C_Item.RequestLoadItemDataByID, itemId) end
    end
    -- Telling the model "look up its real stats first - don't guess from the name alone" would be
    -- a dead end: the model has NO way to look anything up (qwenClient.js has no tool-calling, no
    -- internet, no item database), so that instruction would only invite it to invent
    -- plausible-but-wrong stats. Instead, actually reads the real stats/type via GetItemStats/
    -- ns.GetItemInfo (same helpers ItemAdvisor.lua/DungeonLookup.lua already use) and gives them
    -- directly instead of an empty instruction to "look it up."
    local itemRef = hasLink and link or ('"' .. name .. '"')
    local lookupInstruction = ""
    -- Hoisted out of the `if hasLink` block below (where they're actually set) so the hard
    -- constraint built further down can see them - they were declared `local` INSIDE that block
    -- before, which would have silently read as nil outside it and made the fix below a no-op.
    local armorNote, weaponNote, upgradeNote
    if hasLink then
        local okStats, stats = pcall(GetItemStats, link)
        local statsText = okStats and type(ns.FormatItemStats) == "function" and ns.FormatItemStats(stats) or nil
        local okItemInfo, _, _, _, itemLevel, _, itemType, subType, _, equipLoc = pcall(ns.GetItemInfo, link)
        -- With no real comparison against currently-equipped gear,
        -- the model could judge "is this weak/worth it" from nothing and produce a self-contradicting
        -- reply ("Need... this gear is weak... don't waste your roll on trash"). Same fix pattern
        -- as armorNote/weaponNote below - give it the real fact instead of letting it guess.
        if okItemInfo and type(itemLevel) == "number" and type(equipLoc) == "string"
            and type(ns.EquippedLevelForEquipLoc) == "function" then
            local okEquipped, equippedLevel = pcall(ns.EquippedLevelForEquipLoc, equipLoc)
            if okEquipped and type(equippedLevel) == "number" then
                if equippedLevel == 0 then
                    upgradeNote = string.format(" FACT: your matching equip slot for this item type is currently empty, so this would be a straightforward upgrade.")
                elseif itemLevel > equippedLevel then
                    upgradeNote = string.format(" FACT: this is ilvl %d, higher than your currently equipped ilvl %d in that slot - a real upgrade by item level.", itemLevel, equippedLevel)
                else
                    upgradeNote = string.format(" FACT: this is ilvl %d, NOT higher than your currently equipped ilvl %d in that slot - by item level alone, this is not an upgrade.", itemLevel, equippedLevel)
                end
            end
        end
        if okItemInfo and type(subType) == "string" and type(ns.PlayerArmorType) == "function" then
            local myArmor = ns.PlayerArmorType()
            local ARMOR_TYPES = { Cloth = true, Leather = true, Mail = true, Plate = true }
            if myArmor and ARMOR_TYPES[subType] and subType ~= myArmor then
                armorNote = string.format(" This is %s armor - my class can only wear %s, so I CANNOT equip it at all.",
                    subType, myArmor)
            end
        end
        -- "The Libram of Divinity is a good item for a Priest" -
        -- a Libram is a Paladin-only relic, and the Priest in question CANNOT equip it at all.
        -- ns.ItemUnusableByMe's tooltip scan (below) should catch this in theory, but a relic that
        -- JUST dropped is often not cached client-side yet (see the RequestLoadItemDataByID
        -- comment above) - the tooltip hasn't rendered its "Classes: Paladin" line yet, so the
        -- scan finds no red line and silently reports the item as usable. subType from GetItemInfo
        -- is available immediately (no caching involved), and relic subtypes are a small, fixed,
        -- hard-coded Blizzard rule that never changes - a direct check here doesn't have the
        -- tooltip-timing gap the generic scan does.
        if okItemInfo and type(subType) == "string" and okClass and type(classToken) == "string" then
            local RELIC_CLASS = { Libram = "PALADIN", Idol = "DRUID", Totem = "SHAMAN", Sigil = "DEATHKNIGHT" }
            local requiredClass = RELIC_CLASS[subType]
            if requiredClass and requiredClass ~= classToken then
                armorNote = string.format(" This is a %s - only %ss can use relics of this type, so I CANNOT equip it at all.",
                    subType, requiredClass:sub(1, 1) .. requiredClass:sub(2):lower())
            end
        end
        -- a Strength polearm got called "solid for a Priest, roll
        -- need" - Priests can't equip polearms at all. See DungeonLookup.lua's ns.ItemUnusableByMe
        -- for why this asks the game client instead of hand-maintaining a weapon-proficiency table.
        --
        -- gating this to `itemType == "Weapon"` left the identical
        -- hole open for a SHIELD (itemType "Armor", subType "Shields" - not a Weapon, and not one
        -- of the Cloth/Leather/Mail/Plate types the armor-type check above covers) - the same
        -- Priest who cannot equip any shield at all could still get "Need it" advice on one.
        -- ns.ItemUnusableByMe's tooltip scan is generic (reads the client's own real requirement
        -- line, not an itemType-specific rule), so there's no reason to restrict it to weapons.
        if okItemInfo and type(ns.ItemUnusableByMe) == "function" then
            if ns.ItemUnusableByMe(link) == true then
                weaponNote = " IMPORTANT: my game client reports I cannot actually use/equip this item at all (a class, level, or type restriction) - factor that in, it may make rolling need pointless."
            end
        end
        lookupInstruction = string.format("Real data - %s%s%s%s%s%s ",
            okItemInfo and tostring(itemType) or "item", (okItemInfo and type(subType) == "string") and (" / " .. subType) or "",
            statsText and (", stats: " .. statsText) or "", upgradeNote or "", armorNote or "", weaponNote or "")
    end
    local specName = currentSpecName()
    local whoAmI = okClass and tostring(classToken) or "character"
    if specName then whoAmI = specName .. " " .. whoAmI end
    local instanceName = currentInstanceName()
    local whereClause = instanceName and (" (in " .. instanceName .. ")") or ""
    -- Even with the armorNote/weaponNote already in the prompt, the model can still answer "Need
    -- it. Your class can't use leather, so pass or disenchant." - a self-contradicting verdict,
    -- since the armor/weapon note alone isn't a strong enough constraint to stop a reflexive
    -- "Need it" opener. An explicit hard rule when the item is known-unusable closes that gap,
    -- same "never let the model quietly ignore a real fact" pattern used elsewhere in this
    -- project (dungeon-lore grounding, hallucination audits).
    --
    -- That hard rule must not say "Pass or Disenchant" unconditionally whenever the item is
    -- known-unusable, since disenchant may not actually be an option for THIS roll
    -- (canDisenchant can be false - e.g. no disenchanter in the group, or the item simply isn't
    -- disenchantable) - recommending "disenchant" when that choice was never actually available
    -- would be a new, different flavor of the same "don't let the model recommend something
    -- impossible" bug this whole rule exists to prevent. Narrowed to the one choice that's
    -- ALWAYS available (Pass) when disenchant specifically isn't, so the constraint can never
    -- itself suggest an impossible action.
    local hardConstraint
    if armorNote or weaponNote then
        if canDisenchant then
            hardConstraint = " Since I genuinely cannot equip this item, your answer MUST recommend Pass or Disenchant, NEVER Need - do not say \"Need it\" anywhere, even as an opening word before correcting yourself."
        else
            hardConstraint = " Since I genuinely cannot equip this item AND disenchant isn't an option for this roll, your answer MUST recommend Pass, NEVER Need and NEVER Disenchant - do not say \"Need it\" anywhere, even as an opening word before correcting yourself."
        end
    else
        hardConstraint = ""
    end
    local prompt = string.format(
        "A group loot roll just started on %s%s (quality %s). %sI can need=%s, greed=%s, "
        .. "disenchant=%s. I'm a %s. Should I roll need, greed, pass, or disenchant for my own "
        .. "character, and why - one short honest line for my speech bubble?%s Just advise, "
        .. "don't assume I've already rolled anything.",
        itemRef, whereClause, tostring(quality), lookupInstruction, tostring(canNeed), tostring(canGreed),
        tostring(canDisenchant), whoAmI, hardConstraint)
    ns.EnqueueAutomaticAsk(prompt)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("START_LOOT_ROLL")
frame:SetScript("OnEvent", function(_, _, rollId)
    if not ns.FeatureEnabled("dungeonBossBriefing") then return end
    lastRollId = rollId
    pcall(askRollAdvice, rollId)
end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Loot roll advisor: %s | last roll seen: %s",
            tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(lastRollId ~= nil))
    end)
end

SlashCmdList.SOPHIELOOTROLLDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (loot roll debug):|r feature=%s GetLootRollItemInfo=%s lastRollId=%s",
        tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(type(GetLootRollItemInfo) == "function"),
        tostring(lastRollId)))
end
