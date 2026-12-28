local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 33) - switches between the
-- player's OWN real saved HUD layouts from Blizzard's Edit Mode (Esc > Edit Mode, the same
-- "Profiles" the player already has set up themselves) - "switch to pvp ui!" activates whichever
-- of THEIR existing layouts matches by name.
--
-- GENUINELY UNVERIFIED on this server - C_EditMode is a comparatively modern Blizzard namespace,
-- and this project has repeatedly found "obviously should exist" APIs missing or shaped
-- differently on this server. Run /sophiedebug ui FIRST - it prints whether C_EditMode
-- exists at all and lists every real layout name/index it can read. Never silently fails - if
-- nothing matches or the API isn't shaped as expected, says so plainly instead of pretending it
-- worked.

local function getLayouts()
    if type(_G.C_EditMode) ~= "table" or type(C_EditMode.GetLayouts) ~= "function" then return nil end
    local ok, info = pcall(C_EditMode.GetLayouts)
    if not ok or type(info) ~= "table" or type(info.layouts) ~= "table" then return nil end
    return info.layouts
end

-- Checks both directions (keyword-in-name and name-in-keyword) so phrasing like "pvp ui!" still
-- matches a real layout literally named "PvP" even with trailing words the player added.
local function findLayoutIndex(keyword)
    local layouts = getLayouts()
    if not layouts then return nil end
    local lowered = keyword:lower()
    for index, layout in ipairs(layouts) do
        local okName, name = pcall(function() return layout.layoutName end)
        if okName and type(name) == "string" and name ~= "" then
            local loweredName = name:lower()
            if lowered:find(loweredName, 1, true) or loweredName:find(lowered, 1, true) then
                return index, name
            end
        end
    end
    return nil
end

local function applyLayout(index)
    local manager = _G.EditModeManagerFrame
    if type(manager) ~= "table" then return false, "EditModeManagerFrame doesn't exist here" end
    if type(manager.SelectLayout) == "function" then
        local ok = pcall(manager.SelectLayout, manager, index)
        if ok then return true end
    end
    return false, "no known way to switch layouts was found on this client"
end

function ns.SwitchSophieUiLayout(keyword)
    if type(keyword) ~= "string" or keyword:match("^%s*$") then
        print("|cff66ccffSophie:|r Switch to which layout? Try /sophieui <name>, matching one of your real Edit Mode layout names.")
        return
    end
    if not ns.FeatureEnabled("uiLayoutSwitcher") then
        print("|cff66ccffSophie:|r UI layout switching is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    local index, name = findLayoutIndex(keyword)
    if not index then
        print(string.format(
            "|cff66ccffSophie:|r I can't find a saved layout matching \"%s\" - run /sophiedebug ui to see your real layout names.",
            keyword))
        return
    end
    local ok, reason = applyLayout(index)
    if ok then
        print(string.format("|cff66ccffSophie:|r Switched to \"%s\".", name))
    else
        print(string.format("|cff66ccffSophie:|r Found \"%s\" but couldn't switch to it (%s).", name, reason))
    end
end

SLASH_SOPHIEUI1 = "/sophieui"
SlashCmdList.SOPHIEUI = function(input)
    ns.SwitchSophieUiLayout((input or ""):match("^%s*(.-)%s*$"))
end

SlashCmdList.SOPHIEUIDEBUG = function()
    local hasNamespace = type(_G.C_EditMode) == "table"
    local hasGetLayouts = hasNamespace and type(C_EditMode.GetLayouts) == "function"
    local hasManager = type(_G.EditModeManagerFrame) == "table"
    local hasSelect = hasManager and type(EditModeManagerFrame.SelectLayout) == "function"
    print(string.format(
        "|cff66ccffSophie (UI debug):|r C_EditMode=%s GetLayouts=%s EditModeManagerFrame=%s SelectLayout=%s",
        tostring(hasNamespace), tostring(hasGetLayouts), tostring(hasManager), tostring(hasSelect)))
    local layouts = getLayouts()
    if not layouts then
        print("  Could not read any real layouts - this feature likely doesn't work on this client.")
        return
    end
    for index, layout in ipairs(layouts) do
        local okName, name = pcall(function() return layout.layoutName end)
        print(string.format("  [%d] %s", index, (okName and name) or "?"))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local layouts = getLayouts()
        return string.format("UI layout switcher: %s | real layouts found: %s",
            tostring(ns.FeatureEnabled("uiLayoutSwitcher")), layouts and tostring(#layouts) or "API unverified")
    end)
end
