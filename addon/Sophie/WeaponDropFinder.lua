local _, ns = ...

-- A plain "best sword for me at lvl 32" question matches NONE of the gear-grounding keyword sets:
-- GearBisEnrichment.lua's GEAR_BIS_KEYWORDS has "best gear for"/"best item for" but not "best
-- sword/weapon for"; the bridge's own BIS_KEYWORDS regex (wowtbc/ground.js) doesn't match "sword"
-- either. And even if either matched, the only BiS data source behind them (wowtbc.gg's
-- getBisList) is endgame level-60 pre-raid gear - the wrong category entirely for a leveling
-- question. Without a dedicated handler, this falls all the way through to the AI's own
-- ungrounded recall - exactly the hallucination risk this whole project exists to prevent.
--
-- The real fix: per-dungeon drop data (name/weapon-subtype/quality) with real dungeon level ranges
-- already sits in the exact same ForeverDungeonJournal/DungeonFallback data DungeonLookup.lua
-- reads for "what drops in X" - this is a ZERO-AI-CALL local scan across EVERY dungeon in that
-- data whose level range covers the player's level, filtered by the asked weapon type and the
-- player's own real class/weapon proficiency (DungeonLookup.lua's ns.ItemUnusableByMe tooltip
-- scan, the same technique LootRollAdvisor.lua already trusts for this exact question).
--
-- Deliberately never claims to rank anything as "the best" - there is no real stat-weight/DPS
-- data anywhere in this project to judge that honestly. Just lists the REAL options on record,
-- highest quality first, and says so plainly when nothing real is found near that level - same
-- "never guess" posture as DungeonQuestOverview.lua.

local WEAPON_TYPE_WORDS = {
    { word = "crossbow", subType = "Crossbow" }, -- checked before "bow" so it isn't swallowed by it
    { word = "fist weapon", subType = "Fist Weapon" },
    { word = "off-hand", subType = "Off Hand" },
    { word = "off hand", subType = "Off Hand" },
    { word = "sword", subType = "Sword" },
    { word = "axe", subType = "Axe" },
    { word = "mace", subType = "Mace" },
    { word = "dagger", subType = "Dagger" },
    { word = "staff", subType = "Staff" },
    { word = "polearm", subType = "Polearm" },
    { word = "wand", subType = "Wand" },
    { word = "bow", subType = "Bow" },
    { word = "gun", subType = "Gun" },
    { word = "shield", subType = "Shield" },
    { word = "thrown", subType = "Thrown" },
    -- Checked LAST (below every specific type above) - "best weapon for" alone means any weapon,
    -- never narrowed to one subtype.
    { word = "weapon", subType = nil },
}

local function detectWeaponType(lowered)
    for _, entry in ipairs(WEAPON_TYPE_WORDS) do
        if lowered:find(entry.word, 1, true) then return entry.subType, entry.word end
    end
    return nil, nil
end
-- Exposed for NaturalLanguageCommand.lua's ACTIONS table to decide whether its own trigger phrase
-- actually named a weapon type, without duplicating this list a second time.
ns.DetectWeaponType = detectWeaponType

-- The player's own typed level (if they mentioned one) always wins over the client's real level -
-- "best sword for a level 20 alt" should search level 20, not whatever level this logged-in
-- character actually is.
local function mentionedLevel(lowered)
    local level = lowered:match("level%s*(%d+)") or lowered:match("lvl%s*(%d+)")
    level = level and tonumber(level)
    if level and level > 0 and level <= 255 then return level end
    local okLevel, actual = pcall(UnitLevel, "player")
    if okLevel and type(actual) == "number" and actual > 0 then return actual end
    return nil
end

local function parseLevelRange(levelField)
    if type(levelField) == "number" then return levelField, levelField end
    if type(levelField) == "string" then
        local lo, hi = levelField:match("(%d+)%s*-%s*(%d+)")
        if lo and hi then return tonumber(lo), tonumber(hi) end
        local single = levelField:match("(%d+)")
        if single then return tonumber(single), tonumber(single) end
    end
    return nil, nil
end

-- A dungeon "covers" the player's level with a little headroom BELOW its own stated minimum (a
-- player a few levels under a dungeon's range can usually still queue/run it with a group) but
-- none above - anything already fully outleveled going forward isn't a real option.
local LEVEL_HEADROOM_BELOW = 4

local function dungeonCoversLevel(info, playerLevel)
    local lo, hi = parseLevelRange(info.level)
    if not lo or not hi then return false end
    return playerLevel >= (lo - LEVEL_HEADROOM_BELOW) and playerLevel <= hi
end

local QUALITY_NAME_BY_INDEX = { [0] = "Poor", [1] = "Common", [2] = "Uncommon", [3] = "Rare", [4] = "Epic", [5] = "Legendary" }

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Gear", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- A minimal "item:<id>" link is enough for GameTooltip:SetHyperlink to resolve - no enchant/suffix
-- data is needed just to read the real "can't use this" red requirement line.
local function minimalLink(itemId)
    return type(itemId) == "number" and ("item:" .. itemId) or nil
end

function ns.AnswerWeaponDropQuestion(lowered)
    if not ns.FeatureEnabled("gearGapAdvisor") then return end
    local subType, matchedWord = detectWeaponType(lowered)
    if not matchedWord then return end -- the NL trigger already requires one of these words

    local playerLevel = mentionedLevel(lowered)
    if not playerLevel then
        say("I don't know a level to search by - try again with one, e.g. \"best sword for level 32\".")
        return
    end

    local source = type(ns.DungeonActiveSource) == "function" and ns.DungeonActiveSource()
    if not source then
        say("No dungeon loot data available - DungeonJournal isn't installed, and I have no local copy for this one either.")
        return
    end

    local matches = {}
    for dungeonName, info in pairs(source.DB) do
        if type(info) == "table" and type(info.bosses) == "table" and dungeonCoversLevel(info, playerLevel) then
            for _, boss in ipairs(info.bosses) do
                if type(boss.loot) == "table" and type(boss.name) == "string" then
                    for _, item in ipairs(boss.loot) do
                        -- loot entries are {itemId, name, slotOrType, quality} (DungeonLookup.lua's
                        -- own documented shape for this exact data).
                        if type(item) == "table" and type(item[1]) == "number" and type(item[2]) == "string"
                            and type(item[3]) == "string" and (not subType or item[3]:find(subType, 1, true)) then
                            matches[#matches + 1] = {
                                itemId = item[1], name = item[2],
                                quality = type(item[4]) == "number" and item[4] or 1,
                                dungeon = dungeonName, boss = boss.name,
                            }
                        end
                    end
                end
            end
        end
    end

    if #matches == 0 then
        say(string.format("No real %s drops on record in a dungeon near level %d - I won't guess one.",
            matchedWord, playerLevel))
        return
    end

    -- Drop anything the real tooltip reports as unusable by this character at all (a hard class/
    -- weapon-type restriction) - never recommend something that genuinely can't be equipped, same
    -- technique LootRollAdvisor.lua already trusts for this.
    local usable = {}
    for _, m in ipairs(matches) do
        local link = minimalLink(m.itemId)
        local unusable = link and type(ns.ItemUnusableByMe) == "function" and ns.ItemUnusableByMe(link)
        if not unusable then usable[#usable + 1] = m end
    end
    if #usable == 0 then
        say(string.format("Found %d real %s drop(s) near level %d, but my game client reports none of them are usable by my class.",
            #matches, matchedWord, playerLevel))
        return
    end

    table.sort(usable, function(a, b) return a.quality > b.quality end)

    -- the speech bubble/toast has a hard 400-char display budget
    -- (UI.lua's MAX_CHARS) - the original 5-item, boss-name-included format routinely overflowed
    -- it and got silently "…"-truncated mid-item, so most of the real list never actually reached
    -- the player. Capped tighter (3) and shortened per-item (dungeon name only, dropping the boss
    -- name - the least useful part for "where do I go get this") so a normal answer fits
    -- comfortably inside the budget instead of relying on truncation to save it.
    --
    -- Also dedups by item NAME (not just itemId) - this real data genuinely lists some generic
    -- "Trash Drops" items under more than one boss/wing entry (e.g. the same sword in two
    -- different Scarlet Monastery wings), and showing the identical name twice wastes a scarce
    -- character budget on a repeat instead of a 4th distinct real option.
    local CAP = 3
    local lines, seenNames, totalDistinct = {}, {}, 0
    for _, m in ipairs(usable) do
        if not seenNames[m.name] then
            seenNames[m.name] = true
            totalDistinct = totalDistinct + 1
            if #lines < CAP then
                lines[#lines + 1] = string.format("%s (%s, %s)", m.name, QUALITY_NAME_BY_INDEX[m.quality] or "item", m.dungeon)
            end
        end
    end
    local remaining = totalDistinct - #lines
    say(string.format("Real %s drops near level %d - never a ranked \"best,\" just what's on record: %s%s",
        matchedWord, playerLevel, table.concat(lines, "; "),
        remaining > 0 and string.format(" (+%d more not shown)", remaining) or ""))
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Weapon drop finder: %s", tostring(ns.FeatureEnabled("gearGapAdvisor")))
    end)
end

SlashCmdList.SOPHIEWEAPONDROPDEBUG = function(input)
    print(string.format("|cff66ccffSophie (weapon drop debug):|r feature=%s", tostring(ns.FeatureEnabled("gearGapAdvisor"))))
    if (input or ""):match("%S") then pcall(ns.AnswerWeaponDropQuestion, input:lower()) end
end
