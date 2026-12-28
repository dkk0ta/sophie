local _, ns = ...

-- Closes the same class of bug `TalentTooltipReader.lua` already fixed for talents, but for
-- ordinary SPELL/ability mechanics (cast type, channeled vs instant, duration, tick damage): the
-- model can't be trusted to recall spell mechanics from memory (e.g. getting channeled-vs-instant
-- wrong), so this grounds answers in the client's own tooltip instead. `GameTooltip:SetSpellByID`
-- reads the actual tooltip text for any spell, which spells out "Channeled" vs an instant cast /
-- a cast time explicitly, the same way a player's own tooltip would - strictly more reliable than
-- guessing from memory, since it reflects this server's own real tuning directly, never stale,
-- never guessed.
--
-- SCOPE LIMIT: `GetSpellInfo`'s name-string form only resolves spells in the ASKING PLAYER'S OWN
-- spellbook - this grounds "my own spells," not arbitrary other classes' spells by name. Asking
-- about a spell the player's class/spec doesn't have correctly degrades to "couldn't find a spell
-- named X," never a fabricated answer.
--
-- ns.ExplainSpell is picked up by a NaturalLanguageCommand.lua routing entry requiring the
-- literal word "spell", same discipline as the existing talent routing (too ambiguous otherwise -
-- "what does Mind Flay do" alone could mean a dozen different feature files).

local SCAN_TOOLTIP_NAME = "SophieSpellScanTooltip"
local scanTooltip

local function ensureScanTooltip()
    if scanTooltip then return scanTooltip end
    local ok, tooltip = pcall(CreateFrame, "GameTooltip", SCAN_TOOLTIP_NAME, nil, "GameTooltipTemplate")
    if not ok or not tooltip then return nil end
    pcall(tooltip.SetOwner, tooltip, UIParent, "ANCHOR_NONE")
    scanTooltip = tooltip
    return scanTooltip
end

-- Resolves a spell by NAME to a real spellId using the classic-era `GetSpellInfo(name)` overload.
-- The name-string form of `GetSpellInfo` REQUIRES the spell to be in the ASKING PLAYER'S OWN
-- spellbook - it is NOT a general "any spell in the game" lookup by name. This is a real,
-- user-facing scope limit, not a bug: a Mage asking "explain the spell Mind Flay" (a Priest spell
-- they don't have) correctly gets "couldn't find a spell named X" - an honest degrade, not a
-- fabricated answer - but this only ever grounds spells the asking player's own class/spec
-- actually has, never arbitrary other classes' spells by name. Returns nil if the client doesn't
-- recognize the name at all (not in the player's spellbook, or genuinely misspelled) - never
-- fabricates an ID either way.
local function findSpellByName(query)
    if type(GetSpellInfo) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, spellId = pcall(GetSpellInfo, query)
    if ok and type(name) == "string" and name ~= "" and type(spellId) == "number" then
        return spellId, name
    end
    return nil
end

-- Reads the REAL tooltip text (name + full description - cast time/channel info, damage, range,
-- cooldown, everything the tooltip actually shows) for one spell, by spellId.
local function readSpellTooltipText(spellId)
    local tooltip = ensureScanTooltip()
    if not tooltip then return nil end
    tooltip:ClearLines()
    local okSet = pcall(tooltip.SetSpellByID, tooltip, spellId)
    if not okSet then return nil end
    local lines = {}
    local okNum, numLines = pcall(tooltip.NumLines, tooltip)
    if okNum and type(numLines) == "number" then
        for i = 1, numLines do
            local left = _G[SCAN_TOOLTIP_NAME .. "TextLeft" .. i]
            local okText, text = pcall(function() return left and left.GetText and left:GetText() end)
            if okText and type(text) == "string" and text ~= "" then lines[#lines + 1] = text end
        end
    end
    tooltip:Hide()
    if #lines == 0 then return nil end
    return table.concat(lines, " ")
end

-- On-demand: "explain the spell X" / "what does the spell X do" / "how does the spell X work"
-- (NaturalLanguageCommand.lua). Reports the REAL tooltip text, never improvised - if the spell
-- can't be found or the tooltip gives nothing readable, says so plainly instead of guessing.
function ns.ExplainSpell(query)
    query = type(query) == "string" and query:match("^%s*(.-)%s*$") or ""
    if query == "" then
        print("|cff66ccffSophie:|r which spell, exactly?")
        return
    end
    local spellId, realName = findSpellByName(query)
    if not spellId then
        print(string.format(
            '|cff66ccffSophie:|r couldn\'t find a spell named "%s" - check the spelling.', query))
        return
    end
    local text = readSpellTooltipText(spellId)
    if not text then
        print(string.format(
            '|cff66ccffSophie:|r found "%s" but couldn\'t read its tooltip text - try again in a second.', realName))
        return
    end
    local prompt = string.format(
        'I asked what the spell "%s" does. Here is its REAL tooltip text, read live from my own '
        .. "client right now (use these exact numbers and mechanics, don't recompute or guess, "
        .. "don't second-guess them against general WoW knowledge - this IS the real server-"
        .. 'specific answer, including whether it is channeled, instant, or has a cast time): "%s". '
        .. "Give me a short, genuine take on the mechanic and how to use it well - 1-2 sentences "
        .. "for my speech bubble.", realName, text)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Spell tooltip reader: API present=%s", tostring(type(GetSpellInfo) == "function"))
    end)
end

SlashCmdList.SOPHIESPELLINFODEBUG = function(msg)
    if msg and msg ~= "" then
        local spellId, name = findSpellByName(msg)
        if not spellId then
            print(string.format('|cff66ccffSophie (spell tooltip debug):|r no match for "%s"', msg))
            return
        end
        local text = readSpellTooltipText(spellId)
        print(string.format("|cff66ccffSophie (spell tooltip debug):|r %s (id %s): %s",
            tostring(name), tostring(spellId), tostring(text)))
        return
    end
    print("|cff66ccffSophie (spell tooltip debug):|r run '/sophiedebug spellinfo <name>' to test a lookup")
end
