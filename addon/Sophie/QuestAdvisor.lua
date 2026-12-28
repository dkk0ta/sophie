local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 30) - /sophiequest: while a
-- quest-giver dialog is open (accept or turn-in screen), compares each reward item (choice or
-- guaranteed) against what's currently equipped, same upgrade logic LootAdvisor.lua uses for bag
-- items. On-demand only, not a hook on the quest frame itself for the manual command - this
-- project has been deliberately cautious about adding new automatic hooks since past
-- ADDON_ACTION_FORBIDDEN incidents, and a quest dialog is already open and visible when the
-- player would run this, so there's no real cost to making it explicit. (The automatic OFFER
-- below is safe precisely because it never calls the AI itself - see its own comment.)
--
-- GetNumQuestChoices/GetQuestItemLink/GetQuestItemInfo/GetNumQuestRewards are the long-standing
-- quest-giver-dialog reward API (predates retail's separate quest-log reward API) - stable and
-- extremely widely used, existence-checked and pcall-wrapped the same as everywhere else in this
-- project.

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Quest Reward", message)
    else print("|cff66ccffSophie (quest):|r " .. message) end
end

-- Judges by REAL stats, not item level - an ilvl-only heuristic has confidently called an
-- agility/stamina item an upgrade for a caster class before (confirmed wrong against Zygor's own
-- stat-weighted verdict on the original build). Gets the REAL stats (ns.FormatItemStats) and the
-- actually-equipped item per slot (ns.CurrentlyEquippedDescription, both from ItemAdvisor.lua,
-- ported this same batch) and asks the live AI to judge it for real.
local function rewardDetail(itemId, isChoice)
    local okInfo, name, link, quality, itemLevel, _, itemType, subType, _, equipLoc, _, sellPrice = pcall(ns.GetItemInfo, itemId)
    if not okInfo or type(name) ~= "string" then return nil end
    local okStats, stats = pcall(GetItemStats, link or itemId)
    local statsText = okStats and type(ns.FormatItemStats) == "function" and ns.FormatItemStats(stats) or nil
    local equippedText = type(ns.CurrentlyEquippedDescription) == "function" and ns.CurrentlyEquippedDescription(equipLoc) or nil
    return string.format("%s: %s (ilvl %s, %s%s%s)%s", isChoice and "Choice" or "Reward", name,
        tostring(itemLevel), tostring(itemType), subType and (" / " .. subType) or "",
        statsText and (", stats: " .. statsText) or "",
        equippedText and (" vs currently equipped " .. equippedText) or "")
end

local function collectRewardDetails()
    local details = {}
    local choiceCount = (type(GetNumQuestChoices) == "function" and GetNumQuestChoices()) or 0
    for index = 1, (type(choiceCount) == "number" and choiceCount or 0) do
        local okLink, link = pcall(GetQuestItemLink, "choice", index)
        local itemId = okLink and type(link) == "string" and ns.GetItemInfoInstant and select(1, ns.GetItemInfoInstant(link))
        if type(itemId) == "number" then
            local detail = rewardDetail(itemId, true)
            if detail then details[#details + 1] = detail end
        end
    end
    local rewardCount = (type(GetNumQuestRewards) == "function" and GetNumQuestRewards()) or 0
    for index = 1, (type(rewardCount) == "number" and rewardCount or 0) do
        local okLink, link = pcall(GetQuestItemLink, "reward", index)
        local itemId = okLink and type(link) == "string" and ns.GetItemInfoInstant and select(1, ns.GetItemInfoInstant(link))
        if type(itemId) == "number" then
            local detail = rewardDetail(itemId, false)
            if detail then details[#details + 1] = detail end
        end
    end
    return details
end

local function questRewardReport()
    if not ns.FeatureEnabled("questSummary") then return end
    if type(GetNumQuestChoices) ~= "function" and type(GetNumQuestRewards) ~= "function" then
        say("No quest dialog is open, or this server's client doesn't expose the reward API this reads.")
        return
    end
    local details = collectRewardDetails()
    if #details == 0 then
        say("No quest dialog is open right now, or this quest has no item rewards to check.")
        return
    end
    local okClass, _, classToken = pcall(UnitClass, "player")
    local detailsText = table.concat(details, " | ")
    local template = "Quest reward choices: %s. I'm a %s. Judge by REAL stats, not item level - "
        .. "which (if any) is an actual upgrade, and call out any that look higher-ilvl but are "
        .. "actually a downgrade for my class. 2-4 short sentences for my speech bubble."
    local classText = okClass and tostring(classToken) or "character"
    -- Hard safety net: truncate the reward details rather than ever risk the prompt itself
    -- becoming unreasonably large.
    local budget = 600 - #string.format(template, "", classText)
    if #detailsText > budget then detailsText = detailsText:sub(1, budget - 3) .. "..." end
    local ok, reason = ns.Ask(string.format(template, detailsText, classText))
    if not ok then
        say("couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEQUEST1 = "/sophiequest"
SlashCmdList.SOPHIEQUEST = function() pcall(questRewardReport) end

-- The SAME real upgrade-detection logic above fires an OFFER the moment a turn-in dialog with
-- reward choices opens, instead of requiring the player to remember a command while the dialog is
-- already on screen. QUEST_COMPLETE is the standard quest-giver turn-in event (fires once the
-- reward screen with GetNumQuestChoices/GetQuestItemLink data is populated) - a safe, long-
-- standing event category, nowhere near the ADDON_ACTION_FORBIDDEN risk class (combat-log/
-- PLAYER_DEAD events are the ones that threw that live on this project).
--
-- This OFFER never announces "possible upgrade" itself using an ilvl-only heuristic - that was
-- never accurate enough to state as a verdict automatically. It just OFFERS - fast, free, no AI
-- round-trip at all (nothing here ever calls ns.Ask/ns.EnqueueAutomaticAsk) - the moment reward
-- items exist, and only runs the real stat-aware /sophiequest check (via
-- ns.TryAnswerQuestOffer, wired into Core.lua's main handler) if the player actually says yes.
local lastAutoCheckedQuestId
local lastAutoCheckedAt = 0
local offeringAt = 0
local OFFER_TIMEOUT_SECONDS = 120
local AFFIRMATIVE_WORDS = { "yes", "yeah", "yep", "yup", "sure", "please", "ok", "okay", "go ahead", "compare", "check it", "do it" }

-- Exposed for status inspection and for Core.lua's main handler to know whether an offer is even
-- outstanding before bothering to check the player's next message against it.
function ns.QuestOfferAwaitingAnswer()
    return offeringAt > 0 and (GetTime() - offeringAt) < OFFER_TIMEOUT_SECONDS
end

-- Returns true if this text answered an outstanding offer (and, if affirmative, already ran the
-- real check) - false if there's no offer outstanding or this text isn't a yes, so the caller
-- knows to let the message fall through as a normal question instead of swallowing it.
function ns.TryAnswerQuestOffer(text)
    if not ns.QuestOfferAwaitingAnswer() then return false end
    offeringAt = 0
    local lowered = (text or ""):lower()
    for _, word in ipairs(AFFIRMATIVE_WORDS) do
        -- Whole-word match, not plain substring - "ok"/"sure" as a bare substring match inside an
        -- unrelated question ("look at this weapon", "treasure chest nearby?") would otherwise be
        -- silently consumed as an offer acceptance instead of being answered. %f[%a]/%f[%A] are
        -- Lua's word-boundary frontier patterns.
        if lowered:find("%f[%a]" .. word .. "%f[%A]") then
            questRewardReport()
            return true
        end
    end
    return false
end

local autoFrame = CreateFrame("Frame")
autoFrame:RegisterEvent("QUEST_COMPLETE")
autoFrame:SetScript("OnEvent", function()
    if not ns.FeatureEnabled("questSummary") then return end
    local okId, questId = pcall(GetQuestID)
    if okId and type(questId) == "number" then
        if questId == lastAutoCheckedQuestId and (GetTime() - lastAutoCheckedAt) < 5 then return end
        lastAutoCheckedQuestId = questId
    elseif (GetTime() - lastAutoCheckedAt) < 5 then
        return -- no questID available on this client - fall back to a flat time debounce instead
    end
    lastAutoCheckedAt = GetTime()
    local hasChoices = (type(GetNumQuestChoices) == "function" and GetNumQuestChoices()) or 0
    local hasRewards = (type(GetNumQuestRewards) == "function" and GetNumQuestRewards()) or 0
    if hasChoices > 0 or hasRewards > 0 then
        offeringAt = GetTime()
        say("Got item rewards here - want me to compare them against your gear?")
    end
end)
