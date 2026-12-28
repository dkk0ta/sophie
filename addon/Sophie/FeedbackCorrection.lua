local _, ns = ...

-- Gives the player an explicit, reliable signal: say "good tip"/"bad tip" (or similar) right
-- after a reply and it's logged as a real, unambiguous correction.
--
-- Deliberately asymmetric in AI cost: "good" feedback is pure positive reinforcement,
-- acknowledged instantly and locally (no AI turn needed). "bad" feedback DOES spend a real AI
-- turn, asking the model to produce a brief acknowledgment scoped to just this one reply. The
-- qwen3:8b model backing this build has no persistent memory or file access, so the correction
-- is not actually recorded anywhere beyond this one acknowledgment.

local goodCount, badCount = 0, 0

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Feedback", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

function ns.LogFeedback(polarity)
    if not ns.FeatureEnabled("feedbackCorrection") then return end
    local lastReply = type(ns.LastReplyText) == "string" and ns.LastReplyText ~= "" and ns.LastReplyText or nil
    if polarity == "good" then
        goodCount = goodCount + 1
        say(lastReply and "Glad that helped!" or "Thanks!")
        return
    end
    badCount = badCount + 1
    if not lastReply then
        say("Noted - though I'm not sure which reply you mean, nothing recent to point at.")
        return
    end
    -- Explicitly scoped to THIS reply only (not a lasting style change) - the original build found
    -- live that an unscoped brevity instruction bled into later, unrelated answers for the rest of
    -- a persistent session. Also kept well under this transport's prompt-size headroom by clipping
    -- the flagged reply itself.
    local flagged = lastReply
    if #flagged > 200 then flagged = flagged:sub(1, 200) end
    local prompt = string.format(
        'I just flagged your last reply as wrong/unhelpful: "%s". Give me a brief one-line '
        .. "acknowledgment for THIS reply only, not a restatement - don't carry this tone into "
        .. "anything after.", flagged)
    local ok = ns.Ask(prompt)
    if not ok then
        say("Noted - couldn't reach the model to acknowledge it though.")
    end
end

ns.GoodFeedbackThisSession = function() return goodCount end
ns.BadFeedbackThisSession = function() return badCount end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Feedback correction: %s | good: %d | bad: %d",
            tostring(ns.FeatureEnabled("feedbackCorrection")), goodCount, badCount)
    end)
end

SlashCmdList.SOPHIEFEEDBACKDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (feedback debug):|r feature=%s good=%d bad=%d lastReplyKnown=%s",
        tostring(ns.FeatureEnabled("feedbackCorrection")), goodCount, badCount,
        tostring(type(ns.LastReplyText) == "string" and ns.LastReplyText ~= "")))
end
