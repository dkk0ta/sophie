local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 30) - a small structured
-- key->value fact table about THIS character, instead of relying only on narrative memory.
-- Structured facts are cheap to read, always current, and don't depend on the AI correctly
-- recalling something it wrote in prose weeks ago.
--
-- Not a replacement for narrative memory (CompanionStory.lua/CompanionDiary.lua) - this is for
-- the boring, mechanically verifiable facts: class/race/faction/level/professions today, and any
-- other feature can add to it over time via ns.SetFact(key, value) as a cheap side effect of work
-- it's already doing.
--
-- Retrieval: ns.EnrichFactQuestion(question), same convention as
-- NaturalLanguageCommand.lua's ns.EnrichQuestQuestion - keyword-gated (only attaches the fact
-- dump when the question actually sounds like it's asking Sophie to recall something about the
-- player), not attached to every single /sophie ask, to keep normal prompts small.
--
-- Stored per-character via ns.CharacterStore() (CharacterStore.lua) - SophieDB is account-wide,
-- so without this a second character on the same account would read/overwrite the first
-- character's class/race/level/professions.
--
-- Per-character facts work exactly as intended, but
-- a player asking "what classes do I play" expects an ANSWER ACROSS THEIR ALTS, which is
-- structurally impossible from per-character-isolated facts alone - this character's own
-- factIndex only ever has ONE class value (itself). Fixed with a separate, deliberately
-- account-wide roster (characterRoster below, keyed by ns.CharacterKey() same as everywhere else,
-- but NOT behind ns.CharacterStore()) that every character's own refresh contributes its own
-- name/class/race/level to - this is knowledge a player legitimately has about their own account
-- (which alts exist and what they are), not personal history/opinion about any one character, so
-- it doesn't re-introduce the cross-character leakage CharacterStore.lua was built to prevent.

local REFRESH_SECONDS = 60

local function store()
    local char = ns.CharacterStore()
    if not char then return nil end
    char.factIndex = type(char.factIndex) == "table" and char.factIndex or {}
    char.factIndex.facts = type(char.factIndex.facts) == "table" and char.factIndex.facts or {}
    return char.factIndex
end

function ns.SetFact(key, value)
    if type(key) ~= "string" or key == "" then return end
    local remembered = store()
    if not remembered then return end
    if value == nil then remembered.facts[key] = nil; return end
    remembered.facts[key] = { value = tostring(value), updatedAt = time() }
end

function ns.GetFact(key)
    local remembered = store()
    local entry = remembered and remembered.facts[key]
    return entry and entry.value or nil
end

function ns.AllFacts()
    local remembered = store()
    local lines = {}
    if not remembered then return lines end
    local keys = {}
    for key in pairs(remembered.facts) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        lines[#lines + 1] = string.format("%s: %s", key, remembered.facts[key].value)
    end
    return lines
end

-- Bounded, comma-joined - meant to be folded directly into an AI prompt, not printed as a report.
--
-- A generic "only use what's given, never invent detail" prompt instruction is not concrete
-- enough on its own: the model can still invent a specific-sounding fake recipe/item name
-- ("Enchanted Lute", "Arcane Salvager recipe", "Wizard Oil") tied to the bare "professions:
-- Enchanting & Skinning" fact - a fact-specific caveat works where a generic one doesn't.
-- Appending the caveat HERE, once, covers every caller (CompanionChat/Diary/Opinion/Story)
-- without needing the same fix copy-pasted into each file.
local function professionCaveatIfNeeded(lines)
    for _, line in ipairs(lines) do
        if line:match("^professions:") then
            return " (Note: you only know the PROFESSION NAMES above, not any specific recipe, "
                .. "item, or material the player actually has - never invent a specific-sounding "
                .. "recipe/item/material name as if it were a known fact.)"
        end
    end
    return ""
end

function ns.FactSummaryText()
    local lines = ns.AllFacts()
    if #lines == 0 then return nil end
    return table.concat(lines, "; ") .. professionCaveatIfNeeded(lines)
end

-- Deliberately account-wide (direct _G.SophieDB, NOT ns.CharacterStore()) - see the file
-- header note above for why a roster of "which alts exist and what class they are" is meant to be
-- shared across characters, unlike every other table in this file.
local function rosterStore()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.characterRoster = type(db.characterRoster) == "table" and db.characterRoster or {}
    return db.characterRoster
end

local function refreshRosterEntry()
    local roster = rosterStore()
    local key = type(ns.CharacterKey) == "function" and ns.CharacterKey()
    if not roster or not key then return end
    local okName, name = pcall(UnitName, "player")
    local okClass, _, classToken = pcall(UnitClass, "player")
    local okLevel, level = pcall(UnitLevel, "player")
    roster[key] = {
        name = okName and tostring(name) or key,
        class = okClass and tostring(classToken) or nil,
        level = (okLevel and type(level) == "number" and level > 0) and level or nil,
        updatedAt = time(),
    }
end

-- Removes one roster entry by name (case-insensitive) - the player's own maintenance tool for a
-- deleted or renamed alt, which otherwise lingers forever since nothing else ever prunes this
-- table (an alt that's gone never logs in again to clean up its own entry). Matches on the
-- roster's own recorded display name, not the "Name-Realm" key, since that's what a player
-- actually remembers/types. Returns true if something was removed, false if no match was found,
-- so the caller can give an honest result either way.
function ns.RemoveRosterEntry(name)
    if type(name) ~= "string" or name == "" then return false end
    local roster = rosterStore()
    if not roster then return false end
    local lowered = name:lower()
    for key, entry in pairs(roster) do
        if type(entry) == "table" and type(entry.name) == "string" and entry.name:lower() == lowered then
            roster[key] = nil
            return true
        end
    end
    return false
end

-- "Name (Class, level N)" lines across every character this account has ever logged in with the
-- addon enabled, sorted by name - meant to be folded directly into an AI prompt, same convention
-- as ns.FactSummaryText(). nil if there's only the current character (nothing an "across my alts"
-- question could usefully add over the per-character facts already given).
function ns.AllCharactersSummaryText()
    local roster = rosterStore()
    if not roster then return nil end
    local names = {}
    for key in pairs(roster) do names[#names + 1] = key end
    if #names <= 1 then return nil end
    table.sort(names, function(a, b) return (roster[a].name or a) < (roster[b].name or b) end)
    local lines = {}
    for _, key in ipairs(names) do
        local entry = roster[key]
        local detail = entry.class or "unknown class"
        if entry.level then detail = detail .. ", level " .. entry.level end
        lines[#lines + 1] = string.format("%s (%s)", entry.name or key, detail)
    end
    return table.concat(lines, "; ")
end

-- a live report showed highestLevelSeen=48 on an actual
-- level-20 character that had NEVER been any other level - UnitLevel("player") returned a
-- stale/wrong value on (most likely) the very first refresh right after a relog, on a server
-- with its own client-sync timing (Forever), before the real character data had fully synced.
-- Because this field only ever ratchets UP and never re-validates, that one bad transient read
-- poisoned it permanently. Fixed by requiring the SAME elevated reading to show up again on a
-- LATER refresh tick (60s later) before it's trusted - a real level-up persists for a long time
-- so this costs at most one tick's delay; a one-off sync glitch right after login essentially
-- never repeats identically 60s later once the client has actually finished syncing.
local pendingHighLevel = nil
local MAX_PLAUSIBLE_LEVEL = 100 -- generous sanity bound, well above any real level this game reaches

local function refreshMechanicalFacts()
    if not ns.FeatureEnabled("factIndex") then return end
    local okClass, _, classToken = pcall(UnitClass, "player")
    if okClass and type(classToken) == "string" then ns.SetFact("class", classToken) end
    local okRace, _, raceToken = pcall(UnitRace, "player")
    if okRace and type(raceToken) == "string" then ns.SetFact("race", raceToken) end
    local okFaction, faction = pcall(UnitFactionGroup, "player")
    if okFaction and type(faction) == "string" and faction ~= "" then ns.SetFact("faction", faction) end
    local okLevel, level = pcall(UnitLevel, "player")
    if okLevel and type(level) == "number" and level > 0 and level <= MAX_PLAUSIBLE_LEVEL then
        local highest = tonumber(ns.GetFact("highestLevelSeen")) or 0
        if level > highest then
            if pendingHighLevel == level then
                ns.SetFact("highestLevelSeen", level)
                pendingHighLevel = nil
            else
                pendingHighLevel = level -- seen once - needs to be confirmed on the NEXT tick before it's trusted
            end
        else
            pendingHighLevel = nil -- back to a normal reading - any earlier spike wasn't real
        end
    end
    -- "how rested am I" questions previously got inconsistent
    -- freeform AI guesses since no real number was ever fed to the model - the exact same anti-
    -- pattern class already fixed for armor-type/loot advice elsewhere. GetXPExhaustion()/
    -- UnitXPMax() are the same real, long-stable API RestedNudge.lua already uses for its own
    -- cap-warning check; this just additionally surfaces the number as a structured fact so a
    -- direct question gets a real answer instead of a guess.
    local okRested, rested = pcall(GetXPExhaustion)
    local okXpMax, xpMax = pcall(UnitXPMax, "player")
    if okRested and okXpMax and type(xpMax) == "number" and xpMax > 0 then
        if type(rested) == "number" and rested > 0 then
            local percent = math.floor((rested / xpMax) * 100 + 0.5)
            ns.SetFact("restedXp", percent .. "% rested bonus banked")
        else
            ns.SetFact("restedXp", "no rested bonus banked right now")
        end
    end
    if type(GetProfessions) == "function" then
        local okProf, prof1, prof2 = pcall(GetProfessions)
        if okProf then
            local names = {}
            for _, slot in ipairs({ prof1, prof2 }) do
                if type(slot) == "number" then
                    local okInfo, name = pcall(GetProfessionInfo, slot)
                    if okInfo and type(name) == "string" and name ~= "" then names[#names + 1] = name end
                end
            end
            if #names > 0 then ns.SetFact("professions", table.concat(names, " & ")) end
        end
    end
    refreshRosterEntry()
end

C_Timer.NewTicker(REFRESH_SECONDS, function() ns.SafeCall("factIndex", refreshMechanicalFacts, nil) end)
C_Timer.After(5, function() ns.SafeCall("factIndex", refreshMechanicalFacts, nil) end) -- don't wait a full minute after login

local RECALL_KEYWORDS = {
    "what do you know about me", "what do you remember about me", "remember about me",
    "my facts", "what have you learned about me", "do you know me",
    -- a direct "how rested am I" question needs the real restedXp fact
    -- attached too, not just the generic "what do you know about me" phrasing above.
    "how rested am i", "am i rested", "rested xp", "rested bonus", "my rest",
    -- "what class am I" got sent completely ungrounded (no real
    -- data attached at all - ROSTER_KEYWORDS below only covers the PLURAL "what classes do I
    -- play" alts question, a different thing) and the model hallucinated "you haven't chosen a
    -- class yet" to an actual level-51 Priest. Same "NL pattern too narrow" bug class hit
    -- repeatedly elsewhere (dungeon/scan/Spotify routing) - fixed the same way: attach the real
    -- class/race/faction/level facts for a direct singular self-identity question too.
    "what class am i", "what's my class", "whats my class", "which class am i",
    "what is my class", "what race am i", "what's my race", "whats my race",
    "what level am i", "what's my level", "whats my level",
}

-- Separate from RECALL_KEYWORDS above (which attaches THIS character's own facts): these
-- specifically ask about other characters on the account, so they attach the roster instead.
local ROSTER_KEYWORDS = {
    "my alts", "my other character", "my other characters", "what classes do i play",
    "what class do i play", "all my characters", "my characters",
}

function ns.EnrichFactQuestion(question)
    if type(question) ~= "string" then return question end
    local lowered = question:lower()
    local matchedFacts, matchedRoster = false, false
    for _, keyword in ipairs(RECALL_KEYWORDS) do
        if lowered:find(keyword, 1, true) then matchedFacts = true; break end
    end
    for _, keyword in ipairs(ROSTER_KEYWORDS) do
        if lowered:find(keyword, 1, true) then matchedRoster = true; break end
    end
    if not matchedFacts and not matchedRoster then return question end
    local parts = {}
    if matchedFacts then
        local summary = ns.FactSummaryText()
        if summary then
            parts[#parts + 1] = 'Real facts I\'ve tracked about THIS character so far, straight '
                .. 'data not guesses: ' .. summary .. '.'
        end
    end
    if matchedRoster then
        local roster = ns.AllCharactersSummaryText()
        if roster then
            parts[#parts + 1] = 'Every character on this account I\'ve actually seen logged in '
                .. 'with me: ' .. roster .. '.'
        else
            parts[#parts + 1] = 'I\'ve only ever seen this one character logged in with me so far '
                .. '- I don\'t know of any others.'
        end
    end
    if #parts == 0 then return question end
    return string.format('%s (%s Use that directly if relevant, no need to re-derive it.)',
        question, table.concat(parts, " "))
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local count = #ns.AllFacts()
        return string.format("Fact index: %d facts tracked", count)
    end)
end

-- Per-character isolation relies on CharacterKey()/UnitGUID() (one real character, one real key);
-- a bad UnitLevel() read right after a relog could otherwise report a wildly wrong
-- highestLevelSeen, not an actual cross-character leak. Guarded above with a two-reads-confirm
-- debounce; "reset" below repairs data poisoned by a bad read before that debounce existed.
SlashCmdList.SOPHIEFACTINDEXDEBUG = function(input)
    input = input or ""
    if input:lower() == "reset" then
        ns.SetFact("highestLevelSeen", nil)
        print("|cff66ccffSophie:|r cleared this character's highestLevelSeen - it'll be re-tracked correctly from here.")
        return
    end
    -- Player-facing roster maintenance: "removealt <name>" for a deleted/renamed alt that will
    -- never log in again to clean up its own entry.
    local removeTarget = input:match("^removealt%s+(.+)$")
    if removeTarget then
        if ns.RemoveRosterEntry(removeTarget) then
            print("|cff66ccffSophie:|r removed \"" .. removeTarget .. "\" from the account roster.")
        else
            print("|cff66ccffSophie:|r no roster entry named \"" .. removeTarget .. "\" - /sophiedebug facts to see current roster.")
        end
        return
    end
    local lines = ns.AllFacts()
    print(string.format("|cff66ccffSophie (fact index debug):|r %d facts tracked (this character)", #lines))
    for _, line in ipairs(lines) do print("  " .. line) end
    local roster = ns.AllCharactersSummaryText()
    print("|cff66ccffSophie (account roster):|r " .. (roster or "only this one character seen so far"))
end
