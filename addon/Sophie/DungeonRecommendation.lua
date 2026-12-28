local _, ns = ...

-- "What dungeon should I do" - answers LOCALLY and INSTANTLY, grounded in the player's REAL
-- current level (UnitLevel) and the same real dungeon level-range data DungeonLookup.lua already
-- reads (ForeverDungeonJournal's live table, or DungeonFallback/*.lua's offline copy), via
-- ns.DungeonActiveSource() (exposed by DungeonLookup.lua for exactly this reuse).
--
-- without this, "what dungeon should I do" fell through to a
-- free-text AI answer with no real level data grounding it at all - confirmed live, the model
-- recommended The Stockade (really level 24-32 per this exact local data) to a level-48
-- character. wowtbc/ground.js's own bridge-side grounding only fires when a SPECIFIC dungeon
-- name is already present in the question (loot/BiS/attunement lookups) - it has no "which
-- dungeon fits my level" category at all, so this question was never grounded by anything.

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Dungeon", message)
    else print("|cff66ccffSophie (dungeon):|r " .. message) end
end

-- Parses the real "A-B" string format every dungeon entry's OWN level field uses (verified
-- against the actual table: every top-level FDJ.DB[name].level is a range string - a bare number
-- only ever appears on NESTED quest entries this never reads). A plain number is still accepted
-- defensively (treated as a single-level range) rather than assumed impossible.
local function parseLevelRange(levelField)
    if type(levelField) == "string" then
        local lo, hi = levelField:match("^(%d+)%-(%d+)$")
        if lo and hi then return tonumber(lo), tonumber(hi) end
    elseif type(levelField) == "number" then
        return levelField, levelField
    end
    return nil, nil
end

function ns.RecommendDungeonForLevel()
    if not ns.FeatureEnabled("dungeonBossBriefing") then return end
    local source = type(ns.DungeonActiveSource) == "function" and ns.DungeonActiveSource()
    if not source then
        say("I don't have real dungeon data loaded right now - try again once ForeverDungeonJournal (or its offline fallback) is ready.")
        return
    end
    local okLevel, level = pcall(UnitLevel, "player")
    if not okLevel or type(level) ~= "number" or level <= 0 then
        say("I couldn't read your current level just now.")
        return
    end
    local matches = {}
    for name, dungeon in pairs(source.DB) do
        if type(dungeon) == "table" then
            local lo, hi = parseLevelRange(dungeon.level)
            if lo and hi and level >= lo and level <= hi then
                matches[#matches + 1] = { name = name, lo = lo, hi = hi, location = dungeon.location }
            end
        end
    end
    if #matches == 0 then
        say(string.format("I don't have a real dungeon on record for level %d specifically - you may be above or below this data's covered range.", level))
        return
    end
    table.sort(matches, function(a, b) return a.lo < b.lo end)
    local lines = {}
    for _, match in ipairs(matches) do
        lines[#lines + 1] = string.format("%s (level %d-%d%s)", match.name, match.lo, match.hi,
            (type(match.location) == "string" and match.location ~= "") and (", " .. match.location) or "")
    end
    local usingOffline = (source == ns.DungeonFallback)
    say(string.format("At level %d, your real options are: %s.%s", level, table.concat(lines, "; "),
        usingOffline and " (using the offline fallback copy - ForeverDungeonJournal isn't loaded.)" or ""))
end

SLASH_SOPHIEDUNGEON1 = "/sophiedungeon"
SlashCmdList.SOPHIEDUNGEON = function() pcall(ns.RecommendDungeonForLevel) end
