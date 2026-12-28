local _, ns = ...

-- A natural "which is the BIS for me with 50 for my chest" question has no dedicated command
-- (deliberately - gear/BiS questions are meant to stay conversational) and reaches the bridge's
-- wowtbc/ground.js BIS_KEYWORDS path, which already has real BiS data for 29 real specs... but
-- only fires when the question itself NAMES a spec/class (ground.js's own header comment: "a
-- question like GearsetAdvisor.lua's 'infer my likely spec from this gear' is intentionally left
-- unmatched here - injecting a wrong spec's BiS list would be worse than no grounding"). A player
-- who just says "for me" never names one, so the question would reach the AI completely
-- ungrounded - exactly the hallucination risk this whole grounding system exists to prevent.
--
-- Fix: when a question sounds like a gear/BiS ask, attach the player's own REAL, locally-known
-- spec (talent tab with the most points spent) and class as a plain phrase like "Shadow Priest" -
-- ground.js's existing findSpecSlug already matches a slug's own space-separated text directly
-- (BIS_SPECS has "shadow-priest" -> "shadow priest"), so this needs no bridge-side change at all,
-- just making sure the real spec name is actually present in the text the way a player who DID
-- name their own spec would have typed it.
--
-- Deliberately narrow and degrade-to-nothing: if no talent points are spent yet (a fresh
-- character) or the talent API can't be loaded, this attaches nothing and the question goes
-- through exactly as before - never guesses a spec from gear/level alone (that guess belongs to
-- GearsetAdvisor.lua's own separate, already-flagged-as-intentionally-unmatched path, not here).

local GEAR_BIS_KEYWORDS = {
    "bis", "best in slot", "what should i wear", "what gear should i", "upgrade for my",
    "upgrade my", "piece for my", "best gear for", "best item for",
    -- A phrasing like "which head item should i get" matches none of the "bis"/"upgrade"/
    -- "best ___ for" wording above, and without these entries would get a dismissive non-answer
    -- instead of a real recommendation - same narrow-pattern gap this file exists to close for
    -- the plainer "bis for me" case.
    "item should i get", "item should i wear", "item should i use", "which item", "what item",
}

local function hasTalentApi()
    return type(GetNumTalentTabs) == "function" and type(GetTalentTabInfo) == "function"
end

-- Blizzard_TalentUI is load-on-demand - never opened since the last /reload means this is false
-- forever otherwise (same real gap TalentCritique.lua already found and fixed the same way).
local function ensureTalentApiLoaded()
    if hasTalentApi() then return true end
    local loader = (type(C_AddOns) == "table" and C_AddOns.LoadAddOn) or LoadAddOn
    if type(loader) == "function" then pcall(loader, "Blizzard_TalentUI") end
    return hasTalentApi()
end

-- TalentCritique.lua's own background poller proves LoadAddOn("Blizzard_TalentUI") works
-- self-triggered on this server - but that poller returns immediately if the talentCritique
-- FEATURE TOGGLE is off, before it ever reaches its own copy of ensureTalentApiLoaded(). A player
-- with that feature disabled (or who just hasn't had the poller tick yet) would have a cold,
-- unloaded talent API the very first time they ask a gear question here - and unlike
-- TalentCritique's forever-ticking poll, EnrichGearBisQuestion below only gets ONE synchronous
-- try, with no retry, the instant a question is typed. Loading it proactively on login,
-- independent of any feature toggle, removes that race entirely.
if type(CreateFrame) == "function" then
    local eagerLoadFrame = CreateFrame("Frame")
    eagerLoadFrame:RegisterEvent("PLAYER_LOGIN")
    eagerLoadFrame:SetScript("OnEvent", function(self)
        self:UnregisterEvent("PLAYER_LOGIN")
        pcall(ensureTalentApiLoaded)
    end)
end

-- Returns a real "<tree name> <class>" phrase (e.g. "shadow priest") from the talent tab the
-- player has actually put the MOST points into - the closest honest signal to "my current spec"
-- this classic-era API exposes (there's no GetSpecialization() here). Returns nil (never guesses)
-- if no tab has any points spent, the talent API isn't available, or the class can't be read.
local function likelySpecPhrase()
    if not ensureTalentApiLoaded() then return nil end
    local okClass, _, classToken = pcall(UnitClass, "player")
    if not okClass or type(classToken) ~= "string" or classToken == "" then return nil end
    local okTabs, numTabs = pcall(GetNumTalentTabs)
    if not okTabs or type(numTabs) ~= "number" then return nil end
    local bestTab, bestPoints = nil, 0
    for tabIndex = 1, numTabs do
        local okTabInfo, tabName, _, pointsSpent = pcall(GetTalentTabInfo, tabIndex)
        if okTabInfo and type(tabName) == "string" and type(pointsSpent) == "number" and pointsSpent > bestPoints then
            bestTab, bestPoints = tabName, pointsSpent
        end
    end
    if not bestTab or bestPoints <= 0 then return nil end
    return bestTab:lower() .. " " .. classToken:lower()
end

function ns.EnrichGearBisQuestion(question)
    if type(question) ~= "string" or question == "" then return question end
    local lowered = question:lower()
    local matched = false
    for _, keyword in ipairs(GEAR_BIS_KEYWORDS) do
        if lowered:find(keyword, 1, true) then matched = true; break end
    end
    if not matched then return question end
    local specPhrase = likelySpecPhrase()
    if not specPhrase then return question end
    local okLevel, level = pcall(UnitLevel, "player")
    local levelPart = (okLevel and type(level) == "number" and level > 0) and (", level " .. level) or ""
    return question .. string.format(" (For reference: I'm a %s%s.)", specPhrase, levelPart)
end
