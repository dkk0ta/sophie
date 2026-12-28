local _, ns = ...

-- /sophiecraft: at an open profession window, suggests the best known recipe to craft next
-- for a skill-up, with a reagent cost estimate from Sophie's own AH price cache (AuctionScan.lua,
-- filled by /sophiescan) where it has one.
--
-- No guide text, no external data at all - purely live Blizzard profession API plus Sophie's own
-- AH cache.
--
-- Every C_TradeSkillUI field/function here was checked against real documentation
-- (warcraft.wiki.gg), not guessed:
--   GetAllRecipeIDs() -> recipeID[]
--   GetRecipeInfo(recipeID) -> { name, learned, canSkillUp, relativeDifficulty (Enum.
--     TradeskillRelativeDifficulty: 0 Optimal/1 Medium/2 Easy/3 Trivial), recipeID, ... }
--   GetRecipeNumReagents(recipeID) -> count
--   GetRecipeReagentInfo(recipeID, reagentIndex) -> name, icon, reagentCount, playerReagentCount
--   GetRecipeReagentItemLink(recipeID, reagentIndex) -> itemLink
-- All four reagent/recipe-list functions date from patch 7.0.3 (Legion) and were removed in
-- 10.0.0 (Dragonflight's crafting overhaul, which replaced them with a quality/schematic system).
-- This server's client is confirmed at least patch 8.3 (C_AuctionHouse exists, added then) and is
-- NOT assumed to be on Dragonflight's profession revamp, which is a much bigger UI change - this
-- targets the 7.0.3-10.0.0 window deliberately, the API most likely to actually be present. Every
-- call is still wrapped in an existence check and a pcall, so if this server turns out to be on
-- the newer or (impossibly, given C_AuctionHouse) older API, this reports that honestly rather
-- than erroring.
--
-- Read-only against SophieDB.auctionPrices - the same defensive shape-validation
-- MarketAdvisor.lua uses.

local MAX_STAMP = 2147483647
local DIFFICULTY_NAMES = { [0] = "optimal", [1] = "medium", [2] = "easy", [3] = "trivial" }

local function integer(value, low, high)
    return type(value) == "number" and value == math.floor(value) and value >= low and value <= high
end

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
    if type(copper) ~= "number" then return "unknown price" end
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local bronze = copper % 100
    return string.format("%dg %ds %dc", gold, silver, bronze)
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Crafting", message)
    else print("|cff66ccffSophie (crafting):|r " .. message) end
end

-- The best known, currently-craftable recipe to skill up with: among every learned recipe that can
-- still grant a skill-up, the one Blizzard's own relativeDifficulty ranks hardest (lowest number),
-- since that is always at least as good a skill-up as an easier one.
local function bestRecipe()
    if type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetAllRecipeIDs) ~= "function"
        or type(C_TradeSkillUI.GetRecipeInfo) ~= "function" then
        return nil, "This server's client doesn't expose the profession recipe API this reads (C_TradeSkillUI)."
    end
    local listOk, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
    if not listOk or type(ids) ~= "table" or #ids == 0 then
        return nil, "No recipes to look at - open a profession window first."
    end
    local best
    for _, recipeId in ipairs(ids) do
        local infoOk, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeId)
        if infoOk and type(info) == "table" and info.learned and info.canSkillUp
            and integer(info.relativeDifficulty, 0, 3) and type(info.name) == "string" then
            if not best or info.relativeDifficulty < best.relativeDifficulty then best = info end
        end
    end
    if not best then
        return nil, "Nothing left to skill up with right now - every known recipe looks trivial, or none are craftable."
    end
    return best
end

-- Reagent cost from the AH cache, by quantity actually required - not just one unit's price.
-- Returns nil (not an error) if this server's build doesn't have the reagent-list functions, so
-- the caller can still report the recipe itself without a cost estimate.
local function reagentCost(recipeId)
    if type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetRecipeNumReagents) ~= "function"
        or type(C_TradeSkillUI.GetRecipeReagentInfo) ~= "function"
        or type(C_TradeSkillUI.GetRecipeReagentItemLink) ~= "function" then
        return nil
    end
    local countOk, count = pcall(C_TradeSkillUI.GetRecipeNumReagents, recipeId)
    if not countOk or type(count) ~= "number" or count <= 0 then return nil end
    local total, complete, parts = 0, true, {}
    for index = 1, count do
        local infoOk, name, _, reagentCount = pcall(C_TradeSkillUI.GetRecipeReagentInfo, recipeId, index)
        local linkOk, link = pcall(C_TradeSkillUI.GetRecipeReagentItemLink, recipeId, index)
        local quantity = (infoOk and integer(reagentCount, 1, MAX_STAMP)) and reagentCount or 1
        local itemId = (linkOk and type(link) == "string")
            and ((C_Item and C_Item.GetItemInfoInstant and C_Item.GetItemInfoInstant(link)) or GetItemInfoInstant(link)) or nil
        local cached = type(itemId) == "number" and cachedAuctionPrice(itemId)
        local label = (infoOk and type(name) == "string" and name) or "a reagent"
        if cached and cached.lowestUnitPrice ~= false then
            total = total + cached.lowestUnitPrice * quantity
            parts[#parts + 1] = string.format("%dx %s (%s)", quantity, label, formatMoney(cached.lowestUnitPrice * quantity))
        else
            complete = false
            parts[#parts + 1] = string.format("%dx %s (no AH price data)", quantity, label)
        end
    end
    return { total = total, complete = complete, parts = parts }
end

-- Piggybacks on MarketAdvisor.lua's same AH-cache ranking rather than re-scanning - just the
-- single priciest category, as a "worth farming/crafting right now" nudge.
local function marketTip()
    if type(ns.MarketDemand) ~= "function" then return nil end
    local ranked = ns.MarketDemand()
    if #ranked == 0 then return nil end
    local top = ranked[1]
    return string.format("Market tip: %s is priciest right now (%s/unit)%s.", top.subType,
        formatMoney(top.average), top.hint and (" - " .. top.hint .. " may be worth it") or "")
end

-- "Buy vs craft" reasoning. GetRecipeOutputItemData is the same Legion-era C_TradeSkillUI family
-- bestRecipe()/reagentCost() already use - genuinely unverified on this server's client, pcall-
-- guarded so a missing function just means no buy-vs-craft comparison, not an error.
local function outputItemBuyPrice(recipeId)
    if type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetRecipeOutputItemData) ~= "function" then
        return nil
    end
    local okOutput, outputData = pcall(C_TradeSkillUI.GetRecipeOutputItemData, recipeId)
    local itemId = okOutput and type(outputData) == "table" and outputData.itemID
    if type(itemId) ~= "number" then return nil end
    local cached = cachedAuctionPrice(itemId)
    if not cached or cached.lowestUnitPrice == false then return nil end
    return cached.lowestUnitPrice
end

local function craftAdvice()
    if not ns.FeatureEnabled("professionAdvisor") then return end
    local best, reason = bestRecipe()
    if not best then say(reason); return end
    local difficulty = DIFFICULTY_NAMES[best.relativeDifficulty] or "available"
    local cost = reagentCost(best.recipeID)
    local message
    if cost and #cost.parts > 0 then
        message = string.format("Craft \"%s\" (%s) - needs %s%s", best.name, difficulty,
            table.concat(cost.parts, ", "), cost.complete and (" - about " .. formatMoney(cost.total) .. " total") or "")
    else
        message = string.format("Craft \"%s\" (%s) for a skill-up.", best.name, difficulty)
    end
    local tip = marketTip()
    say(tip and (message .. " " .. tip) or message)

    -- Real numbers on both sides (craft cost from reagentCost above, buy price from the AH cache)
    -- - only worth asking the AI for a verdict when both are actually known, otherwise there's
    -- nothing grounded to reason about.
    if cost and cost.complete and ns.FeatureEnabled("professionAdvisor") then
        local buyPrice = outputItemBuyPrice(best.recipeID)
        if buyPrice and ns.Ask then
            local prompt = string.format(
                'Crafting "%s" costs me about %s in reagents. Buying it off the auction house '
                .. 'right now would cost about %s. Given that, is it actually worth crafting '
                .. 'this one, or just buying it - and why? 1-2 short sentences for my speech '
                .. 'bubble.', best.name, formatMoney(cost.total), formatMoney(buyPrice))
            ns.Ask(prompt)
        end
    end
end

-- /sophiecraft goal asks a genuinely different question than the default skill-up suggestion
-- above - not "what's craftable right now" but "which known recipe's OUTPUT is actually worth
-- prioritizing/farming toward long-term", the kind of profession-defining-item judgment only the
-- AI can make from the real recipe list.
local function allLearnedRecipeNames()
    if type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetAllRecipeIDs) ~= "function"
        or type(C_TradeSkillUI.GetRecipeInfo) ~= "function" then
        return nil
    end
    local listOk, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
    if not listOk or type(ids) ~= "table" then return nil end
    local names = {}
    for _, recipeId in ipairs(ids) do
        local infoOk, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeId)
        if infoOk and type(info) == "table" and info.learned and type(info.name) == "string" then
            names[#names + 1] = info.name
        end
    end
    return names
end

local function goalAdvice()
    if not ns.FeatureEnabled("professionAdvisor") then return end
    local names = allLearnedRecipeNames()
    if not names or #names == 0 then
        say("Open a profession window first so I can see what you know.")
        return
    end
    if not ns.Ask then
        say("Can't reach the AI right now.")
        return
    end
    local okLevel, level = pcall(UnitLevel, "player")
    local prompt = string.format(
        "I know these profession recipes: %s. I'm level %s. Which of these (or what should I be "
        .. "working toward learning) is actually worth prioritizing for my character long-term - "
        .. "a real profession-defining or valuable crafted item, not just incremental skill-ups? "
        .. "Be specific about why. 2-3 sentences for my speech bubble.",
        table.concat(names, ", "), okLevel and tostring(level) or "?")
    local ok, reason = ns.Ask(prompt)
    if not ok then say("Couldn't ask - " .. tostring(reason)) end
end

SLASH_SOPHIECRAFT1 = "/sophiecraft"
SlashCmdList.SOPHIECRAFT = function(input)
    local word = ((input or ""):match("^%s*(%S*)") or ""):lower()
    if word == "goal" or word == "endgame" then pcall(goalAdvice) else pcall(craftAdvice) end
end
