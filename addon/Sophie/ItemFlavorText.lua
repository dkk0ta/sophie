local _, ns = ...

-- Invents a short fictional flavor-text line for an item that doesn't have one, the way
-- Blizzard's own real items sometimes do (e.g. "The worgen stopped howling after this. They just
-- watched." for a Worgenbane Talisman - landing in Blizzard's own understated style).
--
-- Fires automatically as an occasional aside on a freshly looted item, same bag-diff technique
-- LootAdvisor.lua already uses on this build (its own diff is gated on rare+ quality and AH/
-- upgrade notes specifically, not reusable here) - low probability and a cooldown so this reads as
-- a rare spontaneous moment, not commentary on every single pickup. /sophieflavor stays as a
-- manual fallback (shift-click an item) rather than being automatic-only, consistent with every
-- other feature here keeping its dedicated command as optional muscle memory alongside the
-- automatic path.

local AMBIENT_POLL_SECONDS = 3
local AMBIENT_CHANCE = 0.15 -- modest - this should read as occasional, not constant commentary
local AMBIENT_COOLDOWN_SECONDS = 300
local AMBIENT_MIN_QUALITY = 1 -- skip poor/gray junk - not worth flavor commentary

-- Persisted (not a plain local) so the cooldown survives a /reload. Uses time() (real wall
-- clock), not GetTime() - GetTime() counts up from when the WoW CLIENT PROCESS started, so a
-- plain in-memory lastAmbientAt reset to 0 on reload would read as "cooldown already long
-- expired" immediately after every reload - but GetTime() ALSO breaks the opposite way after a
-- real relog (new process): a previous session's stored value can read as AHEAD of the new
-- session's clock, blocking this for hours. time() is stable across both reload and relog.
local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.itemFlavorText = type(db.itemFlavorText) == "table" and db.itemFlavorText or {}
    db.itemFlavorText.lastAmbientAt = type(db.itemFlavorText.lastAmbientAt) == "number"
        and db.itemFlavorText.lastAmbientAt or 0
    return db.itemFlavorText
end

local function getLastAmbientAt()
    local s = store()
    return s and s.lastAmbientAt or 0
end

local function markAmbientFired()
    local s = store()
    if s then s.lastAmbientAt = time() end
end

local knownBagItemIds

-- A prompt with no guardrail on WHAT the invented line could reference can produce a factually
-- wrong result - e.g. a "draenei alchemist... before the Shadowmoon fell" line for "Greater Mana
-- Potion," a plain vanilla item with no draenei/Outland connection at all (draenei and Shadowmoon
-- Valley are Burning Crusade content, an expansion+era this server doesn't run). Same root-cause
-- fix as QuestLoreCommentary.lua/ZoneOverview.lua: forbid any specific race/faction/place/
-- historical-event name, not just tell the model to "be understated" and hope it stays generic.
local function buildFlavorPrompt(name, itemType, subType)
    return string.format(
        'Invent ONE short fictional flavor-text line for the WoW item "%s" (%s%s) - write it in '
        .. "the exact style of Blizzard's own real item flavor text: understated, a single "
        .. 'evocative sentence, usually under 15-20 words - NOT verbose "purple prose" fantasy '
        .. "writing from a different game. Do NOT name any specific race, faction, place, person, "
        .. "or historical event (even one you think you recognize) - this is vanilla/Classic-era "
        .. "WoW ONLY (no Outland, Burning Crusade, Wrath of the Lich King, or any later-expansion "
        .. "content or races like draenei), and you have no verified source for this item beyond "
        .. "its name - keep it a generic, atmospheric sentence, not a claimed fact. Reply with "
        .. "just that one line, nothing else - no quotation marks, no commentary before or after.",
        name, tostring(itemType), subType and (" / " .. subType) or "")
end

local function itemFlavor(input)
    if not ns.FeatureEnabled("companionChat") then return end
    local query = (input or ""):match("^%s*(.-)%s*$")
    if query == "" then
        print("|cff66ccffSophie:|r usage: /sophieflavor <item link or name> (shift-click an item to link it)")
        return
    end
    -- GetItemInfo returns name, link, rarity, level, minLevel, itemType, itemSubType, ... -
    -- itemType is the 6th return value, itemSubType the 7th.
    local okInfo, name, _, _, _, _, itemType, subType = pcall(ns.GetItemInfo, query)
    if not okInfo or type(name) ~= "string" then
        print("|cff66ccffSophie:|r don't have that item's data yet - try shift-clicking it into the "
            .. "chat box, or make sure you've seen it (bags/AH/tooltip) at least once this session.")
        return
    end
    local ok, reason = ns.Ask(buildFlavorPrompt(name, itemType, subType))
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEFLAVOR1 = "/sophieflavor"
SlashCmdList.SOPHIEFLAVOR = function(input) pcall(itemFlavor, input) end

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

local function maybeAmbientFlavor()
    if not ns.FeatureEnabled("companionChat") then knownBagItemIds = nil; return end
    local current = currentBagItemIds()
    if not knownBagItemIds then knownBagItemIds = current; return end -- baseline only, first poll
    if (time() - getLastAmbientAt()) < AMBIENT_COOLDOWN_SECONDS then knownBagItemIds = current; return end
    for itemId in pairs(current) do
        if not knownBagItemIds[itemId] then
            local okInfo, name, _, quality, _, _, itemType, subType = pcall(ns.GetItemInfo, itemId)
            if okInfo and type(name) == "string" and type(quality) == "number" and quality >= AMBIENT_MIN_QUALITY
                and math.random() < AMBIENT_CHANCE then
                -- Automatic/ambient path - goes through the shared queue (fair, single-flight),
                -- never ns.Ask directly (that's the manual entrypoint and would risk the same
                -- starvation/cross-talk bug class AskQueue.lua exists to prevent).
                ns.EnqueueAutomaticAsk(buildFlavorPrompt(name, itemType, subType))
                markAmbientFired()
                break -- at most one ambient remark per poll, even if several new items landed at once
            end
        end
    end
    knownBagItemIds = current
end

C_Timer.NewTicker(AMBIENT_POLL_SECONDS, function() ns.SafeCall("itemFlavorText", maybeAmbientFlavor, nil) end)
