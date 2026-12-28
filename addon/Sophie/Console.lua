local _, ns = ...

-- Sophie's console: an in-game panel for talking to Sophie without the text chat. Opened by
-- saying "open console" to /sophie (NaturalLanguageCommand.lua's CONSOLE action) - no dedicated
-- slash command, per the standing minimize-new-commands rule. A black/white pixel-terminal style:
-- a tab row (SOPHIE / debug console / history) plus a status dot+version chip, an input row with
-- a send button, and a row of quick-ask buttons wired to the SAME dispatch /sophie itself uses, so
-- nothing here duplicates NaturalLanguageCommand.lua's routing.
--
-- Three views, one at a time, swapped by the tab row:
--   "main"    - the input box, send button, and quick-ask buttons.
--   "debug"   - ns.StatusProviders output (same data /sophiestatus prints). Shown by default
--               (SophieConsoleDebugTab defaults to ON - set it to `false` in SavedVariables to
--               hide it; there's no in-game toggle for this).
--   "history" - a running transcript (every reply via ns.AppendConsoleHistory, already a pre-
--               wired call site in UI.lua's showReply - plus whatever the player actually typed
--               into THIS console).
--
-- Persisted (SophieDB.console): position, which view was open, and the transcript itself -
-- same "don't wipe state on /reload" discipline as every other feature here.
--
-- This build has no Ace3 addon object (no ns.Addon, no ns.Addon:HandleSlash), so two adaptations
-- apply throughout:
--   1. sophieDb() reads the flat _G.SophieDB global directly, same convention every other file
--      in this build already uses, instead of an ns.Addon.db wrapper that doesn't exist here.
--   2. sendFromInput() calls SlashCmdList["SOPHIE"](text) directly (Core.lua's own plain
--      function, not a method on an addon object). updateStatus()'s dot/label is simplified to
--      two states (thinking vs idle) rather than three (offline/thinking/live) - this build has
--      no local signal for "is the external bridge process even running"; adding a fake "offline"
--      state with nothing real behind it would be exactly the kind of invented confidence this
--      project avoids elsewhere.
--
-- Every frame/button that calls SetBackdrop needs the "BackdropTemplate" CreateFrame template -
-- SetBackdrop does not exist on a frame without it. The debug/history views' plain hand-built
-- ScrollFrame + EditBox (rather than "InputScrollFrameTemplate") is a self-contained,
-- independently valid implementation that never depends on BackdropTemplate at all.
-- CLAUDE.md's "vanilla-era WoW" section is about the game's WORLD/LORE era (Classic+, pre-
-- Shattering content), not a claim about which client API surface is actually running underneath -
-- don't re-use that section as evidence about Lua/CreateFrame API availability again.

local HISTORY_LIMIT = 60
local STATUS_POLL = 1 -- seconds between status-dot re-checks while the console is shown

local POINTS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true,
    RIGHT = true, BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }

local function finite(value, low, high)
    return type(value) == "number" and value == value and value >= low and value <= high
end

local function validPosition(value)
    if type(value) ~= "table" then return false end
    if value.point ~= nil and not POINTS[value.point] then return false end
    if value.relativePoint ~= nil and not POINTS[value.relativePoint] then return false end
    if value.x ~= nil and not finite(value.x, -10000, 10000) then return false end
    if value.y ~= nil and not finite(value.y, -10000, 10000) then return false end
    return true
end

-- DEFAULT_QUICK_ASKS maps the mockup's button row onto canned phrases sent through the SAME
-- dispatch /sophie itself uses - a phrase doesn't need a NaturalLanguageCommand.lua ACTIONS
-- match to be useful here, the main handler falls through to a normal free-text ask if nothing
-- local matches.
--
-- "Profession CD" is the exact NL trigger phrase NaturalLanguageCommand.lua's ACTIONS table
-- already matches, routing to ProfessionCooldownReminder.lua's account-wide, zero-AI-call read.
-- This row is not a fixed hardcoded list - see quickAsksList/saveQuickAsks below, which persist
-- the player's own customized row into SophieDB.console.quickAsks. This table is now only the
-- fallback used the first time, or if a save somehow ends up empty/invalid.
local DEFAULT_QUICK_ASKS = {
    { label = "Check gear", phrase = "check my gear" },
    { label = "Status", phrase = "status" },
    { label = "Recap", phrase = "recap" },
    { label = "Profession CD", phrase = "profession cooldowns" },
}

local console, tabButtons, mainView, debugView, historyView
local inputBox, debugText, historyText, statusDot, statusLabel
local debugScroll, historyScroll
local quickRow, quickAskButtons = nil, {}
local activeView = "main"
local consoleBuiltWithStyle = "pixel"
local lastStatusCheck = 0

-- Shift-clicking an item only inserts into a chat box WoW itself already recognizes as active,
-- which has no idea this custom EditBox exists. HandleModifiedItemClick is the function bags/
-- tooltips/quest items call directly on a shift/ctrl/alt-click, before it ever gets as far as
-- ChatEdit_InsertLink/ChatEdit_TryInsertChatLink - pre-empting all three so whichever one this
-- client actually calls for an item OR a spell link gets caught, harmless for paths that don't
-- apply since each one only acts when the console box itself has focus.
local realHandleModifiedItemClick = _G.HandleModifiedItemClick
if type(realHandleModifiedItemClick) == "function" then
    _G.HandleModifiedItemClick = function(itemLink, ...)
        if inputBox and inputBox:IsVisible() and inputBox:HasFocus() then
            inputBox:Insert(itemLink)
            return true
        end
        return realHandleModifiedItemClick(itemLink, ...)
    end
end

local realChatEdit_InsertLink = _G.ChatEdit_InsertLink
if type(realChatEdit_InsertLink) == "function" then
    _G.ChatEdit_InsertLink = function(text, ...)
        if inputBox and inputBox:IsVisible() and inputBox:HasFocus() then
            inputBox:Insert(text)
            return true
        end
        return realChatEdit_InsertLink(text, ...)
    end
end

local realChatEdit_TryInsertChatLink = _G.ChatEdit_TryInsertChatLink
if type(realChatEdit_TryInsertChatLink) == "function" then
    _G.ChatEdit_TryInsertChatLink = function(text, ...)
        if inputBox and inputBox:IsVisible() and inputBox:HasFocus() then
            inputBox:Insert(text)
            return true
        end
        return realChatEdit_TryInsertChatLink(text, ...)
    end
end

SlashCmdList.SOPHIECONSOLEDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (console debug):|r HandleModifiedItemClick existed=%s | ChatEdit_InsertLink existed=%s | ChatEdit_TryInsertChatLink existed=%s | console created=%s | inputBox exists=%s | inputBox focused=%s",
        tostring(type(realHandleModifiedItemClick) == "function"),
        tostring(type(realChatEdit_InsertLink) == "function"),
        tostring(type(realChatEdit_TryInsertChatLink) == "function"),
        tostring(console ~= nil), tostring(inputBox ~= nil), tostring(inputBox ~= nil and inputBox:HasFocus())))
    -- Probes the actual tab buttons that got created rather than guessing why one might be
    -- missing or invisible.
    if type(tabButtons) == "table" then
        for _, key in ipairs({ "main", "debug", "history" }) do
            local button = tabButtons[key]
            if button then
                print(string.format("  tab[%s]: exists=true shown=%s width=%.1f left=%s",
                    key, tostring(button:IsShown()), button:GetWidth(), tostring(select(1, button:GetPoint(1)))))
            else
                print(string.format("  tab[%s]: exists=false", key))
            end
        end
    else
        print("  tabButtons table itself doesn't exist (console was never created this session)")
    end
end

local function sophieDb()
    local raw = _G.SophieDB
    return type(raw) == "table" and raw or nil
end

-- Reads the player's own customized quick-ask row, falling back to the defaults above when
-- nothing's been saved yet (or a save somehow ends up empty - never show a blank row). Must come
-- after sophieDb's own definition above - defining this earlier in
-- the file, before sophieDb's `local function` declaration exists, is a real trap since Lua locals aren't hoisted,
-- so at that point in the file `sophieDb` still resolved to a (nil) global instead of this local,
-- throwing "attempt to call a nil value" the moment the console was first built.
local function quickAsksList()
    local db = sophieDb()
    local list = db and db.console and db.console.quickAsks
    if type(list) ~= "table" or #list == 0 then return DEFAULT_QUICK_ASKS end
    return list
end

local function saveQuickAsks(list)
    local db = sophieDb()
    if not db then return end
    db.console = db.console or {}
    db.console.quickAsks = list
end

local function savePosition()
    if not console then return end
    local point, _, relativePoint, x, y = console:GetPoint(1)
    local db = sophieDb()
    if not db then return end
    db.console = db.console or {}
    db.console.position = { point = point, relativePoint = relativePoint, x = x, y = y }
end

-- The console can be switched between the default pixel-terminal skin, a Blizzard-native look,
-- and a "white" transparent skin (a thin white outline over a transparent background, monospace
-- text). A single account-wide string setting (db.consoleStyle: "pixel" | "blizzard" | "white"),
-- set via an Options dropdown (UI.lua's registerSettings), not a new slash command, per the
-- standing minimize-new-commands rule - a dropdown rather than separate checkboxes because the
-- skins are mutually exclusive, which a dropdown expresses directly instead of needing an
-- arbitrary tie-break rule if more than one checkbox were checked at once.
--
-- A black transparent variant (same look, black instead of white) is deliberately not offered: a
-- black outline/text over a transparent background reads as nearly invisible against most of this
-- game's own environments. Kept as a TRANSPARENT_ACCENT table of one entry rather than collapsing
-- back to a single hardcoded white, in case a different accent is ever worth adding - doing so is
-- a one-line change, not a redesign.
--
-- Rather than maintain three entirely separate frame layouts, only the VISUAL SKIN of each widget
-- changes (panel backdrop texture/color, button template, edit box template, font) - the frame
-- structure itself (tab row, quick-ask row, debug/history scroll views, and every function that
-- reads from them) stays identical regardless, so every other feature in this file keeps working
-- unchanged under every skin.
local function consoleStyleName()
    local db = sophieDb()
    if not db then return "pixel" end
    if db.consoleStyle == "blizzard" or db.consoleStyle == "white" or db.consoleStyle == "pixel" then
        return db.consoleStyle
    end
    -- Migrates the earlier two-checkbox version's boolean flag (SophieConsoleBlizzardStyle),
    -- in case this runs before UI.lua's own registerSettings has had a chance to migrate it into
    -- the new string setting (ADDON_LOADED ordering between files isn't guaranteed) - never
    -- silently reverts an existing choice back to "pixel". Also catches "black" from anyone who
    -- saved it during the one day it existed - falls back to "pixel" rather than an unsupported,
    -- now-unstyled value.
    return (db.consoleBlizzardStyle == true) and "blizzard" or "pixel"
end

-- The "white" transparent style's accent color (RGB, 0-1) - nil for any other style, so call
-- sites can tell "not a transparent style" apart from "transparent, white accent".
local TRANSPARENT_ACCENT = { white = { 1, 1, 1 } }
local function transparentAccent()
    return TRANSPARENT_ACCENT[consoleStyleName()]
end

local PIXEL_PANEL_BACKDROP = { bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 2.5 }
-- Interface\Tooltips\UI-Tooltip-Background/Border - Blizzard's own standard stone/metal panel
-- look, used all over the default UI since vanilla; a much safer bet for "looks like Blizzard's
-- own UI" than guessing at a newer template name that might not exist on every client version.
local BLIZZARD_PANEL_BACKDROP = { bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 } }
-- Thin outline, near-fully-transparent fill - matches the geotag-photo-overlay reference image
-- directly (a plain bordered box you can see the photo through), tinted via transparentAccent()
-- above.
local TRANSPARENT_PANEL_BACKDROP = { bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1.5 }

local function applyPanelSkin(frame)
    local style = consoleStyleName()
    local accent = transparentAccent()
    if style == "blizzard" then
        frame:SetBackdrop(BLIZZARD_PANEL_BACKDROP)
        frame:SetBackdropColor(0, 0, 0, 0.85)
        frame:SetBackdropBorderColor(1, 1, 1, 1)
    elseif accent then
        frame:SetBackdrop(TRANSPARENT_PANEL_BACKDROP)
        frame:SetBackdropColor(accent[1], accent[2], accent[3], 0.08)
        frame:SetBackdropBorderColor(accent[1], accent[2], accent[3], 1)
    else
        frame:SetBackdrop(PIXEL_PANEL_BACKDROP)
        frame:SetBackdropColor(0, 0, 0, 0.92)
        frame:SetBackdropBorderColor(1, 1, 1, 1)
    end
end

-- "White" transparent style's monospace font - a real bundled TTF (Share Tech Mono, SIL
-- Open Font License, Fonts/ShareTechMono-Regular.ttf), since Classic's client ships no monospace
-- font at all (the closest built-in, Fonts\ARIALN.TTF, is a condensed sans, not monospace) -
-- matches the geotag reference photo's typeface, not just its color/transparency. CreateFont is a
-- global WoW API that creates (or, called again with the same name, returns) a NAMED REUSABLE font
-- object - safe to call every time this is needed rather than guarding with an "already created"
-- check.
local MONO_FONT_PATH = "Interface\\AddOns\\Sophie\\Fonts\\ShareTechMono-Regular.ttf"
local function consoleMonoFont()
    if type(CreateFont) ~= "function" then return nil end
    local ok, font = pcall(CreateFont, "SophieConsoleMonoFont")
    if not ok or not font then return nil end
    local okSet = pcall(font.SetFont, font, MONO_FONT_PATH, 12, "")
    if not okSet then return nil end
    return font
end

-- Picks the mono font for the transparent styles, falling back to whatever font this text would
-- have used under the other styles if the mono font can't be created for any reason (missing
-- file, SetFont rejecting the path, etc.) - a cosmetic feature degrading honestly rather than
-- erroring.
local function styledFontObject(fallback)
    if transparentAccent() then
        local mono = consoleMonoFont()
        if mono then return mono end
    end
    return fallback
end

-- Text color for anything outside the button/edit-box constructors above (version chip, status
-- label, the debug/history scroll views, the main input box) - matches the current transparent
-- style's accent (currently always white; see TRANSPARENT_ACCENT's own note on the removed
-- "black" variant), white everywhere else.
local function styledTextColor()
    local accent = transparentAccent()
    if accent then return accent[1], accent[2], accent[3] end
    return 1, 1, 1
end

-- Appends one transcript line and persists it - called for every genuine reply (UI.lua's
-- showReply, regardless of where the question came from) and for whatever the player typed into
-- THIS console's own input box (see sendFromInput below). Trimmed to HISTORY_LIMIT so the saved
-- file doesn't grow without bound over a long play session.
function ns.AppendConsoleHistory(role, text)
    local db = sophieDb()
    if not db or type(text) ~= "string" or text == "" then return end
    db.console = db.console or {}
    db.console.history = db.console.history or {}
    table.insert(db.console.history, { role = role, text = text, time = time() })
    while #db.console.history > HISTORY_LIMIT do
        table.remove(db.console.history, 1)
    end
    if historyView and historyView:IsShown() then ns.RefreshConsoleHistoryView() end
end

local function createPixelButton(parent, label, onClick)
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    button:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1.5 })
    button:SetBackdropColor(0, 0, 0, 1)
    button:SetBackdropBorderColor(1, 1, 1, 1)
    local text = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    text:SetPoint("CENTER")
    text:SetTextColor(1, 1, 1, 1)
    text:SetText(label)
    button:SetSize(text:GetStringWidth() + 16, 22)
    button.text = text
    button.isActive = false
    button:SetScript("OnClick", onClick)
    -- isActive-aware so hovering the CURRENTLY ACTIVE tab and leaving doesn't wipe its white
    -- highlight back to black - setActiveView below sets isActive on every tab button each time
    -- the view switches.
    button:SetScript("OnEnter", function(self) if not self.isActive then self:SetBackdropColor(0.18, 0.18, 0.18, 1) end end)
    button:SetScript("OnLeave", function(self) if not self.isActive then self:SetBackdropColor(0, 0, 0, 1) end end)
    button.SetActive = function(self, active)
        self.isActive = active
        if active then
            self:SetBackdropColor(1, 1, 1, 1)
            self.text:SetTextColor(0, 0, 0, 1)
        else
            self:SetBackdropColor(0, 0, 0, 1)
            self.text:SetTextColor(1, 1, 1, 1)
        end
    end
    return button
end

-- "UIPanelButtonTemplate" - the same plain grey beveled button Blizzard's own default UI has used
-- for Okay/Cancel/Close everywhere since vanilla, a safe, long-standing template rather than a
-- newer one that might not exist on every client version. Button:SetText/GetFontString are native
-- Button-widget methods (not template-specific), so this works fine on an anonymously-named button.
local function createBlizzardButton(parent, label, onClick)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetText(label)
    local fs = button:GetFontString()
    local textWidth = (fs and fs:GetStringWidth()) or 60
    button:SetSize(textWidth + 24, 22)
    button:SetScript("OnClick", onClick)
    button.isActive = false
    -- LockHighlight/UnlockHighlight is the standard Blizzard way to show a button as "currently
    -- selected" (same mechanism tab-style UIs like the default character pane use) - no backdrop to
    -- recolor on this template, unlike the pixel skin's button above.
    button.SetActive = function(self, active)
        self.isActive = active
        if active then self:LockHighlight() else self:UnlockHighlight() end
    end
    return button
end

-- "White" transparent style's button: same thin-outline/transparent-fill look as the
-- panel itself, tinted by transparentAccent(), and the bundled monospace font for its label - the
-- geotag reference photo's own look, not just the pixel skin's button recolored.
local function createTransparentButton(parent, label, onClick)
    local accent = transparentAccent() or TRANSPARENT_ACCENT.white
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    button:SetBackdrop(TRANSPARENT_PANEL_BACKDROP)
    button:SetBackdropColor(accent[1], accent[2], accent[3], 0.06)
    button:SetBackdropBorderColor(accent[1], accent[2], accent[3], 1)
    local text = button:CreateFontString(nil, "OVERLAY")
    text:SetFontObject(styledFontObject(GameFontNormal))
    text:SetPoint("CENTER")
    text:SetTextColor(accent[1], accent[2], accent[3], 1)
    text:SetText(label)
    button:SetSize(text:GetStringWidth() + 16, 22)
    button.text = text
    button.isActive = false
    button:SetScript("OnClick", onClick)
    button:SetScript("OnEnter", function(self) if not self.isActive then self:SetBackdropColor(accent[1], accent[2], accent[3], 0.18) end end)
    button:SetScript("OnLeave", function(self) if not self.isActive then self:SetBackdropColor(accent[1], accent[2], accent[3], 0.06) end end)
    button.SetActive = function(self, active)
        self.isActive = active
        self:SetBackdropColor(accent[1], accent[2], accent[3], active and 0.35 or 0.06)
    end
    return button
end

-- A quick-ask button's saved phrase is not always a real question for Sophie's own
-- `/sophie <phrase>` handler (SlashCmdList["SOPHIE"]) - a phrase that's actually a WoW slash
-- command (e.g. a one-click "/reload" button) needs to run as a command, not get asked to the AI
-- as a literal question. A phrase starting with "/" runs as a real slash command through
-- `ChatFrame1EditBox`/`ChatEdit_SendText` - the same parsing path WoW's own chat edit box uses for
-- anything the player types, present since vanilla. `Frame:Execute()` is a retail-only
-- (Dragonflight+) widget method that doesn't exist on this (pre-Cataclysm-era) client;
-- ChatEdit_SendText is the portable one.
local function dispatchQuickAsk(phrase)
    if type(phrase) ~= "string" or phrase == "" then return end
    if phrase:sub(1, 1) == "/" then
        ChatFrame1EditBox:SetText(phrase)
        ChatEdit_SendText(ChatFrame1EditBox, 0)
        return
    end
    local handler = SlashCmdList["SOPHIE"]
    if type(handler) == "function" then handler(phrase) end
end
ns.DispatchQuickAsk = dispatchQuickAsk -- test seam only, same convention as ns.RebuildConsoleQuickRow below

local function createStyledButton(parent, label, onClick)
    local style = consoleStyleName()
    if style == "blizzard" then return createBlizzardButton(parent, label, onClick) end
    if transparentAccent() then return createTransparentButton(parent, label, onClick) end
    return createPixelButton(parent, label, onClick)
end

-- "InputBoxTemplate" - Blizzard's own standard text-entry box look (dashed border, dark fill),
-- same long-standing availability reasoning as UIPanelButtonTemplate above.
local function createStyledEditBox(parent)
    local style = consoleStyleName()
    local accent = transparentAccent()
    if style == "blizzard" then
        local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
        return box
    end
    local box = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
    if accent then
        box:SetBackdrop(TRANSPARENT_PANEL_BACKDROP)
        box:SetBackdropColor(accent[1], accent[2], accent[3], 0.06)
        box:SetBackdropBorderColor(accent[1], accent[2], accent[3], 1)
        return box
    end
    box:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1.5 })
    box:SetBackdropColor(0, 0, 0, 1)
    box:SetBackdropBorderColor(1, 1, 1, 1)
    return box
end

-- Players can add, remove, and rename their own quick-ask buttons. A real multi-field
-- StaticPopup (one for a label, a separate one for a phrase) isn't something Blizzard's dialog
-- template supports out of the box - only one EditBox per popup - so both are entered in a single
-- box as "Label, phrase to ask", split on the first comma. A player who skips the comma gets a
-- plain error telling them the format, not a silently wrong button.
--
-- The separator is a comma rather than "|" (a pipe), which needs Shift+Backslash on most keyboard
-- layouts and is awkward to type. No migration is needed for the choice of separator: saved
-- quick-asks are stored as an already-split {label, phrase} table (see quickAsksList/saveQuickAsks
-- above), never as this raw typed string, so existing buttons are unaffected either way.
StaticPopupDialogs["SOPHIE_ADD_QUICKASK"] = {
    text = "Add a quick-ask button.\nFormat: Label, phrase to ask Sophie (or a real slash command, e.g. Reload, /reload)",
    button1 = "Add",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = 120,
    OnAccept = function(self)
        -- this client's StaticPopup uses the newer GameDialog
        -- template, where the edit box field is `self.EditBox` (capital, confirmed directly from
        -- the live error's own Locals dump) - the classic lowercase `self.editBox` this was
        -- originally written against doesn't exist here and is nil. Falls back to the lowercase
        -- name too, harmless, in case this ever runs against an older client template instead.
        local box = self.EditBox or self.editBox
        local raw = (box and box:GetText()) or ""
        local label, phrase = raw:match("^%s*(.-)%s*,%s*(.-)%s*$")
        if type(label) ~= "string" or label == "" or type(phrase) ~= "string" or phrase == "" then
            print("|cff66ccffSophie:|r couldn't add that button - use the format \"Label, phrase to ask\" (e.g. \"Status, status\" or \"Reload, /reload\").")
            return
        end
        local list = {}
        for _, entry in ipairs(quickAsksList()) do list[#list + 1] = entry end
        list[#list + 1] = { label = label, phrase = phrase }
        saveQuickAsks(list)
        ns.RebuildConsoleQuickRow()
    end,
    -- on this same GameDialog template, neither the edit box's own
    -- parent frame nor its `owningDialog` field exposes a `button1` region at all (confirmed absent
    -- from the live error's own Locals dump of the dialog) - there's no reliable "click button1"
    -- target to depend on. Calls the dialog's own registered OnAccept directly instead (the same
    -- function defined just above) and hides the dialog, which is exactly what clicking the Accept
    -- button would have done, without depending on an internal button-region name that varies by
    -- client/template version.
    EditBoxOnEnterPressed = function(self)
        local dialog = self.owningDialog or self:GetParent()
        if not dialog then return end
        local info = StaticPopupDialogs[dialog.which]
        if info and type(info.OnAccept) == "function" then info.OnAccept(dialog) end
        if type(StaticPopup_Hide) == "function" then StaticPopup_Hide(dialog.which) else dialog:Hide() end
    end,
    EditBoxOnEscapePressed = function(self)
        local dialog = self.owningDialog or self:GetParent()
        if dialog then dialog:Hide() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs["SOPHIE_REMOVE_QUICKASK"] = {
    text = 'Remove the "%s" quick-ask button?',
    button1 = "Remove",
    button2 = "Cancel",
    OnAccept = function(self, data)
        local list = {}
        for _, entry in ipairs(quickAsksList()) do
            if entry ~= data then list[#list + 1] = entry end
        end
        saveQuickAsks(list)
        ns.RebuildConsoleQuickRow()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

-- Rebuilds the quick-ask button row from scratch from quickAsksList() - called at console
-- creation and again after any add/remove, since the list's length (and so every button's anchor
-- chain) can change. Previously-created buttons are hidden and unparented rather than destroyed -
-- WoW has no frame deletion API - so a long play session accumulates hidden, harmless leftover
-- frames rather than erroring; this is the same tradeoff every other dynamically-rebuilt list in
-- this project already makes.
function ns.RebuildConsoleQuickRow()
    if not quickRow then return end
    for _, button in ipairs(quickAskButtons) do
        button:Hide()
        button:SetParent(nil)
    end
    wipe(quickAskButtons)
    local previous
    for _, ask in ipairs(quickAsksList()) do
        local button = createStyledButton(quickRow, ask.label, function()
            dispatchQuickAsk(ask.phrase)
        end)
        button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        button:SetScript("OnClick", function(self, mouseButton)
            if mouseButton == "RightButton" then
                StaticPopup_Show("SOPHIE_REMOVE_QUICKASK", ask.label, nil, ask)
            else
                dispatchQuickAsk(ask.phrase)
            end
        end)
        if previous then
            button:SetPoint("LEFT", previous, "RIGHT", 6, 0)
        else
            button:SetPoint("LEFT", quickRow, "LEFT", 0, 0)
        end
        previous = button
        quickAskButtons[#quickAskButtons + 1] = button
    end
    local addButton = createStyledButton(quickRow, "+", function()
        StaticPopup_Show("SOPHIE_ADD_QUICKASK")
    end)
    if previous then
        addButton:SetPoint("LEFT", previous, "RIGHT", 6, 0)
    else
        addButton:SetPoint("LEFT", quickRow, "LEFT", 0, 0)
    end
    quickAskButtons[#quickAskButtons + 1] = addButton
end

local function setActiveView(view)
    local db = sophieDb()
    -- Re-checked every time rather than only at creation, so flipping the "show debug tab"
    -- checkbox in Options takes effect the next time the console is opened, not just after a
    -- /reload - cheap enough to just always do.
    if tabButtons and tabButtons.debug then tabButtons.debug:SetShown(not (db and db.consoleDebugTab == false)) end
    if view == "debug" and (db and db.consoleDebugTab == false) then view = "main" end
    activeView = view
    if db then db.console = db.console or {}; db.console.view = view end
    mainView:SetShown(view == "main")
    debugView:SetShown(view == "debug")
    historyView:SetShown(view == "history")
    for key, button in pairs(tabButtons) do
        button:SetActive(key == view)
    end
    if view == "debug" then ns.RefreshConsoleDebugView() end
    if view == "history" then ns.RefreshConsoleHistoryView() end
end

function ns.RefreshConsoleDebugView()
    if not debugText then return end
    local lines = {}
    -- Every status provider's string is a live snapshot with no time attached, so a header line
    -- showing when this refresh happened keeps a debug view left open/forgotten obviously old
    -- rather than silently mistaken for current.
    table.insert(lines, "as of " .. date("%m/%d %H:%M:%S", time()))
    if type(ns.StatusProviders) == "table" then
        for _, provider in ipairs(ns.StatusProviders) do
            local ok, line = pcall(provider)
            if ok and type(line) == "string" and line ~= "" then table.insert(lines, line) end
        end
    end
    if #lines == 1 then table.insert(lines, "(no status providers reporting)") end
    debugText:SetText(table.concat(lines, "\n"))
    if debugScroll then debugScroll:SetVerticalScroll(0) end
end

function ns.RefreshConsoleHistoryView()
    if not historyText then return end
    local db = sophieDb()
    local history = db and db.console and db.console.history
    if type(history) ~= "table" or #history == 0 then
        historyText:SetText("(nothing yet - ask Sophie something)")
        return
    end
    local lines = {}
    for _, entry in ipairs(history) do
        local who = entry.role == "you" and "You" or "Sophie"
        -- entry.time was already recorded at insert time (above); showing it here keeps two
        -- different days from looking identical in a long transcript. "%m/%d %H:%M" rather than
        -- a bare time-of-day for that reason. entry.time is nil only for an old save written
        -- before this field existed, so that case still degrades to the untimestamped line
        -- instead of erroring.
        local stamp = entry.time and date("%m/%d %H:%M", entry.time) or nil
        local prefix = stamp and ("[" .. stamp .. "] ") or ""
        table.insert(lines, prefix .. who .. ": " .. entry.text)
    end
    -- Newest entries are appended at table's end but inserted into the text TOP-first (oldest
    -- first) for natural reading order, so showing the most recent means scrolling to the bottom
    -- of the actual text, not the fixed-height EditBox's own max range - reverse the list instead,
    -- newest line first, and just scroll to top; simpler and correct regardless of text length.
    local reversed = {}
    for i = #lines, 1, -1 do table.insert(reversed, lines[i]) end
    historyText:SetText(table.concat(reversed, "\n\n"))
    if historyScroll then historyScroll:SetVerticalScroll(0) end
end

local function sendFromInput()
    local text = (inputBox:GetText() or ""):match("^%s*(.-)%s*$")
    if text == "" then return end
    inputBox:SetText("")
    -- this box never released keyboard focus after Enter, unlike
    -- WoW's own real chat EditBox (which clears focus on send by default) - every subsequent
    -- keypress kept typing into the (now empty) input box instead of reaching the game, so a
    -- single "d" meant to strafe left came through as "ddddddd" the instant the key was held.
    -- ClearFocus() here matches native chat behavior - safe to call unconditionally even for the
    -- Send BUTTON's call path (sendButton above), since releasing focus the box never actually had
    -- keyboard-wise from a mouse click is a harmless no-op.
    inputBox:ClearFocus()
    ns.AppendConsoleHistory("you", text)
    dispatchQuickAsk(text)
end

local function updateStatus()
    if not statusDot then return end
    local color, label
    if type(ns.IsAskInFlight) == "function" and ns.IsAskInFlight() then
        color, label = { 0.95, 0.75, 0.2 }, "thinking"
    else
        color, label = { 1, 1, 1 }, "idle"
    end
    statusDot:SetVertexColor(color[1], color[2], color[3], 1)
    statusLabel:SetText(label)
end

-- Hand-built ScrollFrame + EditBox (no "InputScrollFrameTemplate" - doesn't exist on this vanilla-
-- era client, see the header note above) - the standard pre-8.0 scrollable-text pattern. A plain
-- FontString can never be selected or copied in WoW, only a real EditBox supports mouse-drag
-- selection and Ctrl+C. Editable rather than locked read-only on purpose - a player accidentally
-- typing into it does nothing harmful (nothing reads this text back; the next refresh overwrites
-- it anyway). Height is a fixed multiple of the visible frame so there's always room to scroll
-- into - crude but robust, doesn't need to measure real line-wrap count.
local function buildScrollingText(parent, contentWidth)
    local scrollFrame = CreateFrame("ScrollFrame", nil, parent)
    scrollFrame:SetPoint("TOPLEFT", 4, -4)
    scrollFrame:SetPoint("BOTTOMRIGHT", -4, 4)
    local editBox = CreateFrame("EditBox", nil, scrollFrame)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    editBox:SetFontObject(styledFontObject(GameFontHighlight))
    editBox:SetWidth(contentWidth - 8)
    editBox:SetHeight(600)
    editBox:SetTextColor(styledTextColor())
    editBox:SetText("")
    editBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    scrollFrame:SetScrollChild(editBox)
    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local current = self:GetVerticalScroll()
        local maxScroll = self:GetVerticalScrollRange()
        local next_ = current - (delta * 20)
        if next_ < 0 then next_ = 0 end
        if next_ > maxScroll then next_ = maxScroll end
        self:SetVerticalScroll(next_)
    end)
    return scrollFrame, editBox
end

-- Forward-declared so rebuildConsole (just below, before createConsole's own definition further
-- down the file) can call it - Lua locals aren't hoisted, so without this the call would resolve
-- to a nil global instead.
local createConsole

-- Rebuilds the console from scratch under whatever skin is CURRENTLY selected - called when the
-- Blizzard-style checkbox has changed since the console was last built. The old frame is hidden
-- and unparented rather than destroyed (WoW has no frame deletion API, same tradeoff
-- RebuildConsoleQuickRow already makes above) - a harmless leftover, never shown again once
-- unparented. Preserves open/shown state and position/view across the rebuild since those are all
-- read fresh from db.console by createConsole itself.
local function rebuildConsole()
    local wasShown = console and console:IsShown()
    if console then
        console:Hide()
        console:SetParent(nil)
        console = nil
    end
    createConsole()
    if wasShown and console then
        console:Show()
        updateStatus()
    end
end

function ns.ToggleSophieConsole()
    -- Checking this on every toggle (not just at login) means flipping the Options checkbox
    -- takes effect the next time the console is opened, with no /reload needed.
    if console and consoleStyleName() ~= consoleBuiltWithStyle then
        rebuildConsole()
    end
    if not console then return end
    if console:IsShown() then
        console:Hide()
        local db = sophieDb()
        if db then db.console = db.console or {}; db.console.open = false end
    else
        console:Show()
        updateStatus()
        local db = sophieDb()
        if db then db.console = db.console or {}; db.console.open = true end
    end
end

createConsole = function()
    local db = sophieDb()
    if not db then return end
    db.console = type(db.console) == "table" and db.console or {}
    consoleBuiltWithStyle = consoleStyleName()

    -- Height is the EXACT sum of every stacked piece below (12 top pad + 26 tab row + 10 gap + 26
    -- input row + 10 gap + 26 quick-ask row + 14 bottom pad = 124). Keep this in sync if any row
    -- height/gap above changes.
    local frame = CreateFrame("Frame", "SophieConsole", UIParent, "BackdropTemplate")
    frame:SetSize(420, 124)
    frame:SetFrameStrata("HIGH")
    applyPanelSkin(frame)
    frame:SetScale(0.78)
    frame:Hide()

    local saved = db.console.position
    if saved and validPosition(saved) and POINTS[saved.point] then
        frame:SetPoint(saved.point, UIParent, POINTS[saved.relativePoint] and saved.relativePoint or saved.point,
            finite(saved.x, -10000, 10000) and saved.x or 0, finite(saved.y, -10000, 10000) and saved.y or 0)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
    end

    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePosition() end)

    -- Tab row.
    local tabRow = CreateFrame("Frame", nil, frame)
    tabRow:SetPoint("TOPLEFT", 14, -12)
    tabRow:SetPoint("TOPRIGHT", -14, -12)
    tabRow:SetHeight(26)

    tabButtons = {}
    local sophieTab = createStyledButton(tabRow, "Sophie", function() setActiveView("main") end)
    sophieTab:SetPoint("LEFT", 0, 0)
    tabButtons.main = sophieTab

    local debugTab = createStyledButton(tabRow, "debug console", function() setActiveView("debug") end)
    debugTab:SetPoint("LEFT", sophieTab, "RIGHT", 4, 0)
    tabButtons.debug = debugTab
    debugTab:SetShown(db.consoleDebugTab ~= false)

    local historyTab = createStyledButton(tabRow, "history", function() setActiveView("history") end)
    historyTab:SetPoint("LEFT", debugTab, "RIGHT", 4, 0)
    tabButtons.history = historyTab

    local versionChip = tabRow:CreateFontString(nil, "OVERLAY")
    versionChip:SetFontObject(styledFontObject(GameFontNormal))
    versionChip:SetPoint("RIGHT", tabRow, "RIGHT", 0, 0)
    versionChip:SetTextColor(styledTextColor())
    versionChip:SetText("v0.1")

    statusDot = tabRow:CreateTexture(nil, "OVERLAY")
    statusDot:SetTexture("Interface\\Buttons\\WHITE8x8")
    statusDot:SetSize(8, 8)
    statusDot:SetPoint("LEFT", historyTab, "RIGHT", 16, 0)

    statusLabel = tabRow:CreateFontString(nil, "OVERLAY")
    statusLabel:SetFontObject(styledFontObject(GameFontNormal))
    statusLabel:SetPoint("LEFT", statusDot, "RIGHT", 5, 0)
    statusLabel:SetTextColor(styledTextColor())

    -- Main view: input row + quick-ask row.
    mainView = CreateFrame("Frame", nil, frame)
    mainView:SetPoint("TOPLEFT", tabRow, "BOTTOMLEFT", 0, -10)
    mainView:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 14)

    local sendButton = createStyledButton(mainView, "Send", sendFromInput)
    sendButton:SetPoint("TOPRIGHT", mainView, "TOPRIGHT", 0, 0)
    sendButton:SetHeight(26)

    inputBox = createStyledEditBox(mainView)
    inputBox:SetHeight(26)
    inputBox:SetPoint("TOPLEFT", mainView, "TOPLEFT", 0, 0)
    inputBox:SetPoint("RIGHT", sendButton, "LEFT", -6, 0)
    inputBox:SetAutoFocus(false)
    inputBox:SetFontObject(styledFontObject(GameFontHighlight))
    inputBox:SetTextColor(styledTextColor())
    inputBox:SetTextInsets(8, 8, 0, 0)
    inputBox:SetScript("OnEnterPressed", sendFromInput)
    inputBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    quickRow = CreateFrame("Frame", nil, mainView)
    quickRow:SetPoint("TOPLEFT", inputBox, "BOTTOMLEFT", 0, -10)
    quickRow:SetPoint("RIGHT", mainView, "RIGHT", 0, 0)
    quickRow:SetHeight(26)
    ns.RebuildConsoleQuickRow()

    -- Debug view. TOPLEFT+BOTTOMRIGHT anchors already fully determine this frame's size - never
    -- call SetWidth/SetHeight here (WoW's frame layout rejects that combination with both
    -- horizontal anchors set); contentWidth is a separately-known constant, not read off this
    -- frame's own anchor-determined size.
    local CONTENT_WIDTH = 420 - 28
    debugView = CreateFrame("Frame", nil, frame)
    debugView:SetPoint("TOPLEFT", tabRow, "BOTTOMLEFT", 0, -10)
    debugView:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 14)
    local dScroll, dText = buildScrollingText(debugView, CONTENT_WIDTH)
    debugScroll, debugText = dScroll, dText
    debugView:Hide()

    -- History view - same fix as the debug view above.
    historyView = CreateFrame("Frame", nil, frame)
    historyView:SetPoint("TOPLEFT", tabRow, "BOTTOMLEFT", 0, -10)
    historyView:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 14)
    local hScroll, hText = buildScrollingText(historyView, CONTENT_WIDTH)
    historyScroll, historyText = hScroll, hText
    historyView:Hide()

    frame:SetScript("OnUpdate", function()
        if (GetTime() - lastStatusCheck) < STATUS_POLL then return end
        lastStatusCheck = GetTime()
        updateStatus()
    end)

    console = frame
    local startView = db.console.view
    if startView ~= "main" and startView ~= "debug" and startView ~= "history" then startView = "main" end
    if startView == "debug" and db.consoleDebugTab == false then startView = "main" end
    setActiveView(startView)
    -- db.console.open is nil on a brand-new install (no saved state yet) - default to shown so a
    -- first-time player actually sees the console, instead of reading as "nothing happened."
    -- false (the player explicitly closed it before) still stays hidden.
    if db.console.open ~= false then frame:Show(); updateStatus() end
end

-- Minimap button (user ask: "I want that for Sophie, click toggles the console") - classic
-- drag-around-the-minimap-edge style, no external library (LibDBIcon would add a dependency for
-- one button). Angle persisted to db.minimapButton.angle so it stays put across sessions.
local function createMinimapButton()
    local db = sophieDb()
    if not db then return end
    db.minimapButton = type(db.minimapButton) == "table" and db.minimapButton or { angle = 215 }

    local button = CreateFrame("Button", "SophieMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("LeftButtonUp")
    button:RegisterForDrag("LeftButton")

    local icon = button:CreateTexture(nil, "BACKGROUND")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER", 0, 1)
    icon:SetTexture("Interface\\AddOns\\Sophie\\Textures\\MinimapIcon") -- Sophie's own logo, not the generic Blizzard chat-bubble icon

    local overlay = button:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetPoint("TOPLEFT")
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    -- A hardcoded radius assumes a standard-size Blizzard minimap; this client's actual minimap
    -- can be a different size, so a fixed value can land well inside the circle instead of on its
    -- edge. Measuring the real radius off Minimap:GetWidth() instead of guessing a constant.
    local function updatePosition()
        local angle = math.rad(db.minimapButton.angle or 215)
        local radius = (Minimap:GetWidth() / 2) + 5
        button:ClearAllPoints()
        button:SetPoint("CENTER", Minimap, "CENTER",
            -radius * math.cos(angle), radius * math.sin(angle))
    end

    button:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local px, py = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            px, py = px / scale, py / scale
            db.minimapButton.angle = math.deg(math.atan2(py - my, px - mx))
            updatePosition()
        end)
    end)
    button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

    button:SetScript("OnClick", function() ns.ToggleSophieConsole() end)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Sophie")
        GameTooltip:AddLine("Click to open/close the console", 1, 1, 1)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)

    updatePosition()
end

-- Deferred until after ADDON_LOADED has run (SophieDB must exist first) - PLAYER_LOGIN fires
-- well after every addon's own ADDON_LOADED, same ordering assumption DirectionArrow.lua and
-- friends already rely on elsewhere in this addon.
local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("PLAYER_LOGIN")
initFrame:SetScript("OnEvent", function(self)
    self:UnregisterEvent("PLAYER_LOGIN")
    createConsole()
    createMinimapButton()
end)
