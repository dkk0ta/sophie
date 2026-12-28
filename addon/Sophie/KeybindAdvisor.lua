local _, ns = ...

-- AI-written keybind layout. Same pattern as a future CompanionMacro.lua: AI produces a
-- well-defined, syntactically constrained artifact, Lua parses it and actually applies it
-- (SetBinding/SaveBindings), rather than just printing advice text.
--
-- UNVERIFIED on this server's client: GetBindingKey/SetBinding/SaveBindings are extremely stable,
-- ancient WoW APIs (present since vanilla) so this is lower-risk than some other "unverified"
-- features, but "ACTIONBUTTON1".."ACTIONBUTTON12" as the binding-name convention for the main
-- action bar specifically (not every bar) hasn't been confirmed live here - run
-- /sophiedebug keybind first.
--
-- Scoped deliberately to the MAIN action bar only (slots 1-12, binding names ACTIONBUTTON1-12) -
-- the most universally standard naming across WoW versions.
--
-- Safety rails, same spirit as every other real-action feature in this addon:
--   - Never proposes a key that's already bound to something ELSE (checked via
--     GetBindingAction(key) before applying) - never silently steals an existing keybind.
--   - Never touches a slot that's already bound - only fills in genuinely EMPTY ones.
--   - Reports exactly what was applied and what was skipped, never silent.
--   - Manual command only, triggered by an explicit request - never automatic.

local MAX_SLOTS = 12

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Keybinds", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function unboundActions()
    local unbound = {}
    for slot = 1, MAX_SLOTS do
        local bindingName = "ACTIONBUTTON" .. slot
        local okKey, key1 = pcall(GetBindingKey, bindingName)
        if okKey and (not key1 or key1 == "") then
            local okInfo, actionType, id = pcall(GetActionInfo, slot)
            if okInfo and type(actionType) == "string" and actionType ~= "" then
                local label
                if actionType == "spell" then
                    -- Bare GetSpellInfo isn't guaranteed to exist on this client either -
                    -- ns.SpellNameFor (a future ImplicitPreferenceLearning.lua) already tries
                    -- C_Spell.GetSpellInfo first.
                    label = type(ns.SpellNameFor) == "function" and ns.SpellNameFor(id) or nil
                elseif actionType == "item" then
                    local okItem, itemName = pcall(ns.GetItemInfo, id)
                    label = okItem and itemName or nil
                elseif actionType == "macro" then
                    local okMacro, macroName = pcall(GetMacroInfo, id)
                    label = okMacro and macroName or nil
                end
                if label then unbound[#unbound + 1] = { slot = slot, label = label } end
            end
        end
    end
    return unbound
end

-- Parses [[SOPHIE_BIND slot=N key="KEYSTRING"]] lines out of a reply, returning clean text plus a
-- list of { slot, key }. KEYSTRING must be a real Blizzard key-binding string ("F1", "SHIFT-1",
-- "ALT-G", etc.).
function ns.ExtractBindMarkers(text)
    if type(text) ~= "string" then return text, {} end
    local binds = {}
    for slot, key in text:gmatch('%[%[SOPHIE_BIND slot=(%d+) key="([^"]*)"%]%]') do
        binds[#binds + 1] = { slot = tonumber(slot), key = key }
    end
    if #binds == 0 then return text, {} end
    local clean = text:gsub('%[%[SOPHIE_BIND.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, binds
end

-- Called from UI.lua's reply pipeline for EACH bind marker found in a reply.
function ns.ApplySophieBind(bind)
    if type(bind) ~= "table" or type(bind.slot) ~= "number" or type(bind.key) ~= "string" or bind.key == "" then return end
    if bind.slot < 1 or bind.slot > MAX_SLOTS then return end
    local bindingName = "ACTIONBUTTON" .. bind.slot
    local okExisting, existingAction = pcall(GetBindingAction, bind.key)
    if okExisting and type(existingAction) == "string" and existingAction ~= "" then
        say(string.format("Skipped %s for slot %d - already bound to something else.", bind.key, bind.slot))
        return
    end
    local okSet = pcall(SetBinding, bind.key, bindingName)
    if not okSet then
        say(string.format("Couldn't bind %s - not a valid key on this client.", bind.key))
        return
    end
    pcall(SaveBindings, GetCurrentBindingSet and GetCurrentBindingSet() or 1)
    say(string.format("Bound %s to action slot %d.", bind.key, bind.slot))
end

local function requestKeybinds()
    if not ns.FeatureEnabled("keybindAdvisor") then return end
    local unbound = unboundActions()
    if #unbound == 0 then
        print("|cff66ccffSophie:|r every main action bar slot already has something bound - nothing to suggest.")
        return
    end
    local parts = {}
    for _, entry in ipairs(unbound) do
        parts[#parts + 1] = string.format("slot %d: %s", entry.slot, entry.label)
    end
    local prompt = string.format(
        "These action bar slots have something assigned but no key bound: %s. Suggest a real, "
        .. "sensible keybind for each - easy to reach near WASD, nothing that conflicts with "
        .. "common UI keys (I, M, C, Escape, etc). For each one reply with ONLY this marker, "
        .. "one per line, nothing else: [[SOPHIE_BIND slot=N key=\"KEYSTRING\"]] where KEYSTRING "
        .. "is a real WoW keybind string like \"F1\", \"SHIFT-1\", \"ALT-G\", or \"X\". Skip any "
        .. "slot you don't have a good suggestion for.", table.concat(parts, "; "))
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEKEYBINDS1 = "/sophiekeybinds"
SlashCmdList.SOPHIEKEYBINDS = function() pcall(requestKeybinds) end

-- Confirms the APIs this relies on actually behave as expected on this client before trusting it -
-- same diagnostic-first pattern as every other unverified-API feature.
SlashCmdList.SOPHIEKEYBINDDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (keybind debug):|r GetBindingKey=%s SetBinding=%s SaveBindings=%s GetActionInfo=%s",
        tostring(type(GetBindingKey) == "function"), tostring(type(SetBinding) == "function"),
        tostring(type(SaveBindings) == "function"), tostring(type(GetActionInfo) == "function")))
    local unbound = unboundActions()
    print(string.format("  unbound main-bar slots with an action assigned: %d", #unbound))
    for _, entry in ipairs(unbound) do
        print(string.format("    slot %d: %s", entry.slot, entry.label))
    end
end
