local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 27) - fixes a real wrong-
-- percentage class of bug (a talent stated as flat +5%, the real value was +2%/rank, +10% at
-- 5/5): no web source gives a verified number for this server's own tuning. The real answer is
-- always sitting in the client itself: GameTooltip:SetTalent(tabIndex, talentIndex) reads the
-- actual tooltip text for any talent - the same classic-era talent API family TalentCritique.lua
-- already uses (GetNumTalentTabs/GetTalentInfo). Strictly more reliable than any website: it
-- reflects this server's own real tuning directly, never stale, never guessed.
--
-- ns.ExplainTalent / ns.CompareTalents are picked up automatically by
-- NaturalLanguageCommand.lua's existing (previously defensive no-op) routing entries - no routing
-- changes needed here.

local SCAN_TOOLTIP_NAME = "SophieTalentScanTooltip"
local scanTooltip

local function ensureScanTooltip()
    if scanTooltip then return scanTooltip end
    local ok, tooltip = pcall(CreateFrame, "GameTooltip", SCAN_TOOLTIP_NAME, nil, "GameTooltipTemplate")
    if not ok or not tooltip then return nil end
    pcall(tooltip.SetOwner, tooltip, UIParent, "ANCHOR_NONE")
    scanTooltip = tooltip
    return scanTooltip
end

local function hasTalentApi()
    return type(GetNumTalentTabs) == "function" and type(GetTalentTabInfo) == "function"
        and type(GetNumTalents) == "function" and type(GetTalentInfo) == "function"
end

-- GetNumTalentTabs/GetTalentInfo are defined inside Blizzard_TalentUI, a load-on-demand addon
-- this classic-era client only loads once the player actually opens their talent pane - load it
-- ourselves instead of requiring that first. pcall-guarded since the loader function name differs
-- across client eras (modern C_AddOns.LoadAddOn vs the older global LoadAddOn).
local function ensureTalentApiLoaded()
    if hasTalentApi() then return true end
    local loader = (type(C_AddOns) == "table" and C_AddOns.LoadAddOn) or LoadAddOn
    if type(loader) == "function" then pcall(loader, "Blizzard_TalentUI") end
    return hasTalentApi()
end

-- Finds (tabIndex, talentIndex) for a talent by name - exact match preferred, falls back to the
-- first substring match. Returns nil if not found or the API is missing - degrade silently, never
-- guess.
local function findTalentByName(query)
    if not ensureTalentApiLoaded() then return nil end
    query = query:lower()
    local okTabs, numTabs = pcall(GetNumTalentTabs)
    if not okTabs or type(numTabs) ~= "number" then return nil end
    local substringMatch
    for tabIndex = 1, numTabs do
        local okCount, numTalents = pcall(GetNumTalents, tabIndex)
        if okCount and type(numTalents) == "number" then
            for talentIndex = 1, numTalents do
                local okInfo, name = pcall(GetTalentInfo, tabIndex, talentIndex)
                if okInfo and type(name) == "string" and name ~= "" then
                    local lowered = name:lower()
                    if lowered == query then return tabIndex, talentIndex, name end
                    if not substringMatch and lowered:find(query, 1, true) then
                        substringMatch = { tabIndex, talentIndex, name }
                    end
                end
            end
        end
    end
    if substringMatch then return substringMatch[1], substringMatch[2], substringMatch[3] end
    return nil
end

-- Reads the REAL tooltip text (name + full description, including rank-specific numbers) for one
-- talent. Returns the full concatenated text, or nil if the scan produced nothing readable.
local function readTalentTooltipText(tabIndex, talentIndex)
    local tooltip = ensureScanTooltip()
    if not tooltip then return nil end
    tooltip:ClearLines()
    local okSet = pcall(tooltip.SetTalent, tooltip, tabIndex, talentIndex)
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

-- On-demand: "explain talent X" / "what does the talent X do" (NaturalLanguageCommand.lua).
-- Reports the REAL tooltip text, never improvised - if the talent can't be found or the tooltip
-- gives nothing readable, says so plainly instead of guessing.
function ns.ExplainTalent(query)
    query = type(query) == "string" and query:match("^%s*(.-)%s*$") or ""
    if query == "" then
        print("|cff66ccffSophie:|r which talent, exactly?")
        return
    end
    if not ensureTalentApiLoaded() then
        print("|cff66ccffSophie:|r can't read talent data on this client.")
        return
    end
    local tabIndex, talentIndex, realName = findTalentByName(query)
    if not tabIndex then
        print(string.format(
            '|cff66ccffSophie:|r couldn\'t find a talent named "%s" in your current tree - check the spelling.', query))
        return
    end
    local text = readTalentTooltipText(tabIndex, talentIndex)
    if not text then
        print(string.format(
            '|cff66ccffSophie:|r found "%s" but couldn\'t read its tooltip text - try again in a second.', realName))
        return
    end
    local prompt = string.format(
        'I asked what the talent "%s" does. Here is its REAL tooltip text, read live from my own '
        .. "client right now (use these exact numbers, don't recompute or guess, don't second-"
        .. "guess them against general WoW knowledge - this IS the real server-specific answer): "
        .. '"%s". Give me a short, genuine take - the mechanic and whether it\'s generally worth '
        .. "taking - 1-2 sentences for my speech bubble.", realName, text)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

-- Closes the loop on the ORIGINAL bug report this whole feature came from (a talent vs talent
-- comparison answered with a wrong percentage) - same single-talent lookup, run twice and handed
-- to the AI together so it compares using two REAL tooltips instead of one remembered (and
-- possibly wrong) number per side.
local function splitComparisonQuery(query)
    for _, sep in ipairs({ " vs ", " versus ", " or " }) do
        local left, right = query:match("^(.-)" .. sep .. "(.-)$")
        if left and right and left ~= "" and right ~= "" then
            return left:match("^%s*(.-)%s*$"), right:match("^%s*(.-)%s*$")
        end
    end
    return nil
end

function ns.CompareTalents(query)
    query = type(query) == "string" and query:match("^%s*(.-)%s*$") or ""
    local leftQuery, rightQuery = splitComparisonQuery(query)
    if not leftQuery then
        print('|cff66ccffSophie:|r say it as "X vs Y" so I know which two talents to compare.')
        return
    end
    if not ensureTalentApiLoaded() then
        print("|cff66ccffSophie:|r can't read talent data on this client.")
        return
    end
    local leftTab, leftIdx, leftName = findTalentByName(leftQuery)
    local rightTab, rightIdx, rightName = findTalentByName(rightQuery)
    if not leftTab or not rightTab then
        local missing = not leftTab and leftQuery or rightQuery
        print(string.format('|cff66ccffSophie:|r couldn\'t find a talent named "%s" - check the spelling.', missing))
        return
    end
    local leftText = readTalentTooltipText(leftTab, leftIdx)
    local rightText = readTalentTooltipText(rightTab, rightIdx)
    if not leftText or not rightText then
        print("|cff66ccffSophie:|r found both talents but couldn't read one of their tooltips - try again in a second.")
        return
    end
    local prompt = string.format(
        'I\'m comparing two talents: "%s" and "%s". Here is each one\'s REAL tooltip text, read '
        .. "live from my own client right now (use these exact numbers for both, don't recompute "
        .. "or guess, don't second-guess them against general WoW knowledge - this IS the real "
        .. 'server-specific answer for each): "%s" is "%s". "%s" is "%s". Give me a short, honest '
        .. "take on which is generally the better pick and why - 1-2 sentences for my speech bubble.",
        leftName, rightName, leftName, leftText, rightName, rightText)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Talent tooltip reader: API present=%s", tostring(hasTalentApi()))
    end)
end

SlashCmdList.SOPHIETALENTINFODEBUG = function(msg)
    if not ensureTalentApiLoaded() then
        print("|cff66ccffSophie (talent tooltip debug):|r talent API not present on this client.")
        return
    end
    if msg and msg ~= "" then
        local tabIndex, talentIndex, name = findTalentByName(msg)
        if not tabIndex then
            print(string.format('|cff66ccffSophie (talent tooltip debug):|r no match for "%s"', msg))
            return
        end
        local text = readTalentTooltipText(tabIndex, talentIndex)
        print(string.format("|cff66ccffSophie (talent tooltip debug):|r %s (tab %d, index %d): %s",
            tostring(name), tabIndex, talentIndex, tostring(text)))
        return
    end
    print("|cff66ccffSophie (talent tooltip debug):|r run '/sophiedebug talentinfo <name>' to test a lookup")
end
