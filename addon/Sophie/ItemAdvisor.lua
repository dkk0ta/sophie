local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 30) - reads the REAL stats via
-- GetItemInfo/GetItemStats and hands them to the AI directly, so the reasoning is about what the
-- item actually is, not a guess from memory or whatever the player happened to transcribe.
-- /sophieitemcheck <link or name> - shift-click an item into the chat box after typing the
-- command (standard WoW convention) for an exact instance, or just type a plain name for the
-- item's generic definition. Also reachable as "/sophie what's your take on [item link]" via
-- NaturalLanguageCommand.lua's already-pre-wired item-link detection.

local function formatStats(stats)
    if type(stats) ~= "table" or not next(stats) then return nil end
    local lines = {}
    for key, value in pairs(stats) do
        local label = key:gsub("^ITEM_MOD_", ""):gsub("_SHORT$", ""):gsub("_", " "):lower()
        lines[#lines + 1] = string.format("%s %d", label, value)
    end
    table.sort(lines)
    return table.concat(lines, ", ")
end
-- Exposed so QuestAdvisor.lua's AI-judged reward check can reuse the same real stat formatting
-- rather than a second copy of it.
ns.FormatItemStats = formatStats

-- The comparison needs the player's own equipped item in that slot, already readable locally
-- (GearsetAdvisor.lua/GearGapAdvisor.lua do this same lookup for other features). Reuses
-- LootAdvisor.lua's equipLoc -> slot-name table (ns.SLOT_NAMES) rather than duplicating it again.
local function currentlyEquippedDescription(equipLoc)
    local slotNames = type(ns.SLOT_NAMES) == "table" and ns.SLOT_NAMES[equipLoc]
    if not slotNames then return nil end
    local descriptions = {}
    for _, slotName in ipairs(slotNames) do
        local okId, slotId = pcall(GetInventorySlotInfo, slotName)
        if okId and type(slotId) == "number" then
            local okLink, equippedLink = pcall(GetInventoryItemLink, "player", slotId)
            if okLink and equippedLink then
                local okEq, eqName, _, eqQuality, eqIlvl = pcall(ns.GetItemInfo, equippedLink)
                descriptions[#descriptions + 1] = okEq and type(eqName) == "string"
                    and string.format("%s (ilvl %s, quality %s)", eqName, tostring(eqIlvl), tostring(eqQuality))
                    or nil
            else
                descriptions[#descriptions + 1] = "(that slot is empty)"
            end
        end
    end
    if #descriptions == 0 then return nil end
    return table.concat(descriptions, " and ")
end
-- Exposed so QuestAdvisor.lua's AI-judged reward check can reuse the same "what's actually
-- equipped there right now" lookup rather than a second copy of it.
ns.CurrentlyEquippedDescription = currentlyEquippedDescription

local function itemCheck(input)
    if not ns.FeatureEnabled("gearGapAdvisor") then return end
    local fullText = (input or ""):match("^%s*(.-)%s*$")
    if fullText == "" then
        print("|cff66ccffSophie:|r usage: /sophieitemcheck <item link or name> (shift-click an item to link it)")
        return
    end
    -- A plain "/sophie what is your take on [item]" reaches here with the WHOLE sentence (see
    -- NaturalLanguageCommand.lua), not just the bare link - pull the link out of it for the actual
    -- lookup, and keep whatever free text surrounds it as the player's real question instead of
    -- discarding it for a fixed keep-or-sell framing.
    local embeddedLink = type(ns.ExtractItemLinkPattern) == "function" and ns.ExtractItemLinkPattern(fullText) or nil
    local query = embeddedLink or fullText
    local question = nil
    if embeddedLink then
        local without = fullText:gsub(embeddedLink:gsub("(%W)", "%%%1"), ""):match("^%s*(.-)%s*$")
        if without ~= "" then question = without end
    end
    local okInfo, name, link, quality, ilvl, _, itemType, subType, _, equipLoc, _, sellPrice
        = pcall(ns.GetItemInfo, query)
    if not okInfo or type(name) ~= "string" then
        print("|cff66ccffSophie:|r don't have that item's data yet - try shift-clicking it into the "
            .. "chat box, or make sure you've seen it (bags/AH/tooltip) at least once this session.")
        return
    end
    local okStats, stats = pcall(GetItemStats, link or query)
    local statsText = okStats and formatStats(stats) or nil
    local okLevel, level = pcall(UnitLevel, "player")
    local okClass, _, classToken = pcall(UnitClass, "player")
    -- Wires in ImplicitPreferenceLearning.lua's inferred junk-disposal habit (via
    -- PlayerFactIndex.lua's fact store, ported this same batch) - only when a real pattern has
    -- actually been learned (that file isn't ported yet), so this degrades to nil harmlessly.
    local disposalPref = type(ns.GetFact) == "function" and ns.GetFact("junkDisposalPreference") or nil
    local equippedText = currentlyEquippedDescription(equipLoc)
    -- itemType/subType alone in the prompt (below) leaves the class-restriction FACT implicit -
    -- the model would have to correctly reason "Leather means a Druid can't wear this" on its own
    -- every time, which it does not do reliably. Spelling out the mismatch as a given fact (same
    -- ns.PlayerArmorType() table LootAdvisor.lua and DungeonLookup.lua use) is far more reliable
    -- than hoping the model infers it.
    local armorMismatchNote = nil
    if type(subType) == "string" and type(ns.PlayerArmorType) == "function" then
        local myArmor = ns.PlayerArmorType()
        local ARMOR_TYPES = { Cloth = true, Leather = true, Mail = true, Plate = true }
        if myArmor and ARMOR_TYPES[subType] and subType ~= myArmor then
            armorMismatchNote = string.format(
                " IMPORTANT: this is %s armor, but my class can only wear %s - I CANNOT equip this at all.",
                subType, myArmor)
        end
    end
    -- a Strength polearm got called "solid
    -- for a Priest" - Priests can't equip polearms at all. Same fix here: see DungeonLookup.lua's
    -- ns.ItemUnusableByMe for why this asks the game client instead of a hand-maintained table.
    local weaponMismatchNote = nil
    if itemType == "Weapon" and type(link) == "string" and type(ns.ItemUnusableByMe) == "function" then
        if ns.ItemUnusableByMe(link) == true then
            weaponMismatchNote = " IMPORTANT: my game client reports I cannot actually use/equip this weapon at all (a class, level, or weapon-type restriction) - factor that in."
        end
    end
    local ask = question and string.format("My actual question: \"%s\" - answer that directly.", question)
        or "Should I use/keep this, or sell/disenchant it, and why?"
    local prompt = string.format(
        'Here\'s a real item: "%s" (quality %s, item level %s, %s%s)%s%s.%s I\'m a level %s %s.%s%s '
        .. '%s Be specific about what actually matters here, not generic advice. 2-3 short '
        .. 'sentences for my speech bubble.',
        name, tostring(quality), tostring(ilvl), tostring(itemType), subType and (" / " .. subType) or "",
        statsText and (" - stats: " .. statsText) or "", armorMismatchNote or "", weaponMismatchNote or "",
        okLevel and tostring(level) or "?",
        okClass and tostring(classToken) or "character",
        disposalPref and (" FYI, this player " .. disposalPref .. " - factor that into your framing "
            .. "if relevant.") or "",
        equippedText and (" My current gear in that slot: " .. equippedText .. ".") or "", ask)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEITEMCHECK1 = "/sophieitemcheck"
SlashCmdList.SOPHIEITEMCHECK = function(input) pcall(itemCheck, input) end
