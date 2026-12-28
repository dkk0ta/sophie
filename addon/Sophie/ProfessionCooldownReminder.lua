local _, ns = ...

-- Reminds when a profession recipe with a long reset (Transmute, Mooncloth, Salt Shaker, etc.)
-- comes off cooldown. Purely mechanical/local, no AI needed.
--
-- Profession recipes are NOT resolvable through GetSpellInfo/GetSpellCooldown at all on
-- this server (every single recipe reports "not in your spellbook", even ones genuinely known) -
-- recipes live behind the MODERN C_TradeSkillUI API instead (same pattern already confirmed for
-- talents: C_Traits instead of the classic talent API). The Tailoring window has a
-- "Track Recipe" checkbox, confirming this is the modern retail-style trade-skill UI underneath
-- vanilla-era content. Resolves a recipe NAME to its real recipeId via
-- C_TradeSkillUI.GetAllRecipeIDs() + GetRecipeInfo(id).name (cached once found), then reads its
-- cooldown via C_TradeSkillUI.GetRecipeCooldown(recipeId), which returns seconds-
-- remaining as its first value (e.g. 269719.46875 for Mooncloth's real "3 Days 2 Hours" tooltip
-- reading - the math checks out: 269719/3600 = 74.9h = 3d2.9h). The old GetSpellInfo/
-- GetSpellCooldown path is kept as a harmless fallback only (tried if the trade-skill lookup finds
-- nothing), in case this ever runs on a server/client where recipes genuinely are spellbook-based.
-- Run /sophiedebug profcooldown to confirm this fires correctly.
--
-- Named recipes rather than IDs on purpose: if a name doesn't exist on this character/server, the
-- lookup just finds nothing - a wrong or missing name means "nothing detected", never incorrect
-- info. This recipe list is a reasonable guess at common vanilla/TBC-era profession cooldowns,
-- confirmed against real cooldowns observed in live play on this server where noted below - easy
-- to extend once more are confirmed.
--
-- WoW: Forever rebalances some of these versus standard vanilla, same spirit as the
-- foreverchanges.pro grounding elsewhere in this project - "Transmute: Legionite" is a
-- Forever-specific Alchemy transmute alongside the standard Arcanite one, both ~47h here. Salt
-- Shaker is NOT in this recipe list: it's actually a crafted ITEM sitting in bags (~71h
-- cooldown), not a castable/craftable recipe with its own cooldown entry - see
-- KNOWN_COOLDOWN_ITEMS/checkItem below instead. Mooncloth (~95h, Tailoring) stays here as a
-- confirmed real, directly-observed trade-skill recipe cooldown on this server.

local POLL_SECONDS = 30
local MIN_COOLDOWN_SECONDS = 1800 -- only treat a cooldown over 30 min as a "profession cooldown",
-- filters out any ordinary short ability cooldown if a name ever collided

local KNOWN_COOLDOWN_RECIPES = {
    "Transmute: Arcanite", "Transmute: Legionite", "Transmute: Primal Might", "Transmute: Living Element",
    "Transmute: Elemental Fire", "Transmute: Elemental Earth", "Transmute: Elemental Air",
    "Transmute: Elemental Water", "Transmute: Earthstorm Diamond", "Transmute: Skyfire Diamond",
    "Transmute: Primal Earth to Water", "Transmute: Primal Earth to Air",
    "Transmute: Primal Fire to Earth", "Transmute: Primal Fire to Life",
    "Transmute: Primal Mana to Fire", "Transmute: Primal Air to Fire",
    "Transmute: Primal Shadow to Fire", "Transmute: Primal Water to Air",
    "Transmute: Primal Water to Earth", "Philosopher's Stone",
    "Mooncloth", "Shadowcloth", "Spellcloth", "Primal Mooncloth",
    "Void Sphere", "The Burning Vial",
    "Brilliant Glass", "Dawnstone", "Nightstone",
}

-- Item-based cooldowns (a crafted item sitting in bags, not tracked via the trade-skill recipe
-- cooldown itself) - tracked by scanning bags for a matching item NAME each poll (not a hardcoded
-- item ID: this is WoW: Forever, a server already confirmed elsewhere in this project to sometimes
-- differ from standard Classic, so matching by the item's own real, locally-resolved name is safer
-- than guessing an ID).
local KNOWN_COOLDOWN_ITEMS = { "Salt Shaker" }

local wasOnCooldown = {} -- recipe/item name -> true/false, last known state
local recipeIdByName = {} -- recipe name -> real recipeId, cached once resolved via GetAllRecipeIDs

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Profession", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Account-wide cooldown knowledge (so Sophie can report all characters' prof CDs, not just the
-- one currently played) needs real persistence - `wasOnCooldown` above is a plain Lua local,
-- never written to SavedVariables, wiped by every /reload and only ever a yes/no flag with no
-- "ready at" time. `ns.CharacterStore()` already returns THIS character's own subtree of the
-- single account-wide `SophieDB` table (see CharacterStore.lua's own header - every character
-- on this account already shares that one file), so persisting a REAL ready-at timestamp here and
-- reading every character's subtree elsewhere needs no new storage mechanism, just actually using
-- the one that already exists.
--
-- Stored as a real wall-clock `time()` timestamp, never `GetTime()` - this must survive a
-- /reload AND a full relog days later across real elapsed time, the exact "GetTime()-vs-relog"
-- bug class this project has a standing rule against (GetTime() resets to 0 every session and
-- means nothing days later; time() is the real Unix clock, comparable across any gap).
local function cooldownStore()
    local char = ns.CharacterStore()
    if type(char) ~= "table" then return nil end
    char.professionCooldowns = type(char.professionCooldowns) == "table" and char.professionCooldowns or {}
    return char.professionCooldowns
end

-- Called with a REAL secondsRemaining reading (never a guess) - above the same MIN_COOLDOWN_SECONDS
-- threshold the live reminder itself uses, so a trivial/ordinary cooldown never pollutes the
-- persisted account-wide list. A seconds <= that threshold (including a true 0 = off cooldown)
-- PRUNES any stale persisted entry instead - a character who finishes a cooldown and is never
-- checked again must not leave a permanently-stuck "still on cooldown" ghost entry behind.
-- name -> true once a single "ready" (<=MIN_COOLDOWN_SECONDS) reading has been seen for an entry
-- that was still persisted as active - see the debounce comment in persistCooldownState below.
local pendingClear = {}

-- Right after using an item like the Salt Shaker, a single momentary "ready" (0/near-0) reading
-- from GetContainerItemCooldown can race against the client's own bag-cooldown data right as the
-- item was freshly used - enough to immediately prune a real, still-active persisted entry on
-- nothing more than one glitchy sample, dropping it from the account-wide list for one ~30s poll
-- cycle before it reappears with the correct cooldown.
--
-- Scoped to `debounceClear` callers only (checkItem below) - NOT checkRecipe, whose
-- GetRecipeCooldown path has no evidence of this same race, and whose existing immediate-prune
-- behavior is deliberate: a single forced re-check must correct a stale persisted value in ONE
-- call, not need a second poll.
local function persistCooldownState(name, secondsRemaining, debounceClear)
    local store = cooldownStore()
    if not store then return end
    if type(secondsRemaining) == "number" and secondsRemaining > MIN_COOLDOWN_SECONDS then
        pendingClear[name] = nil
        store[name] = { readyAt = time() + secondsRemaining }
    elseif not debounceClear or store[name] == nil then
        pendingClear[name] = nil
        store[name] = nil
    elseif pendingClear[name] then
        -- Confirmed on a second consecutive poll (~POLL_SECONDS apart) - a real completion reads
        -- "ready" again next time too, so this costs at most one extra poll of delay to confirm,
        -- while a one-off transient glitch never gets to erase real data.
        pendingClear[name] = nil
        store[name] = nil
    else
        pendingClear[name] = true -- first "ready" reading - leave the persisted entry alone for now
    end
end

-- A toast alone is easy to miss mid-gameplay - a cooldown becoming ready gets the same
-- attention-grabbing StaticPopup style as NpcWatch.lua's check-in popup, a simple one-button
-- acknowledge (no real follow-up action needed here, unlike NpcWatch's Yes/No), same
-- hardcoded-button-text convention used everywhere else in this project.
StaticPopupDialogs["SOPHIE_PROFCOOLDOWN_READY"] = {
    text = "%s is ready again!",
    button1 = "Nice",
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

local function announceReady(name)
    say(string.format("%s is ready again.", name))
    if type(StaticPopup_Show) == "function" then
        StaticPopup_Show("SOPHIE_PROFCOOLDOWN_READY", name)
    end
end

-- Resolves a recipe NAME to its real recipeId by scanning every id C_TradeSkillUI currently knows
-- about and matching GetRecipeInfo(id).name. Cached per name once found so a repeat poll doesn't
-- rescan all ~470+ ids every time - cheap enough to do once, not every 30s forever.
local function findRecipeIdByName(name)
    if recipeIdByName[name] then return recipeIdByName[name] end
    if type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetAllRecipeIDs) ~= "function"
        or type(C_TradeSkillUI.GetRecipeInfo) ~= "function" then
        return nil
    end
    local okIds, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
    if not okIds or type(ids) ~= "table" then return nil end
    for _, recipeId in ipairs(ids) do
        local okInfo, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeId)
        if okInfo and type(info) == "table" and info.name == name then
            recipeIdByName[name] = recipeId
            return recipeId
        end
    end
    return nil
end

-- GetRecipeCooldown(recipeId)'s first return value is seconds remaining (0 = off cooldown) -
-- verified against Mooncloth's real tooltip reading.
local function tradeSkillCooldownSecondsFor(name)
    local recipeId = findRecipeIdByName(name)
    if not recipeId or type(C_TradeSkillUI) ~= "table" or type(C_TradeSkillUI.GetRecipeCooldown) ~= "function" then
        return nil
    end
    local okCd, secondsRemaining = pcall(C_TradeSkillUI.GetRecipeCooldown, recipeId)
    if okCd and type(secondsRemaining) == "number" then return secondsRemaining end
    return nil
end

-- Resolves a recipe NAME to a real spellId, same proven pattern as SpellTooltipReader.lua's
-- findSpellByName - kept only as a FALLBACK now that the trade-skill path above is the confirmed
-- real one on this server (every recipe reported "not in your spellbook" here), in case this ever
-- runs somewhere recipes genuinely are spellbook-based.
local function resolveSpellId(name)
    if type(GetSpellInfo) ~= "function" then return nil end
    local ok, foundName, _, _, _, _, _, spellId = pcall(GetSpellInfo, name)
    if ok and type(foundName) == "string" and foundName ~= "" and type(spellId) == "number" then
        return spellId
    end
    return nil
end

local function spellCooldownFor(name)
    local spellId = resolveSpellId(name)
    local query = spellId or name
    if type(C_Spell) == "table" and type(C_Spell.GetSpellCooldown) == "function" then
        local okCd, info = pcall(C_Spell.GetSpellCooldown, query)
        if okCd and type(info) == "table" and type(info.startTime) == "number" and type(info.duration) == "number" then
            return info.startTime, info.duration
        end
    end
    if type(GetSpellCooldown) == "function" then
        local okCd, start, duration = pcall(GetSpellCooldown, query)
        if okCd and type(start) == "number" and type(duration) == "number" then return start, duration end
    end
    return nil
end

-- "ready in Xd Yh"/"ready in Xh Ym" - same style/rounding convention as RaidLockoutTracker.lua's
-- own formatReset(), just a different verb since this is a readiness, not a reset. Declared this
-- early (before it's needed) so both the debug handler and the account-wide answer function below
-- can see it - a `local function` is only visible to code written AFTER it in the same file.
local function readyInText(secondsRemaining)
    if type(secondsRemaining) ~= "number" or secondsRemaining <= 0 then return "ready now" end
    local hours = math.floor(secondsRemaining / 3600)
    if hours >= 24 then return string.format("ready in %dd %dh", math.floor(hours / 24), hours % 24) end
    return string.format("ready in %dh %dm", hours, math.floor((secondsRemaining % 3600) / 60))
end

local function noteCooldownState(name, onCooldown)
    if wasOnCooldown[name] and not onCooldown then
        announceReady(name)
    end
    wasOnCooldown[name] = onCooldown
end

local function checkRecipe(name)
    local seconds = tradeSkillCooldownSecondsFor(name)
    if seconds ~= nil then
        -- this used to gate "ready" on
        -- seconds <= MIN_COOLDOWN_SECONDS (30 min) rather than on genuinely reaching 0 - a recipe
        -- could announce "ready again" up to 30 minutes BEFORE it actually was, and one first
        -- observed inside that window would never even establish an on-cooldown state at all.
        -- GetRecipeCooldown's own seconds-remaining value is already exact real-time data (unlike
        -- the spell fallback below, which reports a GetTime()-relative duration needing its own
        -- separate filter against short-ability-name collisions) - trust it directly: any positive
        -- value is still cooling down, only a real 0 means ready. MIN_COOLDOWN_SECONDS stays in
        -- use just below, filtering what gets PERSISTED into the account-wide list, so a trivial
        -- short cooldown still never pollutes that list.
        noteCooldownState(name, seconds > 0)
        persistCooldownState(name, seconds)
        return
    end
    local start, duration = spellCooldownFor(name)
    if not start then return end
    noteCooldownState(name, start > 0 and duration > MIN_COOLDOWN_SECONDS)
    -- The spell-cooldown fallback reports start/duration in GetTime()-relative seconds (session
    -- ticks, meaningless once persisted) - converted to a real secondsRemaining here before it
    -- ever reaches persistCooldownState, same real-time conversion checkItem's own item-cooldown
    -- path below needs for exactly the same reason.
    persistCooldownState(name, start > 0 and ((start + duration) - GetTime()) or 0)
end

-- Scans all bags for an item whose real, locally-resolved name (via ns.GetItemInfo, the
-- BagItemCache.lua shim - the bare GetItemInfo global doesn't exist on this server's client, same
-- gap that file was built to close) matches `name` exactly. Returns bag, slot, itemId or nil if
-- not currently carried - degrades honestly (no state change) rather than ever guessing.
local function findBagItemByName(name)
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItemId = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
    if type(getNumSlots) ~= "function" or type(getItemId) ~= "function" then return nil end
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" then
            for slot = 1, slots do
                local okId, itemId = pcall(getItemId, bag, slot)
                if okId and type(itemId) == "number" then
                    local okName, realName = pcall(ns.GetItemInfo, itemId)
                    if okName and type(realName) == "string" and realName == name then
                        return bag, slot, itemId
                    end
                end
            end
        end
    end
    return nil
end

local function itemCooldownAt(bag, slot)
    local getCd = (C_Container and C_Container.GetContainerItemCooldown) or GetContainerItemCooldown
    if type(getCd) ~= "function" then return nil end
    local okCd, start, duration = pcall(getCd, bag, slot)
    if okCd and type(start) == "number" and type(duration) == "number" then return start, duration end
    return nil
end

-- a user report (Salt Shaker reading "51d 20h" remaining instead
-- of the real ~2d3h) traced to GetContainerItemCooldown's `start` field NOT being on the same
-- clock/units as GetTime() on this server.
--
-- A tooltip-text-scan diagnostic was tried first (reading Blizzard's own rendered cooldown text)
-- but came back completely blank on live data - a from-scratch CreateFrame("GameTooltip", ...)
-- frame doesn't get Blizzard's own tooltip-text-building script hooks (those are wired only to the
-- one global `GameTooltip` instance via FrameXML, not to every GameTooltip-type frame generically),
-- so that approach is a dead end and was removed again.
--
-- A first attempt added only a sanity bound - discard any reading where remaining falls outside
-- [0, duration] (mathematically impossible, since duration IS the item's total cooldown length) -
-- on the theory this was a transient stale read right after /reload. The USER then ran the SAME
-- debug probe three more times, ~10 minutes apart, still mid-session with no reload in between:
-- `start` stayed EXACTLY 4239561.111 every single time while GetTime() climbed normally
-- (14167 -> 14785 -> 15076) - so this isn't a one-off stale read, it's a real, reproducible units
-- bug. Dividing `start` by 1000 (treating it as MILLISECONDS, unlike duration which is already
-- correct whole seconds - unchanged at 255600 = 71h across all three polls) makes everything
-- self-consistent: the resulting remaining-time drops by EXACTLY the real GetTime() delta between
-- each poll (618s, then 291s) - not an approximation, a match to the second. That is conclusive:
-- GetContainerItemCooldown's `start` is returned in milliseconds on this server's shim, while
-- GetTime() and `duration` are both in ordinary seconds. The as-seconds interpretation is tried
-- first (in case a different server/item genuinely does return correct seconds); only when that
-- already fails the impossible-range sanity check is the milliseconds interpretation tried as a
-- fallback, so a client where `start` really is correct seconds is unaffected either way.
local function sanitizeItemRemaining(start, duration, now)
    if type(start) ~= "number" or type(duration) ~= "number" or type(now) ~= "number" then return nil end
    if start <= 0 then return 0 end
    local remaining = (start + duration) - now
    if remaining >= 0 and remaining <= duration then return remaining end
    local msRemaining = (start / 1000 + duration) - now
    if msRemaining >= 0 and msRemaining <= duration then return msRemaining end
    return nil
end

-- Deliberately does NOT clear wasOnCooldown[name] when the item isn't currently found in bags -
-- it may just be in the bank, mailed off, or temporarily moved; only a REAL cooldown reading of
-- 0 (truly off cooldown) clears the "ready again" state, same honest-only-on-real-data posture as
-- the rest of this file.
-- Gating "on cooldown" on remaining > MIN_COOLDOWN_SECONDS (30 min) would let an item announce
-- "ready again" up to 30 minutes before it genuinely was, and let persistCooldownState() delete
-- its own persisted entry at that same early point. Fix: any positive sanitized remaining is
-- still cooling down, only a real 0 means ready. MIN_COOLDOWN_SECONDS still gates what
-- persistCooldownState() keeps persisted, filtering out any trivial short cooldown from ever
-- reaching the account-wide list.
--
-- The real root cause here is not a units bug: GetContainerItemCooldown's `start` field is on
-- THIS session's GetTime() clock, which resets to 0 on every client restart. When a cooldown
-- began in an EARLIER session, no unit conversion can recover real elapsed time from `start`
-- alone - a plain "seconds vs milliseconds" fix produces a plausible-looking but wrong number for
-- exactly this reason, not a wrong constant.
--
-- Real fix: stop recomputing from the live `start` field on every poll. `duration` alone (how
-- long the cooldown is, not when it began) is reliable - it comes back correct and consistent
-- regardless of session boundaries. The first time this item is ever seen on cooldown with no
-- trustworthy persisted entry yet, anchor off `duration` using the real wall-clock `time()` (this
-- can overestimate by at most one full duration if the addon happens to start mid-cooldown, but
-- it is never confidently WRONG the way start-based math was, and fully self-corrects after the
-- next real use). Every poll after that trusts the already-persisted real-time `readyAt`, which
-- survives reloads/relogs/restarts fine since it's time()-based, not GetTime()-based.
local function checkItem(name)
    local bag, slot = findBagItemByName(name)
    if not bag then return end -- not currently in bags - leave any persisted entry untouched (see note above)
    local start, duration = itemCooldownAt(bag, slot)
    if not start then return end

    if not duration or duration <= 0 then
        noteCooldownState(name, false)
        persistCooldownState(name, 0, true)
        return
    end

    local store = cooldownStore()
    local persisted = store and store[name]
    if persisted and type(persisted.readyAt) == "number" and persisted.readyAt > time() then
        noteCooldownState(name, true)
        return -- already tracked off a real wall-clock timestamp - nothing to recompute
    end

    noteCooldownState(name, true)
    persistCooldownState(name, duration, true)
end

local function scan()
    if not ns.FeatureEnabled("professionCooldownReminder") then return end
    for _, name in ipairs(KNOWN_COOLDOWN_RECIPES) do
        pcall(checkRecipe, name)
    end
    for _, name in ipairs(KNOWN_COOLDOWN_ITEMS) do
        pcall(checkItem, name)
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("professionCooldownReminder", scan, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local onCooldownCount = 0
        for _, isOn in pairs(wasOnCooldown) do if isOn then onCooldownCount = onCooldownCount + 1 end end
        return string.format("Profession cooldowns: %s | currently tracked on cooldown: %d",
            tostring(ns.FeatureEnabled("professionCooldownReminder")), onCooldownCount)
    end)
end

-- Lists every known recipe/item name that returned ANY cooldown data, so whether these APIs even
-- work this way on this server can be told live before trusting the reminder at all.
--
-- a user report showed Salt Shaker's ACCOUNT-WIDE answer (the
-- "all" branch below) reporting "ready in 51d 20h" while the plain live read (this same command,
-- no "all") showed real start/duration consistent with the player's own reported ~2d3h remaining.
-- The gap: this debug handler used to be PURELY READ-ONLY (findRecipeIdByName/
-- tradeSkillCooldownSecondsFor/findBagItemByName/itemCooldownAt only) - it never actually called
-- checkRecipe/checkItem/persistCooldownState, so it could show the correct LIVE number forever
-- without that ever correcting whatever stale/wrong value scan()'s own periodic poll had
-- previously persisted into SophieDB. Two real changes: (1) this now calls the SAME
-- checkRecipe/checkItem functions scan() itself uses (not a second, separately-maintained
-- read-only copy of their logic) so running this diagnostic also force-refreshes the persisted
-- value instead of just describing a mismatch; (2) prints GetTime()/time() and the real computed
-- secondsRemaining right next to the raw start/duration, so a future mismatch is visible in ONE
-- command's output instead of needing a second correlated command and manual arithmetic.
SlashCmdList.SOPHIEPROFCOOLDOWNDEBUG = function(input)
    if (input or ""):lower():find("all", 1, true) then
        local active = ns.AllAccountProfessionCooldownsStillActive()
        print(string.format("|cff66ccffSophie (profession cooldown debug, account-wide):|r %d entr%s on record as still active",
            #active, #active == 1 and "y" or "ies"))
        for _, entry in ipairs(active) do
            print(string.format("  %s (%s): %s", entry.name, entry.characterKey, readyInText(entry.secondsRemaining)))
        end
        return
    end
    print(string.format(
        "|cff66ccffSophie (profession cooldown debug):|r C_TradeSkillUI.GetRecipeCooldown exists: %s | GetContainerItemCooldown exists: %s | GetTime()=%.0f | time()=%d",
        tostring(type(C_TradeSkillUI) == "table" and type(C_TradeSkillUI.GetRecipeCooldown) == "function"),
        tostring(type((C_Container and C_Container.GetContainerItemCooldown) or GetContainerItemCooldown) == "function"),
        GetTime(), time()))
    local foundAny = false
    for _, name in ipairs(KNOWN_COOLDOWN_RECIPES) do
        local recipeId = findRecipeIdByName(name)
        local seconds = tradeSkillCooldownSecondsFor(name)
        pcall(checkRecipe, name) -- force a real persist, same as scan() would do on its own next tick
        local stored = cooldownStore()
        local persisted = stored and stored[name]
        if seconds ~= nil and seconds > 0 then
            foundAny = true
            print(string.format("  [recipe] %s (recipeId=%s) -> %.0fs remaining, persisted: %s", name, tostring(recipeId), seconds,
                persisted and readyInText(persisted.readyAt - time()) or "nothing stored"))
        elseif seconds ~= nil then
            print(string.format("  [recipe] %s (recipeId=%s) -> off cooldown", name, tostring(recipeId)))
        else
            print(string.format("  [recipe] %s -> not found via C_TradeSkillUI (not learned, or not this character's profession)", name))
        end
    end
    for _, name in ipairs(KNOWN_COOLDOWN_ITEMS) do
        local bag, slot = findBagItemByName(name)
        if not bag then
            print(string.format("  [item] %s -> not currently in bags", name))
        else
            local start, duration = itemCooldownAt(bag, slot)
            local sanitized = start and sanitizeItemRemaining(start, duration, GetTime())
            pcall(checkItem, name) -- force a real persist, same as scan() would do on its own next tick
            local stored = cooldownStore()
            local persisted = stored and stored[name]
            foundAny = foundAny or (start and (start > 0 or (type(duration) == "number" and duration > 0)))
            print(string.format("  [item] %s -> bag=%d slot=%d start=%s duration=%s, sanitized=%s, persisted: %s",
                name, bag, slot, tostring(start), tostring(duration),
                sanitized == nil and "DISCARDED (impossible reading, clock desync)" or string.format("%.0fs", sanitized),
                persisted and readyInText(persisted.readyAt - time()) or "nothing stored"))
        end
    end
    if not foundAny then
        print("  no known recipe/item name returned any ON-cooldown data right now - either none"
            .. " are actually on cooldown, or (for a recipe) it hasn't been learned by this character.")
    end
end

-- Reads EVERY character's own persisted professionCooldowns subtree out of the single account-wide
-- SophieDB table (not just this logged-in character's) - the entire point of this feature.
-- Only ever reports an entry this exact code itself persisted from a REAL cooldown reading on that
-- character in some earlier session; a character Sophie has never actually played on this account
-- has no entry here at all, honestly, rather than a guess.
function ns.AllAccountProfessionCooldownsStillActive()
    local db = _G.SophieDB
    local characters = type(db) == "table" and type(db.characters) == "table" and db.characters
    if not characters then return {} end
    local now = time()
    local active = {}
    for characterKey, char in pairs(characters) do
        local cooldowns = type(char) == "table" and char.professionCooldowns
        if type(cooldowns) == "table" then
            for name, entry in pairs(cooldowns) do
                if type(entry) == "table" and type(entry.readyAt) == "number" and entry.readyAt > now then
                    active[#active + 1] = { characterKey = characterKey, name = name, secondsRemaining = entry.readyAt - now }
                end
            end
        end
    end
    table.sort(active, function(a, b) return a.secondsRemaining < b.secondsRemaining end)
    return active
end

-- Zero-AI-call answer, same posture as WeaponDropFinder.lua/DungeonQuestOverview.lua - this is
-- pure real recorded data, nothing for the model to add.
--
-- A one-cooldown-per-line format forces the speech bubble into its biggest size tier (UI.lua
-- SIZE_TIERS) on a tall multi-line list, and the companion sprite is anchored to the bubble's own
-- BOTTOM edge (CompanionSprite.lua), so that visibly shoves the sprite far down the screen. This
-- stays as one wrapped line, no per-entry cap, to avoid that.
--
-- A single character's own recipes can still push the bubble into its biggest tier on their own
-- (e.g. 3 Alchemy Transmutes that genuinely share one server-side cooldown, hence the identical
-- "ready in 4h 59m" on all three, each printed as their own near-identical "Name (Character):
-- ready in X" segment). Recipes for the SAME character that share the exact same ready time are
-- collapsed into one segment instead ("RecipeA, RecipeB, RecipeC (Character): ready in X") -
-- still shows every recipe, just without repeating the character name and ready time three times
-- over.
--
-- The collapse is NOT all-or-nothing per character: a character with a mix of matching and
-- non-matching ready times (e.g. 3 Transmutes sharing one cooldown PLUS Salt Shaker on a
-- different cooldown) sub-groups by ready time WITHIN each character, so the genuinely-matching
-- Transmutes still merge even though Salt Shaker doesn't match them.
function ns.AnswerAccountProfessionCooldowns()
    local active = ns.AllAccountProfessionCooldownsStillActive()
    if #active == 0 then
        say("No profession cooldowns on record as still active across any of your characters right now.")
        return
    end

    local order, byCharacter = {}, {}
    for i = 1, #active do
        local entry = active[i]
        local charGroup = byCharacter[entry.characterKey]
        if not charGroup then
            charGroup = { subOrder = {}, subGroups = {} }
            byCharacter[entry.characterKey] = charGroup
            order[#order + 1] = entry.characterKey
        end
        local label = readyInText(entry.secondsRemaining)
        local subGroup = charGroup.subGroups[label]
        if not subGroup then
            subGroup = { recipes = {} }
            charGroup.subGroups[label] = subGroup
            charGroup.subOrder[#charGroup.subOrder + 1] = label
        end
        subGroup.recipes[#subGroup.recipes + 1] = entry.name
    end

    local parts = {}
    for _, characterKey in ipairs(order) do
        local charGroup = byCharacter[characterKey]
        for _, label in ipairs(charGroup.subOrder) do
            local subGroup = charGroup.subGroups[label]
            parts[#parts + 1] = string.format("%s (%s): %s", table.concat(subGroup.recipes, ", "), characterKey, label)
        end
    end

    say("Profession cooldowns across your characters: " .. table.concat(parts, "; "))
end
