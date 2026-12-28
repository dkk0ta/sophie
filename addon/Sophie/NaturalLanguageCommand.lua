local _, ns = ...

-- "Too many commands to remember" - every dedicated advisor command becomes optional muscle
-- memory instead of something that has to be learned: /sophie tries ns.TryLocalCommand(question)
-- FIRST, and only falls through to a normal AI ask if nothing local matched - so there is exactly
-- ONE command to remember for everyday use.
--
-- Deliberately a fast LOCAL keyword match, not an AI round-trip - every action here already has a
-- dedicated, instant slash command; round-tripping through the live AI just to figure out "run
-- /sophierecap" would add latency for something that should be instant. Genuinely ambiguous
-- phrasing that doesn't match anything here still reaches the AI completely normally, as an
-- ordinary question - the AI can also reply with a [[SOPHIE_ACTION name="X"]] marker if a question
-- clearly wants one of these actions, so coverage doesn't stop at this keyword list, it just isn't
-- instant for the cases this list doesn't catch.
--
-- Deliberately only informational/reversible actions are dispatchable this way - nothing that
-- changes game state (selling, repairing, accepting/abandoning anything) is triggered from a
-- parsed sentence.
--
-- Every SlashCmdList reference below is this build's own SOPHIE-prefixed command name, not the
-- original build's bare name - most of these commands aren't ported yet, and that's fine: every
-- call site already guards with `if SlashCmdList.X then` or `type(ns.X) == "function"`, so an
-- unported feature's entry here safely no-ops until that feature's own file lands, instead of
-- erroring.

local ACTIONS = {
    -- RECAP is checked before PVP_SUMMARY/FIGHT_RECAP and its own patterns ("recap", "summary")
    -- are plain substrings of theirs ("fight recap", "pvp summary") - meaning those two actions'
    -- own dedicated patterns could never actually fire without this exclude, same guard shape as
    -- PVE_NEMESIS/TRAINER_CHECK below.
    { name = "RECAP", patterns = { "recap", "summary", "summarize", "how's my session", "how is my session" },
      exclude = { "pvp", "fight" },
      run = function() if SlashCmdList.SOPHIERECAP then SlashCmdList.SOPHIERECAP() end end },
    { name = "STATUS", patterns = { "status", "feature overview", "what's working", "what is working" },
      run = function() if SlashCmdList.SOPHIESTATUS then SlashCmdList.SOPHIESTATUS() end end },
    -- Only touches keys ErrorCapture.lua itself disabled (see ns.ReenableAutoDisabledFeatures),
    -- never a feature the player deliberately turned off in Options.
    { name = "REENABLE_SELFHEAL", patterns = { "turn self-heal features back on", "re-enable everything self-heal turned off",
        "turn back on what self-heal disabled", "re-enable disabled features", "turn my disabled features back on",
        "turn the broken features back on" },
      run = function() if type(ns.ReenableAutoDisabledFeatures) == "function" then ns.ReenableAutoDisabledFeatures() end end },
    { name = "MOOD", patterns = { "mood", "how am i doing", "vibe", "feeling" },
      run = function() if SlashCmdList.SOPHIEMOOD then SlashCmdList.SOPHIEMOOD() end end },
    { name = "JUNK", patterns = { "junk", "vendor trash", "gray item", "grey item" },
      run = function() if SlashCmdList.SOPHIEJUNK then SlashCmdList.SOPHIEJUNK() end end },
    -- Widened with the natural insertions ("pvp"/"player"/"today") a plain substring match can't
    -- infer on its own - "how many pvp kills did I do today" doesn't literally contain "my kills".
    { name = "KILLS", patterns = { "my kills", "how many kills", "how many pvp kills", "how many player kills",
        "pvp kills today", "kills today", "kill count", "killing blows", "honorable kills" },
      run = function() if SlashCmdList.SOPHIEKILLS then SlashCmdList.SOPHIEKILLS() end end },
    { name = "ADVICE", patterns = { "what should i do", "what next", "what now" },
      run = function() if SlashCmdList.SOPHIEADVICE then SlashCmdList.SOPHIEADVICE() end end },
    -- without this, "what dungeon should I do" fell through to
    -- the AI as a plain free-text question with no real level data grounding it - confirmed
    -- live, the model recommended a level-24-32 dungeon to a level-48 character. Never collides
    -- with ADVICE's own "what should i do" pattern above - "what DUNGEON should i do" isn't a
    -- contiguous substring match for it ("dungeon" sits between "what" and "should").
    { name = "DUNGEON_RECOMMENDATION", patterns = { "what dungeon should i do", "which dungeon should i do",
        "what dungeon should i run", "which dungeon should i run", "what dungeon for my level",
        "suggest a dungeon", "recommend a dungeon", "what dungeon can i do" },
      run = function() if type(ns.RecommendDungeonForLevel) == "function" then ns.RecommendDungeonForLevel() end end },
    { name = "CANCEL_WAYPOINT", patterns = { "cancel the waypoint", "stop tracking", "stop the arrow", "stop the waypoint",
        "cancel waypoint", "remove the waypoint", "clear the waypoint", "clear waypoint" },
      run = function() if SlashCmdList.SOPHIECANCEL then SlashCmdList.SOPHIECANCEL() end end },
    { name = "GEAR", patterns = { "empty gear slot", "gear gap", "any empty slot" },
      run = function() if SlashCmdList.SOPHIEGEAR then SlashCmdList.SOPHIEGEAR() end end },
    { name = "CRAFT", patterns = { "what should i craft", "profession advice", "crafting advice", "what should i make", "what can i craft" },
      run = function() if SlashCmdList.SOPHIECRAFT then SlashCmdList.SOPHIECRAFT() end end },
    { name = "BAGS", patterns = { "any upgrades", "loot advice", "gear upgrade", "loot upgrade", "any loot upgrades" },
      run = function() if SlashCmdList.SOPHIEBAGS then SlashCmdList.SOPHIEBAGS() end end },
    { name = "GOLD", patterns = { "how much gold", "gold tracker", "how much money", "my gold", "check my gold" },
      exclude = { "incoming", "coming in", "auction", "mail" },
      run = function() if SlashCmdList.SOPHIEGOLD then SlashCmdList.SOPHIEGOLD() end end },
    -- Checked with an exclude on GOLD above so "how much gold is incoming" (which also contains
    -- "how much gold") reaches THIS action, not the plain session gold tracker.
    { name = "INCOMING_GOLD", patterns = { "incoming gold", "gold incoming", "gold coming in",
        "gold is incoming", "how much gold is incoming", "how much gold is coming",
        "how much gold do i have coming", "pending auction gold",
        "auction gold on the way", "gold on the way" },
      run = function() if type(ns.ReportIncomingGold) == "function" then ns.ReportIncomingGold() end end },
    { name = "STORY", patterns = { "tell me our story", "tell me the story", "our adventures", "what's our history" },
      run = function() if SlashCmdList.SOPHIESTORY then SlashCmdList.SOPHIESTORY() end end },
    { name = "OPINION", patterns = { "what do you think of me", "opinion of me", "how am i playing",
        "what do you think about me", "rate my playing" },
      run = function() if SlashCmdList.SOPHIEOPINION then SlashCmdList.SOPHIEOPINION() end end },
    { name = "NEMESIS", patterns = { "who's been fighting me", "who has been fighting me", "remembered enemies", "my rivals",
        "my nemesis", "my nemeses", "my enemies", "who's attacked me", "who has attacked me" },
      run = function() if SlashCmdList.SOPHIENEMESIS then SlashCmdList.SOPHIENEMESIS() end end },
    { name = "WHEREAMI", patterns = { "where am i", "my coordinates", "my position" },
      run = function() if SlashCmdList.SOPHIEWHEREAMI then SlashCmdList.SOPHIEWHEREAMI() end end },
    { name = "SPOTIFY_NOWPLAYING", patterns = { "what's playing", "whats playing", "what song is this",
        "what's this song", "whats this song", "what are you playing", "what music is playing" },
      run = function() if type(ns.SpotifyNowPlaying) == "function" then ns.SpotifyNowPlaying() end end },
    { name = "SPOTIFY_PLAYPAUSE", patterns = { "pause the music", "pause the song", "play the music",
        "resume the music", "pause spotify", "play spotify" },
      run = function() if type(ns.SpotifyPlayPause) == "function" then ns.SpotifyPlayPause() end end },
    { name = "SPOTIFY_NEXT", patterns = { "skip this song", "skip the song", "next song", "skip track" },
      run = function() if type(ns.SpotifyNext) == "function" then ns.SpotifyNext() end end },
    { name = "SPOTIFY_PREVIOUS", patterns = { "previous song", "go back a song", "last song", "previous track" },
      run = function() if type(ns.SpotifyPrevious) == "function" then ns.SpotifyPrevious() end end },
    { name = "DIARY", patterns = { "your diary", "write a diary", "diary entry" },
      run = function() if SlashCmdList.SOPHIEDIARY then SlashCmdList.SOPHIEDIARY() end end },
    -- A question explicitly about a PLAYER ("which Horde player killed me the most") must not get
    -- swallowed by this action's broad "killed me the most" substring match - exclude is a generic
    -- guard (see the matching loop below): any pattern here containing one of these words is
    -- skipped, falling through to TOP_ENEMY_PLAYER or a genuine AI question instead.
    { name = "PVE_NEMESIS", patterns = { "beaten me", "killed me the most", "mobs that killed me",
        "npcs that killed me", "monsters that killed me", "creatures that killed me",
        "which mob killed me", "which npc killed me", "which monster killed me", "which creature killed me" },
      exclude = { "player", "horde", "alliance", "enemy", "rival", "class" },
      run = function() if SlashCmdList.SOPHIEPVENEMESIS then SlashCmdList.SOPHIEPVENEMESIS() end end },
    -- Reads EnemyNemesis.lua's real tracked contacts (ns.NemesisContacts) - "confirmed" kills (via
    -- ns.ConfirmNemesisKill, which real C_DamageMeter attacker data can set) rank above proximity-
    -- guess-only contacts, and are reported as a genuine confirmation rather than a guess;
    -- everything else is still honestly framed as "my best guess", never stated as fact.
    { name = "TOP_ENEMY_PLAYER", patterns = {
        "player killed me", "which player killed me", "what player killed me",
        "which enemy killed me the most", "rival killed me the most", "enemy player killed me the most",
    }, run = function(lowered)
        if type(ns.NemesisContacts) ~= "function" then return end
        local contacts = ns.NemesisContacts()
        local factionFilter
        if type(lowered) == "string" then
            if lowered:find("horde", 1, true) then factionFilter = "Horde"
            elseif lowered:find("alliance", 1, true) then factionFilter = "Alliance" end
        end
        local function score(info)
            return (info.confirmedKills or 0) * 1000 + #(info.deathTimes or {}) * 10 + (info.timesSeen or 0)
        end
        local best
        for _, info in pairs(contacts) do
            if (not factionFilter or info.faction == factionFilter) and (not best or score(info) > score(best)) then
                best = info
            end
        end
        if not best then
            print(string.format("|cff66ccffSophie:|r no remembered %sencounters yet - /sophienemesis to see who's tracked.",
                factionFilter and (factionFilter .. " ") or ""))
            return
        end
        local descriptor = best.class and (tostring(best.faction) .. " " .. tostring(best.class)) or tostring(best.faction)
        if (best.confirmedKills or 0) > 0 then
            print(string.format("|cff66ccffSophie:|r %s (%s) has %d confirmed kill(s) on you - the real leader.",
                tostring(best.name), descriptor, best.confirmedKills))
        else
            print(string.format(
                "|cff66ccffSophie:|r %s (%s) is my best guess - nearby %d time(s) when you died, though nothing's combat-confirmed.",
                tostring(best.name), descriptor, #(best.deathTimes or {})))
        end
    end },
    { name = "KEYBINDS", patterns = { "suggest keybinds", "keybind layout", "bind my keys", "unbound keys" },
      run = function() if SlashCmdList.SOPHIEKEYBINDS then SlashCmdList.SOPHIEKEYBINDS() end end },
    { name = "PETNAME", patterns = { "name my pet", "rename my pet", "pet name" },
      run = function() if SlashCmdList.SOPHIEPETNAME then SlashCmdList.SOPHIEPETNAME() end end },
    { name = "QUIZ", patterns = { "quiz me", "trivia", "lore trivia", "ask me a trivia question" },
      run = function() if SlashCmdList.SOPHIEQUIZ then SlashCmdList.SOPHIEQUIZ("") end end },
    { name = "BET", patterns = { "bet me", "make a bet", "beat my bet", "challenge me" },
      run = function() if SlashCmdList.SOPHIEBET then SlashCmdList.SOPHIEBET() end end },
    { name = "WANTED", patterns = { "wanted poster", "bounty poster", "draw up a wanted poster" },
      run = function() if SlashCmdList.SOPHIEWANTED then SlashCmdList.SOPHIEWANTED("") end end },
    -- Broadened so the plain, casual way someone would actually ask ("gear", "my gear") reaches
    -- the comprehensive check (GEARSET) rather than needing an exact phrase like "full gear check".
    { name = "GEARSET", patterns = {
        "full gear check", "is my gear good", "gear rating", "bis check", "rate my gear",
        "check my gear", "check your gear", "check out my gear", "my gear", "my equipment",
        "how's my gear", "hows my gear", "look at my gear", "gear",
    }, run = function() if SlashCmdList.SOPHIEGEARSET then SlashCmdList.SOPHIEGEARSET() end end },
    { name = "LOCKOUTS", patterns = { "raid lockouts", "saved instances", "what's my lockout", "whats my lockout",
        "my lockouts", "instance lockouts", "lockout timers" },
      run = function() if SlashCmdList.SOPHIELOCKOUTS then SlashCmdList.SOPHIELOCKOUTS() end end },
    { name = "PVPSTATS", patterns = { "my pvp stats", "my honor", "my arena rating", "pvp progress", "my pvp rank" },
      run = function() if SlashCmdList.SOPHIEPVPSTATS then SlashCmdList.SOPHIEPVPSTATS() end end },
    -- Deliberately an ACTIONS entry (no argument, intercepted locally, never forwarded to the AI
    -- as a normal question) rather than a PASSTHROUGH_COMMANDS entry - the player's own words
    -- ("good tip") aren't something the AI needs to see or answer, just a signal this file logs.
    { name = "FEEDBACK_GOOD", patterns = { "good tip", "good call", "that was helpful", "that helped", "good advice", "you were right" },
      run = function() if type(ns.LogFeedback) == "function" then ns.LogFeedback("good") end end },
    { name = "FEEDBACK_BAD", patterns = { "bad tip", "bad call", "that was wrong", "that wasn't helpful", "that was not helpful", "bad advice", "you were wrong" },
      run = function() if type(ns.LogFeedback) == "function" then ns.LogFeedback("bad") end end },
    { name = "CONSOLE", patterns = { "open console", "open the console", "open terminal", "open the terminal", "show console", "sophie console" },
      run = function() if type(ns.ToggleSophieConsole) == "function" then ns.ToggleSophieConsole() end end },
    -- Local nameplate/proximity data (NearbyQuestNpc.lua) the AI has no access to at all - must
    -- resolve locally, never fall through to a free-text AI question that can only ever see the
    -- quest LOG, not what's physically nearby.
    { name = "NEARBY_QUESTS", patterns = { "nearby quest", "quest npc near", "quest targets nearby", "what quests are nearby",
        "quest mobs nearby", "nearby quest mob", "enemies nearby for quest", "npcs nearby for quest", "monsters nearby for quest" },
      run = function() if type(ns.ReportNearbyQuestTargets) == "function" then ns.ReportNearbyQuestTargets() end end },
    -- On-demand long-term PvP class breakdown - deliberately distinct wording from
    -- TOP_ENEMY_PLAYER's "which player killed me" above, so the two don't collide.
    { name = "PVP_SUMMARY", patterns = { "pvp summary", "summarize my pvp", "pvp death breakdown",
        "what classes killed me", "which classes killed me", "what class killed me", "which class killed me",
        "what class killed me the most", "which class killed me the most", "which class killed me more" },
      run = function() if type(ns.AskPvpSummary) == "function" then ns.AskPvpSummary() end end },
    -- On-demand only, deliberately distinct wording from PVP_SUMMARY above (that's long-term class
    -- stats; this is "how did THIS fight just go").
    { name = "FIGHT_RECAP", patterns = { "how'd that fight go", "how did that fight go", "rate that fight", "fight recap", "how was that fight" },
      run = function() if type(ns.AskFightRecap) == "function" then ns.AskFightRecap() end end },
    -- The no-argument recall - "watch for X"/"stop watching X" are in PASSTHROUGH_COMMANDS below
    -- since they need the item NAME as an argument; this is just "what am I watching", which takes
    -- none.
    { name = "WATCHLIST", patterns = { "my watchlist", "item watchlist", "what am i watching for", "what items am i watching" },
      run = function() if type(ns.ListItemWatch) == "function" then ns.ListItemWatch() end end },
    { name = "BUFF_WATCHLIST", patterns = { "my buffs", "my buff list", "what buffs am i tracking", "what am i tracking" },
      run = function() if type(ns.ListBuffWatch) == "function" then ns.ListBuffWatch() end end },
    -- A progress-check question ("are you still scanning", "how far along is the scan") must
    -- reach /sophiescan (which itself now reports live progress when already running - see
    -- AuctionScan.Run's live-progress reporting), not AUCTION_DEALS below, even though "scan" overlaps.
    { name = "SCAN_PROGRESS", patterns = { "still scanning", "scan progress", "how far along is the scan",
        "how much of the scan", "are you done scanning", "is the scan done", "scan done yet" },
      run = function() if SlashCmdList.SOPHIESCAN then SlashCmdList.SOPHIESCAN() end end },
    { name = "AUCTION_DEALS", patterns = { "find auction deals", "auction deals", "what's cheap at the ah", "whats cheap at the ah", "scan the auction house", "scan the ah" },
      run = function() if type(ns.FindAuctionDeals) == "function" then ns.FindAuctionDeals() end end },
    -- This is a pure client-API limitation (GetTrainerServiceInfo only works with the window open)
    -- - intercepting locally lets Sophie say that honestly instead of guessing. Widened with
    -- "skills" vocabulary alongside "spells"/"train"/"learn".
    { name = "TRAINER_CHECK", patterns = {
        "what can i train", "what should i train", "anything to train", "anything new to train",
        "something to train", "do i have anything to train", "check the trainer", "trainer check",
        "new spells to learn", "spells to learn", "new spells", "new ranks to learn",
        "anything new to learn", "what should i learn", "what can i learn",
        "new skills", "which skills", "what skills", "skills to learn", "any new skills",
        "which new skills", "what new skills", "do i have new skills",
    -- "what can i learn ABOUT X" (lore/trivia) is a different question entirely, not a trainer
    -- check - excluded the same way PVE_NEMESIS excludes "player"/"horde"/"alliance" above.
    }, exclude = { "about", "lore", "story" },
      run = function() if type(ns.ReportTrainingOnDemand) == "function" then ns.ReportTrainingOnDemand() end end },
    -- Player-facing conversation-history controls (HistoryControl.lua) - checked BEFORE STORY
    -- above would matter since none of these phrases overlap it, but listed here for locality
    -- with the other history-shaped entries.
    { name = "HISTORY_SHOW", patterns = { "show my conversation history", "show our conversation history",
        "what have we talked about", "what have we discussed", "show my history", "conversation history" },
      run = function() if SlashCmdList.SOPHIEHISTORY then SlashCmdList.SOPHIEHISTORY("show") end end },
    { name = "HISTORY_CLEAR", patterns = { "clear my conversation history", "clear our conversation history",
        "clear my history", "forget our conversation", "forget what we talked about", "wipe my conversation history" },
      run = function() if SlashCmdList.SOPHIEHISTORY then SlashCmdList.SOPHIEHISTORY("clear") end end },
    { name = "HISTORY_EXPORT", patterns = { "export my conversation history", "export our conversation history",
        "export my history", "save our conversation history" },
      run = function() if SlashCmdList.SOPHIEHISTORY then SlashCmdList.SOPHIEHISTORY("export") end end },
    { name = "HISTORY_OFF", patterns = { "turn off conversation history", "stop remembering our conversations",
        "stop keeping conversation history", "disable conversation history", "turn off my conversation history" },
      run = function() if SlashCmdList.SOPHIEHISTORY then SlashCmdList.SOPHIEHISTORY("off") end end },
    { name = "CONNECTIONS_LIST", patterns = { "my connections", "who am i connected to", "list my connections",
        "connected characters", "show my connections" },
      run = function() if type(ns.ListConnections) == "function" then
          local names = ns.ListConnections()
          print("|cff66ccffSophie:|r connected characters: " .. (#names > 0 and table.concat(names, ", ") or "none yet"))
      end end },
    { name = "HISTORY_ON", patterns = { "turn on conversation history", "remember our conversations again",
        "start keeping conversation history", "enable conversation history", "turn on my conversation history" },
      run = function() if SlashCmdList.SOPHIEHISTORY then SlashCmdList.SOPHIEHISTORY("on") end end },
}

-- Several commands need a free-text ARGUMENT (what the macro/ad/script should do), not just a
-- no-argument dispatch like everything in ACTIONS above - handled as a shared passthrough pattern:
-- detect a trigger phrase, pass the REMAINDER of the message through as the argument.
local PASSTHROUGH_COMMANDS = {
    { triggers = { "make me a macro", "create a macro", "write me a macro", "build me a macro" },
      run = function(remainder) if SlashCmdList.SOPHIEMACRO then SlashCmdList.SOPHIEMACRO(remainder) end end },
    { triggers = { "trade ad", "sell this in trade", "advertise in trade", "post in trade" },
      run = function(remainder) if SlashCmdList.SOPHIETRADE then SlashCmdList.SOPHIETRADE(remainder) end end },
    { triggers = { "run a script", "execute a script", "write a script" },
      run = function(remainder) if SlashCmdList.SOPHIERUN then SlashCmdList.SOPHIERUN(remainder) end end },
    { triggers = { "switch to", "switch my ui to", "switch the ui to", "switch ui to" },
      run = function(remainder) if type(ns.SwitchSophieUiLayout) == "function" then ns.SwitchSophieUiLayout(remainder) end end },
    { triggers = { "flavor text for", "lore for this item", "make up lore for", "invent lore for" },
      run = function(remainder) if SlashCmdList.SOPHIEFLAVOR then SlashCmdList.SOPHIEFLAVOR(remainder) end end },
    { triggers = { "write me a roleplay line", "write an emote", "roleplay this moment", "write me an emote" },
      run = function(remainder) if SlashCmdList.SOPHIEEMOTE then SlashCmdList.SOPHIEEMOTE(remainder) end end },
    { triggers = { "prep for", "what should i bring to", "consumables for", "shopping list for" },
      run = function(remainder) if SlashCmdList.SOPHIEPREP then SlashCmdList.SOPHIEPREP(remainder) end end },
    { triggers = { "my goal for today is", "my goal is", "today i want to", "this session i want to" },
      run = function(remainder) if type(ns.SetSessionGoal) == "function" then ns.SetSessionGoal(remainder) end end },
    { triggers = { "does the guild bank have", "guild bank have", "check the guild bank for", "is there a guild bank" },
      run = function(remainder) if type(ns.QueryGuildBank) == "function" then ns.QueryGuildBank(remainder) end end },
    { triggers = { "note about" },
      run = function(remainder) if type(ns.AddReputationNote) == "function" then ns.AddReputationNote(remainder) end end },
    { triggers = { "what does the guild think of", "guild's impression of", "guild's read on" },
      run = function(remainder) if type(ns.QueryReputation) == "function" then ns.QueryReputation(remainder) end end },
    -- Answered LOCALLY via DungeonLookup.lua (real boss/loot data, either DungeonJournal's own
    -- live table or an offline copy) - never routed through the AI's web-fetch, since this is
    -- already real structured data sitting in memory.
    { triggers = { "what drops in", "what drops off", "loot in", "loot table for", "loot off" },
      run = function(remainder) if type(ns.AnswerDungeonLoot) == "function" then ns.AnswerDungeonLoot(remainder) end end },
    -- "what bosses are in Hyjal Summit?" doesn't match any of the loot-phrasing triggers above,
    -- so without this it would fall through to a plain, ungrounded AI ask that could invent a
    -- boss name. ns.AnswerDungeonLoot already answers a whole-dungeon/raid query with its REAL
    -- boss names (no specific boss asked = list names, not loot) - it just needs a trigger phrase
    -- that matches this wording, same handler as above.
    { triggers = { "what bosses are in", "which bosses are in", "what bosses does", "bosses are in" },
      run = function(remainder) if type(ns.AnswerDungeonLoot) == "function" then ns.AnswerDungeonLoot(remainder) end end },
    -- Answered LOCALLY via ProfessionCooldownReminder.lua's account-wide read (real persisted
    -- ready-at timestamps, one per character this account has actually played with Sophie
    -- installed) - zero AI call, same "real data already exists, just use it" posture as every
    -- local-lookup entry in this table.
    { triggers = { "profession cooldowns", "professions on cooldown", "cooldowns on all my characters",
        "account wide cooldown", "account-wide cooldown", "cooldowns across my characters",
        "all my characters' cooldowns", "all my character cooldowns", "my characters' cooldowns" },
      run = function() if type(ns.AnswerAccountProfessionCooldowns) == "function" then ns.AnswerAccountProfessionCooldowns() end end },
    -- Answered LOCALLY via WeaponDropFinder.lua (real per-dungeon drop data, same source
    -- DungeonLookup.lua reads above) - a "best sword/weapon for my level" question has no real
    -- stat-weight data to rank by, but DOES have a real list of actual drops to search instead of
    -- ever letting the AI invent one. Checked as a PASSTHROUGH entry (not an ACTIONS pattern) so
    -- this reuses the same ns.DetectWeaponType word list as the trigger phrases themselves,
    -- instead of hand-duplicating it here.
    { triggers = { "best sword for", "best axe for", "best mace for", "best dagger for", "best staff for",
        "best polearm for", "best wand for", "best bow for", "best crossbow for", "best gun for",
        "best shield for", "best fist weapon for", "best off-hand for", "best off hand for",
        "best thrown for", "best weapon for" },
      run = function(_, original)
        if type(ns.AnswerWeaponDropQuestion) == "function" then ns.AnswerWeaponDropQuestion(original:lower()) end
      end },
    -- Prefer a REAL shift-clicked item link's own display name if one's present in the original
    -- message; otherwise pull just the text between manually-typed brackets if there are any
    -- ("[Mana Fragment]" -> "Mana Fragment", dropping anything after the closing bracket too, like
    -- a stray trailing "watchlist"); otherwise fall back to a plain trailing-phrase strip
    -- ("X drops" -> "X"). Checked BEFORE the single-talent "explain" entry below, since a message
    -- like "compare the talent X vs Y" would otherwise get swallowed by that entry's "the talent"
    -- substring first and only ever see the single-talent half.
    { triggers = { "compare the talents", "compare talents", "compare the talent", "compare talent" },
      run = function(remainder) if type(ns.CompareTalents) == "function" then ns.CompareTalents(remainder) end end },
    -- Requires the literal word "talent" in the trigger, deliberately - "what does Darkness do"
    -- alone is too ambiguous (could mean an ability, a buff, anything), and this project's
    -- suffix-only passthrough extraction can't pull a name out of the middle of a sentence anyway.
    -- Trailing " do"/" do?" is stripped since "what does the talent X do" puts the real name
    -- there, not at the very end.
    { triggers = { "explain the talent", "explain talent", "tell me about the talent", "tell me about talent",
                   "what does the talent", "what does talent" },
      run = function(remainder)
          remainder = remainder:gsub("%s+do%??%s*$", "")
          if type(ns.ExplainTalent) == "function" then ns.ExplainTalent(remainder) end
      end },
    -- asked about Mind Flay's cast mechanics, Sophie
    -- confidently said "instant cast, recasting cancels it" - wrong, it's channeled. Requires the
    -- literal word "spell", same discipline as the talent routing above - "what does Mind Flay
    -- do" alone is too ambiguous (a dozen feature files could plausibly answer that).
    { triggers = { "explain the spell", "explain spell", "tell me about the spell", "tell me about spell",
                   "what does the spell", "what does spell", "how does the spell", "how does spell" },
      run = function(remainder)
          remainder = remainder:gsub("%s+do%??%s*$", ""):gsub("%s+work%??%s*$", "")
          if type(ns.ExplainSpell) == "function" then ns.ExplainSpell(remainder) end
      end },
    -- Asked what "Flask of Natural Accuracy" does, Sophie once invented a flat 10% hit
    -- bonus - the real item (confirmed against wowhead.com/forever) grants +30 Stam and only +2%
    -- Hit, zone-restricted. Requires the literal word "item", same discipline as spell/talent above.
    { triggers = { "explain the item", "explain item", "tell me about the item",
                   "what does the item", "what's the effect of the item", "whats the effect of the item" },
      run = function(remainder)
          remainder = remainder:gsub("%s+do%??%s*$", "")
          if type(ns.ExplainItemEffect) == "function" then ns.ExplainItemEffect(remainder) end
      end },
    { triggers = { "watch for", "alert me when", "let me know when", "tell me when" },
      run = function(remainder, original)
          if type(ns.AddItemWatch) ~= "function" then return end
          local link = type(ns.ExtractItemLinkPattern) == "function" and ns.ExtractItemLinkPattern(original or remainder)
          local linkName = link and link:match("|h%[(.-)%]|h")
          if linkName and linkName ~= "" then
              ns.AddItemWatch(linkName)
              return
          end
          local bracketed = remainder:match("%[(.-)%]")
          if bracketed and bracketed ~= "" then
              ns.AddItemWatch(bracketed)
              return
          end
          remainder = remainder:gsub("^item%s+", "")
              :gsub("%s+drops.*$", ""):gsub("%s+drop.*$", "")
              :gsub("%s+shows? up.*$", ""):gsub("%s+appears?.*$", ""):gsub("%s+lands.*$", "")
          ns.AddItemWatch(remainder)
      end },
    { triggers = { "stop watching", "remove from watchlist", "unwatch" },
      run = function(remainder) if type(ns.RemoveItemWatch) == "function" then ns.RemoveItemWatch(remainder) end end },
    -- "look out for <NPC>" alerts when a named NPC is nearby.
    -- Deliberately distinct wording from the item-watchlist triggers above ("watch for"/"stop
    -- watching") so a plain substring match never confuses an NPC name with an item name - same
    -- precedent as the buff-watch entries below choosing "track buff" over reusing "watch for".
    -- Removal checked first (same ordering reason "untrack buff" is checked before "track buff").
    { triggers = { "stop looking out for", "stop keeping an eye out for", "untrack npc" },
      run = function(remainder) if type(ns.RemoveNpcWatch) == "function" then ns.RemoveNpcWatch(remainder) end end },
    { triggers = { "look out for", "keep an eye out for", "track npc" },
      run = function(remainder) if type(ns.AddNpcWatch) == "function" then ns.AddNpcWatch(remainder) end end },
    -- Deliberately distinct wording from the item-watchlist triggers right above ("watch for"/
    -- "unwatch") so a plain substring match never confuses a buff name with an item name. original
    -- passed through (same as the item-watchlist entries above) so ns.AddBuffWatch/RemoveBuffWatch
    -- can find a real shift-clicked spell link anywhere in the message, not just within the
    -- trigger-stripped remainder.
    --
    -- "untrack buff" literally CONTAINS "track buff" as a substring ("un" + "track buff") - with
    -- the add-trigger checked first, typing "untrack buff Thorns" would match "track buff" at
    -- position 3 and call AddBuffWatch instead of RemoveBuffWatch, the exact opposite of what was
    -- typed. PASSTHROUGH_COMMANDS has no exclude mechanism (unlike ACTIONS), so the fix is order:
    -- the removal entry is checked FIRST, so "untrack buff"/"stop tracking buff" always match
    -- their own real trigger before the add entry ever gets a chance at the substring.
    { triggers = { "stop tracking buff", "stop tracking my buff", "stop tracking that buff", "untrack buff", "untrack my buff" },
      run = function(remainder, original) if type(ns.RemoveBuffWatch) == "function" then ns.RemoveBuffWatch(remainder, original) end end },
    { triggers = { "track buff", "track my buff", "track that buff", "track this buff", "remind me about my buff", "keep track of my buff" },
      run = function(remainder, original) if type(ns.AddBuffWatch) == "function" then ns.AddBuffWatch(remainder, original) end end },
    -- Narrows the same bulk auction scan to a name match, rather than a separate search code path.
    -- Only suffix-argument phrasings (same shape as every other passthrough trigger above) - a
    -- phrasing with the name in the middle ("look up X on the AH") can't be caught this way.
    { triggers = { "check the auction house for", "check the ah for", "search the auction house for", "search the ah for" },
      run = function(remainder) if type(ns.CheckAuctionItems) == "function" then ns.CheckAuctionItems(remainder) end end },
    -- Connection system: "connect with X" sends a friend-request-style handshake
    -- (Connections.lua) - checked BEFORE the removal triggers would matter here (no substring
    -- overlap between "connect with" and "disconnect from"/"remove connection", unlike the buff-
    -- watch add/remove pair above, but kept in the same disconnect-first order as a matter of
    -- habit/consistency with that established convention anyway).
    { triggers = { "disconnect from", "remove connection with", "remove connection to", "remove connection" },
      run = function(remainder) if type(ns.RemoveConnection) == "function" then ns.RemoveConnection(remainder) end end },
    { triggers = { "connect with", "sophie connect with", "add connection with", "add a connection with" },
      run = function(remainder) if type(ns.RequestConnection) == "function" then ns.RequestConnection(remainder) end end },
    -- Spotify-sharing (built on top of the same connection list, not a separate allowlist) - see
    -- SpotifyControl.lua's ns.SpotifyShareWith for why the real lookup still has to round-trip
    -- through the bridge rather than happening locally.
    { triggers = { "share this song with", "share what's playing with", "share the song with", "share my song with" },
      run = function(remainder) if type(ns.SpotifyShareWith) == "function" then ns.SpotifyShareWith(remainder) end end },
}

-- three separate real macro requests in one session all missed
-- the exact-phrase triggers above ("can you build an shield macro with mouseover for allies",
-- "can you create an macro where mind flay...", "can u try to do that macro") - real phrasing
-- varies more than a fixed contiguous substring can ever cover (an extra word, "an" vs "a", the
-- object noun sitting between the verb and "macro"), so every one of these silently fell through
-- to the ordinary ungrounded conversational pipeline instead of ever reaching the real
-- macro-creation code - explaining why Sophie kept insisting Mind Flay is "instant cast" and
-- refusing, even AFTER real grounding (MACRO_SYNTAX_REFERENCE in CompanionMacro.lua) was added
-- to the macro-creation prompt specifically: that grounding was simply never reached. Same
-- recurring "NL pattern too narrow" bug class this project has hit before (see memory) - fixed
-- with a more forgiving fallback scoped to macro intent only: the word "macro" ANYWHERE in the
-- message plus at least one real creation verb ANYWHERE (not necessarily adjacent, either
-- order), checked only after every exact-phrase trigger above has already failed to match, so
-- existing behavior for every other passthrough command is completely unaffected.
-- "generate" is included for a common, natural phrasing ("can you generate a
-- macro for...") that shares no root with any of the original four. Deliberately NOT adding
-- "need"/"want" - those drift into the same over-match risk "try" is still excluded for.
--
-- "do" WAS excluded here for exactly that over-match worry, but two separate real live attempts
-- in the same session ("Sophie do a sinister strike and eviscerate marco", repeated verbatim on
-- retry) used "do" as the ONLY verb and silently fell through every time - Sophie answered with a
-- plain-prose macro explanation (no [[SOPHIE_MACRO]] marker at all, so nothing got created, and no
-- error was ever shown to explain why). Handled as its own special case rather than just appended
-- to the plain-substring list above, for two reasons a bare `:find("do", 1, true)` would get
-- wrong: (1) "do" as a raw substring also matches inside totally unrelated words - "window",
-- "undo", "code", "random" - so it needs real word-boundary matching (the `%f[%a]...%f[%A]`
-- frontier pattern below); (2) even word-bounded, "do" alone can't tell a creation request
-- ("Sophie do a ... macro") from a QUESTION about an existing one ("what does my macro do") -
-- those two differ in word ORDER, not vocabulary, so "do" only counts as creation intent when it
-- appears BEFORE the macro/marco keyword, matching the live bug's real phrasing while still
-- leaving an existing-macro question alone.
--
-- Separately, the same two live attempts spelled it "marco" (a plausible fat-finger of "macro",
-- and/or autocorrect), which the exact substring check below doesn't catch either - so even with
-- "do" allowed, the message still wouldn't have matched without this. Checked as its own
-- alternative rather than folded into a pattern, since "marco" is an uncommon enough word on its
-- own (a name, "polo") that treating it as interchangeable with "macro" here is a safe trade.
local MACRO_CREATION_VERBS = { "make", "build", "create", "write", "generate" }
local function hasMacroCreationIntent(lowered)
    local macroPos = lowered:find("macro", 1, true)
    local marcoPos = lowered:find("marco", 1, true)
    if not macroPos and not marcoPos then return false end
    local keywordPos = math.min(macroPos or math.huge, marcoPos or math.huge)
    for _, verb in ipairs(MACRO_CREATION_VERBS) do
        if lowered:find(verb, 1, true) then return true end
    end
    local doStart = lowered:find("%f[%a]do%f[%A]")
    if doStart and doStart < keywordPos then return true end
    return false
end

-- "What loot does <name> drop" phrasing puts the boss/dungeon name in the MIDDLE of the
-- sentence, between "what ... does " and a trailing "drop"/"drops", unlike every loot-phrasing
-- trigger above, which expects the name AFTER a fixed trigger phrase (e.g. "what drops off
-- <name>"). A plain prefix-cut trigger can't extract a middle-positioned name, so without this,
-- the question falls through to a plain, ungrounded AI ask that can invent a wrong answer about
-- a real boss.
--
-- Rather than enumerate fixed prefixes ("what loot does ", "what items does ", "what does "),
-- which fails on any wording with a qualifier phrase between "what" and "does" (e.g. "what
-- crossbow or range weapon does X drop"), this matches a single pattern: anchored to the start of
-- the message, "what" followed by anything (lazily) up to the first " does ", with the
-- boss/dungeon name being whatever sits between that "does" and a trailing "drop"/"drops". This
-- subsumes every fixed-prefix case without needing to enumerate qualifier phrasings. It's still
-- anchored to message-start and still requires the trailing "drop(s)" to count as a loot ask at
-- all, so "what does arcane intellect do" (no "does"-then-"drop" shape) still safely falls through
-- to the AI.
--
-- A literal leading punctuation character (e.g. a stray quote mark before "What") would defeat a
-- literal "^what" anchor, since that anchor requires "what" at position 1. Any leading non-letter
-- characters are skipped before anchoring, rather than requiring "what" at the literal first byte.
local function extractLootMiddleName(original, lowered)
    local leadTrim = #(lowered:match("^[^%a]*") or "")
    local searchLower = lowered:sub(leadTrim + 1)
    local doesStart, doesEnd = searchLower:find("^what%s.-%sdoes%s")
    if not doesStart then
        doesStart, doesEnd = searchLower:find("^what%s+does%s")
    end
    if not doesEnd then return nil end
    local absDoesEnd = leadTrim + doesEnd
    local rest = lowered:sub(absDoesEnd + 1)
    local dropStart = rest:find("%s+drops?%s*[%.%?!]*%s*$")
    if not dropStart then return nil end
    local name = original:sub(absDoesEnd + 1, absDoesEnd + dropStart - 1):match("^%s*(.-)%s*$")
    if name ~= "" then
        return name
    end
    return nil
end

local function extractPassthrough(original, lowered)
    for _, command in ipairs(PASSTHROUGH_COMMANDS) do
        for _, trigger in ipairs(command.triggers) do
            local startPos = lowered:find(trigger, 1, true)
            if startPos then
                local remainder = original:sub(startPos + #trigger):match("^%s*(.-)%s*$")
                return function() command.run(remainder, original) end
            end
        end
    end
    -- Fallback for macro requests specifically - see hasMacroCreationIntent's own note above. No
    -- fixed trigger phrase to cut after here, so the WHOLE original message becomes the request
    -- text - requestMacro/the AI can extract real intent from a full sentence just as well as
    -- from a stripped remainder.
    if hasMacroCreationIntent(lowered) and SlashCmdList.SOPHIEMACRO then
        return function() SlashCmdList.SOPHIEMACRO(original) end
    end
    -- See extractLootMiddleName's own header note above - "what loot does <name> drop" phrasing.
    local lootMiddleName = extractLootMiddleName(original, lowered)
    if lootMiddleName and type(ns.AnswerDungeonLoot) == "function" then
        return function() ns.AnswerDungeonLoot(lootMiddleName) end
    end
    return nil
end

-- A shift-clicked item link is an unambiguous "look at THIS item" gesture regardless of the words
-- around it - checked after the passthrough table, not before it: several passthrough triggers
-- (flavor text, auto-destroy add/remove) EXPECT an item link in their own remainder, so checking
-- the bare link first would silently swallow every one of those into /sophieitemcheck instead,
-- since a link is present in literally all of them. Only falls through to the bare-link shortcut
-- if no explicit trigger phrase matched first.
-- This server doesn't always use the standard 8-hex-digit color code (|cffRRGGBB) - a shift-
-- clicked link can come through as "|cnIQ1:|Hitem:..." instead, which would silently fail any
-- item-link check assuming hex digits. The color-code segment carries no information used here, so
-- match it permissively between "|c" and "|Hitem:" instead of assuming hex digits.
local function extractItemLink(text)
    return text:match("(|c.-|Hitem:.-|h%[.-%]|h|r)")
end
-- Exposed so a future ItemAdvisor.lua can find a link inside a full free-text question too,
-- without duplicating this same pattern.
ns.ExtractItemLinkPattern = extractItemLink

-- A plain sentence like "tell my friend Jane Doe hello" used to be swallowed as ordinary AI
-- chat - Sophie had no idea "Jane Doe" was a relay target, not a weird name to riff on. Matched
-- against the player's OWN trusted-contacts list (ns.RelayMatchTrustedName, the SAME
-- longest-name-first prefix matcher /sophierelay send already uses) rather than guessing where
-- a name ends in free text - a name can be one or two words with no quoting to mark its boundary,
-- but the trusted list is already the exact set of names this player actually wants to reach, so
-- matching against it is unambiguous and reuses already-live-tested logic instead of duplicating
-- it. Requires a trigger verb (tell/send/message/whisper/say) to appear BEFORE the matched name -
-- a bare mention of a trusted name with no verb, or no real text left after it, falls through to
-- ordinary chat exactly as before.
local RELAY_SEND_VERBS = { "tell", "send", "message", "whisper", "say" }
local RELAY_SEND_FILLERS = { "my friend ", "to ", "that ", "saying " }

-- the original
-- plain substring find had no word-boundary check, so "essay" matched "say", "sender" matched
-- "send", and "telling"/"says" matched "tell"/"say" - mostly harmless on their own since a real
-- trusted name still has to immediately follow, EXCEPT that only the single EARLIEST match was
-- ever tried, so a false hit earlier in the sentence (e.g. "essay") permanently blocked a real,
-- later verb ("after my essay, tell Jane Doe hi" never reached "tell" at all). Fixed two ways:
-- require a non-letter (or string start/end) on both sides of a match, and collect EVERY
-- word-bounded occurrence of every verb, trying them in order until one actually yields a real
-- trusted-name match - a single false/unused verb position earlier in the sentence no longer
-- blocks a real one later in it.
local function isWordBoundary(lowered, index)
    if index < 1 or index > #lowered then return true end
    return not lowered:sub(index, index):match("%a")
end

local function allRelayVerbEnds(lowered)
    local ends = {}
    for _, verb in ipairs(RELAY_SEND_VERBS) do
        local searchFrom = 1
        while true do
            local s, e = lowered:find(verb, searchFrom, true)
            if not s then break end
            if isWordBoundary(lowered, s - 1) and isWordBoundary(lowered, e + 1) then
                ends[#ends + 1] = e
            end
            searchFrom = s + 1
        end
    end
    table.sort(ends)
    return ends
end

local function stripRelayFillers(text)
    local changedAny = true
    while changedAny do
        changedAny = false
        for _, filler in ipairs(RELAY_SEND_FILLERS) do
            if #text >= #filler and text:sub(1, #filler):lower() == filler then
                text = text:sub(#filler + 1)
                changedAny = true
            end
        end
    end
    return text
end

local function tryRelaySend(original, lowered)
    if type(ns.RelayMatchTrustedNameStrict) ~= "function" or type(ns.RelaySendAnyWithFeedback) ~= "function" then
        return nil
    end
    for _, verbEnd in ipairs(allRelayVerbEnds(lowered)) do
        local rest = stripRelayFillers(original:sub(verbEnd + 1):match("^%s*(.-)%s*$"))
        local name, message = ns.RelayMatchTrustedNameStrict(rest)
        message = (message or ""):match("^%s*(.-)%s*$")
        if name and message ~= "" then
            return function() ns.RelaySendAnyWithFeedback(name, message) end
        end
    end
    return nil
end

-- "sophie mark 58.9 78.4 in winterspring" used to fall through to the plain AI chat path, which
-- has no idea what a waypoint marker is (ExtractWaypointMarker/StartDirectionTracking live in
-- DirectionArrow.lua, never explained to the model) - the AI just wrote a friendly sentence
-- claiming it marked the spot and nothing was actually placed on the map. Explicit numeric
-- coordinates plus a named zone aren't a judgment call the way "point me to Ironforge" is - they're
-- exact data already in the request, so this resolves and places the waypoint directly in Lua,
-- no AI round-trip (and no chance of a confident-sounding no-op) involved.
local function findZoneMapId(zoneText)
    if type(ns.ZONE_MAP_IDS) ~= "table" or type(zoneText) ~= "string" then return nil, nil end
    local target = zoneText:lower():match("^%s*(.-)%s*$")
    for zoneName, mapId in pairs(ns.ZONE_MAP_IDS) do
        if type(zoneName) == "string" and zoneName:lower() == target then return mapId, zoneName end
    end
    return nil, nil
end

local function tryWaypointMark(original, lowered)
    if type(ns.StartDirectionTracking) ~= "function" then return nil end
    if not lowered:find("mark", 1, true) then return nil end
    local x, y, zonePart = lowered:match("mark.-(%d+%.?%d*)[,%s]+(%d+%.?%d*).-%f[%a]in%f[%A]%s+(.+)$")
    if not x then return nil end
    local nx, ny = tonumber(x), tonumber(y)
    if not nx or not ny then return nil end
    zonePart = zonePart:gsub("[%.%!%?,]+$", ""):match("^%s*(.-)%s*$")
    local mapId, zoneName = findZoneMapId(zonePart)
    if not mapId then
        -- Numbers + "in <zone>" were clearly a mark request, just for a zone not yet known
        -- (ZoneMapAutoDiscovery.lua only learns a zone once the player has actually been there).
        -- Say so plainly instead of silently falling through to the AI, which would otherwise
        -- write a confident "Marking you down..." reply with nothing real behind it.
        return function()
            if type(ns.ShowToast) == "function" then
                ns.ShowToast("Sophie: Direction", "I don't have a map ID for \"" .. zonePart
                    .. "\" yet - visit it once (even briefly) and I'll learn it, then try the mark again.")
            else
                print("|cff66ccffSophie (direction):|r I don't have a map ID for \"" .. zonePart
                    .. "\" yet - visit it once (even briefly) and I'll learn it, then try the mark again.")
            end
        end
    end
    -- Coordinates given on the common 0-100 scale (default map UI, most coordinate addons) need
    -- normalizing to Blizzard's own 0-1 scale; already-normalized input (both <=1) passes through.
    if nx > 1 then nx = nx / 100 end
    if ny > 1 then ny = ny / 100 end
    return function() ns.StartDirectionTracking(mapId, nx, ny, zoneName) end
end

local function localMatch(original, lowered)
    local passthrough = extractPassthrough(original, lowered)
    if passthrough then return passthrough end
    local waypointMark = tryWaypointMark(original, lowered)
    if waypointMark then return waypointMark end
    local relaySend = tryRelaySend(original, lowered)
    if relaySend then return relaySend end
    -- "/sophie what is your take on [item]" should answer THAT question, not silently swap in
    -- a fixed keep-or-sell framing - pass the FULL original text through (not just the extracted
    -- link), so the player's own words survive as context.
    local link = extractItemLink(original)
    if link and SlashCmdList.SOPHIEITEMCHECK then
        return function() SlashCmdList.SOPHIEITEMCHECK(original) end
    end
    for _, action in ipairs(ACTIONS) do
        for _, pattern in ipairs(action.patterns) do
            if lowered:find(pattern, 1, true) then
                local excluded = false
                if action.exclude then
                    for _, bad in ipairs(action.exclude) do
                        if lowered:find(bad, 1, true) then excluded = true break end
                    end
                end
                -- lowered is passed through to every action now (for TOP_ENEMY_PLAYER's faction
                -- filter) - harmless for every other action here, since a Lua function declared
                -- with no parameters silently ignores an extra argument.
                if not excluded then return function() action.run(lowered) end end
            end
        end
    end
    -- "auction scan now" fell through to the plain AI ask, which
    -- hallucinated "Auction scan is a retail feature, WoW: Forever doesn't have that" - it
    -- contains none of AUCTION_DEALS's exact phrases above ("scan the auction house", "scan the
    -- ah", ...), and SCAN_PROGRESS's phrases are deliberately about a scan ALREADY running, not
    -- starting one. Same "NL pattern too narrow" bug class as hasMacroCreationIntent below - fixed
    -- the same way: a forgiving intent check (the word "scan" plus "auction" or the standalone
    -- word "ah", either order/spacing) checked only after every exact ACTIONS pattern above has
    -- already failed, routed straight to the real /sophiescan command - SOPHIESCAN already
    -- handles both "start a new scan" and "report progress of one already running" on its own
    -- (see AuctionScan.Run), so this fallback doesn't need to pick between those itself.
    if lowered:find("scan", 1, true)
        and (lowered:find("auction", 1, true) or lowered:find("%f[%a]ah%f[%A]"))
        and SlashCmdList.SOPHIESCAN then
        return function() SlashCmdList.SOPHIESCAN() end
    end
    -- "which dungeon with lvl 51?" and a typo'd "which dungeonw
    -- hould i go?" (the space landed one letter early) both fell through to the plain AI ask,
    -- which hallucinated "there are no dungeons for level 51" and invented a "heroic instance"
    -- (this server has none - heroics don't exist pre-TBC) - neither matches
    -- DUNGEON_RECOMMENDATION's exact phrase list above ("what/which dungeon should i do/run",
    -- etc). Same "NL pattern too narrow" bug class as the scan/Spotify fallbacks above - fixed
    -- the same way: the word "dungeon" anywhere (plain substring, deliberately no trailing word
    -- boundary, so it still catches a merged-typo case like "dungeonw" too - no other real English
    -- word contains "dungeon" as a substring, so this is a safe net to cast), checked only after
    -- every exact ACTIONS pattern has already failed (so "what drops in <dungeon>"/"loot in
    -- <dungeon>" above still win first, since those are handled earlier by extractPassthrough),
    -- routes to the same real, level-grounded recommendation - the single most common thing
    -- someone means by just naming a dungeon with no other specific request recognized.
    if lowered:find("dungeon", 1, true) and type(ns.RecommendDungeonForLevel) == "function" then
        return function() ns.RecommendDungeonForLevel() end
    end
    -- "when are my proffesional cd over?" fell through to the
    -- plain AI ask, which hallucinated something completely unrelated ("You're not a guild leader.
    -- What class are you?") - it contains none of the account-wide profession-cooldown
    -- PASSTHROUGH_COMMANDS trigger phrases above (all built around the exact words "profession
    -- cooldowns"/"account wide cooldown"/etc), and the player's own typo ("proffesional", not
    -- "professional" or "profession") wouldn't have matched even a plain "profession" substring
    -- check. Same "NL pattern too narrow" bug class as the scan/dungeon/Spotify fallbacks above -
    -- fixed the same way: "prof" (the shared 4-letter prefix of profession/professional/
    -- proffesional/proficient - no other common English word starts with it) anywhere, together
    -- with "cd" or "cooldown" anywhere, checked only after every exact PASSTHROUGH_COMMANDS trigger
    -- above has already failed, routes to the same real, zero-AI-call account-wide answer.
    if lowered:find("prof", 1, true) and (lowered:find("cd", 1, true) or lowered:find("cooldown", 1, true))
        and type(ns.AnswerAccountProfessionCooldowns) == "function" then
        return function() ns.AnswerAccountProfessionCooldowns() end
    end
    -- "what is Spotify currently playing" and "Spotify what is
    -- playing right now" both fell through to the plain AI ask, which hallucinated an in-game-lore
    -- refusal ("You're asking about a service that doesn't exist here...") - neither phrase
    -- contains any of SPOTIFY_NOWPLAYING's exact patterns above (all built around "what's playing"
    -- as a fixed phrase). Same "NL pattern too narrow" bug class as the scan/macro fallbacks above -
    -- fixed the same way: whenever the player names "spotify" explicitly, route by whichever
    -- control verb is also present, defaulting to now-playing status when none is (the single most
    -- common thing someone means by just naming Spotify at all).
    if lowered:find("spotify", 1, true) then
        if lowered:find("skip", 1, true) or lowered:find("next song", 1, true) or lowered:find("next track", 1, true) then
            return function() if type(ns.SpotifyNext) == "function" then ns.SpotifyNext() end end
        elseif lowered:find("previous", 1, true) or lowered:find("last song", 1, true) or lowered:find("go back", 1, true) then
            return function() if type(ns.SpotifyPrevious) == "function" then ns.SpotifyPrevious() end end
        elseif lowered:find("pause", 1, true) or (lowered:find("play", 1, true) and not lowered:find("playing", 1, true)) then
            return function() if type(ns.SpotifyPlayPause) == "function" then ns.SpotifyPlayPause() end end
        else
            return function() if type(ns.SpotifyNowPlaying) == "function" then ns.SpotifyNowPlaying() end end
        end
    end
    -- "where I am" (word-order-swapped from WHEREAMI's exact "where am i" pattern above) can
    -- reach a plain, completely ungrounded AI ask - a risk that's worse here because voice
    -- dictation naturally produces this kind of word-order drift more often than typed text does.
    -- "where" together with "am i" OR "i am" anywhere (either order), checked only after the exact
    -- ACTIONS pattern above has already failed, routes to the same real, zero-AI-call
    -- SOPHIEWHEREAMI (real mapId/zone/x/y from the client's own API, never invented).
    --
    -- A proximity/boundary constraint between "where" and "am i"/"i am" is required: without one,
    -- this fires on any sentence containing both words anywhere, for any unrelated reason ("I am
    -- not sure where the quest giver is", "I am ready, where should we raid tonight"), silently
    -- redirecting an unrelated question to the player's own coordinates instead of ever reaching
    -- the AI. Real phrasings ("sophie where I am right?", "do you know where i am") land 6
    -- characters apart at most; a tested false-positive case ("I am ready, where should we raid
    -- tonight") lands exactly 12 apart, so 12 is too loose - 8 keeps real phrasings working with
    -- margin while rejecting that case and others like it.
    local whereIdx = lowered:find("where", 1, true)
    local amIdx = lowered:find("am i", 1, true) or lowered:find("i am", 1, true)
    if whereIdx and amIdx and math.abs(whereIdx - amIdx) <= 8 and SlashCmdList.SOPHIEWHEREAMI then
        return function() SlashCmdList.SOPHIEWHEREAMI() end
    end
    -- "tell me about the lore in this zone" matches nothing above ("zone"+"lore" has no trigger),
    -- so without this it reaches a plain, completely ungrounded AI ask that can invent a
    -- real-sounding but fake sub-area or historical detail - qwen3:8b runs think:false and has no
    -- real mechanism to check its own certainty, so a wording-only "only mention it if you're
    -- sure" instruction reliably fails here, project-wide. Same root-cause-removal fix as
    -- ZoneFactDropper.lua/ZoneOverview.lua: route this exact question shape to the SAME safe,
    -- zero-specific-detail prompt style instead of a bare ask - a real zone name is the only
    -- grounded fact given, and the prompt explicitly forbids any specific NPC/historical/sub-area
    -- detail rather than merely asking it not to guess.
    if lowered:find("zone", 1, true) and (lowered:find("lore", 1, true) or lowered:find("history", 1, true))
            and type(ns.EnqueueAutomaticAsk) == "function" then
        return function()
            local okZone, zone = pcall(GetZoneText)
            if not okZone or type(zone) ~= "string" or zone == "" then return end
            local prompt = string.format(
                'I asked you about the lore/history of "%s". Give a short, warm or curious reaction '
                .. 'about being here, for my speech bubble - do NOT state any specific NPC name, '
                .. 'historical event, or lore/sub-area detail about this zone, even one you think you '
                .. 'recognize - you have no verified source for anything beyond its real name. If you '
                .. "genuinely don't have verified lore details for it, say so plainly instead of "
                .. 'inventing any. 1-2 sentences.', zone)
            ns.EnqueueAutomaticAsk(prompt, nil)
        end
    end
    return nil
end

-- A MANUALLY typed quest question ("what do I need for X") deserves a path to real objectives.
-- Quest log data is free to read locally regardless of how the question arrived, so if the
-- free-text question names a quest currently in the log, attach its real objectives before
-- sending - the SAME data a future QuestSummary.lua would read - so the AI answers as a normal
-- conversational reply, grounded in real data, instead of needing a lookup tool or refusing.
-- Deliberately appended as a parenthetical, not a rewrite of the player's own words - this is NOT
-- a dispatched command (see ACTIONS above for that shape); the player's actual question still
-- goes through as a genuine free-text ask, just with real data attached.
local function findLoggedQuestByName(lowered)
    if type(C_QuestLog) ~= "table" or type(C_QuestLog.GetNumQuestLogEntries) ~= "function" then return nil end
    local okCount, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okCount or type(numEntries) ~= "number" then return nil end
    for index = 1, numEntries do
        local okInfo, info = pcall(C_QuestLog.GetInfo, index)
        if okInfo and type(info) == "table" and not info.isHeader and type(info.title) == "string"
            and type(info.questID) == "number" then
            -- Only match titles long enough to be unambiguous - a short common word inside a
            -- quest title (e.g. "the") could otherwise false-positive-match unrelated questions.
            if #info.title >= 5 and lowered:find(info.title:lower(), 1, true) then
                return info.title, info.questID
            end
        end
    end
    return nil
end

function ns.EnrichQuestQuestion(question)
    if type(question) ~= "string" or question == "" then return question end
    local lowered = question:lower()
    -- Cheap pre-filter - only bother scanning the quest log if the question even looks quest-
    -- related, so an unrelated question never risks a coincidental title substring match.
    if not (lowered:find("quest", 1, true) or lowered:find("turn in", 1, true)
        or lowered:find("turn-in", 1, true) or lowered:find("objective", 1, true)) then
        return question
    end
    if type(ns.FormatQuestObjectives) ~= "function" then return question end
    local title, questID = findLoggedQuestByName(lowered)
    if not title then return question end
    local objectivesText = ns.FormatQuestObjectives(questID)
    if not objectivesText then return question end
    return string.format(
        '%s (About the quest "%s" - my quest log\'s real objectives for it are: %s. Use that '
        .. 'directly, no lookup tool needed, you already have it.)', question, title, objectivesText)
end

-- Tried first by the manual-ask command, before anything reaches the AI. Returns true if
-- something local handled it (caller should stop), false otherwise (caller should send the
-- question through to the AI exactly as it would have before this existed).
function ns.TryLocalCommand(text)
    if not ns.FeatureEnabled("naturalLanguageCommand") then return false end
    if type(text) ~= "string" or text == "" then return false end
    local run = localMatch(text, text:lower())
    if not run then return false end
    pcall(run)
    return true
end

-- Parses [[SOPHIE_ACTION name="X"]] out of a reply and returns the clean text plus the action
-- name, or nil if there's no marker. Exposed on ns so UI.lua's reply pipeline can call it alongside
-- ns.ExtractWaypointMarker - the AI can choose to emit this marker on its own for a question the
-- local matcher above didn't catch, not just in response to something this file sent.
function ns.ExtractActionMarker(text)
    if type(text) ~= "string" then return text, nil end
    local name = text:match('%[%[SOPHIE_ACTION name="([^"]*)"%]%]')
    if not name then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_ACTION.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, name
end

-- Called from UI.lua's reply pipeline when a reply contains an action marker.
function ns.RunSophieAction(name)
    for _, action in ipairs(ACTIONS) do
        if action.name == name then
            pcall(action.run)
            return true
        end
    end
    return false
end
