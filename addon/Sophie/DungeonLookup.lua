local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 34) - answers "what drops in X"/
-- "what drops off boss Y" questions LOCALLY and INSTANTLY, reading the ForeverDungeonJournal
-- addon's own real boss/loot data (CurseForge: dungeonjournal, author ExehnTV) instead of routing
-- through the AI bridge every time - this data is already structured, already has real item IDs,
-- and doesn't need a round trip at all.
--
-- Reads the LIVE addon's own global table first (DungeonFallback/*.lua's copy, ported this same
-- batch, is only a fallback for when that addon isn't installed/enabled). Every answer says
-- plainly when it's using the offline copy, so staleness is visible rather than silent.

local function liveSource()
    local live = _G.ForeverDungeonJournal_NS
    if type(live) == "table" and type(live.DB) == "table" and next(live.DB) then return live end
    return nil
end

local function activeSource()
    return liveSource() or (type(ns.DungeonFallback) == "table" and type(ns.DungeonFallback.DB) == "table"
        and next(ns.DungeonFallback.DB) and ns.DungeonFallback or nil)
end
-- Exposed so DungeonRecommendation.lua can read the exact same real dungeon data (live
-- ForeverDungeonJournal table, or the offline DungeonFallback copy) without duplicating this
-- live-vs-fallback resolution logic a second time.
ns.DungeonActiveSource = activeSource

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Dungeon", message)
    else print("|cff66ccffSophie (dungeon):|r " .. message) end
end

local function normalize(text)
    if type(text) ~= "string" then return "" end
    return text:lower():gsub("^%s+", ""):gsub("%s+$", "")
end

-- Exact name, then a known alias, then a loose substring match either direction - in that order of
-- confidence, so "stocks" resolves via the alias table rather than coincidentally substring-
-- matching the wrong dungeon.
local function resolveDungeonName(source, query)
    local lowered = normalize(query)
    if lowered == "" then return nil end
    for name in pairs(source.DB) do
        if name:lower() == lowered then return name end
    end
    local aliases = source.DUNGEON_SEARCH_ALIASES
    if type(aliases) == "table" then
        for name, list in pairs(aliases) do
            if type(list) == "table" then
                for _, alias in ipairs(list) do
                    if type(alias) == "string" and alias:lower() == lowered then return name end
                end
            end
        end
    end
    for name in pairs(source.DB) do
        if name:lower():find(lowered, 1, true) or lowered:find(name:lower(), 1, true) then return name end
    end
    return nil
end
-- Exposed so DungeonQuestOverview.lua can resolve GetInstanceInfo()'s real instance name against
-- this same real data (exact/alias/substring match) without duplicating this logic.
ns.ResolveDungeonName = resolveDungeonName

-- Searches every dungeon's boss list for a name/alias match - returns the dungeon name and the
-- boss's own table (so its real .loot list can be read directly).
local function findBoss(source, query)
    local lowered = normalize(query)
    if lowered == "" then return nil end
    for dungeonName, dungeon in pairs(source.DB) do
        local bosses = dungeon.bosses
        if type(bosses) == "table" then
            for _, boss in ipairs(bosses) do
                if type(boss.name) == "string" and boss.name:lower() == lowered then return dungeonName, boss end
                if type(boss.aliases) == "table" then
                    for _, alias in ipairs(boss.aliases) do
                        if type(alias) == "string" and alias:lower() == lowered then return dungeonName, boss end
                    end
                end
            end
        end
    end
    return nil
end

-- Raid boss/loot lookup (DungeonFallback/Raids.lua's FDJ.RAID_DB) - deliberately NOT part of
-- activeSource()/source.DB above: raids have no live-read path at all (the live addon's own
-- per-boss loot table is unreachable outside its file, see Raids.lua's header), and mixing them
-- into FDJ.DB would make DungeonRecommendation.lua's "/sophiedungeon" level-range scan
-- recommend a raid as if it were a queueable 5-man. Always offline; every raid answer says so.
local function raidDB()
    return type(ns.DungeonFallback) == "table" and type(ns.DungeonFallback.RAID_DB) == "table"
        and ns.DungeonFallback.RAID_DB or nil
end

local function findRaidBoss(query)
    local db = raidDB()
    local lowered = normalize(query)
    if not db or lowered == "" then return nil end
    for raidName, raid in pairs(db) do
        local bosses = raid.bosses
        if type(bosses) == "table" then
            for _, boss in ipairs(bosses) do
                if type(boss.name) == "string" and boss.name:lower() == lowered then return raidName, boss end
                if type(boss.aliases) == "table" then
                    for _, alias in ipairs(boss.aliases) do
                        if type(alias) == "string" and alias:lower() == lowered then return raidName, boss end
                    end
                end
            end
        end
    end
    return nil
end

local function resolveRaidName(query)
    local db = raidDB()
    local lowered = normalize(query)
    if not db or lowered == "" then return nil end
    for name in pairs(db) do
        if name:lower() == lowered then return name end
    end
    local aliases = ns.DungeonFallback.RAID_SEARCH_ALIASES
    if type(aliases) == "table" then
        for name, list in pairs(aliases) do
            if type(list) == "table" then
                for _, alias in ipairs(list) do
                    if type(alias) == "string" and alias:lower() == lowered then return name end
                end
            end
        end
    end
    for name in pairs(db) do
        if name:lower():find(lowered, 1, true) or lowered:find(name:lower(), 1, true) then return name end
    end
    return nil
end

-- "loot related to the character should appear first" - doesn't hide anything, just reorders so a
-- capped preview surfaces gear the player can actually wear instead of whatever happened to be
-- first in the data. Only armor TYPE is checked (Cloth/Leather/Mail/Plate) since that's a hard
-- class restriction; weapons, jewelry, and anything without a listed armor type are left in their
-- original order, never pushed to the back.
local ARMOR_BY_CLASS = {
    WARRIOR = "Plate", PALADIN = "Plate", HUNTER = "Mail", SHAMAN = "Mail",
    ROGUE = "Leather", DRUID = "Leather", MAGE = "Cloth", PRIEST = "Cloth", WARLOCK = "Cloth",
}
local OTHER_ARMOR_TYPES = { Cloth = true, Leather = true, Mail = true, Plate = true }

local function playerArmorType()
    local okClass, _, class = pcall(UnitClass, "player")
    return okClass and ARMOR_BY_CLASS[class] or nil
end
-- Exposed so LootAdvisor.lua's live bag/drop upgrade check can reuse this same class->armor-type
-- table, instead of ever flagging a "possible upgrade" for armor the player's class can't equip.
ns.PlayerArmorType = playerArmorType

-- a loot roll on a Strength polearm got called "solid for a
-- Priest, roll need" - a Priest cannot equip a polearm AT ALL (a hard weapon-type restriction,
-- same category of mistake as the armor-type check above), but nothing anywhere checked weapon
-- usability, only armor type. Deliberately NOT hand-maintaining our own weapon-proficiency table
-- here the way ARMOR_BY_CLASS does for armor - real weapon proficiency depends on class, race
-- (e.g. Night Elf bow, Dwarf gun) AND talents (e.g. Paladin 2H swords, Druid 2H maces), which is
-- far too easy to get subtly wrong by hand - the exact mistake this bug report is about.
--
-- A FIRST ATTEMPT used the real Blizzard global IsUsableItem(link) and was shipped with
-- an explicit "genuinely unverified" flag, but a Crossbow
-- (which a Priest also cannot equip at all) was NOT flagged - IsUsableItem came back usable, so
-- the note never appeared and the model went right back to inventing a comparison ("a bit weaker
-- than your wand... better for spellcasting"). IsUsableItem is documented/intended for "can I
-- USE (right-click) this item" (potions, scrolls, on-use trinkets) - it apparently does NOT
-- reliably reflect simple equip-type proficiency the way this needed.
--
-- REPLACED with the standard, well-established addon technique instead: WoW's own tooltip
-- renders a "Requires <Weapon Type>" (or "Requires <Armor Type>", "Requires Level X", etc) line
-- in red text specifically when the player's character cannot use/equip that item - the exact
-- same signal the player sees with their own eyes in the real tooltip. Scanning for that red line
-- on a hidden off-screen tooltip (never the player's visible GameTooltip, so this never flickers
-- their screen) is authoritative because it's reading the client's own already-computed answer,
-- not re-deriving it. STILL GENUINELY UNVERIFIED on this exact server/client build - confirm next
-- time a weapon or armor piece the current character definitely can't use is checked. Fails open
-- (returns nil, meaning "say nothing new") on any error or missing API/template, same
-- conservative stance as every other optional cross-file lookup in this build - never worse than
-- the gap this is fixing, only ever strictly additive.
local scanTooltip = CreateFrame("GameTooltip", "SophieScanTooltip", nil, "GameTooltipTemplate")
scanTooltip:SetOwner(UIParent, "ANCHOR_NONE")

local function hasRedRequirementLine(link)
    if type(link) ~= "string" or link == "" then return nil end
    if type(scanTooltip.SetHyperlink) ~= "function" then return nil end
    local okClear = pcall(scanTooltip.ClearLines, scanTooltip)
    local okSet = okClear and pcall(scanTooltip.SetHyperlink, scanTooltip, link)
    if not okSet then return nil end
    local okLines, numLines = pcall(scanTooltip.NumLines, scanTooltip)
    if not okLines or type(numLines) ~= "number" then return nil end
    -- Line 1 is always just the item's own (colored-by-quality) name - requirement lines, if any,
    -- show up after that.
    for i = 2, numLines do
        local region = _G["SophieScanTooltipTextLeft" .. i]
        if region then
            local okColor, r, g, b = pcall(region.GetTextColor, region)
            local okText, text = pcall(region.GetText, region)
            -- Blizzard's standard "you can't use this" red, same threshold convention tooltip-
            -- scanning addons have used for years - not a wrong-color false positive risk since
            -- ordinary tooltip stat lines are never rendered anywhere close to pure red.
            if okColor and okText and type(text) == "string" and r and r > 0.85 and g and g < 0.3 and b and b < 0.3 then
                return true
            end
        end
    end
    return false
end

local function itemUnusableByMe(link)
    return hasRedRequirementLine(link)
end
-- Exposed so LootAdvisor.lua/LootRollAdvisor.lua/ItemAdvisor.lua can all flag "I cannot equip this
-- weapon at all" instead of just reasoning from itemType/subType text alone.
ns.ItemUnusableByMe = itemUnusableByMe

-- True only for an armor type the player's class definitely CANNOT wear - never true for weapons/
-- jewelry/questItems, which have no armor-type field to check in the first place.
local function isWrongArmorType(item, myArmor)
    if not myArmor then return false end
    local typeField = type(item[3]) == "string" and item[3] or ""
    for armor in pairs(OTHER_ARMOR_TYPES) do
        if armor ~= myArmor and typeField:find(armor, 1, true) then return true end
    end
    return false
end

-- loot entries are {itemId, name, slotOrType, quality} - only the name matters for a spoken line.
-- cap, if given, is for the WHOLE-DUNGEON summary (a handful of items per boss, so a 4+ boss
-- dungeon doesn't produce one giant wall of text) - omitted for a single-boss query, which should
-- show everything that one boss drops.
local function lootNames(lootList, cap)
    local names, total = {}, 0
    if type(lootList) ~= "table" then return names, total end
    local myArmor = playerArmorType()
    local relevant, other = {}, {}
    for _, item in ipairs(lootList) do
        if type(item) == "table" and type(item[2]) == "string" then
            total = total + 1
            if isWrongArmorType(item, myArmor) then other[#other + 1] = item[2]
            else relevant[#relevant + 1] = item[2] end
        end
    end
    for _, name in ipairs(relevant) do
        if cap and #names >= cap then break end
        names[#names + 1] = name
    end
    for _, name in ipairs(other) do
        if cap and #names >= cap then break end
        names[#names + 1] = name
    end
    return names, total
end

function ns.AnswerDungeonLoot(query)
    local source = activeSource()

    -- Raid bosses are checked even if the ordinary 5-man source is unavailable, since they come
    -- from a completely separate, always-offline table (see findRaidBoss's own comment).
    -- NOTE: `source and findBoss(...)` would silently truncate findBoss's second return value
    -- (Lua's `and`/`or` only ever yield one value) - hence the explicit `if` instead.
    local dungeonName, boss
    if source then dungeonName, boss = findBoss(source, query) end
    local raidTag = ""
    if not boss then
        dungeonName, boss = findRaidBoss(query)
        if boss then raidTag = " (offline raid data)" end
    end
    if dungeonName and boss then
        local offlineTag = raidTag ~= "" and raidTag or (liveSource() and "" or " (offline copy, may be out of date)")
        -- One specific boss asked for by name - no cap, show everything that boss drops.
        local items = lootNames(boss.loot)
        if #items == 0 then say(string.format("%s in %s has no listed loot%s.", boss.name, dungeonName, offlineTag))
        else say(string.format("%s (%s) drops: %s%s.", boss.name, dungeonName, table.concat(items, ", "), offlineTag)) end
        return
    end

    local resolved = source and resolveDungeonName(source, query)
    if resolved then
        -- falls through to the existing whole-dungeon-summary branch below
    else
        local raidResolved = resolveRaidName(query)
        if raidResolved then
            local raidBosses = ns.DungeonFallback.RAID_DB[raidResolved].bosses
            local names = {}
            for _, b in ipairs(raidBosses) do
                if type(b.name) == "string" and not b.trash then names[#names + 1] = b.name end
            end
            if #names == 0 then
                say(raidResolved .. " has no listed boss loot (offline raid data).")
            else
                say(string.format('%s has %d boss%s: %s. Ask about one by name for its loot. (offline raid data)',
                    raidResolved, #names, #names == 1 and "" or "es", table.concat(names, ", ")))
            end
            return
        end
        if not source then
            say("No dungeon loot data available - DungeonJournal isn't installed, and I have no local copy for this one either.")
        else
            say("Don't recognize that dungeon or boss name - try the full dungeon name, or a specific boss's name.")
        end
        return
    end
    local offlineTag = liveSource() and "" or " (offline copy, may be out of date)"
    local bosses = source.DB[resolved].bosses
    if type(bosses) ~= "table" or #bosses == 0 then
        say(resolved .. " has no listed boss loot" .. offlineTag .. ".")
        return
    end
    -- A whole-dungeon query lists just the BOSS NAMES rather than dumping every item from every
    -- boss into one wall of text - asking about one by name still gets its full, uncapped loot
    -- list (the branch above this one). "Trash Drops" and "Recipes & Patterns" are addon-internal
    -- category dividers in this data, not real NPCs; the `trash` field is this data's own marker
    -- for one of them, the other has no marker in this snapshot so it's matched by name directly.
    local NON_BOSS_NAMES = { ["Trash Drops"] = true, ["Recipes & Patterns"] = true }
    local names = {}
    for _, b in ipairs(bosses) do
        if type(b.name) == "string" and not b.trash and not NON_BOSS_NAMES[b.name] then
            names[#names + 1] = b.name
        end
    end
    if #names == 0 then
        say(resolved .. " has no listed boss loot" .. offlineTag .. ".")
        return
    end
    say(string.format('%s%s has %d boss%s: %s. Ask about one by name for its loot.',
        resolved, offlineTag, #names, #names == 1 and "" or "es", table.concat(names, ", ")))
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local live = liveSource() ~= nil
        local fallback = type(ns.DungeonFallback) == "table" and type(ns.DungeonFallback.DB) == "table"
        return string.format("Dungeon loot lookup: source=%s",
            live and "DungeonJournal (live)" or (fallback and "local offline copy" or "none available"))
    end)
end

SlashCmdList.SOPHIEDUNGEONLOOTDEBUG = function(input)
    print(string.format("|cff66ccffSophie (dungeon loot debug):|r DungeonJournal live=%s | local fallback=%s",
        tostring(liveSource() ~= nil),
        tostring(type(ns.DungeonFallback) == "table" and type(ns.DungeonFallback.DB) == "table")))
    if (input or ""):match("%S") then pcall(ns.AnswerDungeonLoot, input) end
end

-- asked "what is the lore behind this dungeon in this zone?
-- maraudon?" and the AI fully fabricated the answer - wrong zone ("Azuremire"/"Ashen Wastes"
-- instead of the real Desolace), wrong NPC (Grommash Hellscream, who has nothing to do with
-- Maraudon), wrong race (draenei instead of centaur) - despite the REAL description already
-- sitting unused in this exact data file (`location = "Desolace"`, the real Theradras/Zaetar
-- centaur lore). No existing grounding covered dungeon LORE at all (only boss/loot and level-range
-- recommendations did) - same "answers before grounding it" bug class as the earlier spell-
-- mechanics and macro-syntax fixes, just never hit for dungeons until now. Same attach-real-facts
-- pattern as PlayerFactIndex.lua's EnrichFactQuestion/NaturalLanguageCommand.lua's
-- EnrichQuestQuestion - reuses `resolveDungeonName`'s existing exact-name/alias/substring matching
-- (already handles a dungeon name embedded anywhere in a full free-text question, no change
-- needed there) rather than duplicating it.
local LORE_KEYWORDS = { "lore", "story", "history", "background" }

function ns.EnrichDungeonLoreQuestion(question)
    if type(question) ~= "string" or question == "" then return question end
    local lowered = question:lower()
    local looksLikeLore = false
    for _, keyword in ipairs(LORE_KEYWORDS) do
        if lowered:find(keyword, 1, true) then looksLikeLore = true break end
    end
    if not looksLikeLore then return question end
    local source = activeSource()
    if not source then return question end
    local resolved = resolveDungeonName(source, question)
    if not resolved then return question end
    local info = source.DB[resolved]
    if type(info) ~= "table" or type(info.description) ~= "string" or info.description == "" then
        return question
    end
    return string.format(
        '%s (The real lore/description for %s%s%s: "%s" - use that directly, don\'t invent '
        .. 'different lore, NPCs, or a different zone.)',
        question, resolved,
        type(info.level) == "string" and (" (a level " .. info.level .. " dungeon)") or "",
        type(info.location) == "string" and (" in " .. info.location) or "",
        info.description)
end
