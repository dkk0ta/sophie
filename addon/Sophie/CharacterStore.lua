local _, ns = ...

-- Shared per-character storage accessor. Sophie.toc declares SophieDB as a single
-- ACCOUNT-WIDE SavedVariables table (WoW has no separate per-character SavedVariables file for
-- this kind of addon), so any feature that stores facts about "this character" has to key its own
-- subtree by character itself, or a second character on the same account silently inherits (and
-- overwrites) the first character's memory. This file is that one shared key + subtree accessor -
-- feature modules should call ns.CharacterStore() instead of reading/writing _G.SophieDB
-- directly for anything that's actually character-specific. Account-wide settings (Features.lua
-- toggles, UI.lua layout, QualityOfLife.lua, etc.) still belong at the top level and are unaffected.

-- Forever character names can be two words (e.g. "Jean Luc") - UnitName("player") already returns
-- the full name as one string, so it's used whole. Never split on whitespace and take only the
-- first word, or two-word-named characters would collide/misattribute.
--
-- On this server, BOTH GetRealmName() and GetNormalizedRealmName() return an empty string for
-- every character (not an error, just genuinely empty), while UnitFullName("player")'s second
-- return value (its realm) comes back as a real, non-empty value. So the first two are tried
-- first (in case a future client build fixes them), with UnitFullName("player")'s realm as the
-- real working fallback, before ever giving up to the "UnknownRealm" placeholder.
function ns.CharacterKey()
    local ok, name = pcall(UnitName, "player")
    if not ok or type(name) ~= "string" or name == "" then return nil end
    local realm
    local okRealm, directRealm = pcall(GetRealmName)
    if okRealm and type(directRealm) == "string" and directRealm ~= "" then realm = directRealm end
    if not realm then
        local okNorm, normalized = pcall(GetNormalizedRealmName)
        if okNorm and type(normalized) == "string" and normalized ~= "" then realm = normalized end
    end
    if not realm then
        local okFull, _, fullRealm = pcall(UnitFullName, "player")
        if okFull and type(fullRealm) == "string" and fullRealm ~= "" then realm = fullRealm end
    end
    return name .. "-" .. (realm or "UnknownRealm")
end

-- Diagnostic only - prints every real WoW realm-identifying API's raw return value (including
-- whether the call itself errored) so a live report can confirm exactly WHY GetRealmName() fails
-- here instead of guessing at a fix blind. Run with `/sophiedebug realm`.
function ns.DebugRealmInfo()
    local function describe(label, fn)
        local ok, value = pcall(fn)
        if not ok then
            print(string.format("|cff66ccffSophie:|r %s -> ERROR: %s", label, tostring(value)))
        else
            print(string.format("|cff66ccffSophie:|r %s -> %s (%s)", label, tostring(value), type(value)))
        end
    end
    describe("GetRealmName()", GetRealmName)
    describe("GetNormalizedRealmName()", GetNormalizedRealmName)
    describe("UnitFullName(\"player\") realm", function()
        local _, realm = UnitFullName("player")
        return realm
    end)
    print("|cff66ccffSophie:|r ns.CharacterKey() -> " .. tostring(ns.CharacterKey()))
end
-- Looked up by name through DebugDispatcher.lua's ns.DEBUG_NAMES ("/sophiedebug realm") rather
-- than its own dedicated SLASH_ registration, per this project's standing rule to route new debug
-- commands through the single consolidated dispatcher instead of adding another slash command.
SlashCmdList.SOPHIEREALMDEBUG = function() ns.DebugRealmInfo() end

-- One-time move of pre-existing flat top-level fields (from before per-character storage existed)
-- into an archive, NOT into any character's bucket - there's no reliable way to know which
-- logged-in character that old account-wide data actually belonged to, and guessing would silently
-- hand one character's facts/origin story to another. Archived verbatim so nothing is lost; every
-- per-character store below simply starts empty/honest for every character until it learns things
-- about that specific character again.
local LEGACY_TOP_LEVEL_KEYS = { "factIndex" }

local function archiveLegacyTopLevelData()
    local db = _G.SophieDB
    if type(db) ~= "table" then return end
    if db.legacyAccountWideDataArchived then return end
    local archive = {}
    local foundAny = false
    for _, key in ipairs(LEGACY_TOP_LEVEL_KEYS) do
        if db[key] ~= nil then
            archive[key] = db[key]
            db[key] = nil
            foundAny = true
        end
    end
    if foundAny then
        db.legacyAccountWideData = archive
    end
    db.legacyAccountWideDataArchived = true
end

-- Returns this character's own subtree of the account-wide SavedVariables table, creating it if
-- needed. Returns nil only if the DB or character identity isn't available yet (very early load).
function ns.CharacterStore()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    archiveLegacyTopLevelData()
    local key = ns.CharacterKey()
    if not key then return nil end
    db.characters = type(db.characters) == "table" and db.characters or {}
    db.characters[key] = type(db.characters[key]) == "table" and db.characters[key] or {}
    return db.characters[key]
end

-- Player-facing legacy-archive recovery: the archive above needs a player-facing recovery path,
-- not just storage. Deliberately NOT automatic and NOT guessed onto any
-- character - that's exactly the risk archiveLegacyTopLevelData() was built to avoid (there's no
-- reliable way for CODE to know which character old account-wide data belonged to). The PLAYER
-- knows, though, so this is an explicit, manual, confirmation-shaped action: they ask to see what's
-- archived, then explicitly ask to apply it to THIS (currently logged in) character.
function ns.LegacyArchiveSummary()
    local db = _G.SophieDB
    local archive = type(db) == "table" and db.legacyAccountWideData
    if type(archive) ~= "table" then return nil end
    local parts = {}
    if type(archive.factIndex) == "table" and type(archive.factIndex.facts) == "table" then
        local count = 0
        for _ in pairs(archive.factIndex.facts) do count = count + 1 end
        if count > 0 then parts[#parts + 1] = string.format("%d old fact(s) (class/race/level/etc.)", count) end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, " and ")
end

-- Copies the archive onto the CURRENT character's own store, but only into fields that are
-- currently empty - never overwrites real data this character has already accumulated under the
-- per-character system, so re-running this (or running it on the wrong character by mistake) can't
-- clobber anything. Returns true if anything was actually copied.
function ns.ApplyLegacyArchiveToCurrentCharacter()
    local db = _G.SophieDB
    local archive = type(db) == "table" and db.legacyAccountWideData
    local char = ns.CharacterStore()
    if type(archive) ~= "table" or not char then return false end
    local appliedAny = false
    if type(archive.factIndex) == "table" and type(archive.factIndex.facts) == "table"
        and (type(char.factIndex) ~= "table" or type(char.factIndex.facts) ~= "table" or not next(char.factIndex.facts)) then
        char.factIndex = archive.factIndex
        appliedAny = true
    end
    return appliedAny
end

SlashCmdList.SOPHIELEGACYDEBUG = function(input)
    if (input or ""):lower() == "apply" then
        if ns.ApplyLegacyArchiveToCurrentCharacter() then
            print("|cff66ccffSophie:|r applied the archived pre-isolation data to this character.")
        else
            print("|cff66ccffSophie:|r nothing to apply - either there's no archive, or this character already has its own data in those fields.")
        end
        return
    end
    local summary = ns.LegacyArchiveSummary()
    if summary then
        print("|cff66ccffSophie:|r archived from before per-character memory existed: " .. summary
            .. ". If this is actually YOUR data for THIS character, run /sophiedebug legacy apply to recover it.")
    else
        print("|cff66ccffSophie:|r no archived pre-isolation data.")
    end
end
