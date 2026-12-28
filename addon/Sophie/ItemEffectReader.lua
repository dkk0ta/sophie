local _, ns = ...

-- A question about a specific item's real effect (e.g. "Flask of Natural Accuracy") is a
-- hallucination risk if answered from the model's general WoW knowledge instead of this server's
-- actual tuning - a flask or trinket's real stats/duration/zone-restriction can differ from what
-- the model assumes, especially after a hotfix. Same fix shape as `SpellTooltipReader.lua`/
-- `TalentTooltipReader.lua`: the real answer is always sitting in the client's own tooltip -
-- `GameTooltip:SetHyperlink` reads the item's actual stat/use-effect text directly, the same way
-- the player's own tooltip would, strictly more reliable than guessing from memory since it
-- reflects this server's own real tuning (including any hotfix already applied), never stale,
-- never guessed.
--
-- SCOPE LIMIT, stated honestly rather than silently overclaimed: this reads an item's own real
-- EFFECT/stat text, never its NPC drop source, drop rate, or recipe acquisition source - none of
-- that is exposed by any client API at all (there is no "where does this item drop from" lookup).
-- A question asking WHERE to obtain something is a different, unsolved problem (see ground.js's
-- DROP_SOURCE_KEYWORDS honest-abstention caveat) - this file only ever answers "what does it
-- actually do."
--
-- ns.GetItemInfo (BagItemCache.lua's shim for the missing bare `GetItemInfo` global on this
-- client) resolves a plain item NAME the same way the real global would - this is NOT restricted
-- to items already in the player's bags (unlike SpellTooltipReader's own real spellbook-only
-- limit), since item data is a shared client-side cache keyed by name/id, not per-character
-- inventory. Still degrades honestly to "couldn't find" if the client has genuinely never seen
-- this item's data at all (never been looked at in bags/AH/a link this session).

local SCAN_TOOLTIP_NAME = "SophieItemScanTooltip"
local scanTooltip

local function ensureScanTooltip()
    if scanTooltip then return scanTooltip end
    local ok, tooltip = pcall(CreateFrame, "GameTooltip", SCAN_TOOLTIP_NAME, nil, "GameTooltipTemplate")
    if not ok or not tooltip then return nil end
    pcall(tooltip.SetOwner, tooltip, UIParent, "ANCHOR_NONE")
    scanTooltip = tooltip
    return scanTooltip
end

-- Resolves a plain item name (or an already-real link/id) to a real item link via ns.GetItemInfo.
-- Returns nil, never fabricates, if the client has no cached data for it at all.
local function findItemLink(query)
    if type(ns.GetItemInfo) ~= "function" then return nil end
    local ok, name, link = pcall(ns.GetItemInfo, query)
    if ok and type(name) == "string" and name ~= "" and type(link) == "string" and link ~= "" then
        return link, name
    end
    return nil
end

-- Reads the REAL tooltip text (name + every stat/use-effect line the tooltip actually shows) for
-- one item, by its real link.
local function readItemTooltipText(link)
    local tooltip = ensureScanTooltip()
    if not tooltip then return nil end
    tooltip:ClearLines()
    local okSet = pcall(tooltip.SetHyperlink, tooltip, link)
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

-- On-demand: "explain the item X" / "what does the item X do" / "what's the effect of the item X"
-- (NaturalLanguageCommand.lua). Reports the REAL tooltip text, never improvised - if the item
-- can't be found or the tooltip gives nothing readable, says so plainly instead of guessing.
function ns.ExplainItemEffect(query)
    query = type(query) == "string" and query:match("^%s*(.-)%s*$") or ""
    if query == "" then
        print("|cff66ccffSophie:|r which item, exactly?")
        return
    end
    local link, realName = findItemLink(query)
    if not link then
        print(string.format(
            '|cff66ccffSophie:|r couldn\'t find an item named "%s" - check the spelling, or make '
            .. "sure you've seen it (bags/AH/tooltip) at least once this session.", query))
        return
    end
    local text = readItemTooltipText(link)
    if not text then
        print(string.format(
            '|cff66ccffSophie:|r found "%s" but couldn\'t read its tooltip text - try again in a second.', realName))
        return
    end
    local prompt = string.format(
        'I asked what the item "%s" does. Here is its REAL tooltip text, read live from my own '
        .. "client right now (use these exact numbers and effects, don't recompute or guess, don't "
        .. "second-guess them against general WoW knowledge or add a bonus/effect that isn't "
        .. 'literally in this text - this IS the real server-specific answer): "%s". This is only '
        .. "the item's own effect/stats - you do NOT know where it drops or how its recipe (if any) "
        .. "is obtained, so don't invent a source if I didn't ask about one. Give me a short, "
        .. "genuine take on it - 1-2 sentences for my speech bubble.", realName, text)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Item tooltip reader: API present=%s", tostring(type(ns.GetItemInfo) == "function"))
    end)
end

SlashCmdList.SOPHIEITEMEFFECTDEBUG = function(msg)
    if msg and msg ~= "" then
        local link, name = findItemLink(msg)
        if not link then
            print(string.format('|cff66ccffSophie (item effect debug):|r no match for "%s"', msg))
            return
        end
        local text = readItemTooltipText(link)
        print(string.format("|cff66ccffSophie (item effect debug):|r %s: %s", tostring(name), tostring(text)))
        return
    end
    print("|cff66ccffSophie (item effect debug):|r run '/sophiedebug itemeffect <name>' to test a lookup")
end
