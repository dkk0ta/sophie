local _, ns = ...

-- Most classes have one long-duration self-buff that's easy to forget to refresh after a death/
-- reload/dungeon reset (Mage's Arcane Intellect, Priest's Power Word: Fortitude, Druid's Mark of
-- the Wild, etc). Reads your own buffs via UnitBuff (same confirmed-first-return-is-name API every
-- other file here already assumes) - no combat log, no new event registration, same safe polling
-- convention as everywhere else in this addon.
--
-- Deliberately only out-of-combat, and only the handful of buffs listed below - this is NOT a
-- full buff/consumable tracker. Paladin/Rogue/Death Knight are intentionally absent: Paladins keep
-- uptime through a Seal (combat-dependent, not a simple "is it up" check) and Blessings are
-- usually cast on others, not the self; Rogues have no comparable long-duration self-buff in this
-- era.
-- A priest who buffs the whole raid, themselves included, with Prayer of Fortitude instead of
-- casting the single-target Power Word: Fortitude on themselves still HAS a real Fortitude buff
-- active, just under a different aura name - matching only the single-target fragment would
-- falsely keep nagging "not up" even though it plainly is. Same gap for Mage (Arcane Brilliance,
-- the raid version of Arcane Intellect) and Druid (Gift of the Wild, the raid version of Mark of
-- the Wild). Each raid-wide aura name is included as an extra fragment alongside the
-- single-target one.
local CLASS_SELF_BUFFS = {
    MAGE = { minLevel = 4, friendlyName = "Arcane Intellect", fragments = { "arcane intellect", "arcane brilliance" } },
    PRIEST = { minLevel = 4, friendlyName = "Power Word: Fortitude", fragments = { "power word: fortitude", "prayer of fortitude" } },
    DRUID = { minLevel = 4, friendlyName = "Mark of the Wild", fragments = { "mark of the wild", "gift of the wild" } },
    WARLOCK = { minLevel = 4, friendlyName = "Demon Armor/Skin", fragments = { "demon armor", "demon skin" } },
    SHAMAN = { minLevel = 4, friendlyName = "a shield (Lightning/Water)", fragments = { "lightning shield", "water shield" } },
    HUNTER = { minLevel = 4, friendlyName = "an Aspect", fragments = { "aspect of" } },
    WARRIOR = { minLevel = 4, friendlyName = "a Shout (Battle/Commanding)", fragments = { "battle shout", "commanding shout" } },
}

local POLL_SECONDS = 5
local ANNOUNCE_COOLDOWN = 600 -- 10 minutes - plain in-memory cooldown, harmless if a reload resets it
local MAX_BUFF_INDEX = 40

local lastReminderAt

-- The class's own signature buff above always gets checked automatically, no setup needed - this
-- adds a PLAYER-CHOSEN list on top of that (a world buff, a specific food buff, whatever they
-- actually want nagged about).
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.selfBuffWatch = type(db.selfBuffWatch) == "table" and db.selfBuffWatch or {}
    db.selfBuffWatch.items = type(db.selfBuffWatch.items) == "table" and db.selfBuffWatch.items or {}
    return db.selfBuffWatch
end

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

-- First return value is confirmed to be the aura's name on both UnitBuff (Classic-era, still
-- present - Forever is Interface < 100000) and its modern replacement, so one pcall covers both
-- without guessing which is present.
local function buffNameAt(index)
    local getBuff = UnitBuff or (C_UnitAuras and C_UnitAuras.GetBuffDataByIndex)
    if type(getBuff) ~= "function" then return nil end
    local ok, a = pcall(getBuff, "player", index)
    if not ok then return nil end
    if type(a) == "table" then return a.name end -- C_UnitAuras.GetBuffDataByIndex returns a table
    return a -- UnitBuff returns name as the first plain value
end

local function hasAnyFragment(fragments)
    for i = 1, MAX_BUFF_INDEX do
        local name = buffNameAt(i)
        if name == nil then break end
        if type(name) == "string" then
            local lowered = name:lower()
            for _, fragment in ipairs(fragments) do
                if lowered:find(fragment, 1, true) then return true end
            end
        end
    end
    return false
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Buff Check", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Pasting/typing a buff's rank tag along with its name ("Thorns [Rank 2]", "Thorn[rank2]" with no
-- space) would store the rank text as part of the lookup key, which could never match UnitBuff's
-- real aura name (that API never includes a rank suffix) - strip it regardless of spacing/bracket
-- style, after any real link's display name is already pulled out.
local function stripRankTag(name)
    name = type(name) == "string" and name or ""
    name = name:gsub("%s*[%(%[]?%s*[Rr]ank%s*%d+%s*[%)%]]?%s*$", "")
    return name:match("^%s*(.-)%s*$") or ""
end

-- A shift-clicked SPELL link (what you get copying a buff out of your buff bar/spellbook) looks
-- like |cxxxxxxxx|Hspell:ID|h[Display Name]|h|r - a separate pattern from ItemWatchlist.lua's
-- item-only link pattern (which only matches |Hitem:, never |Hspell:). Searched against the FULL
-- original message (not the trigger-stripped remainder) - the link's real markup needs to survive
-- untouched.
local function extractSpellLinkName(text)
    return type(text) == "string" and text:match("|c.-|Hspell:.-|h%[(.-)%]|h|r")
end

-- Exposed on ns so NaturalLanguageCommand.lua's passthrough entries can call these directly, same
-- shape as ItemWatchlist.lua's ns.AddItemWatch/RemoveItemWatch/ListItemWatch.
function ns.AddBuffWatch(remainder, original)
    local name = stripRankTag(extractSpellLinkName(original or remainder) or remainder)
    if name == "" then say("Watch for which buff, exactly?"); return end
    local s = store()
    if not s then return end
    s.items[name:lower()] = name
    say(string.format('Tracking "%s" - I\'ll say something if it\'s not up.', name))
end

function ns.RemoveBuffWatch(remainder, original)
    local name = stripRankTag(extractSpellLinkName(original or remainder) or remainder)
    local s = store()
    if not s then return end
    if name == "" then
        s.items = {}
        say("Cleared your custom buff list - still checking your class's own signature buff automatically.")
        return
    end
    if s.items[name:lower()] then
        s.items[name:lower()] = nil
        say(string.format('Stopped tracking "%s".', name))
    else
        say(string.format('"%s" wasn\'t on your buff list.', name))
    end
end

function ns.ListBuffWatch()
    local s = store()
    local names = {}
    if s then for _, display in pairs(s.items) do names[#names + 1] = display end end
    if #names == 0 then
        print("|cff66ccffSophie:|r no custom buffs tracked - say \"track buff <name>\" to add one "
            .. "(your class's own signature buff is always checked automatically, no setup needed).")
        return
    end
    print("|cff66ccffSophie:|r also tracking: " .. table.concat(names, ", "))
end

-- Returns a list of missing buff display names (empty if everything tracked is up) - combines the
-- always-on class default with whatever the player has added to their own custom list.
local function missingBuffs()
    local missing = {}
    local okClass, _, classToken = pcall(UnitClass, "player")
    local entry = okClass and type(classToken) == "string" and CLASS_SELF_BUFFS[classToken]
    if entry then
        local okLevel, level = pcall(UnitLevel, "player")
        if okLevel and type(level) == "number" and level >= entry.minLevel and not hasAnyFragment(entry.fragments) then
            missing[#missing + 1] = entry.friendlyName
        end
    end
    local s = store()
    if s then
        for key, display in pairs(s.items) do
            if not hasAnyFragment({ key }) then missing[#missing + 1] = display end
        end
    end
    return missing
end

local function check()
    if not ns.FeatureEnabled("selfBuffReminder") then return end
    if inCombatNow() then return end
    if lastReminderAt and (GetTime() - lastReminderAt) < ANNOUNCE_COOLDOWN then return end
    local missing = missingBuffs()
    if #missing > 0 then
        lastReminderAt = GetTime()
        say(string.format("I don't see %s active - might want to refresh before your next pull.", table.concat(missing, ", ")))
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("selfBuffReminder", check, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local missing = missingBuffs()
        return string.format("Self-buff reminder: %s | %s",
            tostring(ns.FeatureEnabled("selfBuffReminder")),
            #missing > 0 and ("missing " .. table.concat(missing, ", ")) or "all tracked buffs up")
    end)
end

SlashCmdList.SOPHIESELFBUFFDEBUG = function(msg)
    if msg == "test" then
        local missing = missingBuffs()
        if #missing > 0 then
            say(string.format("I don't see %s active - might want to refresh before your next pull.", table.concat(missing, ", ")))
        end
        print(string.format("|cff66ccffSophie (selfbuff debug):|r forced check - missing=%s", #missing > 0 and table.concat(missing, ", ") or "(none)"))
        return
    end
    if msg == "list" then ns.ListBuffWatch(); return end
    local missing = missingBuffs()
    print(string.format("|cff66ccffSophie (selfbuff debug):|r feature=%s inCombat=%s missing=%s (run '/sophiedebug selfbuff test' to fire now, '/sophiedebug selfbuff list' for your custom list)",
        tostring(ns.FeatureEnabled("selfBuffReminder")), tostring(inCombatNow()), #missing > 0 and table.concat(missing, ", ") or "(none)"))
end
