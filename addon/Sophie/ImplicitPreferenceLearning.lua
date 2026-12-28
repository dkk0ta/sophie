local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 31) - implicit-feedback pick:
-- noticing a pattern the player never stated out loud, from what they actually DO. Scoped to ONE
-- concrete, safely observable signal: JUNK ITEM DISPOSAL STYLE. AutoVendor.lua (auto-sell at a
-- merchant) and a disenchant cast both call ns.RecordJunkDisposal(method) as a one-line hook into
-- logic those files already run. Once there's a real sample size and one method clearly dominates,
-- writes a genuine inferred preference into PlayerFactIndex.lua's structured store (ns.SetFact),
-- so "what do you know about me" and ItemAdvisor.lua (both ported earlier) can reflect it.
--
-- UNIT_SPELLCAST_SUCCEEDED is a normal, extremely common, long-standing addon event - safe to
-- register directly like QUEST_COMPLETE elsewhere in this project.

local MIN_SAMPLES_BEFORE_INFERRING = 6
local DOMINANT_SHARE = 0.7 -- one method needs to be this share of total disposals to count as "a preference"

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.implicitPreferences = type(db.implicitPreferences) == "table" and db.implicitPreferences or {}
    db.implicitPreferences.junkDisposal = type(db.implicitPreferences.junkDisposal) == "table"
        and db.implicitPreferences.junkDisposal or { sell = 0, destroy = 0, disenchant = 0 }
    return db.implicitPreferences
end

local DESCRIPTIONS = {
    sell = "tends to vendor-sell junk items rather than disenchant or destroy them",
    destroy = "tends to permanently destroy junk items outright rather than sell or disenchant them",
    disenchant = "tends to disenchant junk items rather than sell or destroy them",
}

local function reevaluate()
    local remembered = store()
    if not remembered then return end
    local counts = remembered.junkDisposal
    local total = counts.sell + counts.destroy + counts.disenchant
    if total < MIN_SAMPLES_BEFORE_INFERRING then return end
    local topMethod, topCount = nil, 0
    for method, count in pairs(counts) do
        if count > topCount then topMethod, topCount = method, count end
    end
    if not topMethod or (topCount / total) < DOMINANT_SHARE then
        ns.SetFact("junkDisposalPreference", nil) -- no longer a clear pattern - don't keep a stale one
        return
    end
    ns.SetFact("junkDisposalPreference", DESCRIPTIONS[topMethod])
end

-- Exposed for AutoVendor.lua/the disenchant handler below - method is "sell", "destroy", or
-- "disenchant".
function ns.RecordJunkDisposal(method)
    if not ns.FeatureEnabled("implicitPreferenceLearning") then return end
    if type(DESCRIPTIONS[method]) ~= "string" then return end
    local remembered = store()
    if not remembered then return end
    remembered.junkDisposal[method] = remembered.junkDisposal[method] + 1
    pcall(reevaluate)
end

local disenchantFrame = CreateFrame("Frame")
disenchantFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
-- GetSpellInfo's return shape differs across client API generations - same "handle both shapes"
-- posture as GetContainerItemInfo elsewhere in this project.
local function spellNameFor(spellId)
    if type(C_Spell) == "table" and type(C_Spell.GetSpellInfo) == "function" then
        local okInfo, info = pcall(C_Spell.GetSpellInfo, spellId)
        if okInfo and type(info) == "table" and type(info.name) == "string" then return info.name end
    end
    local okInfo, name = pcall(GetSpellInfo, spellId)
    if okInfo and type(name) == "string" then return name end
    return nil
end
ns.SpellNameFor = spellNameFor

disenchantFrame:SetScript("OnEvent", function(_, _, unit, _, spellId)
    if unit ~= "player" then return end
    local name = spellNameFor(spellId)
    if type(name) ~= "string" then return end
    if name:lower():find("disenchant", 1, true) then ns.RecordJunkDisposal("disenchant") end
end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local counts = remembered and remembered.junkDisposal or { sell = 0, destroy = 0, disenchant = 0 }
        return string.format("Implicit preferences: junk disposal sell=%d destroy=%d disenchant=%d | inferred: %s",
            counts.sell, counts.destroy, counts.disenchant, tostring(ns.GetFact("junkDisposalPreference")))
    end)
end

SlashCmdList.SOPHIEPREFERENCESDEBUG = function()
    local remembered = store()
    local counts = remembered and remembered.junkDisposal or { sell = 0, destroy = 0, disenchant = 0 }
    print(string.format(
        "|cff66ccffSophie (preferences debug):|r junk disposal - sell=%d destroy=%d disenchant=%d",
        counts.sell, counts.destroy, counts.disenchant))
    print(string.format("  inferred preference: %s", tostring(ns.GetFact("junkDisposalPreference"))))
end
