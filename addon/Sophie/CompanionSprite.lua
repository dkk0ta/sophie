local _, ns = ...

-- Sophie's companion sprite - hand-made pixel art (24 expression images: 12 at 48x48
-- "new"/standard, 12 at 32x32 "old"/classic), converted by convert-sprites.js into
-- CompanionSpriteDataNew.lua/CompanionSpriteDataOld.lua, using a GRID size, a PALETTE of flat
-- colors, and RECTS (horizontally run-length-encoded rows) - drawn with
-- CreateTexture("Interface\\Buttons\\WHITE8x8") + SetVertexColor per rect, a technique proven to
-- work on this client (see Console.lua's BackdropTemplate note for why "proven to work here" is
-- worth stating plainly rather than assumed) - deliberately NOT loading the PNGs directly as
-- textures, since nothing else in this build does that and this avoids finding out live whether
-- this client's CreateTexture accepts a raw PNG path.
--
-- Position: TOPLEFT of the sprite to BOTTOMLEFT of the speech bubble, 10px right and 10px down
-- from it (sitting just below-left of the bubble). Scaled to a consistent ~60px on-screen
-- footprint regardless of which data set's native grid size (48 or 32) is active, so switching
-- styles doesn't change the companion's apparent size.
--
-- Mood <-> expression: the MODEL itself picks the mood, per reply, not a keyword-guess here -
-- "mood and expression should be coupled together, chosen by Sophie (the AI) depending on what
-- she thinks and what she feels." bridge/src/llm/qwenClient.js's system prompt asks it to prefix
-- every reply with
-- "[[mood:X]]"; Core.lua's Sophie_OnReplyChunk strips that tag and calls
-- ns.SetCompanionMood(X) - the one function this file exposes for that purpose. A reply with no
-- recognized tag (echo mode, a failed LLM call, or the model not following instructions) simply
-- leaves the current expression as it was, rather than flickering back to neutral unnecessarily.

local TARGET_H = 80 -- on-screen pixels, regardless of the active data set's native grid size
-- A single TARGET_SIZE for a square sprite box doesn't fit the new art set's content, which is
-- naturally wider than tall (~5:4) - forcing it into a square canvas pads it with a lot of blank
-- top/bottom space and makes the face read as tiny. Only the on-screen HEIGHT is fixed; the width
-- is derived per-expression from its own gridW/gridH aspect (cell = TARGET_H / gridH, TARGET_W =
-- gridW * cell), so a non-square data set (new, 100x80) renders at its natural aspect while a
-- square one (old, 32x32) still renders perfectly square - neither ever gets stretched/distorted,
-- and both share one exact-integer cell (TARGET_H=80, gridH=80 for new -> cell=1.0px) so no
-- fractional-cell seam/line artifact appears.
-- The new 12-expression art set (qwenClient.js's MOODS, CompanionSpriteDataNew.lua) dropped
-- "neutral" entirely for a different vocabulary - "unimpressed" is the calmest/most
-- baseline-reading expression in the new set, so it takes over as the default/fallback look.
local DEFAULT_MOOD_NEW = "unimpressed"
-- A single shared DEFAULT_MOOD would not work for the OLD/classic
-- data set (whose keys are still the original 12 - happy/surprised/excited/shy/calm/shocked/
-- determined/celebrating/pleased/love/sleepy/neutral, NONE of them "unimpressed") - it would have
-- no valid fallback of its own. Whenever currentMood also doesn't exist in the old set (e.g. the model just
-- said a new-vocabulary word like "confused" while the player had the classic style toggled on),
-- `render()` returned before even hiding the previous textures, leaving the sprite either blank
-- (nothing drawn yet) or stuck showing stale leftovers from before the style switch. Each data set
-- now gets its OWN real default/fallback expression instead of sharing one that only exists in one
-- of them.
local DEFAULT_MOOD_OLD = "neutral"

local sprite = nil
local spriteTextures = {} -- reused across redraws instead of recreated every time
local currentMood = DEFAULT_MOOD_NEW

local function activeDataSet()
    local db = _G.SophieDB
    local useOld = type(db) == "table" and db.useOldSpriteStyle == true
    local set = useOld and ns.SPRITE_DATA_OLD or ns.SPRITE_DATA_NEW
    local defaultMood = useOld and DEFAULT_MOOD_OLD or DEFAULT_MOOD_NEW
    return (type(set) == "table" and set or nil), defaultMood
end

local function hideAllTextures()
    for _, tex in ipairs(spriteTextures) do
        tex:Hide()
    end
end

local function render()
    if not sprite then return end
    local dataSet, defaultMood = activeDataSet()
    if not dataSet then return end
    local expression = dataSet[currentMood] or dataSet[defaultMood]
    if not expression then
        -- Neither the current mood nor even this data set's OWN default exists (shouldn't happen
        -- now that each set has a real default, but stays defensive) - hide rather than leave a
        -- stale, possibly wrong-style texture showing.
        hideAllTextures()
        return
    end

    hideAllTextures()

    local gridW = expression.gridW or expression.grid
    local gridH = expression.gridH or expression.grid
    local cell = TARGET_H / gridH
    local targetW = gridW * cell
    sprite:SetSize(targetW, TARGET_H)

    local used = 0
    for _, rect in ipairs(expression.rects) do
        local color = expression.palette[rect[4]]
        if color then
            used = used + 1
            local tex = spriteTextures[used]
            if not tex then
                tex = sprite:CreateTexture(nil, "ARTWORK")
                tex:SetTexture("Interface\\Buttons\\WHITE8x8")
                spriteTextures[used] = tex
            end
            tex:ClearAllPoints()
            tex:SetVertexColor(color[1], color[2], color[3], 1)
            tex:SetSize(rect[3] * cell, cell)
            tex:SetPoint("TOPLEFT", sprite, "TOPLEFT", rect[1] * cell, -(rect[2] * cell))
            tex:Show()
        end
    end
end

-- The one function Core.lua calls once it SEES a "[[X]]"-shaped prefix on an assembled reply -
-- NOT yet committed to stripping it, which is exactly why this returns true/false: Core.lua only
-- actually removes the tag from the displayed/spoken text if this recognizes X as a real mood
-- name, so a normal reply that happens to start with "[[something]]" for unrelated reasons (rare,
-- but not impossible) never gets silently mangled. Unknown/invalid mood names also leave whatever
-- expression was already showing untouched, rather than falling back to neutral - a slightly
-- malformed tag from the model is more likely a typo than a deliberate "be neutral" signal.
function ns.SetCompanionMood(mood)
    if type(mood) ~= "string" then return false end
    local dataSet = activeDataSet()
    if not dataSet or not dataSet[mood] then return false end
    currentMood = mood
    local db = _G.SophieDB
    if type(db) == "table" then db.companionMood = mood end
    render()
    return true
end


local function createSprite()
    local bubble = _G.SophieSpeechBubble
    if not bubble then return end
    sprite = CreateFrame("Frame", nil, bubble)
    sprite:SetSize(TARGET_H, TARGET_H) -- placeholder, render() resizes to the real aspect below
    -- Computing a position relative to the bubble's own default anchor point ("TOP", horizontally
    -- centered, vertically fixed at the top) would drift as the bubble resized, since that anchor
    -- makes its BOTTOMLEFT corner move both sideways and down as replies get longer - no fixed
    -- offset from a moving reference point can stay correct (see UI.lua's createBubble() for the
    -- full explanation). UI.lua normalizes the bubble frame itself to a BOTTOMLEFT anchor (using
    -- its real resolved screen position, not a guess) right after positioning it, so the box only
    -- ever grows UP and RIGHT from that fixed corner. That makes this the simplest possible
    -- anchor correct: snug against the
    -- bubble's BOTTOMLEFT, same as the very original pre-session design, with zero gap and zero
    -- drift, because the corner itself no longer moves for any reply length.
    sprite:SetPoint("TOPLEFT", bubble, "BOTTOMLEFT", 10, -10)
    -- Same entry point the original build's sprite used: clicking her toggles the console,
    -- alongside saying "open console" to /sophie (NaturalLanguageCommand.lua).
    sprite:EnableMouse(true)
    sprite:SetScript("OnMouseUp", function()
        if type(ns.ToggleSophieConsole) == "function" then ns.ToggleSophieConsole() end
    end)

    local db = _G.SophieDB
    if type(db) == "table" and type(db.companionMood) == "string" then
        currentMood = db.companionMood
    end
    render()
end

-- Registered here (not relying on UI.lua to call it) so this file stays independently removable,
-- same convention as every other feature file in this build. Must run AFTER UI.lua's own
-- ADDON_LOADED handler has created _G.SophieSpeechBubble - guaranteed by this file's .toc
-- position being listed after UI.lua (Blizzard fires same-event handlers in registration order).
local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:SetScript("OnEvent", function(self, event, addonName)
    if addonName ~= "Sophie" then return end
    createSprite()
end)

-- The options checkbox itself ("Classic companion portrait (32x32)") lives in UI.lua's own
-- registerSettings(), alongside toastChat/darkMode/largeText/aiVoiceEnabled - one real options
-- panel, not a second one just for this file. It only writes SophieDB.useOldSpriteStyle;
-- activeDataSet() above reads that flag fresh on every render(), so toggling it takes effect the
-- next time a mood update happens, same as every other checkbox in this build.

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local db = _G.SophieDB
        return string.format("Companion sprite: mood=%s | style=%s", currentMood,
            (type(db) == "table" and db.useOldSpriteStyle == true) and "old (32x32)" or "new (48x48)")
    end)
end
