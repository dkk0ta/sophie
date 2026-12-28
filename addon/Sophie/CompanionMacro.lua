local _, ns = ...

-- "Especially AI written Macro is an insane idea!" - /sophiemacro <what you want> asks the AI
-- to write REAL WoW macro syntax and actually creates it (CreateMacro/EditMacro), not just prints
-- suggested text. Genuine code generation grounded in a specific, well-defined output format,
-- something no static addon could adapt to an arbitrary request.
--
-- Same embedded-marker extraction pattern as waypoints/actions:
-- [[SOPHIE_MACRO name="X"]]...body...[[/SOPHIE_MACRO]]
-- Icon is deliberately NOT taken from the AI - always a fixed generic icon (134400,
-- INV_Misc_QuestionMark, Blizzard's own "no icon chosen" default) to avoid needing to validate an
-- arbitrary icon reference. Name truncated to 16 characters and body to 255 (classic macro
-- limits) if the AI's answer runs long, with an honest warning if truncated rather than silently
-- cutting functionality.
--
-- Only CREATES the macro - never executes it. The player still has to manually use/bind it
-- afterward; nothing here runs automatically or without the player explicitly asking for this
-- exact thing by name.
--
-- An undo for the single most recent macro this created/overwrote, and a distinct heads-up when
-- the body contains /run, /script or /click - those execute arbitrary code rather than just
-- pressing a button, so they get called out separately from an ordinary cast macro.
-- /sophiemacro undo only ever reverts the LAST one touched, not a whole set from one reply
-- with several markers - an honest, narrow scope rather than a fake "full history."

local MACRO_ICON = 134400
local MAX_NAME_LENGTH = 16
local MAX_BODY_LENGTH = 255

-- Without real grounding, the AI has no reliable way to know the "!" prefix trick for a macro
-- that casts a channeled spell (e.g. Mind Flay) without cancelling it on a second click - a
-- long-standing, well-documented WoW macro convention, but general knowledge rather than
-- something readable from any live client API (it isn't server state). There's no "read macro
-- syntax" equivalent to SpellTooltipReader.lua's live-tooltip data for spell MECHANICS questions,
-- so the fix here is a different shape: a small, hand-curated reference spliced into the prompt
-- every time, the same grounding-travels-with-the-prompt pattern as the talent/spell readers,
-- just static text instead of a live tooltip scan.
--
-- SOURCING, read honestly: checked warcraft.wiki.gg/wiki/Macro_conditionals directly rather than
-- trusting memory. That page does NOT document "!" at all (it's a separate, older,
-- informally-documented convention, confirmed via an independent source). The bracket
-- conditionals below ARE on that wiki page, but the page is clearly retail-oriented and dates
-- several of its OWN entries to specific post-vanilla patches (talent: WoD 6.0.2, @cursor:
-- Legion 7.1.0, pvpcombat: Legion 7.3.0, known: Dragonflight 10.0.2, advflyable: Dragonflight
-- 10.0.7, house: The War Within 11.2.7) - deliberately EXCLUDED below, since suggesting
-- retail-only syntax on this vanilla-era server would just trade one hallucination for another.
-- Only conditionals with no such post-vanilla dating on that page are included, plus "!" from
-- the separate confirmed source. Revisit if a real in-game test ever shows one of these doesn't
-- actually work on this server's client.
local MACRO_SYNTAX_REFERENCE =
    'Real macro syntax, use these when relevant: a "!" right before a spell name (e.g. '
    .. '"/cast !Mind Flay") makes it NOT cancel an already-active cast/channel of that same spell '
    .. 'if the macro is used again - use this whenever asked for a version that "won\'t cancel" '
    .. "or \"won't interrupt\" a channeled spell like Mind Flay, Drain Soul, etc. Real bracket "
    .. "conditionals: [mod:shift] / [mod:ctrl] / [mod:alt] (a modifier key is held), "
    .. "[@target] / [@focus] / [@mouseover] / [@player] / [@pet] (who the command targets), "
    .. "[harm] / [help] (target can be attacked / helped), [combat] / [nocombat], [stealth], "
    .. "[mounted], [channeling] / [channeling:SpellName], [exists] / [noexists], [dead] / [nodead], "
    .. '[party] / [raid]. Example: "/cast [@mouseover,harm][harm] Fireball; [@mouseover,help][help] '
    .. 'Flash Heal". Do NOT use newer conditionals like [talent], [@cursor], [pvpcombat], [known], '
    .. '[advflyable], or [house] - those are retail-only and will not work on this vanilla-era server.'

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Macro", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function db()
    local store = ns.CharacterStore()
    return type(store) == "table" and store or nil
end

-- Records what was there before (or that nothing was), overwriting any earlier undo record -
-- deliberately a single slot, not a stack: see the file header note on scope.
local function captureUndo(name)
    local store = db()
    if not store then return end
    local okIndex, existingIndex = pcall(GetMacroIndexByName, name)
    if okIndex and type(existingIndex) == "number" and existingIndex > 0 then
        local okInfo, oldName, oldIcon, oldBody = pcall(GetMacroInfo, existingIndex)
        if okInfo and oldName then
            store.macroUndo = { name = name, existed = true, body = oldBody, icon = oldIcon }
            return
        end
    end
    store.macroUndo = { name = name, existed = false }
end

local function hasCodeRisk(body)
    local lower = body:lower()
    return lower:find("/run", 1, true) ~= nil or lower:find("/script", 1, true) ~= nil
        or lower:find("/click", 1, true) ~= nil
end

local function undoLastMacro()
    local store = db()
    local undo = store and store.macroUndo
    if type(undo) ~= "table" or type(undo.name) ~= "string" then
        say("Nothing to undo.")
        return
    end
    local okIndex, existingIndex = pcall(GetMacroIndexByName, undo.name)
    if not (okIndex and type(existingIndex) == "number" and existingIndex > 0) then
        say("Can't undo - \"" .. undo.name .. "\" isn't there anymore.")
        store.macroUndo = nil
        return
    end
    if undo.existed and type(undo.body) == "string" then
        local ok = pcall(EditMacro, existingIndex, undo.name, undo.icon or MACRO_ICON, undo.body)
        say(ok and ("Restored \"" .. undo.name .. "\" to what it was before.")
            or ("Couldn't restore \"" .. undo.name .. "\"."))
    else
        local ok = pcall(DeleteMacro, existingIndex)
        say(ok and ("Removed \"" .. undo.name .. "\" - it didn't exist before Sophie made it.")
            or ("Couldn't remove \"" .. undo.name .. "\"."))
    end
    store.macroUndo = nil
end

-- "Macro sets, not just one macro" - a reply can carry SEVERAL
-- [[SOPHIE_MACRO]]...[[/SOPHIE_MACRO]] blocks (e.g. "give me a full burst/utility kit for my
-- spec"), each creating its own macro. Parses the reply, returning clean display text plus a LIST
-- of { name, body } tables (empty list if none found). Exposed on ns so UI.lua's reply pipeline
-- can call it.
function ns.ExtractMacroMarker(text)
    if type(text) ~= "string" then return text, {} end
    local macros = {}
    for name, body in text:gmatch('%[%[SOPHIE_MACRO name="([^"]*)"%]%](.-)%[%[/SOPHIE_MACRO%]%]') do
        macros[#macros + 1] = { name = name, body = body:gsub('^%s+', ''):gsub('%s+$', '') }
    end
    if #macros == 0 then return text, {} end
    local clean = text:gsub('%[%[SOPHIE_MACRO.-%[%[/SOPHIE_MACRO%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, macros
end

-- Called from UI.lua's reply pipeline for EACH macro marker found in a reply.
function ns.CreateSophieMacro(macro)
    if type(macro) ~= "table" or type(macro.name) ~= "string" or type(macro.body) ~= "string" then return end
    if macro.name == "" or macro.body == "" then return end
    if type(GetMacroIndexByName) ~= "function" or type(CreateMacro) ~= "function" then
        say("Can't create macros on this client - the macro API isn't available.")
        return
    end
    local name = macro.name:sub(1, MAX_NAME_LENGTH)
    local body, truncated = macro.body, false
    if #body > MAX_BODY_LENGTH then body = body:sub(1, MAX_BODY_LENGTH); truncated = true end

    captureUndo(name)

    local okIndex, existingIndex = pcall(GetMacroIndexByName, name)
    local ok, result
    if okIndex and type(existingIndex) == "number" and existingIndex > 0 then
        ok, result = pcall(EditMacro, existingIndex, name, MACRO_ICON, body)
    else
        -- The 4th CreateMacro arg (perCharacter) must be `1`, not nil - `nil` creates a GENERAL
        -- (account-wide) macro; `1` is the real value WoW's API expects for "this character only".
        ok, result = pcall(CreateMacro, name, MACRO_ICON, body, 1)
    end
    if ok and result then
        say(string.format("Made the macro \"%s\" - drag it from the macro window (Esc > Macros) onto your bars.%s "
            .. "/sophiemacro undo reverts this.",
            name, truncated and " (shortened to fit the 255-character macro limit)" or ""))
        if hasCodeRisk(body) then
            say(string.format(
                "Heads up: \"%s\" uses /run, /script or /click - that runs real code, not just a game action. "
                .. "Read it in the macro window before you use it.", name))
        end
    else
        say("Couldn't create \"" .. name .. "\" - you might be at the macro limit, or the name collides with a protected one.")
    end
end

local function requestMacro(input)
    if not ns.FeatureEnabled("companionMacro") then return end
    local request = (input or ""):match("^%s*(.-)%s*$")
    if request:lower() == "undo" then
        undoLastMacro()
        return
    end
    if request == "" then
        print("|cff66ccffSophie:|r usage: /sophiemacro <describe what you want it to do>, or /sophiemacro undo")
        return
    end
    -- Kept concise rather than embedding real line breaks in the OUTGOING text - this build's
    -- pixel-grid transport has no confirmed restriction on control characters the way the original
    -- bridge's outbound validation did, but a shorter prompt still transmits in fewer chunks, so
    -- the format instructions stay in prose rather than literal newlines regardless. The AI's
    -- REPLY is free to contain real newlines in the macro body.
    local prompt = string.format(
        'Write a WoW macro for: "%s". %s Reply with ONLY: [[SOPHIE_MACRO name="ShortName"]] on its '
        .. 'own line, then the body (one slash command per line), then [[/SOPHIE_MACRO]] on its '
        .. 'own line. Name <=16 chars, body <=255 chars. For several macros (a full kit), repeat '
        .. 'the whole block once per macro with its own name. Only real WoW slash commands - if '
        .. 'impossible as a macro, say so in plain text instead.', request, MACRO_SYNTAX_REFERENCE)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEMACRO1 = "/sophiemacro"
SlashCmdList.SOPHIEMACRO = function(input) pcall(requestMacro, input) end
