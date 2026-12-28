local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 33) - client-tweak toggles
-- inspired by a Leatrix Plus "System" tab. A second Settings subcategory nested under Sophie's
-- own category (see ns.RegisterQolSettings, called from UI.lua's registerSettings()), separate
-- from Sophie's own feature toggles - these don't make Sophie do anything, they just flip a
-- built-in Blizzard CVar/dialog, so they're persisted in SophieDB.qol, not
-- SophieDB.features. All default OFF (unlike Sophie's own advisory features, which default
-- on) - these are opt-in client tweaks the player has to choose, not Sophie proactively doing
-- anything.
--
-- Only toggles with a confirmed, documented mechanism are included (checked against
-- warcraft.wiki.gg, and - for the one genuinely unconfirmed CVar name, WeatherDensity - gated
-- behind C_Console.GetAllCommands() at runtime rather than trusting the name blind).
--
-- The two StaticPopupDialogs overrides below (disableLootWarnings, easyItemDestroy) auto-accept a
-- REAL game action (binding/destroying an item) - genuinely higher stakes than a screen-effect
-- toggle, so flagged clearly here and to the user: the exact dialog keys ("LOOT_BIND",
-- "CONFIRM_LOOT_ROLL", "DELETE_GOOD_ITEM") are long-standing, widely-referenced Blizzard FrameXML
-- keys from WoW addon-dev community knowledge, not independently confirmed live on this server.
-- If a key is wrong, StaticPopupDialogs[key] is simply nil and the override is a no-op.

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.qol = type(db.qol) == "table" and db.qol or {}
    return db.qol
end

local function qolEnabled(key)
    local qol = store()
    return qol ~= nil and qol[key] == true
end

-- The only runtime way to confirm a console-command name is actually real on THIS client, instead
-- of trusting a name unchanged from Leatrix/the wiki.
local function knownCommandSet()
    if type(C_Console) ~= "table" or type(C_Console.GetAllCommands) ~= "function" then return nil end
    local ok, list = pcall(C_Console.GetAllCommands)
    if not ok or type(list) ~= "table" then return nil end
    local set = {}
    for _, name in ipairs(list) do
        if type(name) == "string" then set[name:lower()] = true end
    end
    return set
end
local knownCommands = knownCommandSet()

local function cvarExists(name)
    if not knownCommands then return true end -- couldn't enumerate; assume present rather than hide the option
    return knownCommands[name:lower()] == true
end

-- Plain CVar flips. onValue is applied when the checkbox is checked, offValue when unchecked -
-- re-applied on a shared timer (see the ticker below) rather than an immediate Settings-API
-- change callback, avoiding any dependency on a Settings-API callback shape this project hasn't
-- verified exists on this client.
local CVAR_TOGGLES = {
    { key = "disableScreenEffects", cvar = "ffxGlow", onValue = "0", offValue = "1",
      label = "Disable screen glow / drunk haze effects",
      tooltip = "Turns off Blizzard's fullscreen glow filter (CVar ffxGlow) - this is also what "
          .. "drives the drunk-blur screen effect." },
    { key = "increaseCameraZoom", cvar = "cameraDistanceMaxZoomFactor", onValue = "3.5", offValue = "1.9",
      label = "Increase max camera zoom distance",
      tooltip = "Raises the camera's max zoom distance from Blizzard's default (1.9) to 3.5." },
    { key = "fasterAutoLoot", cvar = "autoLootRate", onValue = "10", offValue = "150",
      label = "Faster auto loot",
      tooltip = "Lowers Blizzard's auto-loot tick delay from the default 150ms to 10ms." },
    { key = "muteSoundEffects", cvar = "Sound_EnableSFX", onValue = "0", offValue = "1",
      label = "Mute sound effects (SFX)",
      tooltip = "Mutes sound effects only - music and ambience are unaffected." },
    { key = "reduceWeatherDensity", cvar = "WeatherDensity", onValue = "0", offValue = "3",
      label = "Reduce weather density",
      tooltip = "Lowers rain/snow/sandstorm density. Unconfirmed against Blizzard documentation "
          .. "(only reported via player forum posts) - only shown if this client actually "
          .. "recognizes the command.",
      needsExistenceCheck = true },
}

local function applyCvarToggles()
    local qol = store()
    if not qol then return end
    for _, toggle in ipairs(CVAR_TOGGLES) do
        local value = qol[toggle.key] == true and toggle.onValue or toggle.offValue
        pcall(SetCVar, toggle.cvar, value)
    end
end

-- Combat plates: show enemy nameplates only while in combat, restoring whatever the player's own
-- nameplateShowEnemies setting was once combat ends. Polls InCombatLockdown() on a timer rather
-- than PLAYER_REGEN_DISABLED/ENABLED - same no-new-RegisterEvent caution as every other passive
-- feature in this addon.
local combatPlatesSavedValue
local combatPlatesWasInCombat = false

local function combatPlatesTick()
    if not qolEnabled("combatPlates") then
        if combatPlatesSavedValue then
            pcall(SetCVar, "nameplateShowEnemies", combatPlatesSavedValue)
            combatPlatesSavedValue = nil
        end
        combatPlatesWasInCombat = false
        return
    end
    local okCombat, inCombat = pcall(InCombatLockdown)
    inCombat = okCombat and inCombat == true
    if inCombat and not combatPlatesWasInCombat then
        local okGet, current = pcall(GetCVar, "nameplateShowEnemies")
        combatPlatesSavedValue = (okGet and type(current) == "string") and current or "1"
        pcall(SetCVar, "nameplateShowEnemies", "1")
    elseif not inCombat and combatPlatesWasInCombat and combatPlatesSavedValue then
        pcall(SetCVar, "nameplateShowEnemies", combatPlatesSavedValue)
        combatPlatesSavedValue = nil
    end
    combatPlatesWasInCombat = inCombat
end

-- Auto-accepts a StaticPopupDialogs entry while its matching qol toggle is on, by calling the
-- dialog's OWN OnAccept (the same function a real click would run) and hiding it - the documented
-- lower-taint-risk pattern (overriding the table directly) rather than hooking the global
-- StaticPopup_Show. Checks the toggle live on every show, so flipping the checkbox takes effect
-- immediately, no /reload needed.
local function autoAcceptPopup(key, toggleKey)
    local dialogs = _G.StaticPopupDialogs
    local dialog = type(dialogs) == "table" and dialogs[key]
    if type(dialog) ~= "table" or type(dialog.OnAccept) ~= "function" then return end
    local originalOnAccept, originalOnShow = dialog.OnAccept, dialog.OnShow
    dialog.OnShow = function(self, ...)
        if qolEnabled(toggleKey) then
            originalOnAccept(self, self.data)
            self:Hide()
            return
        end
        if originalOnShow then originalOnShow(self, ...) end
    end
end
autoAcceptPopup("LOOT_BIND", "disableLootWarnings")
autoAcceptPopup("CONFIRM_LOOT_ROLL", "disableLootWarnings")
autoAcceptPopup("DELETE_GOOD_ITEM", "easyItemDestroy")

local TICK_SECONDS = 5
C_Timer.NewTicker(TICK_SECONDS, function()
    pcall(applyCvarToggles)
    pcall(combatPlatesTick)
end)

-- existingCategory/existingLayout let UI.lua fold these checkboxes into a tab it already created
-- instead of this file always creating its own standalone "Quality of Life" subcategory. Pass
-- only parentCategory (as the current wiring does) to get the standalone-subcategory behavior.
function ns.RegisterQolSettings(parentCategory, existingCategory, existingLayout)
    local settings = _G.Settings
    if type(settings) ~= "table" then return end
    local category, layout
    if existingCategory then
        category, layout = existingCategory, existingLayout
    elseif parentCategory then
        if type(settings.RegisterVerticalLayoutSubcategory) == "function" then
            category, layout = settings.RegisterVerticalLayoutSubcategory(parentCategory, "Quality of Life")
        else
            -- No subcategory support confirmed on this client - fall back to a standalone entry so
            -- the toggles are still reachable, just not nested as a tab under Sophie.
            category, layout = settings.RegisterVerticalLayoutCategory("Sophie - Quality of Life")
        end
    end
    if not category then return end
    local canCheckbox = type(settings.RegisterAddOnSetting) == "function" and type(settings.CreateCheckbox) == "function"
    if not canCheckbox then return end
    local varType = (settings.VarType and settings.VarType.Boolean) or "boolean"
    local header = _G.CreateSettingsListSectionHeaderInitializer

    if layout and layout.AddInitializer and header then
        layout:AddInitializer(header("Quality of Life (client tweaks, not Sophie features - all off by default)"))
    end

    local db = _G.SophieDB
    if type(db) == "table" then
        db.qol = type(db.qol) == "table" and db.qol or {}
        for _, toggle in ipairs(CVAR_TOGGLES) do
            if not toggle.needsExistenceCheck or cvarExists(toggle.cvar) then
                if db.qol[toggle.key] == nil then db.qol[toggle.key] = false end
                local setting = settings.RegisterAddOnSetting(category, "SophieQol_" .. toggle.key, toggle.key,
                    db.qol, varType, toggle.label, false)
                settings.CreateCheckbox(category, setting, toggle.tooltip)
            end
        end

        if db.qol.combatPlates == nil then db.qol.combatPlates = false end
        local combatSetting = settings.RegisterAddOnSetting(category, "SophieQol_combatPlates", "combatPlates",
            db.qol, varType, "Combat plates (show enemy nameplates only while in combat)", false)
        settings.CreateCheckbox(category, combatSetting,
            "Forces enemy nameplates on when you enter combat, and restores your normal setting when combat ends.")

        if db.qol.disableLootWarnings == nil then db.qol.disableLootWarnings = false end
        local lootSetting = settings.RegisterAddOnSetting(category, "SophieQol_disableLootWarnings",
            "disableLootWarnings", db.qol, varType, "Disable loot confirmation warnings", false)
        settings.CreateCheckbox(category, lootSetting,
            "Auto-accepts the bind-on-pickup loot and loot-roll confirmation popups. Unverified dialog "
                .. "keys - see this file's header; safely does nothing if the key doesn't match on this server.")

        if db.qol.easyItemDestroy == nil then db.qol.easyItemDestroy = false end
        local destroySetting = settings.RegisterAddOnSetting(category, "SophieQol_easyItemDestroy",
            "easyItemDestroy", db.qol, varType, "Easy item destroy (skip the delete confirmation)", false)
        settings.CreateCheckbox(category, destroySetting,
            "Auto-accepts the \"are you sure you want to destroy this item\" popup. Unverified dialog key "
                .. "- see this file's header; safely does nothing if the key doesn't match on this server. "
                .. "Destroying an item is NOT reversible once confirmed.")
    end

    if not existingCategory and type(settings.RegisterVerticalLayoutSubcategory) ~= "function" then
        settings.RegisterAddOnCategory(category)
    end
end

SLASH_SOPHIEQOLCHECK1 = "/sophieqolcheck"
SlashCmdList.SOPHIEQOLCHECK = function()
    local names = { "ffxGlow", "cameraDistanceMaxZoomFactor", "autoLootRate", "Sound_EnableSFX",
        "WeatherDensity", "nameplateShowEnemies" }
    print("|cff66ccffSophie (QoL check):|r CVar existence on this client (via C_Console.GetAllCommands):")
    for _, name in ipairs(names) do
        print(string.format("  %s: %s", name, tostring(cvarExists(name))))
    end
    local dialogs = _G.StaticPopupDialogs
    for _, key in ipairs({ "LOOT_BIND", "CONFIRM_LOOT_ROLL", "DELETE_GOOD_ITEM" }) do
        local exists = type(dialogs) == "table" and type(dialogs[key]) == "table"
        print(string.format("  StaticPopupDialogs[%s]: %s", key, tostring(exists)))
    end
end
