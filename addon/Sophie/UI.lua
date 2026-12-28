local _, ns = ...

-- Sophie's speech bubble, toast banner, and reply pipeline. The bubble/toast/typewriter/markdown-
-- strip logic below is independent of the bridge transport - it only consumes a finished answer
-- string, regardless of how that answer arrived.

local POINTS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true,
    RIGHT = true, BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }

-- Size tiers ported verbatim from the original build's measured mockup proportions.
local SIZE_TIERS = {
    { 180, 70 },
    { 180, 85 },
    { 235, 85 },
    { 295, 85 },
    { 345, 110 },
    { 345, 150 },
    { 340, 200 },
}
local HOLD, FADE = 14, 2
local MAX_CHARS = 400
local TOAST_HOLD = HOLD

local THEME = {
    light = {
        bg = { 0.96, 0.96, 0.94, 0.97 }, text = { 0.05, 0.05, 0.08, 1 },
        lockedBorder = { 0, 0, 0, 1 }, unlockedBorder = { 0.2, 0.6, 0.9, 1 },
    },
    dark = {
        bg = { 0.12, 0.12, 0.14, 0.95 }, text = { 0.92, 0.92, 0.90, 1 },
        lockedBorder = { 0.85, 0.85, 0.85, 1 }, unlockedBorder = { 0.3, 0.7, 1, 1 },
    },
}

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

local bubble, bubbleText, measureText, hideAt, unlocked = nil, nil, nil, 0, false
local boxBorderH, boxBorderV, boxFillH, boxFillV = nil, nil, nil, nil
local tailStep1Border, tailStep1Fill, tailStep2Border, tailStep2Fill = nil, nil, nil, nil
local typingText, typingStart, typingDone = nil, 0, true
local TYPE_CHARS_PER_SEC = 60

local function db()
    local raw = _G.SophieDB
    if type(raw) ~= "table" then raw = {}; _G.SophieDB = raw end
    return raw
end

local function savePosition()
    if not bubble then return end
    local point, _, relativePoint, x, y = bubble:GetPoint(1)
    db().position = { point = point, relativePoint = relativePoint, x = x, y = y }
end

local function currentTheme()
    return db().darkMode and THEME.dark or THEME.light
end

local function applyBubbleColors()
    if not bubble then return end
    local theme = currentTheme()
    bubbleText:SetTextColor(unpack(theme.text))
    local border = unlocked and theme.unlockedBorder or theme.lockedBorder
    if boxBorderH then boxBorderH:SetVertexColor(unpack(border)) end
    if boxBorderV then boxBorderV:SetVertexColor(unpack(border)) end
    if boxFillH then boxFillH:SetVertexColor(unpack(theme.bg)) end
    if boxFillV then boxFillV:SetVertexColor(unpack(theme.bg)) end
    if tailStep1Border then tailStep1Border:SetVertexColor(unpack(border)) end
    if tailStep1Fill then tailStep1Fill:SetVertexColor(unpack(theme.bg)) end
    if tailStep2Border then tailStep2Border:SetVertexColor(unpack(border)) end
    if tailStep2Fill then tailStep2Fill:SetVertexColor(unpack(theme.bg)) end
end
ns.ApplyBubbleColors = applyBubbleColors

local function textSizeFontObject()
    local name = "GameFontHighlight"
    if db().largeText then name = "GameFontHighlightLarge" end
    return _G[name] or _G.GameFontHighlight
end

local function applyBubbleFontSize()
    if not bubble then return end
    local fontObject = textSizeFontObject()
    if not fontObject then return end
    bubbleText:SetFontObject(fontObject)
    if measureText then measureText:SetFontObject(fontObject) end
end
ns.ApplyBubbleFontSize = applyBubbleFontSize

local function setUnlocked(value)
    unlocked = value == true
    if not bubble then return end
    applyBubbleColors()
    applyBubbleFontSize()
    if unlocked then
        typingText = nil
        bubble:SetSize(SIZE_TIERS[1][1], SIZE_TIERS[1][2])
        bubbleText:SetText("Drag me to reposition, then /sophie lock.")
        bubble:SetAlpha(1); bubble:Show(); hideAt = 0
    elseif hideAt == 0 then
        bubble:Hide()
    end
end
ns.SetBubbleUnlocked = setUnlocked

local SHADOW_OFFSET = 4
local SHADOW_COLOR = { 0.02, 0.02, 0.02, 0.55 }
local BOX_BORDER = 3
local BOX_CORNER = 5

local function plusShape(parent, layer, longInset, shortInset)
    local h = parent:CreateTexture(nil, layer)
    h:SetTexture("Interface\\Buttons\\WHITE8x8")
    h:SetPoint("TOPLEFT", parent, "TOPLEFT", shortInset, -longInset)
    h:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -shortInset, longInset)
    local v = parent:CreateTexture(nil, layer)
    v:SetTexture("Interface\\Buttons\\WHITE8x8")
    v:SetPoint("TOPLEFT", parent, "TOPLEFT", longInset, -shortInset)
    v:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -longInset, shortInset)
    return h, v
end

local function createBubble()
    local frame = CreateFrame("Frame", "SophieSpeechBubble", UIParent)
    frame:SetSize(SIZE_TIERS[1][1], SIZE_TIERS[1][2]); frame:SetFrameStrata("HIGH"); frame:SetFrameLevel(2); frame:Hide()
    boxBorderH, boxBorderV = plusShape(frame, "BACKGROUND", BOX_CORNER, 0)
    boxFillH, boxFillV = plusShape(frame, "BORDER", BOX_CORNER + BOX_BORDER, BOX_BORDER)

    -- Speech-bubble tail, pointing down toward the companion avatar, anchored by CompanionSprite.lua
    -- at this frame's BOTTOMLEFT + (10,-10). Blocky 2-step pixel-art pointer (not a rotated-square
    -- diamond - that read as too smooth against the pixel-art style), built from two plain
    -- rectangles, each with its own border-behind/fill-in-front pair matching the box's own layering.
    local STEP1_W, STEP1_H = 16, 6
    local STEP2_W, STEP2_H = 10, 4
    local STEP_BORDER = BOX_BORDER
    -- The avatar sprite starts at the same 10px offset and is ~80px wide (CompanionSprite.lua's
    -- TARGET_H), so the tail's X offset must clear the avatar's own span rather than sit inside
    -- it - pushed past the avatar's right edge (10 + 80 + 5px gap) so the tail is clearly its own
    -- element, not overlapping it.
    local TAIL_X_OFFSET = 95

    local function stepTex(layer, w, h)
        local tex = frame:CreateTexture(nil, layer)
        tex:SetTexture("Interface\\Buttons\\WHITE8x8")
        tex:SetSize(w, h)
        return tex
    end

    tailStep1Border = stepTex("BACKGROUND", STEP1_W, STEP1_H)
    tailStep1Border:SetPoint("TOP", frame, "BOTTOMLEFT", TAIL_X_OFFSET, 0)
    tailStep1Fill = stepTex("BORDER", STEP1_W - STEP_BORDER * 2, STEP1_H - STEP_BORDER)
    tailStep1Fill:SetPoint("TOP", frame, "BOTTOMLEFT", TAIL_X_OFFSET, -STEP_BORDER)
    tailStep2Border = stepTex("BACKGROUND", STEP2_W, STEP2_H)
    tailStep2Border:SetPoint("TOPRIGHT", tailStep1Border, "BOTTOMLEFT", 0, 0)
    tailStep2Fill = stepTex("BORDER", STEP2_W - STEP_BORDER * 2, STEP2_H - STEP_BORDER)
    tailStep2Fill:SetPoint("TOPRIGHT", tailStep1Fill, "BOTTOMLEFT", 0, 0)

    local saved = db().position
    if saved and POINTS[saved.point] then
        frame:SetPoint(saved.point, UIParent, POINTS[saved.relativePoint] and saved.relativePoint or saved.point,
            finite(saved.x, -10000, 10000) and saved.x or 0, finite(saved.y, -10000, 10000) and saved.y or 0)
    else
        frame:SetPoint("TOP", UIParent, "TOP", 0, -140)
    end

    -- Computing Sophie/the tail's position as an OFFSET from the bubble's existing anchor breaks
    -- down under the default "TOP" anchor (horizontally centered, vertically fixed at the TOP):
    -- that makes the box grow DOWN and OUTWARD from its center as replies get longer, so its
    -- BOTTOMLEFT corner (what Sophie/the tail actually sit against) moves both sideways (width
    -- growth) and down (height growth) on every resize. No fixed offset can compensate for a
    -- moving reference point without either drifting (if snug/dynamic) or guessing wrong (if a
    -- hardcoded worst-case offset). The fix: normalize the box to a BOTTOMLEFT anchor, using its
    -- own CURRENT resolved screen position (GetLeft/GetBottom - real numbers, not a guessed
    -- anchor-type/offset) so this is a no-op visually right now. From then on the box only grows
    -- UP and RIGHT from that fixed corner (SetSize respects whatever anchor point is set) - so
    -- Sophie and the tail can use the simplest possible anchor (CompanionSprite.lua: snug
    -- BOTTOMLEFT + (10,-10), no gap) and stay correct, because the corner itself never moves for
    -- any reply length.
    local left, bottom = frame:GetLeft(), frame:GetBottom()
    if left and bottom then
        frame:ClearAllPoints()
        frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    end

    local shadow = CreateFrame("Frame", nil, frame)
    shadow:SetFrameLevel(1)
    shadow:SetPoint("TOPLEFT", frame, "TOPLEFT", SHADOW_OFFSET, -SHADOW_OFFSET)
    shadow:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", SHADOW_OFFSET, -SHADOW_OFFSET)
    local shadowTex = shadow:CreateTexture(nil, "BACKGROUND")
    shadowTex:SetTexture("Interface\\Buttons\\WHITE8x8")
    shadowTex:SetVertexColor(unpack(SHADOW_COLOR))
    shadowTex:SetAllPoints(shadow)

    bubbleText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bubbleText:SetWordWrap(true); bubbleText:SetJustifyV("TOP")
    bubbleText:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
    bubbleText:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 8)

    frame:SetScript("OnUpdate", function()
        if typingText and not typingDone then
            local shown = math.floor((GetTime() - typingStart) * TYPE_CHARS_PER_SEC)
            if shown >= #typingText then
                bubbleText:SetText(typingText); typingDone = true
            else
                -- string.sub cuts by BYTE, not character - a cut mid-UTF-8-sequence renders a
                -- corrupted glyph for one frame (real bug in the original build, found via code
                -- review). Nudge forward through continuation bytes (0x80-0xBF) so a cut always
                -- lands on a character boundary.
                while shown < #typingText do
                    local nextByte = typingText:byte(shown + 1)
                    if not nextByte or nextByte < 0x80 or nextByte > 0xBF then break end
                    shown = shown + 1
                end
                bubbleText:SetText(typingText:sub(1, shown))
            end
        end
        if hideAt == 0 then return end
        local remaining = hideAt - GetTime()
        if remaining <= 0 then frame:Hide(); hideAt = 0; return end
        frame:SetAlpha(remaining < FADE and remaining / FADE or 1)
    end)

    frame:SetMovable(true); frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function() if unlocked then frame:StartMoving() end end)
    frame:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        -- Re-normalize to BOTTOMLEFT after a drag too (StartMoving/StopMovingOrSizing can change
        -- the frame's anchor point) - keeps the "grows up+right from a fixed corner" behavior
        -- intact, and keeps Sophie/the tail (anchored to this same corner) correctly aligned.
        local left, bottom = frame:GetLeft(), frame:GetBottom()
        if left and bottom then
            frame:ClearAllPoints()
            frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
        end
        savePosition()
    end)

    measureText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    measureText:SetWordWrap(true); measureText:SetJustifyV("TOP")
    measureText:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
    measureText:Hide()

    bubble = frame
    setUnlocked(unlocked)
end

local function shrinkToFitHeight(teaser, width, maxHeight)
    measureText:SetWidth(width)
    measureText:SetText(teaser)
    if measureText:GetStringHeight() <= maxHeight then return teaser end
    -- Multi-line content (e.g. ProfessionCooldownReminder's one-entry-per-line list) must be
    -- shrunk by dropping whole trailing LINES, not by the word-cut loop below - that loop was
    -- written for a single wrapped sentence and doesn't know where one entry ends and the next
    -- begins, so it could chop straight through an entry mid-word (e.g. a multi-character
    -- cooldown list cut down to a stray "Tr").
    if teaser:find("\n", 1, true) then
        local lines = {}
        for line in (teaser .. "\n"):gmatch("(.-)\n") do
            lines[#lines + 1] = line
        end
        while #lines > 1 do
            table.remove(lines)
            local text = table.concat(lines, "\n") .. "\n…"
            measureText:SetText(text)
            if measureText:GetStringHeight() <= maxHeight then return text end
        end
        return lines[1] or teaser
    end
    local text = teaser
    while true do
        local cut = text:find(" [^ ]*$")
        if not cut then break end
        text = text:sub(1, cut - 1)
        measureText:SetText(text .. "…")
        if measureText:GetStringHeight() <= maxHeight then break end
    end
    return text .. "…"
end

local function pickSizeTier(teaser)
    for _, tier in ipairs(SIZE_TIERS) do
        local width = tier[1] - 16
        measureText:SetWidth(width)
        measureText:SetText(teaser)
        if measureText:GetStringHeight() <= tier[2] - 16 then
            bubble:SetSize(tier[1], tier[2])
            return teaser
        end
    end
    local largest = SIZE_TIERS[#SIZE_TIERS]
    bubble:SetSize(largest[1], largest[2])
    return shrinkToFitHeight(teaser, largest[1] - 16, largest[2] - 16)
end

local function extractTldr(text)
    local lastLine = text:match("\n([^\n]*)%s*$")
    if not lastLine then return nil end
    local tldr = lastLine:match("^%s*[Tt][Ll];?[Dd][Rr]:%s*(.-)%s*$")
    if tldr and tldr ~= "" then return tldr end
    return nil
end

-- the bubble's own hold duration was computed purely from the
-- DISPLAYED teaser's length - which can be far shorter than the full reply AI Voice actually
-- narrates (either MAX_CHARS-truncated, or ONLY a trailing TL;DR line when `extractTldr` finds
-- one, per this project's own TL;DR convention for long replies). A longer reply's bubble
-- routinely faded out mid-sentence while voice was still talking. `VOICE_CHARS_PER_SEC` is a
-- conservative estimate of natural English speech, not a measured Kokoro rate - the addon has no
-- way to know the real synthesized audio's actual duration, since that's bridge-side-only data
-- never sent back over the wire (see voice.js) - holding a little too long occasionally beats
-- fading early on most long replies.
local VOICE_CHARS_PER_SEC = 13
local function estimatedVoiceSeconds(fullText)
    if not db().aiVoiceEnabled then return 0 end -- nothing being narrated, don't extend the hold
    return #fullText / VOICE_CHARS_PER_SEC
end

local function showBubble(text, hold)
    if not bubble then return end
    applyBubbleColors()
    applyBubbleFontSize()
    local teaser = extractTldr(text) or text
    if #teaser > MAX_CHARS then
        local cut = teaser:sub(1, MAX_CHARS):find(" [^ ]*$") or MAX_CHARS
        teaser = teaser:sub(1, cut - 1) .. "…"
    end
    teaser = pickSizeTier(teaser)
    typingText, typingStart, typingDone = teaser, GetTime(), false
    bubbleText:SetText("")
    bubble:SetAlpha(1); bubble:Show()
    local typeTime = #teaser / TYPE_CHARS_PER_SEC
    -- `text` here is the ORIGINAL full reply (before any TL;DR/MAX_CHARS teaser-shortening above)
    -- - exactly what AI Voice actually narrates, so the estimate matches what's really being said.
    local voiceSec = estimatedVoiceSeconds(text)
    hideAt = unlocked and 0 or (GetTime() + math.max(typeTime + hold, voiceSec) + FADE)
end

-- Defensive strip for any Markdown that slips through (a web-search-grounded reply is the most
-- likely source once this build gains web-aware features) - WoW's chat window and speech bubble
-- render nothing but literal characters.
local function stripMarkdown(text)
    if type(text) ~= "string" then return text end
    text = text:gsub("%[([^%]\n]-)%]%(%S-%)", "%1")
    text = text:gsub("%*%*([^*\n]-)%*%*", "%1"):gsub("__([^_\n]-)__", "%1")
    text = text:gsub("%*([^*\n]-)%*", "%1"):gsub("_([^_\n]-)_", "%1")
    text = text:gsub("`([^`\n]-)`", "%1")
    text = text:gsub("\n[%-%*] ", "\n"):gsub("^[%-%*] ", "")
    return text
end

local quietUntil = 0

local function showToast(title, body)
    if GetTime() < quietUntil then return end
    -- Toasts are not also routed through Blizzard's UIErrorsFrame (the big yellow "can't do that
    -- yet"-style system error banner) - showBubble below already shows every toast in Sophie's
    -- own speech bubble, so a UIErrorsFrame copy would just be redundant and visually jarring.
    showBubble(body, TOAST_HOLD)
    if db().toastChat then print("|cff66ccffSophie:|r " .. ((title .. ": " .. body):gsub("^Sophie: ", ""))) end
end
ns.ShowToast = showToast

-- The reply pipeline: every [[SOPHIE_X ...]] marker extractor gets a slot here, pre-wired but
-- safely no-op (type-checked) until each feature file that defines it is actually ported. This
-- mirrors the original build's own WITCHCRAFT_REPLY handler structure exactly, so porting a new
-- marker feature later never means touching this function again - it already has a slot.
local function showReply(text)
    text = stripMarkdown(text)
    if type(text) ~= "string" or text == "" then
        return
    end

    if type(ns.ExtractWaypointMarker) == "function" then
        local clean, waypoint = ns.SafeCall("directionArrow", ns.ExtractWaypointMarker, text, text)
        if waypoint and type(ns.StartDirectionTracking) == "function" then
            ns.StartDirectionTracking(waypoint.mapId, waypoint.x, waypoint.y, waypoint.label)
        end
        text = clean
    end
    if type(ns.ExtractActionMarker) == "function" then
        local clean, actionName = ns.SafeCall("naturalLanguageCommand", ns.ExtractActionMarker, text, text)
        if actionName and type(ns.RunSophieAction) == "function" then ns.RunSophieAction(actionName) end
        text = clean
    end
    if type(ns.ExtractMacroMarker) == "function" then
        local clean, macros = ns.SafeCall("companionMacro", ns.ExtractMacroMarker, text, text)
        if type(macros) == "table" and type(ns.CreateSophieMacro) == "function" then
            for _, macro in ipairs(macros) do ns.CreateSophieMacro(macro) end
        end
        text = clean
    end
    if type(ns.ExtractBindMarkers) == "function" then
        local clean, binds = ns.SafeCall("keybindAdvisor", ns.ExtractBindMarkers, text, text)
        if type(binds) == "table" and type(ns.ApplySophieBind) == "function" then
            for _, bind in ipairs(binds) do ns.ApplySophieBind(bind) end
        end
        text = clean
    end
    if type(ns.ExtractPetNameMarker) == "function" then
        local clean, petName = ns.SafeCall("petNameAdvisor", ns.ExtractPetNameMarker, text, text)
        if petName and type(ns.ApplySophiePetName) == "function" then ns.ApplySophiePetName(petName) end
        text = clean
    end
    if type(ns.ExtractItemLinkMarkers) == "function" then
        text = ns.SafeCall("itemLinkMarker", ns.ExtractItemLinkMarkers, text, text)
    end
    if type(ns.ExtractEmoteMarker) == "function" then
        local clean, emote = ns.SafeCall("roleplayEmoteWriter", ns.ExtractEmoteMarker, text, text)
        if emote and type(ns.StageSophieEmote) == "function" then ns.StageSophieEmote(emote) end
        text = clean
    end
    if type(ns.ExtractTriviaMarker) == "function" then
        text = ns.SafeCall("loreTriviaGame", ns.ExtractTriviaMarker, text, text)
    end
    if type(ns.ExtractSpotifyShareMarker) == "function" then
        local clean, shareName = ns.SafeCall("spotifyControl", ns.ExtractSpotifyShareMarker, text, text)
        if shareName and type(ns.SendSpotifyShare) == "function" then ns.SendSpotifyShare(shareName, clean) end
        text = clean
    end


    if text ~= "" then ns.LastReplyText = text end
    if text ~= "" then
        -- Real bug, seen live: "Also show notices in chat" was unchecked, several /reloads were
        -- done, and replies still kept printing to chat. Root cause: this print was never gated by
        -- db().toastChat at all - that setting only ever gated showToast()'s own print above, and
        -- showReply (this function) is the ENTIRELY SEPARATE path every normal/ambient AI reply
        -- goes through (manual /sophie asks, idle CompanionChat banter, etc. - see Sophie_ShowReply
        -- below). No amount of reloading could have fixed it since the code itself never checked
        -- the setting here.
        if db().toastChat then
            print("|cff66ccffSophie:|r " .. text)
        end
        if type(ns.AppendConsoleHistory) == "function" then ns.AppendConsoleHistory("sophie", text) end
        showBubble(text, HOLD)
    end
end
ns.ShowSophieReply = showReply

-- Hooked up here (rather than left as a separate callback registration) since this build has no
-- external bridge object to register a callback ON - Core.lua calls this global directly once a
-- reply is fully assembled. This intentionally REPLACES the placeholder Sophie_ShowReply the
-- old minimal UI base defined - that placeholder's job (plain fixed-size bubble) is fully
-- superseded by the real bubble this file builds.
function Sophie_ShowReply(text)
    showReply(text)
end

SLASH_SOPHIESTATUS1 = "/sophiestatus"
SlashCmdList.SOPHIESTATUS = function()
    print("|cff66ccffSophie status:|r")
    if type(ns.StatusProviders) ~= "table" or #ns.StatusProviders == 0 then
        print("  (no status providers registered)")
        return
    end
    for _, provider in ipairs(ns.StatusProviders) do
        local ok, line = pcall(provider)
        if ok and type(line) == "string" then
            print("  " .. line)
        else
            print("  (a status provider errored: " .. tostring(line) .. ")")
        end
    end
end

SLASH_SOPHIEQUIET1 = "/sophiequiet"
SlashCmdList.SOPHIEQUIET = function(input)
    local minutes = tonumber((input or ""):match("%d+"))
    if not minutes or minutes <= 0 then
        if quietUntil > GetTime() then
            quietUntil = 0
            print("|cff66ccffSophie:|r Quiet mode cancelled.")
        else
            print("|cff66ccffSophie:|r Usage: /sophiequiet <minutes>. Doesn't block anything "
                .. "you ask her directly - only unprompted notices.")
        end
        return
    end
    quietUntil = GetTime() + minutes * 60
    print(string.format("|cff66ccffSophie:|r Quiet mode: no proactive notices for %d minute%s.",
        minutes, minutes == 1 and "" or "s"))
end

-- Per-feature checkbox list, added once the feature-file port batches were done (ns.FEATURES now
-- has ~85 real entries, one per ported file that actually checks ns.FeatureEnabled). One
-- subcategory, grouped under a plain text header per category rather than the original build's
-- full separate-tab-per-category system (ns.FEATURE_GROUPS/TABS/hivemind-ideas machinery) - that
-- extra structure doesn't exist on this build and isn't needed to reach the same real goal: every
-- feature individually toggleable. Entries marked `hidden` (background/internal features with no
-- player-facing command worth surfacing) are skipped, same convention the original build used.
local function registerFeatureSettings(parentCategory)
    local settings = _G.Settings
    if type(settings) ~= "table" or type(ns.FEATURES) ~= "table" then return end
    if type(settings.RegisterVerticalLayoutSubcategory) ~= "function" then return end
    local category, layout = settings.RegisterVerticalLayoutSubcategory(parentCategory, "Features")
    if not category then return end
    local canCheckbox = type(settings.RegisterAddOnSetting) == "function" and type(settings.CreateCheckbox) == "function"
    if not canCheckbox then return end
    local varType = (settings.VarType and settings.VarType.Boolean) or "boolean"
    local header = _G.CreateSettingsListSectionHeaderInitializer

    local raw = _G.SophieDB
    if type(raw) ~= "table" then return end
    raw.features = type(raw.features) == "table" and raw.features or {}

    -- Grouped by category, in first-seen order, so related toggles sit together under one header
    -- rather than in whatever order they happen to appear in ns.FEATURES.
    local categoryOrder, byCategory = {}, {}
    for _, feature in ipairs(ns.FEATURES) do
        if not feature.hidden then
            if not byCategory[feature.category] then
                categoryOrder[#categoryOrder + 1] = feature.category
                byCategory[feature.category] = {}
            end
            table.insert(byCategory[feature.category], feature)
        end
    end

    for _, categoryName in ipairs(categoryOrder) do
        if layout and layout.AddInitializer and header then
            layout:AddInitializer(header(categoryName))
        end
        for _, feature in ipairs(byCategory[categoryName]) do
            if raw.features[feature.key] == nil then
                raw.features[feature.key] = not feature.defaultOff
            end
            local variableKey = "SophieFeature_" .. feature.key
            local label = feature.command and (feature.label .. " (" .. feature.command .. ")") or feature.label
            local setting = settings.RegisterAddOnSetting(category, variableKey, feature.key,
                raw.features, varType, label, true)
            settings.CreateCheckbox(category, setting, label)
        end
    end
end

-- Minimal real options panel - checkboxes for what's built directly in this file, plus the
-- per-feature list and QoL toggles folded in as subcategories below.
local function registerSettings()
    local settings = _G.Settings
    if type(settings) ~= "table" or type(settings.RegisterVerticalLayoutCategory) ~= "function" then return end
    local category = settings.RegisterVerticalLayoutCategory("Sophie")
    local canCheckbox = type(settings.RegisterAddOnSetting) == "function" and type(settings.CreateCheckbox) == "function"
    local varType = (settings.VarType and settings.VarType.Boolean) or "boolean"
    if canCheckbox then
        local toastSetting = settings.RegisterAddOnSetting(category, "SophieToastChat", "toastChat", db(),
            varType, "Also show notices in chat", false)
        settings.CreateCheckbox(category, toastSetting,
            "Proactive notices always show in the speech bubble. Enable this to also print them in chat.")

        local darkSetting = settings.RegisterAddOnSetting(category, "SophieDarkMode", "darkMode", db(),
            varType, "Dark mode speech bubble", false)
        settings.CreateCheckbox(category, darkSetting, "Dark background with light text instead of white/black.")

        local largeSetting = settings.RegisterAddOnSetting(category, "SophieLargeText", "largeText", db(),
            varType, "Huge speech bubble text", false)
        settings.CreateCheckbox(category, largeSetting, "Bigger than the default bubble text size.")

        -- AI Voice (bridge/src/voice.js) - off by default. The bridge reads this flag straight off
        -- this SavedVariables file on every reply, so flipping it takes effect on the very next
        -- reply, not just after a reload. Plays through the PC's own speakers via PowerShell, NOT
        -- through WoW's sound engine (dead on this server - see voice.js's header), so there is no
        -- in-game volume slider to tie this to.
        local voiceSetting = settings.RegisterAddOnSetting(category, "SophieAIVoice", "aiVoiceEnabled", db(),
            varType, "AI Voice (experimental)", false)
        settings.CreateCheckbox(category, voiceSetting,
            "Reads Sophie's replies aloud in a synthesized voice, through your PC's own speakers "
            .. "(not WoW's in-game sound - that's sandboxed on this server). Adds a 10-40s delay "
            .. "per reply the first time the voice model loads; faster after that.")

        -- "Pause Spotify while Sophie speaks" (bridge/src/voice.js) - off by default. Same
        -- read-straight-off-SavedVariables convention as aiVoiceEnabled above, so flipping it
        -- takes effect on the very next reply. Uses the same blind media-key toggle
        -- `/sophiespotify` already uses (the real Spotify Web API was tried and removed - see
        -- SpotifyControl.lua's header), so this can't verify Spotify's actual play/pause state -
        -- documented honestly in the checkbox's own tooltip rather than overclaiming.
        local duckSetting = settings.RegisterAddOnSetting(category, "SophieDuckSpotify", "duckSpotifyOnVoice", db(),
            varType, "Pause Spotify while Sophie speaks", false)
        settings.CreateCheckbox(category, duckSetting,
            "Pauses the desktop Spotify app's music while a voice line plays, resumes it after. "
            .. "Uses the same best-effort media-key control as /sophiespotify, so if Spotify "
            .. "was already paused on its own right when a line starts, this may resume it "
            .. "afterward even though you didn't ask it to play.")

        -- Sub-option under the above: her unprompted ambient remarks (CompanionChat.lua etc)
        -- shouldn't interrupt music as often as a real question does. Independent of the main
        -- checkbox so it has no effect unless that one is also on.
        local duckQuestionsOnlySetting = settings.RegisterAddOnSetting(category, "SophieDuckQuestionsOnly",
            "duckSpotifyOnlyForQuestions", db(), varType, "...but only for questions I ask, not her random comments", false)
        settings.CreateCheckbox(category, duckQuestionsOnlySetting,
            "Only pauses Spotify for a line that answers something you actually asked - her "
            .. "unprompted remarks (zone comments, bag-full nudges, etc) won't pause your music. "
            .. "Has no effect unless the checkbox above is also on.")

        -- Companion sprite style (CompanionSprite.lua) - this checkbox opts INTO the older 32x32
        -- set; the newer 48x48 set is the default (false/unset).
        local spriteSetting = settings.RegisterAddOnSetting(category, "SophieOldSpriteStyle", "useOldSpriteStyle", db(),
            varType, "Classic companion portrait (32x32)", false)
        settings.CreateCheckbox(category, spriteSetting,
            "Use the earlier 32x32 portrait style instead of the current 48x48 one.")

    end

    -- Console.lua's own console (open via "open console") defaults to a hand-drawn black/white
    -- pixel-terminal look; this offers two alternate skins instead (same frame layout in all
    -- three - see Console.lua's consoleStyleName note for why only the visual skin changes):
    -- Blizzard's own standard templates, or a thin white outline over a transparent background
    -- with a real bundled monospace font. A single dropdown rather than separate checkboxes,
    -- since the skins are mutually exclusive. Applies the next time the console is opened, same
    -- live-apply convenience as every checkbox above - no /reload needed.
    --
    -- A "black" transparent variant was tried and dropped: a black outline/text over a
    -- transparent background is nearly invisible against most of this game's own environments.
    -- Not offered here.
    local canDropdown = type(settings.RegisterAddOnSetting) == "function" and type(settings.CreateDropdown) == "function"
        and type(settings.CreateControlTextContainer) == "function"
    if canDropdown then
        local stringVarType = (settings.VarType and settings.VarType.String) or "string"
        local raw = db()
        if raw.consoleStyle == "black" then
            -- Clears the now-removed "black" variant for anyone who saved it during the one day
            -- it existed, rather than leaving an option selected the dropdown no longer offers.
            raw.consoleStyle = "pixel"
        elseif type(raw.consoleStyle) ~= "string" then
            -- Migrates the earlier two-checkbox version's boolean (SophieConsoleBlizzardStyle)
            -- so an existing choice is never silently reverted back to "pixel".
            raw.consoleStyle = (raw.consoleBlizzardStyle == true) and "blizzard" or "pixel"
        end
        local consoleStyleSetting = settings.RegisterAddOnSetting(category, "SophieConsoleStyle",
            "consoleStyle", raw, stringVarType, "Console style", "pixel")
        local function consoleStyleOptions()
            local container = settings.CreateControlTextContainer()
            container:Add("pixel", "Pixel terminal (default)")
            container:Add("blizzard", "Blizzard UI")
            container:Add("white", "White / transparent (geotag style)")
            return container:GetData()
        end
        settings.CreateDropdown(category, consoleStyleSetting, consoleStyleOptions,
            "Sophie's console look: the default black/white pixel-terminal style, Blizzard's own "
            .. "standard panel/button look, or a thin white outline over a transparent background "
            .. "with a real monospace font (matching a geotag-style photo overlay). Takes effect "
            .. "next time you open the console.")

        -- A 100%-full bright green threat bar can read as too loud/flashy, so a quieter style is
        -- offered too. Same dropdown convention as the console style above. Applies live, no
        -- /reload (ThreatMeter.lua's own update() rebuilds the bar under the new style the next
        -- time it ticks).
        if raw.threatMeterStyle == "color" then raw.threatMeterStyle = "black" end
        local threatStyleSetting = settings.RegisterAddOnSetting(category, "SophieThreatMeterStyle",
            "threatMeterStyle", raw, stringVarType, "Threat meter style", "black")
        local function threatStyleOptions()
            local container = settings.CreateControlTextContainer()
            container:Add("black", "Black bar, colored text (default)")
            container:Add("blizzard", "Blizzard UI")
            return container:GetData()
        end
        settings.CreateDropdown(category, threatStyleSetting, threatStyleOptions,
            "The threat meter bar's look: a neutral dark/black bar with the status color on the "
            .. "text instead (quieter at a glance), or Blizzard's own real status-bar texture and "
            .. "panel look.")

        -- Same mutually-exclusive-dropdown convention as the two above.
        local threatModeSetting = settings.RegisterAddOnSetting(category, "SophieThreatMeterMode",
            "threatMeterMode", raw, stringVarType, "Threat meter mode", "solo")
        local function threatModeOptions()
            local container = settings.CreateControlTextContainer()
            container:Add("solo", "Just you (default)")
            container:Add("group", "Top 3 + you")
            return container:GetData()
        end
        settings.CreateDropdown(category, threatModeSetting, threatModeOptions,
            "Show only your own threat on the current target (default), or a ranked list of the "
            .. "top 3 highest-threat group members plus your own row if you're not already in it.")
    end

    settings.RegisterAddOnCategory(category)
    registerFeatureSettings(category)
    if type(ns.RegisterQolSettings) == "function" then ns.RegisterQolSettings(category) end
end

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:SetScript("OnEvent", function(self, event, addonName)
    if addonName ~= "Sophie" then return end
    local raw = _G.SophieDB
    if type(raw) ~= "table" then raw = {} end
    if raw.position ~= nil and not validPosition(raw.position) then raw.position = nil end
    _G.SophieDB = raw
    if ns.AuctionScan then ns.AuctionScan.Attach(raw) end
    createBubble()
    registerSettings()
end)
