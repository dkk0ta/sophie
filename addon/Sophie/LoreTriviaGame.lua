local _, ns = ...

-- Sophie quizzes real WoW lore, keeps an informal session score. Manual only, no automatic
-- polling, so zero added backlog risk the way the automatic askers elsewhere in this addon have
-- to guard against.
--
-- Letting the model invent BOTH the question and the answer from pure recall is the same "no
-- real data behind the claim" pattern root-caused and fixed in CompanionReactions.lua/
-- QuestLoreCommentary.lua (see those files' own headers), so this instead draws from
-- `TriviaQuestions.lua`'s curated, verified Q&A bank: the model's only job each round is phrasing
-- the real question aloud and grading the player's free-text answer against the REAL answer it's
-- handed directly - it never invents either one itself.
--
-- The tricky part: grading a free-text answer needs the AI (to judge an imprecisely-worded but
-- correct answer fairly), but the NEXT thing the player types is just their answer, not a new
-- question for the normal command router to parse. Core.lua's SOPHIE handler checks
-- ns.TriviaAwaitingAnswer() before anything else (even before ns.TryLocalCommand) while a question
-- is outstanding, and routes straight to ns.SubmitTriviaAnswer(text) instead of normal dispatch -
-- so answering is just "/sophie <your answer>", no new syntax to learn.
--
-- Score-keeping uses the same embedded-marker pattern as every other AI-writes-something feature
-- here: the grading reply is asked to end with [[SOPHIE_TRIVIA result="correct"]] or
-- result="wrong", which this file extracts/strips and uses to bump the local session tally - the
-- AI judges (against the real answer, not its own recall), the client just counts. In-memory only,
-- resets on /reload, same as every other session-only counter in this addon.

local awaitingAnswer = false
local correctCount, totalCount = 0, 0
local currentAnswer -- the REAL answer for the question currently outstanding, set in SOPHIEQUIZ
local lastQuestionIndex -- avoids immediately repeating the same question twice in a row

function ns.TriviaAwaitingAnswer()
    return awaitingAnswer
end

function ns.SubmitTriviaAnswer(answerText)
    awaitingAnswer = false
    totalCount = totalCount + 1
    local realAnswer = currentAnswer
    currentAnswer = nil
    local prompt = string.format(
        "I just answered a World of Warcraft lore trivia question. My answer: \"%s\". The REAL, "
        .. "confirmed correct answer is: \"%s\" - use ONLY this as the correct answer, don't "
        .. "second-guess or override it with your own recall even if it seems off to you. Judge "
        .. "honestly whether my answer matches this real answer (partial credit for the right idea "
        .. "even if the wording/spelling is imprecise) - tell me plainly if I'm right or wrong, "
        .. "state the real correct answer either way in 1-2 sentences, then end your reply on its "
        .. "own line with exactly [[SOPHIE_TRIVIA result=\"correct\"]] or "
        .. "[[SOPHIE_TRIVIA result=\"wrong\"]] - whichever matches your judgment.", answerText, tostring(realAnswer))
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

-- Parses a trailing [[SOPHIE_TRIVIA result="X"]] marker out of a reply, bumps the local tally if
-- found, and returns the clean text. Called from UI.lua's reply pipeline alongside every other
-- marker extraction.
function ns.ExtractTriviaMarker(text)
    if type(text) ~= "string" then return text end
    local result = text:match('%[%[SOPHIE_TRIVIA result="([^"]*)"%]%]')
    if not result then return text end
    if result == "correct" then correctCount = correctCount + 1 end
    return (text:gsub('%[%[SOPHIE_TRIVIA.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

-- /sophiequiz: starts a question. /sophiequiz cancel: backs out of an outstanding question
-- without it counting against the score - same "command takes its own sub-word" shape as
-- CompanionScript.lua's /sophierun confirm|cancel, so this doesn't need a second slash command.
SLASH_SOPHIEQUIZ1 = "/sophiequiz"
SlashCmdList.SOPHIEQUIZ = function(input)
    local word = ((input or ""):match("^%s*(%S*)") or ""):lower()
    if word == "cancel" then
        awaitingAnswer = false
        print("|cff66ccffSophie:|r Okay, no worries - ask again anytime with /sophiequiz.")
        return
    end
    if not ns.FeatureEnabled("loreTriviaGame") then
        print("|cff66ccffSophie:|r Lore trivia is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    if awaitingAnswer then
        print("|cff66ccffSophie:|r I already asked you one - answer with /sophie <your answer>, or /sophiequiz cancel.")
        return
    end
    local bank = ns.TRIVIA_QUESTIONS
    if type(bank) ~= "table" or #bank == 0 then
        print("|cff66ccffSophie:|r no trivia questions loaded - TriviaQuestions.lua may be missing.")
        return
    end
    local index = math.random(#bank)
    -- Avoids repeating the same question immediately twice in a row (same spirit as the original
    -- "vary topic" instruction, now enforced locally instead of just asked of the model) - only
    -- re-rolls once, so a 1-entry bank (or bad luck) still terminates.
    if #bank > 1 and index == lastQuestionIndex then
        index = (index % #bank) + 1
    end
    lastQuestionIndex = index
    local entry = bank[index]
    currentAnswer = entry.answer
    local prompt = string.format(
        'Ask me this EXACT real World of Warcraft lore trivia question, in your own words if you '
        .. 'like but keeping the same real facts asked for - don\'t change what it\'s actually '
        .. 'asking: "%s". Don\'t reveal the answer yet. Keep it to 1-2 sentences, short enough for '
        .. 'a small speech bubble.', entry.question)
    local ok, reason = ns.Ask(prompt)
    if ok then
        awaitingAnswer = true
    else
        currentAnswer = nil
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Lore trivia: %s | score this session: %d/%d | awaiting answer: %s",
            tostring(ns.FeatureEnabled("loreTriviaGame")), correctCount, totalCount, tostring(awaitingAnswer))
    end)
end
