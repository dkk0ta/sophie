local _, ns = ...

-- Recommends a talent build for the player's class/level via the AI, same as every other
-- advisor. `/sophietalents <free text>` takes that text as the whole topic instead of the
-- level-based default (e.g. "/sophietalents current raid build for moonkin").
--
-- Advisory only - never calls LearnTalent() to spend a point for the player, same "advice, not
-- autopilot" boundary as every other advisor in this build.
--
-- The HIGHLIGHT half (marking the actual talent icon, like Zygor's glow) is NOT built - would need
-- a real frame reference into the Talent window, and this server's non-standard Interface version
-- makes guessing Blizzard's FrameXML hierarchy risky (could error, not just silently do nothing).
-- /sophiedebug talents below is the diagnostic step that would inform building it for real.

local function askForBuild(extra)
    if not ns.FeatureEnabled("talentAdvisor") then
        print("|cff66ccffSophie (talents):|r This feature is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    local okClass, _, classToken = pcall(UnitClass, "player")
    local className = (okClass and type(classToken) == "string") and classToken or "my class"
    local okLevel, level = pcall(UnitLevel, "player")
    local levelText = (okLevel and type(level) == "number") and (" at level " .. level) or ""
    local topic = (type(extra) == "string" and extra ~= "") and extra
        or ("a good leveling talent build for " .. className .. levelText)
    -- An unbounded "list every talent, one per line, with a reason" prompt can let the model
    -- write a long enough reply that even the bubble's own word-boundary truncation still
    -- renders as an overflowing wall of text - technically cut off cleanly, but nowhere near
    -- "skimmable" in practice. Capping both the talent COUNT and the total character budget up
    -- front (rather than relying on the display layer to truncate after the fact) keeps the
    -- actual on-screen result short, not just technically bounded.
    local prompt = string.format(
        'Recommend %s on this server. List ONLY the 4-5 most important talents, in the exact '
        .. 'order to pick them, using their real in-game talent names (not tier/column numbers) '
        .. 'so I can find each one in my Talent window - name and a few-word reason per line, '
        .. 'nothing else. Keep your ENTIRE reply under 350 characters total - this is a hard '
        .. 'limit, not a suggestion, because anything longer gets cut off mid-sentence before the '
        .. 'player ever sees it.', topic)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie (talents):|r " .. tostring(reason))
    end
end

SLASH_SOPHIETALENTS1 = "/sophietalents"
SlashCmdList.SOPHIETALENTS = function(input)
    local extra = (input or ""):match("^%s*(.-)%s*$")
    local ok, err = pcall(askForBuild, extra ~= "" and extra or nil)
    if not ok then print("|cff66ccffSophie (talents) ERROR:|r " .. tostring(err)) end
end

-- This server has no classic talent API at all - GetNumTalentTabs/GetTalentTabInfo/
-- GetNumTalents/GetTalentInfo all read false, only C_Traits (the modern, post-Dragonflight
-- trait-tree API) exists. 5 files share this dead dependency (GearBisEnrichment.lua,
-- LootRollAdvisor.lua, TalentAdvisor.lua, TalentCritique.lua, TalentTooltipReader.lua) -
-- degrade-to-nothing, never crashes, just quietly non-functional against the old API.
--
-- The real chain against C_Traits is GetActiveConfigID -> GetConfigInfo -> GetTreeNodes ->
-- GetNodeInfo -> GetEntryInfo -> GetDefinitionInfo -> a real spellID -> GetSpellInfo for the
-- real learned name - every single step pcall-guarded and printed honestly if it fails, since
-- none of this chain is confirmed to behave the same way on this server as on real retail (same
-- "verify, don't guess" discipline as the C_TradeSkillUI profession-cooldown probe this pattern
-- is modeled on). Also tries loading "Blizzard_PlayerSpells" (the modern talent UI's real
-- load-on-demand addon name - NOT "Blizzard_TalentUI", which is the classic one these 5 files
-- were all originally written against) in case C_Traits needs that loaded first to return real
-- data, the same way Blizzard_TalentUI had to be force-loaded for the classic API elsewhere in
-- this project.
local function ensureModernTalentUiLoaded()
    local loader = (type(C_AddOns) == "table" and C_AddOns.LoadAddOn) or LoadAddOn
    if type(loader) == "function" then pcall(loader, "Blizzard_PlayerSpells") end
end

-- Probe data (real entryIDs resolving correctly all the way to a real spellID, e.g. entryID
-- 130546) showed the one real break was the final step - the old global GetSpellInfo doesn't
-- exist at all on this client. Modern clients moved spell-name lookup to C_Spell; tries
-- C_Spell.GetSpellName first (plain string), then C_Spell.GetSpellInfo (returns a table with
-- .name), then falls back to the legacy global GetSpellInfo in case some other node type needs it.
local function resolveSpellName(spellID)
    if type(C_Spell) == "table" and type(C_Spell.GetSpellName) == "function" then
        local ok, name = pcall(C_Spell.GetSpellName, spellID)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    if type(C_Spell) == "table" and type(C_Spell.GetSpellInfo) == "function" then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
        if ok and type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
            return info.name
        end
    end
    if type(GetSpellInfo) == "function" then
        local ok, name = pcall(GetSpellInfo, spellID)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

local MAX_PURCHASED_NODES_PRINTED = 20

local function probeModernTalents()
    ensureModernTalentUiLoaded()
    print("  GetSpecialization: " .. tostring(type(GetSpecialization) == "function"))
    if type(GetSpecialization) == "function" then
        local okSpec, specIndex = pcall(GetSpecialization)
        print("    GetSpecialization() -> " .. tostring(okSpec and specIndex or "error"))
        if okSpec and type(specIndex) == "number" and type(GetSpecializationInfo) == "function" then
            local okInfo, specID, specName = pcall(GetSpecializationInfo, specIndex)
            print("    GetSpecializationInfo() -> " .. tostring(okInfo and (specID .. " " .. tostring(specName)) or "error"))
        end
    end
    print("  C_ClassTalents: " .. tostring(type(C_ClassTalents) == "table"))
    if type(C_ClassTalents) ~= "table" or type(C_ClassTalents.GetActiveConfigID) ~= "function" then
        print("  (no C_ClassTalents.GetActiveConfigID - can't walk the trait tree)")
        return
    end
    local okConfigID, configID = pcall(C_ClassTalents.GetActiveConfigID)
    print("  C_ClassTalents.GetActiveConfigID() -> " .. tostring(okConfigID and configID or "error"))
    if not okConfigID or type(configID) ~= "number" then return end
    if type(C_Traits) ~= "table" or type(C_Traits.GetConfigInfo) ~= "function" then
        print("  (no C_Traits.GetConfigInfo - can't walk the trait tree)")
        return
    end
    local okConfig, configInfo = pcall(C_Traits.GetConfigInfo, configID)
    if not okConfig or type(configInfo) ~= "table" then
        print("  C_Traits.GetConfigInfo(configID) -> error or nothing")
        return
    end
    print(string.format("  C_Traits.GetConfigInfo -> name=%s type=%s treeIDs=%s",
        tostring(configInfo.name), tostring(configInfo.type),
        type(configInfo.treeIDs) == "table" and #configInfo.treeIDs or "none"))
    if type(configInfo.treeIDs) ~= "table" then return end
    local printedCount = 0
    for _, treeID in ipairs(configInfo.treeIDs) do
        local okNodes, nodeIDs = pcall(C_Traits.GetTreeNodes, treeID)
        if okNodes and type(nodeIDs) == "table" then
            print(string.format("  tree %s: %d node(s)", tostring(treeID), #nodeIDs))
            for _, nodeID in ipairs(nodeIDs) do
                local okNode, node = pcall(C_Traits.GetNodeInfo, configID, nodeID)
                if okNode and type(node) == "table" and type(node.ranksPurchased) == "number" and node.ranksPurchased > 0
                    and printedCount < MAX_PURCHASED_NODES_PRINTED then
                    printedCount = printedCount + 1
                    local entryID = (type(node.activeEntry) == "table" and node.activeEntry.entryID)
                        or (type(node.entryIDs) == "table" and node.entryIDs[1])
                    local realName = "?"
                    local failStep = nil
                    if not entryID then
                        failStep = "entryID"
                    elseif type(C_Traits.GetEntryInfo) ~= "function" then
                        failStep = "GetEntryInfo-missing"
                    else
                        local okEntry, entry = pcall(C_Traits.GetEntryInfo, configID, entryID)
                        if not okEntry or type(entry) ~= "table" then
                            failStep = "GetEntryInfo-call"
                        elseif type(entry.definitionID) ~= "number" then
                            failStep = "definitionID"
                        elseif type(C_Traits.GetDefinitionInfo) ~= "function" then
                            failStep = "GetDefinitionInfo-missing"
                        else
                            local okDef, def = pcall(C_Traits.GetDefinitionInfo, entry.definitionID)
                            if not okDef or type(def) ~= "table" then
                                failStep = "GetDefinitionInfo-call"
                            elseif type(def.overrideName) == "string" and def.overrideName ~= "" then
                                realName = def.overrideName
                            elseif type(def.spellID) ~= "number" then
                                failStep = "spellID"
                            else
                                local resolved = resolveSpellName(def.spellID)
                                if resolved then
                                    realName = resolved
                                else
                                    failStep = "spellName-unresolved"
                                end
                            end
                        end
                    end
                    print(string.format("    node %s: ranksPurchased=%s/%s name=%s%s",
                        tostring(nodeID), tostring(node.ranksPurchased), tostring(node.maxRanks), tostring(realName),
                        failStep and (" (failed at: " .. failStep .. ", entryID=" .. tostring(entryID) .. ")") or ""))
                end
            end
        end
    end
    if printedCount == 0 then
        print("  (no purchased nodes found - either no points spent yet, or this chain doesn't match this server's real shape)")
    end
end

-- /sophiedebug talents: reports which talent-related APIs/frames this client actually has.
-- Run it with the Talent window OPEN for the frame-name checks to mean anything.
local function talentDebug()
    print("|cff66ccffSophie (talent debug):|r API presence on this client:")
    for _, name in ipairs({ "GetNumTalentTabs", "GetTalentTabInfo", "GetNumTalents", "GetTalentInfo",
        "LearnTalent" }) do
        print(string.format("  %s: %s", name, tostring(type(_G[name]) == "function")))
    end
    if type(GetNumTalentTabs) == "function" then
        local okTabs, numTabs = pcall(GetNumTalentTabs)
        print("  GetNumTalentTabs() -> " .. tostring(okTabs and numTabs or "error"))
    end
    print("  Frame presence (open the Talent window first for this to mean anything):")
    for _, name in ipairs({ "PlayerTalentFrame", "ClassTalentFrame", "PlayerSpellsFrame" }) do
        local frame = _G[name]
        local shown = type(frame) == "table" and frame.IsShown and frame:IsShown()
        print(string.format("  %s: exists=%s shown=%s", name, tostring(frame ~= nil), tostring(shown == true)))
    end
    print("  C_Traits (modern talent-tree API): " .. tostring(type(C_Traits) == "table"))
    print("|cff66ccffSophie (talent debug):|r -- modern C_Traits trait-tree probe --")
    local ok, err = pcall(probeModernTalents)
    if not ok then print("  (probe errored: " .. tostring(err) .. ")") end
end

SlashCmdList.SOPHIETALENTSDEBUG = function()
    local ok, err = pcall(talentDebug)
    if not ok then print("|cff66ccffSophie (talent debug) ERROR:|r " .. tostring(err)) end
end
