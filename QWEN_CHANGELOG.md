# Sophie — Qwen Build Changelog

## 2026-12-28/29 (night) — pre-release bug sweep: chat toggle, stale replies, macro fixes

Five real, live-reproduced bugs found and fixed in one session, all verified in-game afterward.

**"Also show notices in chat" did nothing for ordinary replies.** The toggle only ever gated
`showToast()`'s own chat print (used by discrete toast-style features like buff reminders) - the
much more common path every normal/ambient reply goes through, `showReply()` in `UI.lua`, printed
to chat completely unconditionally. Unchecking the box, reloading, asking again - nothing could
ever have changed the behavior, since the code never checked the setting there at all. Gated it
the same way `showToast` already was. Also gated the separate "(thinking...)" acknowledgment print
in `Core.lua` behind the same setting, at the user's follow-up request.

**Stale AI replies could overwrite a newer, unrelated answer.** A question sent right before a
`/reload` (interrupting the addon's one-shot delivery timer) could still have its reply land late,
after the player had already asked something completely different - with no mechanism to recognize
it as stale, it would silently display as if answering the new question. Fixed in `Core.lua`:
a completed reply whose sequence no longer matches the most recently sent question is now dropped
instead of shown. Live-tested with a real reload-interrupt repro; confirmed working as intended.

**AI-written macros had three separate bugs, found via live testing of a single feature:**
1. `/cast!Sinister Strike` (no space after a glued slash-command) is invalid WoW macro syntax -
   the model had picked up the documented `!`-prefix convention and misapplied it, dropping the
   required space. Fixed with a space-insertion normalizer in `CompanionMacro.lua`.
2. A missing underscore in either `[[SOPHIE_MACRO]]`/`[[SOPHIE_MACRO]]` marker tag (the model wrote
   `[[SOPHIEMACRO ...]]`) made the old strict pattern match nothing at all, leaking the raw bracket
   text straight into the visible bubble. Fixed by tolerating a missing underscore independently on
   either tag.
3. The natural-language request "Sophie do a sinister strike and eviscerate marco" (note: "marco",
   not "macro") never reached macro-creation at all - "marco" wasn't recognized as the keyword, and
   "do" had been deliberately excluded as a trigger verb (over-match worry). Fixed in
   `NaturalLanguageCommand.lua`: "marco" is now accepted as an alternate spelling, and "do" now
   counts as a creation verb, but only when it precedes the macro/marco keyword - so a genuine
   question like "what does my macro do" still doesn't misfire into creating a new one.
4. Even once routing correctly reached the macro-creation prompt, the model sometimes answered in
   plain conversational advice with no marker at all - a prompt-compliance problem, not a routing
   one. Rewrote the prompt in `CompanionMacro.lua` so the strict output-format rule is the first
   thing the model reads, with a worked example, instead of one clause buried mid-sentence.

All four fixes live-confirmed: the exact originally-failing phrasing now creates a clean macro with
correctly-spaced `/cast` lines and no leaked marker text.

Also reverted the minimap button back to the default Blizzard chat-bubble icon (Sophie's own logo
had briefly replaced it this session) at the user's request.

## 2026-12-28 — intentional release-scope removals

The current release intentionally removes the Supply Nudge, Talent Advisor/Critique,
Trade Chat Advisor, LFG Advisor, Guild MOTD Advisor, Trade Fairness Check, and Death
Recap modules. This supersedes the historical 2026-12-14/15 note below that Talent
Advisor was shipped but disabled by default; that note described the earlier build.

## 2026-12-17 (cont'd, night) — reflexive-tic fixes moved to post-processing

Live-retested the two SYSTEM_PROMPT-only tic fixes below: restarted the bridge (confirmed by
process start time vs. file mtime - the earlier restart had been stale, process was still running
pre-fix code) and tested in-game. Both tics still fired in the SAME reply ("In WoW, we play games,
not sports. Let's talk about better things, like epic gear or leveling!") even with the correct
prompt loaded - confirms wording-only instructions don't reliably hold against qwen3:8b
(`think:false`), same lesson as every hallucination fix in this project.

Fixed with root-cause removal instead: added `stripReflexiveTics()` in `bridge/src/main.js`,
called right after the existing `stripEmoji()` post-processing step. Two regexes:
- strips a leading "In WoW, "/"In World of Warcraft, " clause after any sentence boundary
  (start of string or after `.`/`!`/`?` + whitespace), capitalizing the next word so the
  sentence still reads naturally
- strips a trailing "let's talk about/get back to/focus on ... gear/loot/leveling/quests/..."
  redirect, but ONLY when it's the last sentence (the instruction was never "don't mention
  gear," only "don't do it as a reflex every single reply")

Verified offline against the exact failing reply (bypassing WoW/pixel-channel entirely via a
direct `askQwen()` call) - both tics correctly stripped, other replies without either tic pass
through unchanged. 110/110 tests pass. Bridge restarted to pick it up. The SYSTEM_PROMPT
instructions themselves were left in place (harmless, occasionally still help) alongside the new
regex safety net.

## 2026-12-17 (cont'd, still later evening) — "In WoW, ..." sentence-opener tic

Same off-topic test session, a different flavor of the exact same repeated-tic problem: nearly
every reply opened with "In WoW, ..."/"In World of Warcraft, ..." as a reflexive sentence starter.
General `SYSTEM_PROMPT` instruction again (not phrase-specific): vary sentence openings, don't lead
with the same phrase reply after reply. 110/110 tests pass. Needs a bridge restart, **not yet
live-retested**.

## 2026-12-17 (cont'd, even later evening) — reflexive "let's talk loot" redirect tic

User enjoyed a string of silly off-topic exchanges (nuking Orgrimmar, AK-47s in WoW) but every
single reply ended with some variant of "let's get back to quests/gear/loot" - fine once, robotic
repeated every single time. Same class as the existing joke-repetition instruction (a tic that's
fine once becomes annoying on repeat) - added a general `SYSTEM_PROMPT` instruction in
`qwenClient.js`: off-topic banter is fine to just enjoy in character, no need to steer back to the
game at the end of every reply, only when it genuinely fits. 110/110 tests pass. Bridge-side only,
needs a restart, **not yet live-retested**.

## 2026-12-17 (cont'd, later evening) — real-person "does X play here" honesty instruction

User noticed Sophie confidently claimed a real streamer (Asmongold) "doesn't play WoW: Forever" -
a real-sounding but totally unverifiable claim (no actual roster of who plays here exists).
Different in kind from the zone/boss-name invention fixes (those are the model inventing a
brand-new specific-sounding fact; this is confidently asserting a yes/no judgment it has no way to
check) - too open-ended to catch by NL-pattern routing (unlike "zone"+"lore", there's no fixed
keyword list for real people's names), so fixed as a general `SYSTEM_PROMPT` addition in
`qwenClient.js` instead, right after the existing vanilla-era grounding sentence: told the model
plainly it has no real data on which real-world people do/don't play here, so it should say so
rather than confidently claiming either way. Explicitly a judgment call, not proven: this project's
track record is that wording-only fixes reliably fail for the *invent-a-new-specific-fact* failure
shape, but this is a different shape (a binary claim, not a new invented proper noun), so a plain
honesty instruction has a real shot even though the same trick failed elsewhere. 110/110 tests
pass (no test asserts the exact `SYSTEM_PROMPT` string). Bridge-side only, no addon file to sync -
needs a bridge restart to take effect, **not yet live-retested**.

## 2026-12-17 (cont'd, evening) — live hallucination fix: "zone lore" questions

Live-caught via bridge.log: "tell me about the lore in this zone" (Teldrassil) fell through to a
completely ungrounded AI ask (no NL pattern matched "zone"+"lore" at all) and the model invented a
fake sub-area, "the Ashen Wastes" (no such place exists) - same "invents a real-sounding specific
place" failure as the 2026-12-12 "Ashen Valley" WHEREAMI hallucination and the Hyjal
"Earthshatterer" boss hallucination ZoneOverview.lua already fixed. Same root-cause-removal pattern
as those and ZoneFactDropper.lua's/ZoneOverview.lua's own 2026-12-07 fixes (wording-only "only
mention it if you're sure" instructions reliably fail against qwen3:8b's think:false behavior,
project-wide, proven 4+ times now): `NaturalLanguageCommand.lua` now catches "zone"+("lore"or
"history") and routes it to the same safe, zero-specific-detail prompt shape instead of a bare ask
- the real zone name is the only grounded fact given, explicitly forbidding any invented NPC/
historical/sub-area detail. 110/110 tests pass, synced to the live AddOns folder, **not yet
live-retested** (needs the user to ask a zone-lore question again and confirm no fake place name
comes back).

## 2026-12-17 (cont'd) — live AddOns sync + `/sophie setup` command

Synced the renamed addon to the live AddOns folder: backed up the archived Claude-build's existing
`AddOns/Sophie` (different codebase, collided on the same folder name and `SophieDB` SavedVariables
global) to `Sophie_ClaudeBuild_backup`, copied the repo's renamed `addon/Sophie` in, removed the old
live `SophieQwen` folder and all 300 stale `SophieQwenSlot####` generated folders, and copied the
bridge's `%APPDATA%\SophieQwen\` config/history/Spotify-auth/caches to `%APPDATA%\Sophie\` (new code
looks there now) — old copy left in place as a backup. User still needs to restart the bridge
process themselves (it was still running pre-rename code) and confirm `Sophie` is ticked in the
in-game AddOns list before `/reload`.

Added `/sophie setup`: shows the `SOPHIE_BRIDGE_MISSING` popup (Ollama/Qwen explanation + copyable
download link) on demand, bypassing its normal once-per-account gating
(`SophieDB.everReceivedBridgeReply`/session flag) meant for the automatic first-timeout nag. User
asked for a way to pull this up again after already having set up once. Also fixed a stale
`"Sophie (Qwen)"` string in the `enableall`/`disableall` help text next to it (missed by the earlier
rename's literal-substring pass since it's spaced differently). 110/110 tests pass, synced live.

## 2026-12-17 — avatar position confirmed fixed; CurseForge prep; addon renamed SophieQwen → Sophie

Confirmed by the user at session start: the 2026-12-16 `BOTTOMLEFT`-anchor avatar/bubble position
fix actually holds. That saga is closed.

Started CurseForge packaging prep (addon-only, not submitted anywhere): found a real gap in
`.pkgmeta` — `convert-sprites.js` and a whole backup sprite-PNG folder
(`sprite_src_new_backup_2026_12_16`) weren't in its `ignore:` list and would have shipped to real
players; fixed. Drafted the actual CurseForge project page text at `docs/CURSEFORGE_LISTING.md`.
`LICENSE` and the local git `user.name` both updated from their `TODO`/placeholder values to the
user's GitHub profile, `dkk0ta`, per explicit instruction.

User then flagged that the addon's actual name was never fixed to just "Sophie" — only the
slash-command *text* had been renamed back on 2026-12-14/15, not the underlying identity. Renamed
for real this time: `addon/SophieQwen/` folder and `.toc` → `addon/Sophie/Sophie.toc`, `.toc` Title/
Category fields, `SophieQwenDB` SavedVariables → `SophieDB`, every `SLASH_SOPHIEQWENx`/
`SlashCmdList.SOPHIEQWENx` pair (one literal substring replace across both halves specifically to
avoid the exact SLASH_/SlashCmdList-pairing bug that broke ~55 commands on 2026-12-15), every
bridge-side mirror (`%APPDATA%\SophieQwen\` paths, `SophieQwenSlot####` prefix,
`SophieQwen_OnReplyChunk` global, `SophieQwenBridge.vbs`, the `sophie-qwen-bridge` process/log tag,
the npm package name), and user-visible text the substring pass couldn't catch (tray icon title/
tooltip, installer console setup messages). Historical/dated files (this changelog, `QWEN_MEMO.md`,
`BASE_STATUS.md`, `docs/PORT_PROGRESS.md`, the already-stale `slot_delivery_redesign_SCOPE.md`, two
test-file comments narrating the 2026-12-14 rename bug) were deliberately left alone as dated
records. `builds/qwen/`, `qwenClient.js`, `X-Sophie-Build: qwen`, and the `// Sophie (Qwen build)`
file-header comment convention were deliberately kept — they're about the model/build, not the
product's name. Full bridge suite re-run after every pass: 110/110 still pass.

**Flagged, not fixed**: this orphans the user's existing `SophieQwenDB` SavedVariables data (no
migration code written — a single pre-release tester's own data, not a real-user-loss scenario
yet). `dist/SophieSetup.exe` is now stale and needs a rebuild before distribution. The user's actual
live WoW AddOns folder still has the OLD `SophieQwen` folder on disk — not synced yet.

## 2026-12-16 (evening) — new 15-expression sprite art shipped; avatar/tail position NOT resolved

New ChatGPT-generated 15-expression art set (12 base moods + 3 shadowform, not yet wired to any
trigger logic) replaced the previous sprite source images. Several real image-pipeline bugs found
and fixed along the way: wrong resize kernel blurred flat pixel-art colors (fixed: nearest-neighbor
kernel); a bottom-edge hard cutoff from the source art's own abrupt silhouette end (fixed: per-column
edge-extend, cloning the last opaque row's color downward — NOT an alpha fade, since
`CompanionSprite.lua`'s renderer always forces full opacity and never draws partial alpha, so a fade
is a silent no-op); a sharp.js pipeline quirk where chaining `.extend()` directly into `.resize()`
without materializing an intermediate buffer silently produced non-square output. Final approach
(after a square-crop attempt shrank faces with too much padding, and a tight content-bbox crop
clipped a thin outline in the source art into looking like a box border): user's explicit
instruction was to stop processing entirely — just resize the whole raw 432x281 source canvas down
to 123x80 (same aspect ratio) with no crop/pad/margin at all. `convert-sprites.js`'s `GRID_W/GRID_H`
and `CompanionSprite.lua`'s `TARGET_H`-derived sizing now support non-square data sets.

**Avatar/tail screen position: many iterations today, ended unresolved/unsatisfying.** The user's
real complaint (bubble is horizontally centered and resizes, so a size-dependent anchor drags the
avatar/tail sideways and down) went through ~8 different fix attempts before landing on what should
be the actual structural fix: `UI.lua`'s `createBubble()` now normalizes the speech bubble frame to
a `BOTTOMLEFT` anchor (using its real resolved `GetLeft()/GetBottom()`, not a guessed offset) right
after positioning it, both at creation and after every drag — so the box only ever grows UP and
RIGHT from that fixed corner instead of down/sideways from a center point. `CompanionSprite.lua`'s
avatar and the tail are back to the simplest original anchor (snug `BOTTOMLEFT + (10,-10)`), which
is now correct because that corner itself never moves for any reply length. 135/135 Lua syntax
passes throughout, synced to the live AddOns folder each round. **User reloaded and was still
disappointed ("reloadded. I am dissapointed")** — this was NOT live-confirmed as actually fixed by
the end of the session; next session should re-verify with the user before assuming this structural
fix actually resolved it, not just claim success from passing syntax tests again.

Lesson for next time (see also `feedback_verify_against_real_state_before_claiming_fixed_2026_12_16`):
multiple rounds this session shipped a position fix calibrated against a *guessed* default (bubble's
coded default position, or the tallest/smallest `SIZE_TIERS` entry) instead of the bubble's actual
real saved position/size — each guess looked reasonable in isolation but broke differently in
practice (overlapping chat UI, "missing" entirely because she rendered in unseen empty screen space,
etc.). A second AI (Codex) was asked to review mid-session and correctly flagged this same pattern.

## 2026-12-16 — CORRECTION: CurseForge is actually needed, not "nice to have"

Said earlier the same day that `SophieSetup.exe` made CurseForge unnecessary for a release (since
`install.js` copies the whole addon as part of setup). That was wrong for the real shipped path:
`installer/sophieSetupEntry.js` (the actual packaged entry point built into `SophieSetup.exe`) says
directly in its own header comment that it assumes the addon already arrived via CurseForge (or
equivalent) — it only finds/saves the AddOns folder path, it never copies the addon itself.
`install.js`'s addon-copying behavior is dev-only, never shipped to a real end user. Corrected in
`CURRENT.md`: CurseForge packaging goes back on the real release-blocker list.

## 2026-12-16 — root-caused and fixed: Ollama-pull failures were nearly invisible

Follow-up to the 2026-12-12 laptop session, where `ensureOllamaAndModel()`'s model pull silently
never completed and the only diagnostic available afterward was an empty `ollama list` — fixed at
the time with a manual `ollama pull qwen3:8b`, but never root-caused in the installer code itself.
Found two real, concrete bugs today:

1. **The manual-fallback message was console.log-only.** `sophieSetupEntry.js`'s `setupAndRun()`
   printed `ollamaStatus.manualStepsNeeded` (e.g. "run `ollama pull` yourself") only to
   `console.log` — invisible on a hidden autostart/tray-relaunch run (no attached console at all),
   and easy to miss even in a visible window, since it stays open with the bridge running in the
   same process rather than closing. The AddOns-folder-detection failure two steps above it in the
   same function already got a `showMessageBoxFn` popup for exactly this reason; the Ollama/model
   step never did. Fixed: now shows the same kind of popup, unconditionally (not just the
   non-interactive case, since even a visible console is easy to miss here).
2. **A failed pull carried zero diagnostic detail.** The fallback message was a flat "run it
   yourself" with no record of what `ollama pull` actually printed before failing - no way to tell
   network failure from disk space from "it never even started." Fixed: `ensureOllamaAndModel` now
   tracks the last real (non-percentage) status line `ollama pull` printed and includes it in the
   fallback message, or says explicitly "no output was captured at all" (itself a useful signal -
   the process was likely killed or never started) when there's nothing to report.

4 new regression tests (`ollamaSetup.test.js` x2, `sophieSetupEntry.test.js` x1), full bridge suite
110/110, 135/135 Lua syntax (installer-only change, no addon files touched). **Not yet live-tested**
— needs a real clean-machine/interrupted-pull scenario to confirm the popup actually fires and the
captured detail is actually useful when a real failure happens.

## 2026-12-16 — command-rename spot-check: full static audit of all 55 real commands

The 2026-12-15 live find was that the `/sophieqwen` -> `/sophie` rename broke ~55 commands because
`SLASH_<KEY><N>` globals and `SlashCmdList.<KEY>` handlers are paired by `<KEY>` name, not by the
command's string text, and the rename pass had inconsistently stripped "QWEN" from some `SLASH_`
variable names without renaming the matching handler keys. That was fixed, then spot-checked live
one command at a time (12/55 by 2026-12-15 evening). Rather than requiring 43 more individual live
tests, did the full structural check that actually catches this specific bug class:

- Extracted every `SLASH_SOPHIEQWENX1 = "/sophie..."` registration (55 total, confirmed against the
  documented count) and every `SlashCmdList.SOPHIEQWENX = function...` handler across the whole
  addon.
- Cross-checked both directions: every registration has a matching handler key, and every non-debug
  handler has a matching registration. Zero orphans either way.
- Checked for duplicate command TEXT across all 55 (two files accidentally claiming the same
  `/sophiex`) — none found.
- Checked for any leftover `"/sophieqwen...\"` string anywhere in the addon — none found.
- Re-ran the existing `debugDispatcherRegistrationSweep.test.js` (the same pairing-by-key bug class,
  for the `*DEBUG` handlers reached through `/sophiedebug <name>` instead of their own `SLASH_`
  entry) — still 1/1 pass.

This closes the item at the level that actually broke last time (the registration/handler-key
pairing), for all 55, not just the 12 already typed in-game. The remaining gap - actually typing
each of the 43 untested ones into WoW chat and confirming the right thing happens - needs a real
session in-game, not something closeable from the code alone.

## 2026-12-16 — avatar anchor "fix" below made it WORSE, reverted same day

Live-tested the `TOP`-anchor change described right below: for every SHORT reply (including the
"Drag me to reposition" placeholder itself), the avatar now sat far below the bubble with a big
constant dead gap ("too much space", "the avatar is at the wrong place") - the `-210` offset was
calibrated for the tallest `SIZE_TIERS` entry, which is wrong for every shorter one. Reverted
`CompanionSprite.lua` back to the original `BOTTOMLEFT`-anchored `sprite:SetPoint("TOPLEFT", bubble,
"BOTTOMLEFT", 10, -10)`. 135/135 Lua syntax tests pass, reverted version synced.

**Reassessment**: the original "bug report" (avatar sitting lower under a long reply than under the
tiny placeholder) was most likely never actually a bug - a bigger reply naturally having more
content below it before the avatar sits is normal behavior for a bubble that resizes to fit its
text, not a defect. No further change planned here unless something more specific than "moves with
reply length" turns up.

## 2026-12-16 — fixed: companion avatar drifted up/down with bubble size (SEE REVERT ABOVE — same day)

Live screenshots (right after the "mark" waypoint test above) showed the companion avatar sitting
noticeably lower, and shifted sideways, under a long reply's speech bubble than under the small
"Drag me to reposition, then /sophie lock." placeholder bubble - with the bubble's own saved
position completely unchanged between the two. Root cause: `CompanionSprite.lua`'s `createSprite()`
anchored the avatar to the bubble's `BOTTOMLEFT` corner (`sprite:SetPoint("TOPLEFT", bubble,
"BOTTOMLEFT", 10, -10)`), but `UI.lua`'s bubble resizes between seven `SIZE_TIERS` (180x70 up to
340x200) depending on how long the current reply's teaser text is - every corner of a frame except
its own single real anchor point moves when `SetSize` changes its dimensions. The bubble's real
anchor is `TOP` (center-top, set once in `createBubble`, preserved through drags) - that's the only
point that stays fixed across every resize.

Fixed by anchoring the avatar to the bubble's `TOP` point instead of `BOTTOMLEFT`, with a fixed
`-210` y-offset (clears even the tallest 200px tier with a 10px gap) instead of one that scales
with the bubble's current height. The avatar now sits at one constant screen position regardless of
how long the current reply is. 135/135 Lua syntax tests pass. Synced `CompanionSprite.lua` to the
live AddOns folder. **Not yet live-retested.**

## 2026-12-16 — fixed: "mark X Y in zone" was a hallucinated no-op, not a real waypoint

Live report from chat log: user typed "sophie mark 58.9 78.4 in winterspring" and Sophie replied
"Marking you down, level 58.9, 78.4..." — but nothing appeared on the map. Root cause:
`DirectionArrow.lua` only ever had the *receiving* half of its waypoint system built —
`ns.ExtractWaypointMarker` parses `[[SOPHIE_WAYPOINT mapId=X x=Y y=Z label="..."]]` out of an AI
reply and places a real `C_Map.SetUserWaypoint` — but nothing (not the bridge's system prompt, not
any NL routing in the addon) ever told the AI that marker exists or when to emit it. So "mark X Y
in zone" fell straight through to plain conversational chat, which just wrote a confident-sounding
sentence with zero grounding and no action behind it.

Fixed by not routing this through the AI at all: added `tryWaypointMark` in
`NaturalLanguageCommand.lua`, checked early in `localMatch` (before `ACTIONS`/relay/AI
fallthrough). It regex-parses `mark <x> <y> ... in <zone>` directly — exact numeric coordinates and
a named zone are data already present in the request, not a judgment call the way "point me to
Ironforge" is — looks the zone up case-insensitively in `ns.ZONE_MAP_IDS` (the same table
`ZoneMapAutoDiscovery.lua` fills in automatically the first time the player visits a zone),
normalizes 0-100-scale coordinates (what the user gave, and what most coordinate addons show) down
to Blizzard's 0-1 scale, and calls `ns.StartDirectionTracking` directly. If the zone isn't in the
table yet (never visited), it now says so explicitly ("I don't have a map ID for ... yet - visit it
once...") instead of silently falling through to the AI's confident fake success.

135/135 Lua syntax tests pass. Synced `NaturalLanguageCommand.lua` to the live AddOns folder.
**Live-confirmed 2026-12-16** — user tried it in Eastern Plaguelands; first attempt silently fell
through to the AI because the running session still had the pre-fix file loaded in memory (as
usual, a Lua sync only takes effect after `/reload`/relog), and a second attempt dropped the word
"mark" entirely so it never matched. After `/reload` and including "mark", `mark 0.7169 0.4962 in
eastern plaguelands` placed a real waypoint.

## 2026-12-16 — code review: swept CHAT_MSG_* handlers for the secret-string crash class

Following up on last night's `SophieRelay.lua` CHAT_MSG_RAID crash fix (same bug class), swept
every file in the addon that registers a `CHAT_MSG_*` event for the same unguarded pattern: a
plain `type(x) == "string"` check is true for a secret-protected string too, so indexing it
(`:sub()`, `:match()`) or even `tostring()`-ing it throws. No live raid to retest against (user is
off raiding for a few days) - this is a defensive fix for a pattern already proven to occur live,
not yet re-triggered live itself. Five files had the gap, all fixed with the same
`isUsableString`/`issecretvalue` guard already established in `DungeonBossBriefing.lua`/
`SophieRelay.lua`, and all synced to the live AddOns folder:

- **`Connections.lua`** — `CHAT_MSG_WHISPER` handler and its `connChatFilter` both only did a
  plain `type()` check on `text`/`sender` before `:sub()`.
- **`GuildBankScanner.lua`** — `CHAT_MSG_ADDON` handler had NO type check at all on `prefix`/
  `text`/`sender` before comparing (`~=`), indexing (`:sub()`), or using as a table key.
- **`ArathiBasinFlagAlert.lua`** — `parseAssault()` (fed by `CHAT_MSG_BG_SYSTEM_HORDE/ALLIANCE`)
  only did a plain `type()` check before `:match()`.
- **`InstanceRecap.lua`** — `CHAT_MSG_LOOT` handler only did a plain `type()` check before
  `:match()`.
- **`LanguageCheck.lua`** (diagnostic-only, armed via `/sophiedebug langcheck`) — passed
  `text`/`sender`/`languageName` straight into `tostring()` with no guard at all; `tostring()`
  throws on a secret value the same way indexing does.

135/135 Lua syntax tests still pass. **Not live-tested** — none of these five code paths have a
confirmed live secret-string repro yet (only `SophieRelay.lua`'s `CHAT_MSG_RAID` path does, from
last night); this closes the same bug class pre-emptively everywhere else it could occur, rather
than waiting for each one to crash in the wild first.

### Follow-up same day: extended the sweep past `CHAT_MSG_*` to `UnitName()`-based nameplate scans
Checked every other registered event across the addon (combat/trade/mail/loot/quest events) for
the same pattern - none of those carry secret-prone string args. But two files share a
`fullUnitName(unit)` helper (`EnemyPlayerAlert.lua`, copied into `NpcWatch.lua`) that guarded the
unit's `surname` against `issecretvalue` but NOT its `first` name - the exact same class of gap
that caused last night's live `DungeonBossBriefing.lua` boss-name bug, except here it runs on
every nameplate-scan poll (not just a one-time boss-name read), which is precisely the
circumstance where `UnitName` on a nameplate unit goes secret. Fixed both call sites with the same
guard. 135/135 Lua syntax tests still pass, synced to the live AddOns folder. Not live-tested.

A third copy of the identical `fullUnitName` helper turned up in `KillTracker.lua`, called on
`"target"` during kill tracking - same unguarded `first` name, same fix applied. Checked every
other nameplate-scanning file (`BetChallenge.lua`, `PveNemesis.lua`, `RaidPrepAdvisor.lua`,
`WorldBossSighting.lua`, `ElitePresenceWarning.lua`, `CompanionReactions.lua`,
`NearbyPlayerActivity.lua`, `GatheringNodePing.lua`) for any other `UnitName()` call - none found;
those only ever read `UnitGUID`, already guarded. 135/135 still pass, synced.

Checked every combat-log event handler too. Only `DeathRecap.lua` actually registers
`COMBAT_LOG_EVENT_UNFILTERED` (every other file that mentions it is a comment explaining why it
deliberately avoids that registration, after past `ADDON_ACTION_FORBIDDEN` incidents) - and that
code path is dead (`DISABLED = true`, never runs). Its `onCombatLog()` compared `destGUID` with
`~=` with no type/secret check first - same comparison-throws pattern as the rest of this sweep.
Fixed for consistency even though nothing can hit it live today, so it's not a fresh landmine if
this ever gets re-enabled. 135/135 still pass, synced.

### Follow-up same day: comparison-throws gap on GUID/classification across every nameplate scanner
Went looking specifically for secret-value *comparisons* (`==`/`~=`) and table-key uses, not just
indexing/`tostring()`, across every file that scans nameplates or reads unit data. Found real gaps
in nine files, all fixed with the same `type(x) == "string" and not issecretvalue(x)` guard before
the comparison/table-use, all 135/135 syntax-tested and synced to the live AddOns folder:

- **`SophieRelay.lua`** - `guid` (the chat event's own 12th positional arg, from the SAME event
  whose text/sender were live-confirmed secret-tainted mid-raid) was only type()-checked before
  `isSelf()` compared it with `==`. Also fixed `describeSelfCheck()`'s `tostring(guid)`, which
  throws on a secret value exactly like indexing does.
- **`EnemyPlayerAlert.lua`** - nameplate-scan `guid` used as a table key (`recentSightings`,
  `seenGuidsThisSession`, `lastPinged`) with only a plain `type()` check.
- **`GatheringNodePing.lua`** - `UnitName("mouseover")` used as a table key in `relevantNode()`
  and concatenated in `say()`, plus the debug dump's `string.format("%s", ...)`, all unguarded.
- **`BetChallenge.lua`, `CompanionReactions.lua`, `ElitePresenceWarning.lua`, `NearbyQuestNpc.lua`
  (two spots), `RaidPrepAdvisor.lua`, `WorldBossSighting.lua`** - every one of these compares
  `UnitClassification`'s return directly (`classification == "worldboss"` or
  `RARE_CLASSIFICATIONS[classification]`) with only an `okClass` check, no secret-value guard -
  exactly the theoretical risk `DungeonBossBriefing.lua`'s own 2026-12-11 header comment already
  named for this API, just never actually closed in these other files. `NearbyQuestNpc.lua` also
  had the same `name`-as-table-key/concat gap in two places (the live scan and its debug dump).

This closes the sweep: every registered event in the addon (chat, nameplate `UnitName`/`UnitGUID`/
`UnitClassification`, combat-log) and every direct comparison/table-key use of a secret-prone value
has now been checked for this exact crash class. None of today's fixes are live-tested (no raid
available this week) - all are grounded in the one confirmed live crash (`SophieRelay.lua`'s
`CHAT_MSG_RAID` handler, 2026-12-15) plus the same risk category `DungeonBossBriefing.lua` already
named for `UnitClassification`.

## 2026-12-15 evening — live Onyxia raid session: 3 real bugs found and fixed via live play.

### `QuestSummary.lua` fabrication — fixed, not yet re-tested
Live bridge.log evidence (quest "Brotherly Love", real objective text only
`"0/1 Commander Louis Philips slain"`): the model invented a level, a location ("Ironforge"), and a
turn-in NPC — a DIFFERENT invented NPC name across two separate runs ("Ironforge Quartermaster"
then "Ironforge Militia Captain"), proving it was guessing, not recalling. The "using ONLY that"
instruction alone didn't stop it. Fixed by explicitly listing what NOT to add (turn-in NPC, level,
elite/rarity, location) unless that literal detail is in the objective text. Synced to live AddOns.

### `SophieRelay.lua` live crash, spammed every ~10s mid-raid — fixed and confirmed
`CHAT_MSG_RAID`'s `text`/`sender` args came through as secret-protected strings during the Onyxia
raid; `type(text) == "string"` is true for a secret value too, so the old check let it through, then
`text:sub(...)` threw. Same bug class as `DungeonBossBriefing.lua`'s 2026-12-11 `isUsableString`
fix, just missed here. Added the same guard. **Live-confirmed**: user reloaded, error spam gone.

### `DungeonBossBriefing.lua` — Onyxia never briefed, root-caused and fixed
`/sophiedebug boss` live evidence: `classification=worldboss`, `targetInCombat=true`,
`playerInCombat=true` all resolved correctly for Onyxia, but `UnitName("target")` was permanently
secret-protected for her specifically, even mid-fight — and all three detection paths
(`checkBossTokens`/`checkTargetBoss`/nameplate scan) required a real, readable name before firing at
all. The readiness line never actually needed her real name (it's generic flavor, not lore or a
mechanic), so switched to falling back to a fixed `"this boss"` placeholder instead of requiring
`isUsableString(name)` to gate firing — unblocks the feature without ever guessing a name. Synced to
live AddOns, not yet re-tested (next Onyxia pull will confirm).

### Stale Options-panel label fixed
`dungeonBossBriefing`'s label still said "(needs the AI)" even though it's been zero-AI since the
2026-12-09 hallucination fix. Reworded to "no AI", matching every sibling feature's label format.

### Status at end of session
Lua syntax: 135/135 (unchanged file count). Bridge test suite not re-run tonight (all three fixes
were live Lua-only changes, verified via syntax parse + direct in-game reload). All four fixes
synced to the live AddOns folder. User was asked a "just curious" Chinese-translation scoping
question — answered (AI-reply translation is cheap, full UI localization is a real multi-session
project, no action taken, correctly deferred as a "ship first" non-priority) and dropped, no code
changed for it.

## 2026-12-15 — working through Codex's review list: setup-exe reprovisioning, lock-handoff race,
## TalentAdvisor wording, and a MAJOR live-tested find: the command rename itself was broken.
## Full detail in CURRENT.md; this is the summary.

### Setup-exe reprovisioning bug (Codex priority #1) — fixed, not yet live-tested
`installer/sophieSetupEntry.js`'s `setupAndRun()` now takes a fast path straight into the bridge on
a normal restart/login once setup has completed once, instead of re-running Ollama/model
provisioning and AddOns-folder detection on every launch. Fixes a silent model-overwrite risk and
an invisible-hang risk (readline prompt under a hidden autostart run with no terminal). Added a
"Run Setup Again" tray item (`trayActions.js`) for explicit repair. New tests in
`installer/test/sophieSetupEntry.test.js`.

### Restart/lock-handoff race (Codex priority #2) — fixed, not yet live-tested
`trayActions.js`'s `restartBridge()`/`runSetupAgain()` used to spawn the replacement process and
then exit, relying on OS-scheduling timing for the old process's lock release to beat the new
process's startup. Now releases the PID lock explicitly and synchronously BEFORE spawning the
replacement, removing the timing dependency entirely. New tests in `bridge/test/trayActions.test.js`.

### TalentAdvisor disabled-vs-removed wording — resolved
User's explicit decision: keep it shipped exactly as-is (real feature, real toggle, off by
default) — no code change. Only fix needed was this changelog's own earlier "scrapped" wording
(see the 2026-12-14 entry below), which read as removed. Reworded for consistency.

### MAJOR FIND (live-tested): the `/sophieqwen` -> `/sophie` command rename broke ~55 commands
Live-testing in WoW (the exact check Codex's review called for and the Node/Lua-syntax test suite
could never do) found `/sophiegear` and `/sophiedebug` both gave WoW's "Unknown command" error
after the rename, despite their `SLASH_` globals holding the correct-looking text on inspection via
`/run`. Root cause: WoW pairs a `SLASH_<KEY><N>` global with its `SlashCmdList.<KEY>` handler **by
that `<KEY>` name**, not by the command's string text. The 2026-12-14 rename pass changed the
command TEXT and, inconsistently, also stripped "QWEN" from many `SLASH_` variable NAMES - but
never renamed the matching `SlashCmdList.SOPHIEQWENXXX` handler keys to match, breaking the pairing
for every affected command while leaving an orphaned-but-correct-looking `SLASH_` global behind (a
`/run print(...)` echo on it, the thing I checked first, could not reveal this). A mechanical
SLASH_/SlashCmdList name-pairing scan across the whole addon found **55 broken commands across 48
files** - essentially every feature-specific slash command except the bare `/sophie`. Fixed by
restoring "QWEN" into each affected `SLASH_` variable's NAME only, keeping its already-renamed
command TEXT untouched - a one-line, fully mechanical fix per command, since nothing in the
codebase ever reads a `SLASH_` variable except WoW's own internal registration. Also fixed 2
existing regression tests (`auctionScanFastScan.test.js`, `sophieRelayTwoWordNames.test.js`) that
had themselves been "corrected" by the same rename pass to assert the exact same broken pairing as
passing - a real test-suite blind spot that only live testing surfaced. Synced to the live AddOns
folder. LIVE-CONFIRMED (2026-12-15): `/sophiedebug` now prints the full feature-status dump and
`/sophiegear` now prints "Empty slots: SecondaryHand" - both were confirmed broken before this fix.

### Quick-ask console button: "|" separator + missing slash-command support - fixed, live bug report
User tried adding a one-click `/reload` button via the console's "Label | phrase" box and it was
rejected. The `|` split itself worked fine in isolation (tested directly) - the real problems were
(1) `|` needs Shift+Backslash on most layouts, a genuine "I don't know how to type that" usability
issue, and (2) even a correctly-typed `/reload` phrase would only ever have been asked to Sophie as
a literal question, never actually run as a real WoW command - the feature never supported that.
Fixed both: separator changed to a comma (no migration - saved buttons are stored pre-split, never
as the raw typed string); new `dispatchQuickAsk()` in `Console.lua` runs any phrase starting with
`/` as a real slash command via `ChatFrame1:Execute()` instead of asking the AI, used by both
quick-ask buttons and the console's free-text input. 3 existing tests updated, 2 new tests added.
Synced, not yet live-retested.

### Spotify auto-play - resolved, made configurable (not just decided)
User's explicit decision: default behavior stays exactly as-is (auto-plays immediately), but it's
now a real per-player checkbox - new `spotifyShareAutoplay` Features.lua entry (default ON),
separate from `spotifyControl` (which also covers unrelated manual `/sophiespotify` commands, so
turning off auto-play alone no longer means giving those up too). Turning it off still shows the
toast, just skips the actual play attempt. New regression test confirms that. Synced, not yet
live-retested.

### Live-test round, part 3: quick-ask button real LUA error + Options panel naming
Live-testing the quick-ask fix immediately surfaced a second real bug the test suite couldn't
catch (same category as the command-rename find): `Frame:Execute()` is a **retail-only
(Dragonflight+) widget method** - this client (pre-Cataclysm-era, `## Interface: 16001`) doesn't
have it, so clicking a "/"-prefixed quick-ask button threw `attempt to call a nil value` instead of
running the command. Fixed with the portable path WoW's own chat edit box has used since vanilla:
`ChatFrame1EditBox:SetText(phrase)` then `ChatEdit_SendText(ChatFrame1EditBox, 0)`. Updated both
regression tests in `consoleQuickAskPopup.test.js` to stub `ChatEdit_SendText`/`SetText` instead of
the nonexistent `Execute`. 110/110 bridge test files, 135/135 Lua syntax. Synced.
**LIVE-CONFIRMED (2026-12-15): the quick-ask "/reload" button now actually reloads, no error.**

Also fixed (user noticed while testing): the Options panel said "Sophie (Qwen)" /
"Sophie Qwen - Quality of Life" - renamed both to just "Sophie" / "Sophie - Quality of Life"
(`UI.lua`'s `registerSettings()`, `QualityOfLife.lua`'s subcategory-fallback label). No test
depended on the old strings. Synced. **LIVE-CONFIRMED (2026-12-15): Options now shows "Sophie".**

### Command-rename spot-check round 2 (all pass) + a real hallucination caught along the way
User tested 10 more mechanically-fixed commands across 10 different files
(`/sophiegold`, `/sophiekills`, `/sophiebags`, `/sophiemarket`, `/sophiecraft`,
`/sophielockouts`, `/sophierecap`, `/sophietrade`, `/sophiebet`, `/sophielfg`) - all 10 work.
Combined with `/sophiedebug`/`/sophiegear` from the first round, that's 12/55 individually
confirmed; the rest were fixed by the same verified mechanical transformation.

While reviewing the pasted chat log for that test, found a real hallucination: `ItemFlavorText.lua`
invented "A draenei alchemist's last offering before the Shadowmoon fell" for **Greater Mana
Potion** - a plain vanilla item with zero draenei/Outland connection (draenei and Shadowmoon
Valley are Burning Crusade content; this server runs vanilla/Classic-era only). Root cause: this
prompt (`buildFlavorPrompt`) was the one ambient-flavor prompt in the whole codebase with NO
guardrail at all on what it could invent - every sibling prompt (`QuestLoreCommentary.lua`,
`ZoneOverview.lua`) already forbids naming a specific race/faction/place/event and states the
vanilla-only era explicitly; this one just said "be understated" and hoped. Fixed by adding the
same guardrail. Lua syntax: 135/135 (no dedicated behavioral test existed for this prompt's
wording, matching the other hardened files - none of them are tested that way either). Synced, not
yet live-retested.

### Setup-exe + lock-handoff race fixes - LIVE-CONFIRMED
Both fixes from earlier today are now confirmed against the real `bridge.log`, not just code:
- `node installer/sophieSetupEntry.js` (no flag) skipped the Ollama/model provisioning entirely
  and went straight to "Starting..." - the fast-path fix working.
- `node installer/sophieSetupEntry.js --setup` re-ran full provisioning and correctly kept the
  player's own saved model (`qwen3:8b`), confirming the repair-run fix.
- Both attempts correctly refused to start a second bridge via the instance lock, with zero
  disruption to the real running process (tested deliberately alongside the live production
  bridge, not in isolation).
- The tray's real "Restart Bridge" button: `bridge.log` shows
  `tray "Restart Bridge" clicked - relaunching.` immediately followed (351ms later) by the NEW
  process's `polling every 150ms` - no "already running" rejection, no gap. Confirms the
  release-before-spawn fix closes the race exactly as designed.
- One real incident during this test, not a bug: clicking tray "Exit" (not "Restart Bridge")
  fully shuts the bridge down with no respawn, by design - this left the bridge offline for ~9
  minutes until caught via `bridge.log` and manually relaunched. No data lost.

### DM scammer check (ScamWhisperDetector) - removed completely, user's call
User's complaint: it fired the AI-grading check on ordinary whispers from real people in regular
conversation, same annoying pattern as the old trade-chat spam filter. Not worth tuning - removed
outright. Deleted `ScamWhisperDetector.lua`; stripped its `.toc` line, `Features.lua` checkbox,
`DebugDispatcher.lua` debug entry, and the `UI.lua` reply-pipeline hook for its
`[[SOPHIE_SCAMCHECK]]` marker. Cleaned up stale comments in `Connections.lua`/`SophieRelay.lua`
that explained an exemption for a file that no longer exists. Removed the now-dead exemption test
block in `connections.test.js` and the filename reference in `luaSyntax.test.js`. 110/110 bridge
test files, 135/135 Lua syntax (one fewer file than before, as expected). Synced to the live
AddOns folder - file confirmed gone there too.

### Distribution: real download URL, CurseForge+GitHub plan confirmed
User's decision (asked directly): ship on both - GitHub Releases hosts the full `SophieSetup.exe`,
CurseForge will eventually host the addon-only package and link back to GitHub for the bridge
(CurseForge can't host a Node/Ollama installer). `Core.lua`'s placeholder
`ns.BRIDGE_DOWNLOAD_URL` now points at `https://github.com/dkk0ta/sophie/releases`. No test
referenced the placeholder string, so no test changes needed. Synced to the live AddOns folder.
Deliberately NOT built yet (CurseForge is explicitly "eventually," not now): a CurseForge-ready
addon zip/packaging script, and an addon↔bridge version-compatibility check (the wire protocol in
`docs/PROTOCOL.md` carries no version field today - adding one is a real protocol change, not a
quick fix; both sides already carry an independent version number -
`SophieQwen.toc`'s `## Version: 0.1.0-base`, `bridge/package.json`'s `"version": "0.1.0"` - just
nothing cross-checks them yet). Still unverified: a genuinely clean-Windows-profile run of the exe
- that needs an actual person running it, not code review.

## 2026-12-14 (late night) — single-exe packaging finished, GitHub repo set up (private), full
## privacy/PII sweep, AI-vibecode comment cleanup across the whole codebase, in-game commands
## renamed, Codex deep review. Full detail in CURRENT.md; this is the summary.

### Single-exe packaging + installer entry point
`installer/sophieSetupEntry.js` + `installer/buildExe.js` (using `@yao-pkg/pkg`) package the
bridge into one real `SophieSetup.exe`: detects/saves the AddOns folder, sets up Ollama + the
hardware-appropriate model with real version transparency, writes its own autostart, then becomes
the running bridge in the same process. Tested end-to-end (tray icon, pixel polling, real Ollama
version detection) with the real production bridge safely restored afterward. Two packaging bugs
found and fixed: systray2's native helper can't spawn from pkg's virtual snapshot path (`copyDir:
true` fixes it); `pkg.assets` globs in `package.json` resolve against cwd, not the `-c` config
path, so `buildExe.js` must `cwd` into `bridge/` explicitly.

### GitHub repo created (private) + git identity set
Installed and authenticated `gh` CLI, created the repo private as `sophie` (renamed from the
initial `sophie-qwen`), local git remote updated to match. No git identity existed on this machine
at all - set LOCAL to this repo only (not `--global`), with a placeholder author name and a
real email the user chose. Initial commit made (316 files) - **this commit predates the privacy
sweep and comment cleanup below, so it's stale**. MIT LICENSE added (recommended, not yet decided
as final). **Repo must stay PRIVATE and nothing gets pushed without explicit go-ahead** - asked
once, no answer yet.

### Full privacy/PII sweep
Removed every real personal and character/realm name from the tracked source tree (replaced with
placeholders like "Jane Doe"/"Alex Testrealm"). Confirmed via repeated `grep` passes that zero
occurrences remain. No secrets/API keys/tokens found anywhere in the tree (Spotify credentials only
ever live in `%APPDATA%\SophieQwen\config.json`, never the repo).

### AI-vibecode comment cleanup (full pass, whole codebase)
Rewrote every dated dev-diary-style comment ("REAL BUG FOUND LIVE 2026-12-XX", "CONFIRMED LIVE",
"Codex review", "user's own ask/idea", "laptop code review") across every addon `.lua` file, every
`bridge/src/*.js` file, `installer/buildExe.js`, and ~15 test files with heavier narration -
stripping the dateline/incident framing while preserving every real technical reason the code is
shaped the way it is. ~63 files fixed by a safe mechanical script first; the rest by hand,
file-by-file, since a generic regex risked mangling sentences with multiple dashes. Caught and
fixed one real regression the cleanup itself introduced: a test
(`coreThinkingMarkerDetection.test.js`) sliced Core.lua using a comment string that had just been
removed, which silently widened its test boundary instead of failing - re-anchored to a stable
function name instead. Two full local backups kept outside git for safety:
`Sophie/backups/sophie_backup_pre_git_2026-12-14` (original, pre-sweep) and
`Sophie/backups/sophie_backup_git_version_2026-12-14` (current, refreshed after cleanup finished).

### In-game command rename: /sophieqwen -> /sophie
Every slash command a player types or sees renamed from `/sophieqwen...` to `/sophie...` (94
files, 367 mechanical literal-string replacements) - internal-only identifiers (addon folder name,
SavedVariables table, Lua function names) deliberately left untouched to avoid risking existing
players' saved data. **Not yet live-tested in an actual WoW client** - only verified via the Node
test suite and Lua syntax parser, which don't exercise real slash-command registration.

### Codex deep review (source-only, no tests run, no live testing)
Full review at `.agent/codex_deep_review_claude_work_2026-12-14.txt`. Verdict: meaningful progress,
not yet release-ready. Highest-priority finding: the packaged setup exe is also the permanent
login/restart entry point, but its entry function still runs full provisioning
(`ensureOllamaAndModel()`, including an `ollama pull` call) on every single launch, not just
first-run - can silently overwrite a user's chosen model on every restart, and can hang invisibly
on a hidden autostart launch if AddOns-folder detection ever fails and falls back to terminal
input. Also flagged: a plausible (unreproduced) race in the restart/lock handoff; no in-game smoke
test or compatibility aliases for the command rename above; TalentAdvisor is disabled-by-default
but still shipped, not actually removed; Spotify share-receive auto-plays with no confirmation
step (a product decision, not a bug); distribution is still an unverified design (placeholder
download URL, no real CurseForge archive tested, no addon/bridge version-compatibility contract).
Full ordered list of next checks is in the review file and in CURRENT.md.

### Status at end of session
Full bridge suite 110/110 (one `wowtbc/client.test.js` live-network test is flaky/order-dependent,
confirmed fine in isolation - not a real failure). Lua syntax 136/136. Synced to the live desktop
AddOns folder. Nothing from this entire session has been live-tested in an actual running WoW
client yet - everything above is verified only via the Node test suite and Lua syntax parser.
Tomorrow's priorities are listed at the top of CURRENT.md, in Codex's recommended order.

## 2026-12-13/14 — cross-player relay matured (AH-watch, inventory check), real two-machine
## bugs fixed, 1-hour release-hardening pass. Full detail in CURRENT.md; this is the summary.

### 2026-12-13: relay transport fixed for real, two new relay features shipped
- `SophieRelay.lua`'s whisper+party/raid transport, built 2026-12-12, confirmed working BOTH
  directions between two real machines after a self-echo bug traced to a genuine WoW client quirk
  on the laptop's Free Trial account: `UnitName`/`UnitFullName` both truncate the two-word name
  "Jane Doe" down to "Sophie" - no name-string comparison could ever self-match reliably. Fixed
  by checking the chat event's own GUID against `UnitGUID("player")` first, names only as fallback.
- `AuctionFriendWatch.lua` (AH-watchlist sharing between trusted contacts) shipped and, after a
  `ns.RelaySendAny` dual-send fix and a dedupe window, confirmed working live both directions.

### 2026-12-14: AH-scan timeout-starvation investigated and PARKED (user's own call)
A real, currently-listed AH item never appeared in a completed slow scan. Added real diagnostics
(distinguish "confirmed empty" from "no server response in time"), shipped a bounded one-shot
retry pass (32 starved items -> 18 on the same scan), checked and ruled out an `isCommodity`
misclassification theory. A small tail (~0.3-0.5%) still occasionally misses - left as a known,
low-severity gap after a full day of iteration; the user's own call to stop chasing it.

### 2026-12-14: cross-player inventory check built and LIVE-CONFIRMED both directions
New `InventoryCheck.lua` - a one-shot "how many of X do you have" question between trusted relay
contacts, deliberately simple (no persisted state, no cooldown), built entirely on
`SophieRelay.lua`'s existing envelope API. Live-tested both directions (desktop<->laptop) with
accurate multi-item counts (Hearthstone: 1, Demonic Rune: 10, multi-word item name). Along the way,
found and fixed a real bug: `ScamWhisperDetector.lua` ran every incoming relay envelope through the
LLM scam-check unnecessarily, which on the laptop's slower CPU produced a false "no response after
60s" + auto-pause for an already-successful reply. Fixed with a new `ns.IsRelayMessage()` early-out.

### 2026-12-14: 1-hour release-hardening pass (user-directed, no live WoW testing)
- `talentAdvisor` disabled by default (user's call) - still fully shipped and working, just
  defaulted off in `Features.lua` until the player turns it on themselves. (2026-12-15: reworded
  from this entry's original "scrapped," which read as removed - Codex's source review flagged the
  mismatch between that word and the feature still being listed in the `.toc` and fully functional
  behind its own toggle. Nothing about the feature itself changed, only this wording.)
- Real installer bug fixed: `installer/ollamaSetup.js` always pulled the 8B model regardless of
  hardware - exactly what slowed the laptop earlier the same day. New `pickModelForHardware()`
  picks a smaller model (`qwen2.5:1.5b`) below a 16GB RAM / 6-core threshold.
- CurseForge/WoWUp packaging structure added (`.pkgmeta`, `.toc` metadata fields) with the real
  structural limitation documented, not solved: CurseForge can package/update the addon only, never
  the separate Node bridge/Ollama dependency - no version-mismatch detection exists yet (design
  proposal written, not built - too close to the session's own hard deadline to risk the live wire
  protocol).
- Two review agents found and fixed real bugs with no live WoW access: a "where am I" NL-routing
  false-positive (misrouted unrelated sentences containing both "where" and "am i"/"i am" anywhere),
  a small defensive gap in `DungeonBossBriefing.lua`'s debug command, and - the most consequential -
  the bridge had NO top-level `uncaughtException`/`unhandledRejection` handler at all (a tray-icon
  library failure could silently kill the whole process) and its stale-lock check only verified "is
  some PID alive," not "is it actually still a bridge" - the exact bug hit live earlier that day
  when Windows reused a dead bridge's PID for an unrelated process. Both fixed, both tested.
- `.gitignore` hardened (defense-in-depth), full repo-wide secret scan confirmed clean, no LICENSE
  chosen (left as the user's own decision, MIT recommended).
- Full bridge suite 104/104 throughout. All addon-side fixes synced to desktop's live AddOns folder
  and sent to the laptop's own Claude session for parallel application.

## 2026-12-12/13 — first real second-machine install, full chain of live bugs found and fixed

### Raid loot data + hallucination fixes (content patch added Hyjal Summit, Barrow Deeps, Onyxia update)
- New `DungeonFallback/Raids.lua`, hand-ported from the live `ForeverDungeonJournal` addon's own
  `Systems/Raids.lua` read directly off disk: real boss rosters + loot for Barrow Deeps, Hyjal
  Summit (all 13 bosses), and Onyxia's Lair. `DungeonLookup.lua`'s `AnswerDungeonLoot` extended with
  a raid-aware fallback path, tagged "(offline raid data)". Found and fixed a real Lua bug along the
  way: `local a, b = cond and f(x)` silently truncates `f`'s second return value (`and`/`or` only
  ever yield one value in Lua) - fixed with an explicit `if cond then a, b = f(x) end`.
- Live-reported hallucination: entering Hyjal Summit, Sophie invented a boss "the Earthshatterer"
  that doesn't exist. Root-caused in two parts via bridge.log (not guessed): (1) `ZoneOverview.lua`
  now skips its "first time in this zone" AI ask entirely inside any dungeon/raid instance; (2) the
  actual trigger was a direct player question "what bosses are in Hyjal Summit?" that matched no
  existing NL trigger at all and fell through to a plain AI ask - added a real trigger routing it to
  the new local raid-data lookup instead. LIVE-CONFIRMED via screenshot (correct 13-boss roster).
- A third instance of the same hallucination class: voice-dictated "sophie where I am right?" missed
  the `WHEREAMI` action's exact "where am i" pattern (word order swapped), fell through to a plain AI
  ask, invented a fake zone. Fixed with a forgiving "where" + ("am i" or "i am") fallback check.

### Installer gap found on the user's actual second machine (laptop)
- Laptop install went quiet (`AUTOMATIC QUEUE PAUSED (transport failing)`, unanswered manual
  questions) - root cause: `installer/install.js` never ran or even mentioned the required one-time
  per-machine pixel-grid calibration (`/sophieqwen calibrate` + `node installer/calibrate.js`).
  `bridge/src/config.js`'s default calibration is explicitly a hand-measurement from the original
  desktop, "NOT universal." Fixed `install.js`'s completion message to spell out the 4-step
  calibration process as required, not optional.
- After calibrating, found and fixed, in order, live on the laptop: the bridge process wasn't even
  running (autostart `.vbs` never launched it - ran `node main.js` directly to see real output); the
  Ollama model was never actually pulled despite Ollama itself installing fine (`ollama pull
  qwen3:8b`); the laptop's old CPU-only hardware (confirmed via Task Manager: 96% CPU, 0% GPU during
  a real request) is too slow for an 8B model within any usable timeout. Switched that one machine's
  `%APPDATA%\SophieQwen\config.json` → `llm.model` to `qwen2.5:1.5b` (no code change needed - the
  config's existing per-machine override already supported this). User's call: left
  `SlotWatcher.lua`'s fixed 30s/38s one-shot text-delivery window as-is despite this smaller model
  occasionally exceeding it (voice always arrives via its own path; bubble text occasionally doesn't
  on this slower machine) - acceptable for a secondary/test machine.

### SophieRelay.lua - real bugs found during the actual two-player test
- WoW: Forever character names can be TWO WORDS (a first name + a surname - confirmed live by
  successfully `/w`-ing a real online character using both words). The `send` command's parser
  assumed the target name was always exactly one word, silently mangling any two-word contact's name
  and producing WoW's own "no player named" error even for a real, online, already-trusted contact.
  `add`/`remove`/`list` never had this bug (no re-split there). Fixed by preferring the longest
  already-trusted name as a whole-word prefix of the remainder, falling back to the old single-word
  split only when nothing trusted matches.
- `/sophieqwenrelaydebug`'s `SlashCmdList` handler existed but its `SLASH_...1` registration was
  never set, so WoW never recognized it as a real command at all.
- The receiving side used to silently do nothing when an incoming relay's sender didn't exactly
  match the trusted list (e.g. a case/spacing/realm-suffix mismatch) - indistinguishable from the
  message never arriving. Now prints the real raw sender name and says plainly it isn't trusted,
  so a format mismatch is visible instead of a silent no-op.
- 8 new real-Lua-VM regression tests (`sophieRelayTwoWordNames.test.js`). Full suite 101/101.
  One-direction relay (desktop → laptop) LIVE-CONFIRMED via screenshot; reverse direction still
  pending a clean retest with the latest fix on the laptop.

## 2026-11-25 (part 5 — user override on code reuse, then ported 70 of the original ~110 Sophie feature files)

### Policy change, not a bug
The user explicitly overrode the previous "nothing from the Sophie 1.0 / Witchcraft build" rule,
with a correction to its premise: `witchcraft/Sophie/*.lua` (the ~110 feature files) is the user's
OWN original work from 2-3 weeks of prior sessions, not "Witchcraft" - Witchcraft was only ever
the bridge/transport underneath it, which this build already fully replaced. Revised rule: full
port of `witchcraft/Sophie/*.lua` (logic, behavior, bugfixes and all), zero reuse of
`witchcraft/Witchcraft/*` ("treat it as if it doesn't exist" - the user's own words), no Witchcraft
naming/terminology anywhere in the result. See `QWEN_MEMO.md`'s "Hard rule — REVISED" section for
the full text.

### Built the foundation (none of this existed before today - 4 bare-bones files, 662 lines total)
- `Features.lua` / `ErrorCapture.lua` - feature on/off flags + Tier-0 self-heal (auto-disable after
  3 failures in 5 minutes), ported near-verbatim (zero Witchcraft coupling in the originals).
- `AskQueue.lua` (new) - the single-flight ask gate + automatic-feature FIFO queue, fixing the same
  two bug classes the original build paid for live (automatic-feature starvation, manual/automatic
  cross-talk), rewired to this build's own `SendMessage`/slot-reply transport.
- `Core.lua` (edited) - added the shared `local _, ns = ...` namespace (didn't exist before),
  exposed a gated `SophieQwen_Ask`/`SophieQwen_IsAskPending` primitive, routed `/sophieqwen`
  through it.
- `UI.lua` (rewritten) - real bubble (theme/dark-mode, 7 measured size tiers, typewriter reveal,
  TL;DR extraction, markdown-stripping), toast banner, and a reply pipeline with pre-wired slots
  for every `[[SOPHIE_X]]` marker type.
- `DebugDispatcher.lua` (new) - `/sophieqwendebug <name>` consolidator.

### Found and fixed one real bug, caused by this session's own first new feature
`AskQueue.lua`'s single-flight gate exposed that `Core.lua`'s `waitingForReply` flag had no real
reset path when a reply never arrives - harmless before today (nothing checked it), a permanent
wedge once something did (confirmed live: a lost reply, caused by the known 200-slot-per-login
limit, left `/sophieqwenstatus` showing "one in flight: true" forever, every later question
silently deferred and never sent). Fixed in `Core.lua`: the existing 45s timeout now actually
clears the flag, guarded by comparing `outbox.sequence` so an old timer can never wrongly clear a
NEWER question's legitimately-pending flag. A faster instant-reset alternative (have
`SlotWatcher.lua` report the loss to `Core.lua` immediately) was tried and deliberately reverted:
its sweep hits every already-loaded slot on its way round-robin, including ones unrelated to the
current question, and resetting there risked prematurely releasing the gate while a real answer
was still genuinely incoming - a worse bug than the one being fixed. Documented directly in
`SlotWatcher.lua`'s own comment so this isn't re-attempted. Live-reverified full cycle after the
fix: lost reply -> 45s timeout -> gate clears -> deferred question auto-sends -> resolves cleanly.

### Ported 70 feature files across 26 verified batches (see `docs/PORT_PROGRESS.md` for the full
batch-by-batch list - file names, what each does, what was rewired, what's deferred)
Highlights, not exhaustive:
- The full economy stack: auction scan -> market demand ranking -> profession crafting advice
  (buy-vs-craft AI verdict) -> loot/gear-upgrade bag watching.
- The full combat-nemesis/PvP-tracking stack: `EnemyPlayerAlert.lua` sights opposing-faction
  players -> `EnemyNemesis.lua`/`PveNemesis.lua` correlate deaths/fights (approximate, no combat
  log) and upgrade to real confirmations via `C_DamageMeter` -> `PvpSummary.lua`/
  `PvpDamageByClass.lua` log permanently -> `NaturalLanguageCommand.lua` answers "which class
  killed me most" with real, honestly-percentaged numbers, never AI-guessed ones.
- `NaturalLanguageCommand.lua` itself - the ~500-line local keyword router that lets
  `/sophieqwen <question>` resolve instantly to a dispatched command instead of an AI round-trip
  for anything already built. Large but entirely defensive: every call site guards with
  `type(x) == "function"` or `if SlashCmdList.X then`, so the many commands not yet ported safely
  no-op and light up automatically as each one lands later.
- Zone/quest storytelling: once-per-zone-ever AI overview, ambient zone-fact dropper, "look back"
  reflection on revisiting a zone (grounded only in quests actually completed there), practical
  (not lore) quest-accept summaries.
- Companion flavor: rare-spawn/level-up/achievement/new-creature reactions, ambient unprompted
  chat (detects "stuck in one spot"/"bags nearly full" conditions, not just a flat timer), origin
  story, diary, cross-session narrative chronicle, honest playstyle opinion.
- AI-written, actually-applied actions: custom macros (with real undo), one-off scripts (staged,
  confirm-before-run), keybind layout, pet rename.

One file (`ProfessionAdvisor.lua`'s prompt wording) was corrected rather than copied uncritically:
the original worked around Witchcraft's old hard 600-byte outbound cap, which this build's own
transport doesn't have (checked `PixelCodec.lua`/`Core.lua` directly before assuming).

### Quality control
Every batch: syntax-checked with `luaparse` (Lua 5.1, matching WoW's runtime) before being called
done, full bridge test suite re-run, synced to the live AddOns folder via the installer. Four full
consistency sweeps run across the growing file set (not just per-file checks): zero stray
`SophieDB` references, zero un-prefixed `SOPHIEX` slash commands (every one is `SOPHIEQWENX`-
prefixed so it can never collide with the sibling Claude build's copies later), zero duplicate
slash-command definitions across files, `.toc` exactly matches the files on disk every time, every
`DebugDispatcher.lua` entry has a real handler, every `Features.lua` key is actually read somewhere
- all clean at every checkpoint (33, 45, 62 files).

### Live-confirmed in-game this session
The ask-gate fix (full cycle), `ZoneMapAutoDiscovery.lua` ("Learned 'Kalimdor'... waypoints will
work here from now on"), `CompanionOrigin.lua` (a genuine AI-written backstory grounded in real
race/class/faction), and `NaturalLanguageCommand.lua`'s instant local routing (`/sophieqwen my
gold` resolving with zero AI round-trip latency). Most of the 70 ported files are not yet
individually live-tested.

### Not done / deferred
~40 feature files remain (endgame/raid features, remaining economy/item advisors, several more
AI-written-action types, talent advisor/critique/tooltip, the console window, sprite art, the full
per-feature options-panel checkbox list). `GuildReputationSynthesis.lua` carries a flagged policy
risk (see `witchcraft/CLAUDE.md`'s matching section, added earlier this same day) - not ported,
and shouldn't be without addressing that first. Test count unchanged at 131 (this phase was
Lua-only; no bridge/Node code touched).

## 2026-11-24 (part 3 — optimization + full audit pass)

### Fixed (10 more real bugs/improvements, on top of the 7 from live testing)
- Bug 5 from part 2 (per-poll PowerShell spawn) actually fixed, not just mitigated: one persistent
  capture process (`persistentCapture.js`) for the bridge's whole lifetime. Its first version had
  its own bug (`-Command -` buffers stdin until EOF, so the request loop never started - caught by
  its own test hanging forever), fixed by loading the script via `-File`.
- `SlotWatcher.lua`'s slot pointer now persists across `/reload` (same fix pattern as the sequence
  counter) - could otherwise add ~30s of latency.
- Outbound pixel grid now reverts to idle 5s after sending, so a bridge restart can't silently
  re-process stale content as a new question.
- Added a 15s client-side timeout: "(no response - is the bridge running?)" instead of
  "(thinking...)" forever.
- Reply bubble now auto-sizes to the text (was a fixed box that visually overflowed on anything
  longer than ~2 lines).
- Installer now scans every drive letter, not just C: - verified it finds this machine's real
  install (on D:) automatically.
- Removed 3 dead, duplicated constants in `PixelCodec.lua`.
- `installer/install.js` no longer runs the entire installer as a side effect of being `require`'d.
- Fixed a stale comment in `config.js` pointing at a file (`installer/calibrate.js`) that was never
  built.
- `persistentCapture.capture()` now has the same anchor/windowOffset fallback as `capture.js`
  (previously would crash if `origin` were ever missing).
- **Real race condition fixed**: a persistent capture process dying before any request was ever
  made used to silently discard the failure, hanging every future `capture()` call forever.

### Added
- `bridge/test/persistentCapture.test.js` (9 tests, including a real integration test and 2
  regression tests for the bugs found while building it).
- `bridge/test/luaSyntax.test.js` - syntax-checks every addon `.lua` file with `luaparse` before
  it's ever deployed.
- `installer/test/detect.test.js` - confirms the broadened drive-scan finds the real install.

### Verified
- All 39 tests pass (up from 25 after the initial base, 30 after live-testing fixes).
- Deployed addon files confirmed byte-identical to source in the real AddOns folder.
- No orphaned PowerShell processes or temp files left behind (one stale temp file from an earlier
  forceful stop was found and cleaned up during this audit).

## 2026-11-24 (part 2 — live testing against a real WoW: Forever client)

### 🎉 Milestone
Full pipeline confirmed working live, end-to-end, fully automatically: `/sophieqwen <text>` →
real speech-bubble reply within seconds, no terminal, no reload, no manual steps. Confirmed with
genuinely fresh message text each time to rule out stale/leftover replies.

### Fixed (5 real bugs, found only by live testing, not by review)
1. Pixel-grid capture calibration was wrong - assumed 6 real px/cell at (4,4); measured live at
   2560x1440 it's actually 7.125px/cell at (5,5). `capture.js` now takes a measured
   `origin`/`cellPitch` instead of trusting the requested UI-pixel values.
2. A 0-byte `ready.wav` still returned `true` from `PlaySoundFile` (assumed it would read as
   invalid) - switched "not ready" to mean the file doesn't exist at all, not that it's empty.
3. **The big one**: `C_AddOns.LoadAddOn` was returning `false, "DISABLED"` for every slot - ~200
   new addon folders appearing at once don't get auto-enabled the way a single new addon does.
   Fixed with `C_AddOns.EnableAddOn(slotName)` immediately before every `LoadAddOn` call.
4. The outbound `SEQUENCE` counter reset to small numbers on every `/reload`, while the bridge's
   "already handled" memory persists for its whole process life - caused a genuinely new message
   to collide with an old sequence number and get silently dropped. Fixed by persisting the
   counter in `SophieQwenDB` (SavedVariables), only resetting on a real fresh login.
5. The bridge spawned a new `powershell.exe` per 150ms poll tick, causing a real observed capture
   failure from process pile-up. Mitigated by slowing to 600ms (not a real fix - still needs a
   persistent capture process long-term).

### Changed
- Removed temporary debug instrumentation (slot-watcher tick prints, Payload.lua trace prints)
  added mid-session to diagnose bugs 3 and 4 - verified none remain in the deployed files.
- `BASE_STATUS.md` rewritten to lead with the live-confirmed milestone and the full bug list.

### Known gaps, carried forward
- Pixel calibration is hand-measured for this one machine/resolution - no auto-calibration yet.
- No real Ollama/Qwen model was ever called (echo mode used throughout, deliberately).
- Per-poll PowerShell spawn is mitigated, not architecturally fixed.

## 2026-11-24 (part 1 — initial base build)

### Added
- `docs/PROTOCOL.md`: original wire-protocol spec for the addon<->bridge transport (pixel-channel
  outbound, slot-addon-pool inbound). No Witchcraft code or format reused.
- `addon/SophieQwen/`: `.toc` + `Core.lua` (bootstrap, outbound pixel-grid driver, `/sophieqwen`
  slash command), `PixelCodec.lua` (CRC-16 framing + byte<->color encode), `SlotWatcher.lua`
  (round-robin `PlaySoundFile` polling + `LoadAddOn`/`DisableAddOn`), `UI.lua` (plain reply bubble).
- `bridge/`: Node.js background bridge - `codec.js` (decoder + frame assembler), `capture.js`
  (GDI+ screen-region capture via PowerShell), `slotPool.js` (slot generation/read/write +
  hand-built silent-WAV signal files), `trayIcon.js` (hand-built `.ico` generator), `trayApp.js`
  (systray2 wiring), `llm/qwenClient.js` (local Ollama `/api/chat` client), `config.js`, `main.js`.
- `installer/install.js`: AddOns-folder detection/prompt, addon copy, slot-pool generation, config
  save, silent `.vbs` autostart launcher (hidden console window via `WshShell.Run` style 0).
- `bridge/test/`: 25 unit tests total across `codec.test.js` (12), `slotPool.test.js` (9), and
  `trayIcon.test.js` (4) - all passing on this machine.
- `BASE_STATUS.md`: honest breakdown of what's verified vs. assumed.

### Fixed (real bugs, caught by actually running the tests, not by review)
- Checksum algorithm switched from Fletcher-16 to CRC-16/ARC: Fletcher-16's mod-255 arithmetic
  made a byte flipping between `0x00` and `0xFF` invisible to the checksum (`255 % 255 == 0`).
  Caught by a round-trip test before any of this was built against the old design.
- Hand-built `.ico` file's `biHeight` field needed to be doubled (classic ICO convention) - assumed
  it didn't on modern Windows, was wrong. Caught by actually loading the generated icon through
  the real Windows `System.Drawing.Icon` API (reported 16x8 instead of 16x16 before the fix).

### Verified for real on this machine (not WoW itself - no client available)
- GDI+ screen capture via PowerShell returns 64 real pixel values with no errors.
- The generated `.ico` file loads correctly as a 16x16 icon via the real Windows icon loader.
- `npm install systray2` resolves and installs cleanly from the public registry.

### Known gaps (see BASE_STATUS.md for the full list)
- Never run inside a real WoW client - pixel-grid rendering/sampling, `PlaySoundFile`-as-presence
  -probe, and live `LoadAddOn` behavior are all unverified against the actual game.
- `capture.js` assumes the WoW window starts at screen (0,0) - window-position auto-detection not
  built.
- Never called a real Ollama/Qwen instance - `llm/qwenClient.js` is unverified against a live server.
- Installer's AddOns-folder auto-detection paths are guesses, not confirmed against a real install.

## 2026-11-24 (part 4 — THE REAL ROOT CAUSE, same night, after real-model setup began)

### Found and fixed: the actual cause of the whole day's intermittent delivery failures
WoW's `PlaySoundFile`-based file-existence check is a ONE-TIME SNAPSHOT taken at client launch -
a file created, deleted, or recreated mid-session is NEVER recognized afterward, no matter the
format or how many restarts follow. Only content changes to an already-existing (at launch) file
are picked up live. The original slot-pool design (delete `ready.wav` = not ready, create it fresh
= ready) was therefore fundamentally incompatible with how WoW actually works on this client -
every single state transition was invisible to the client's cached index. Proven with a precise
controlled experiment (pre-created file + restart + in-place content overwrite = works instantly;
brand-new file post-restart, any format/size = never works).

### Fixed (real fix, not a mitigation)
- `slotPool.js` rewritten: `ready.wav` now created once by `ensureSlotsExist` and never deleted
  again. `isReady()` is now a content check (RIFF header vs a deliberate invalid placeholder), not
  a file-existence check. All writes (`writeReply`, `clearSlot`) use a new `overwriteInPlace()`
  helper - open existing file, write, truncate, close - never delete/rename.
- Pre-created the "always exists" placeholder for all 200 real deployed slots (not just test
  slots) - required before the player's next WoW launch for the fix to take effect.
- Confirmed live, repeatedly, through the real automatic pipeline after the fix - multiple
  genuinely fresh questions delivered correctly end-to-end with zero manual intervention.

### 3 more real bugs found and fixed the same night, all confirmed live
1. **Sound-engine exhaustion**: the slot-watcher polled continuously forever (5 `PlaySoundFile`
   calls/sec, every second, regardless of activity) - confirmed this eventually exhausts WoW's
   entire sound engine (a totally unrelated built-in game sound stopped playing too). Fixed to be
   event-driven: only actively polls for a 90s window after a real question is sent.
2. **Watcher timer falling behind under lag**: `SlotWatcher.lua`'s `OnUpdate` reset its timer to 0
   on every check instead of subtracting the interval, silently discarding surplus time whenever a
   frame hiccup occurred - confirmed this made the watcher fall far behind its intended rate under
   real dungeon-combat conditions. Fixed with a capped catch-up loop (capping itself avoided a
   regression: an uncapped catch-up burst was confirmed live to itself skip a genuinely ready slot).
3. **Bubble hide-timer bug**: `UI.lua`'s `SophieQwen_ShowReply` scheduled an independent 12s hide
   timer on every call - a later reply could get hidden early by an earlier reply's stale timer.
   Fixed with `C_Timer.NewTimer`'s cancel-and-reschedule pattern (Claude's build already had this
   right, no fix needed there).

### Also corrected
- `/reload` does NOT reset a `LoadOnDemand` addon's loaded status once ever loaded this login -
  confirmed live with 5-6 real reloads in a row. Only a full relog does. In-game warning text and
  code comments corrected.

### Still unexplained, not fixed this session
Some freshly-used slot numbers occasionally show `IsAddOnLoaded() == true` immediately despite
never being touched this session, blocking delivery - not yet root-caused. A temporary debug print
is left in `Core.lua`'s `SophieQwen_OnReplyChunk` to help diagnose this next time; remove once
resolved.

**Test count: 48** (bridge 45 + installer 3).

## 2026-11-25 - root-caused and fixed the "fresh slot already loaded" mystery left open above

**Root cause: nothing stopped two bridge processes from running at once.** Found by code review
(no WoW client was up this session to reproduce it live), reasoned from the project's own history:
2026-11-24's "detached process" fix (see memory `sophie_bridge_detached_process_lesson_2026_11_24`)
moved the bridge to a genuinely detached `Start-Process`, specifically so it survives a Claude Code
session restart - but added no guard against a LATER debugging session launching a second detached
copy on top of a first one nobody remembered was still alive. Two live bridges both capture the
same screen, both decode the same pixel message, and each holds its OWN in-memory `nextSlot`
counter (loaded from `config.json` once at its own startup) - each writes its reply into whichever
slot ITS OWN counter believes is free, then saves that counter back over the other's. From either
process's own point of view, a slot its own round-robin logic never touched can still have been
loaded by WoW this login, because the *other*, forgotten process used that number first. This also
explains the other open "same question answered twice" symptom the temporary diagnostics in
`main.js`/`Core.lua` were tracking - two independent assemblers, each correctly deduping only
within itself, both saw the one real message as new.

**Fix**: `bridge/src/instanceLock.js` (new) - a PID lock file in `%APPDATA%\SophieQwen\bridge.lock`,
claimed at the very top of `main()` before anything touches `config.json` or the slot pool. A
second launch refuses to start with a clear error naming the PID already holding it, instead of
silently corrupting shared slot state. A lock left behind by a process that crashed or was killed
(PID no longer alive) is safely reclaimed, not treated as a permanent jam. Both now-diagnosed
temporary debug prints (`Core.lua`'s `OnReplyChunk` trace, `main.js`'s pixel-sequence log) removed.

**Honest caveat**: no real WoW client or second real bridge instance was run today to reproduce the
original symptom end-to-end - this fix is grounded in code review plus 5 new unit tests
(`instanceLock.test.js`, using real spawned child processes to simulate a genuinely separate live
PID and a genuinely dead one, not fakes), not a live before/after comparison. Next session with a
live client up should deliberately try to double-launch the bridge and confirm the refusal message
appears, as the last piece of real-world confirmation.

**Test count: 53** (bridge 50 + installer 3).

## 2026-11-25 (part 2) - live-confirmed the instance-lock fix, then switched to a real qwen3:8b model

Live-tested against the real WoW: Forever client (already running). A second `node src/main.js`
launch correctly refused to start, naming the real first process's PID. The pixel-channel round
trip then worked end-to-end with the fix in place: a fresh in-game question produced the matching
bridge log and the correct speech bubble, screenshot-verified.

Then switched `llm.mode` to `"ollama"` to test the real model instead of the echo stub. Found and
fixed one real bug first: qwen3's hybrid "thinking" mode defaults ON, costing 3-20x the latency of
the same warm model with it off (1.3s vs 4.6s warm / 27s cold, confirmed via direct benchmarking),
with no accuracy benefit - one live comparison even showed the thinking-enabled call hallucinate a
wrong answer the non-thinking call got right. Fixed by sending `think: false` by default in
`qwenClient.js`. 4 new tests (3 against a fake server, 1 real integration test against the live
Ollama server) - `qwenClient.test.js`. Test count now **57**.

Live-tested the real model end-to-end 3 times. 2 succeeded cleanly (8s round-trip, bubble shown
correctly, screenshot-verified both times). 1 failed - the very first attempt, right after the
mode-switch restart - with the addon reporting both "ran out of one-time addon slots" and the 45s
no-response timeout, despite `C_AddOns.IsAddOnLoaded` confirming the slot genuinely was consumed.
Ruled out via live, direct testing: text encoding (pure ASCII), Lua syntax (parsed clean via
`luaparse` against the exact literal), and the display path itself (`/run
SophieQwen_OnReplyChunk(...)` showed a bubble instantly). Not root-caused - most likely a narrow
timing edge case from the addon's sweep/active-window sitting idle for several minutes during the
investigation between the bridge restart and the actual question, not a bug found and fixed. See
`BASE_STATUS.md`'s live-confirmed section for the full account and what to instrument if it
recurs.

## 2026-11-25 (part 3) - built and live-confirmed real auto-calibration

Replaced the hand-measured pixel-grid constants (documented as the biggest remaining fragility)
with a real auto-calibration step. The addon draws 4 pure-blue corner markers
(`/sophieqwen calibrate`, 30s window) - a color `ByteToColor` can never produce for real data, so
it's unambiguous. New `bridge/src/calibrate.js` scans a captured screen region for the 4 marker
blobs and computes the exact origin/cell pitch from their geometry; new `capture.js` function
`captureRawRegion` reads every pixel in a rectangle to make that possible. New CLI entry point
`installer/calibrate.js` (the file `config.js`'s comment had called "never actually built").
11 new unit tests (`calibrate.test.js`), all against synthetic pixel data.

Live-confirmed twice, end to end: measured origin `(4.43, 4.43)` / cell pitch `7.143 x 7.143`,
matching the old hand-measured `(5, 5)` / `7.125` to within half a pixel - strong evidence the
math is genuinely correct. Saved the real result to config, restarted the bridge, and confirmed a
normal question still decodes and answers correctly with the new values (8s round trip, bubble
shown correctly, screenshot-verified). One real bug found and fixed along the way: the CLI's
printed instructions said "10 seconds" after the addon's window had been bumped to 30s for this
testing session - fixed before the final successful run. Test count now **64** (was 57).

## 2026-11-25 (part 4) - ported a calibration-noise bug fix found on the sibling Claude build

The Claude build's live testing found calibration failing intermittently ("expected exactly 4
markers, found 12") - caused by anti-aliased chat text (a blue item link) producing small noise
blobs that this shared detection code doesn't distinguish from real 49-pixel corner markers.
Fixed in `calibrate.js`'s `computeCalibration` by filtering blobs under 20 pixels before the
count check (ported here proactively, since this build shares the identical vulnerable code - not
yet independently reproduced live here, but the fix is low-risk and well-tested: 1 new regression
test, existing hand-written test fixtures updated to include `pixelCount`). Test count now **65**
(bridge 62 + installer 3).

## 2026-11-30 - character-memory isolation, conversation history, Codex review response

NOTE: this entry covers only 2026-11-30 - the gap back to 2026-11-25 (part 4) above was tracked
instead in `sophie_changelogs/2026-11-26.txt` through `2026-11-28-part5.txt` (the cross-build
daily changelog), not backfilled here to avoid reconstructing detail from outside direct record.
Full detail for today: `sophie_changelogs/2026-11-30.txt`.

Fixed the account-wide `SophieQwenDB` character-memory bug Codex's review flagged (new
`CharacterStore.lua`, 27 files migrated, legacy data archived not guessed). Triaged a 15-item
weekend bug list against the real source: fixed four prompts that falsely claimed the model could
read "memory files" it never receives, armor-type-blind loot-upgrade flagging, and a stat-
fabrication bug in `LootRollAdvisor.lua` with the same root cause. Built real per-character
conversation history (`bridge/src/history.js` + a character tag on the outbound pixel message) -
the confirmed fix for "Sophie forgets what I just asked." Live-tested in game: history, armor
fix, and isolation all confirmed working; found and fixed one real post-ship bug
(`highestLevelSeen` ratchet trusting a single bad post-relog `UnitLevel()` read) via live
instrumentation rather than guessing. Then verified and acted on a full Codex code review of all
of the above: migrated `ZoneFactDropper.lua`'s per-zone content-dedup list (a real gap, unlike six
other flagged fields confirmed harmless as account-wide), fixed a `history.js` filename-collision
risk and a non-atomic write, corrected inaccurate system-prompt wording, and closed a
`luaSyntax.test.js` coverage gap.

**Evening (same day)**: shipped new 12-mood sprite art, then live-tested immediately. Found/fixed
right-side sprite clipping (bad center-crop - switched to padding), voice reading literal Markdown
asterisks aloud (`stripMarkdownForSpeech()` added to `main.js`), and reduced sprite color noise via
quantization. Found/fixed a real weapon-usability gap (a polearm called "solid for a Priest") -
first attempt (`IsUsableItem`) failed live on a Crossbow the same day; replaced with the standard
tooltip-red-line-scan technique, confirmed working live afterward. A later Codex review pass found
a real old/new sprite-style fallback bug (shared `DEFAULT_MOOD` didn't exist in the old data set -
fixed with a per-dataset default) and pushed back on the earlier "6 fields are harmless" call with
concrete cross-character failure modes - re-examined and migrated all 6 (SessionRecap, RestedNudge,
SupplyNudge, WorldBuffReminder, CloseCallDetector, SessionMood) plus `LootAdvisor.lua`'s
`itemsLootedThisSession`, agreeing the earlier assessment was too quick.

**Late night**: live-tested everything above directly in game. Classic sprite style, character-
scoping (hunter vs. priest got genuinely separate recaps), and the weapon-usability check all
CONFIRMED working. Found one more real bug this way: `SessionRecap.lua` captured its
time/level/money baseline at bare file-load time - same risky-timing class as the earlier
`highestLevelSeen` bug - so a character's recap could report its ENTIRE current gold as "session
earnings" when `GetMoney()` read 0 (unsynced) at that early moment. Fixed by capturing the
baseline on `PLAYER_ENTERING_WORLD` instead. Noted but didn't build: a "rested XP" question got
inconsistent freeform answers across two characters (model variance, not a bug) - wiring up the
real `GetXPExhaustion()` API would fix that properly; offered to the user as a choice, not started.
Test count: **231**.

## 2026-12-01 - player-facing history controls, roster/legacy-archive recovery, rested XP, first real Lua behavioral tests

Worked through the full open-items list from 2026-11-30 while the user was live in game (AH
activity) - addon edits were Lua-only (synced to the live AddOns folder, inert until the next
`/reload`), and the bridge-side change was applied by stopping and relaunching the live bridge
process via its own normal silent `.vbs` autostart, with the user's explicit go-ahead first.

Built the player-facing conversation-history controls flagged by Codex's review and never done:
`/sophieqwenhistory show|clear|export|off|on` (new `HistoryControl.lua`, natural-language phrasings
added to `NaturalLanguageCommand.lua`). The bridge (`main.js`/`history.js`) intercepts one of five
exact control strings BEFORE the LLM call - instant, free, and never itself recorded as a real
exchange in the history it's controlling. `history.js` gained a real on/off flag stored alongside
each character's turns, `clearHistory`, `formatHistoryForDisplay`, and `exportHistory` (writes a
dated `.txt` file under `%APPDATA%\SophieQwen\history\history-exports\`).

Closed two more flagged gaps in `PlayerFactIndex.lua`/`CharacterStore.lua`: roster entries for a
deleted/renamed alt can now be removed (`/sophieqwendebug facts removealt <name>`), and the
pre-isolation legacy archive (`SophieQwenDB.legacyAccountWideData`) now has a real player-facing
recovery path (`/sophieqwendebug legacy` to see what's archived, `/sophieqwendebug legacy apply`
to copy it onto the CURRENT character) - deliberately manual and confirmation-shaped, never
automatic, since the whole reason that data was archived instead of auto-assigned is that code
can't know which character it belonged to; only the player does.

Asked the user directly about the rested-XP question noted-but-not-built on 2026-11-30 (a real
design choice, not a bug) - got an explicit yes, then wired `GetXPExhaustion()`/`UnitXPMax()` (the
same real, already-live API `RestedNudge.lua` uses) into a new `restedXp` structured fact, with
"rested"/"how rested am I"-style keywords added so it actually gets attached to a direct question
about it.

Built this project's first REAL Lua behavioral test harness (`test/luaVm.js`, using `fengari` - a
pure-JS Lua VM) - closes a standing gap called out repeatedly in status docs: `luaSyntax.test.js`
only ever parses Lua, it can never catch a logic bug (e.g. two characters' data actually
colliding). Wrote 9 tests (`test/characterStoreBehavior.test.js`) that load the REAL
`CharacterStore.lua` against stubbed WoW APIs and exercise character-key formatting, cross-
character isolation, the one-time legacy-archive migration, and the new recovery path's
never-overwrite-real-data guarantee.

Workspace reorg steps 2+ (moving the canonical source directory) were deliberately NOT touched -
the reorg plan's own step 3 requires stopping the bridge first, and the bridge was live/in active
use for the rest of this session; revisit once the user confirms a stop is fine.

Not yet live-tested in a real WoW client: all five additions above pass their automated tests, but
none have been exercised against the real game/bridge yet beyond the file sync and bridge
restart. Test count: **250**, up from 231.

**Afternoon/evening (same day)**: user went to the Auction House to test live. Built a new
feature on request - "how much gold is incoming" (`IncomingGoldAdvisor.lua`,
`/sophieqwenincoming`), summing owned auctions via `C_AuctionHouse.GetOwnedAuctions()` into a sold
vs. still-possible total, deliberately not a full mailbox-style item list. Confirmed working live
immediately. Live feedback right after ("should work away from the AH too") led to a real design
change: per-character cache, silently auto-refreshed on every `AUCTION_HOUSE_SHOW`, so an
away-from-AH question answers from the cache with an honest age note instead of requiring the AH
open.

Then found and fixed TWO real `AuctionScan.lua` bugs via live testing of `/sophieqwenscan`: (1) it
only ever scanned whatever was already cached in `GetBrowseResults()` - including the AH UI's own
auto-shown favorites (confirmed live: exactly 3 items scanned) - instead of ever sending its own
broad query; fixed to always send the broad query and wait for the real
`AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`/`_FAILURE` events instead of polling. (2) even after that,
a scan only covered one ~500-item browse-result page (confirmed live: 161 items on an AH with
clearly thousands) - `HasFullBrowseResults()`/`RequestMoreBrowseResults()` (verified against
warcraft.wiki.gg before touching code) were never called; fixed with a real paging loop, capped
at 40 batches as a safety net. The missing Sophie tooltip line the user separately noticed (other
addons showed a price, Sophie didn't) turned out to be the SAME root cause, not a third bug - the
tooltip only shows data Sophie actually scanned, and the scan was only ever covering a tiny
fraction of the AH. Also added, same round: re-running `/sophieqwenscan` while already running now
reports real progress instead of a flat "already running" message, plus an unprompted throttled
update every 25% - a third live request handled the same session.

8 new Lua-VM behavioral tests across 3 new files cover the cache/auto-refresh and both AuctionScan
fixes. Writing the browse-query event fix introduced a real forward-reference bug of its own
(`install()`'s handler called a function before it was in scope) - caught immediately by the
sibling Lua-VM test, exactly the class of bug a plain syntax check can't catch, and the whole
reason that harness was built earlier the same day. Test count: **266**, up from 231 at the start
of today.

**Still the same day, continued live debugging**: fixed real page-gathering spam (throttled to
every 10th page) and a real accounting bug - a failed per-item lookup used to be silently dropped
from the final count while `done` kept climbing, which explained a genuinely confusing live
report ("1653/5873 (28%)" followed by a final "68 items checked"). Researched (against
warcraft.wiki.gg, not guessed) why Zygor's own AH scan is so much faster: `SendSearchQuery` is
documented as capped at 100 calls/minute, full stop - the real, unavoidable ceiling on the
existing scan design. Zygor/TSM-style scanners use `C_AuctionHouse.ReplicateItems()` instead, a
bulk "download the whole AH" call with a real 15-minute account-wide cooldown and a documented
disconnect history on busy servers. Added `/sophieqwendebug auctionapi` to check live whether it
even exists here before building anything - confirmed it does. With the user's explicit go-ahead
("build both, make fast the default, with an off-switch"), built the fast scan as a new, separate
code path (never touching `AuctionScan.Scan()`, which `AuctionDealFinder.lua` depends on for its
own feature), with a real account-wide cooldown tracker, a timeout-guarded automatic fallback to
the slow scan, and `auctionScanFast` (default ON) as the requested safety toggle. Also corrected a
real factual error repeated twice today (calling WoW: Forever, a genuine official Blizzard
server, "private/custom" in fresh comments) despite it already being correctly documented in
memory from weeks earlier - fixed today's instances, flagged 6 older files with the same old
mistake for a future cleanup pass. 5 new Lua-VM tests. Test count: **274**.

**Still the same day**: user reported Sophie not responding at all. Bridge/Ollama both confirmed
still running via real PID checks; narrowed to "bubble works, voice doesn't." User's own idea -
have Sophie write a status dump to a real file instead of needing a chat-log screenshot - became
`bridge/src/fileLog.js`, mirroring every console.log/console.error to
`%APPDATA%\SophieQwen\bridge.log` (the bridge has no visible console at all). Installed inside
`main()`, not at module load, so test runs never pollute the real log. Restarted the bridge, had
the user ask one real question, read the log - found the exact error in under a minute:
`kokoro-js` was never actually tracked in `package.json`/the lockfile, and installing `fengari`
earlier that same morning caused `npm install` to silently prune it as an untracked
"extraneous" package, breaking AI Voice completely with zero visible trace anywhere. A real
regression from earlier in the same session, owned directly. Fixed by reinstalling `kokoro-js`
and properly saving it this time; also found and fixed a second real bug while there -
`voice.js` cached a FAILED model-load attempt forever, so the package fix alone wouldn't have
helped without a bridge restart, which a rejected-promise-clears-the-cache fix now makes
automatic. Confirmed working live immediately. Test count: **279**.

**Still the same day, round 2 of live-testing**: rested XP, account roster, and legacy-archive
detection all confirmed working correctly. But `/sophieqwenhistory show` surfaced something
clearly wrong - an "exchange" showing the player supposedly saying a combat-log-grounded
instruction prompt ("Your reaction MUST name the actual attack/ability given above by...").
Traced to `DeathFlavorReaction.lua`: an automatic/ambient feature's own engineered AI prompt,
recorded into history identically to a real manual question, since nothing distinguished them.
Affects every automatic feature (zone overviews, quest-lore commentary, etc.), not just death
reactions. Fixed by threading a real "is this automatic" flag through the whole ask pipeline -
Core.lua tags an automatic ask with `[[sophieauto:1]]` (manual asks unchanged on the wire),
`main.js` strips it and skips recording that exchange into history, even on a genuine successful
round-trip. 4 new tests. Test count: **283**.

**Still the same day**: user asked to tackle the long-standing voice/bubble sync complaint
directly (~2s off, reported 2026-11-28). Found the real root cause by reading the actual timing
code: `questionReceivedAt` was captured only once a question's WHOLE pixel-chunk transmission
finished assembling, not when it started - for a longer question that's several real seconds
after the player actually hit Enter, while the in-game bubble's own delivery timer starts from
that exact moment, unaffected by transmission time. This made voice drift progressively later
the longer the question was - a variable lag, not a fixed offset, explaining why it never looked
consistent. Confirmed with the user before touching this previously-regressed, timing-sensitive
area. Fixed additively (no breaking change to `feed()`'s return shape): `codec.js`'s assembler
now tracks each message's first-frame arrival time, exposed via `lastMessageFirstFrameSeenAt()`;
`handleQuestion` gained an optional override param (defaults to the old behavior, so every
existing test still passes unchanged); `pollOnce` passes the real timestamp through. 4 new
tests, including one proving the fix with a real enforced delay between a multi-frame message's
first and last chunk. Bridge restarted; not yet live-tested with an intentionally long question.
Test count: **287**.

**Two more live reports, same day**: (1) a question after `/reload` got voice but no text bubble
- traced to `SlotWatcher.lua`'s own documented, accepted risk (its one-shot `LoadAddOn` delivery
can only ever be attempted once per slot; if the bridge's answer isn't written yet when that
single attempt fires, the text is lost forever while voice, independent and bridge-side, still
plays) - not a new bug, not fixed today, flagged for a future design discussion if it recurs.
(2) Sophie recommended The Stockade (real level 24-32) to a level-48 character - confirmed real
level-range data for every dungeon already existed locally
(`DungeonFallback/Dungeons.lua`) and the player's level was one `UnitLevel()` call away, but
nothing grounded "what dungeon should I do" against either. Built `DungeonRecommendation.lua`:
answers locally and instantly from the real data, reusing `DungeonLookup.lua`'s own live/
fallback table resolution (now exposed as `ns.DungeonActiveSource()`) rather than duplicating it.
4 new tests reproduce the exact live scenario. User stopped playing before either could be
live-tested. Test count: **292**.

## 2026-12-06 (slot delivery redesign shipped + 6 new Lore/PvP features + 3 live bugs found/fixed)

### Slot-pool redesign: group-of-3 delivery, 1000 -> 300 slots
Chased the "silent send-drop mystery" open item first; it hadn't recurred, and a fresh live
timing-debug screenshot (3-4 successes, no failures) prompted the user to revisit the slot delivery
architecture directly instead. Real `bridge.log` usage audit (342 real Q&A pairs, worst continuous
session 88 questions) replaced guesswork on sizing. User's own call: 3 slots reserved per question
(not 1) for staggered redelivery attempts, pool downsized 1000 -> 300 (100-question capacity per
login, "please relog" if exceeded - accepted risk). `slotGroupForSequence`/`SlotGroupForSequence`
replace the old single-slot addressing in both `main.js`/`slotPool.js` and `Core.lua`/`SlotWatcher.lua`;
`ns.LastCompletedSequence` (set by the real reply landing) is the correctness guard preventing a
later attempt in the same group from re-delivering a duplicate. Deleted all ~1000 stale
`SophieQwenSlot*` folders from the live AddOns dir before deploying the new 300. **Live-confirmed
working** (sequences 760/761: first-attempt SUCCESS, later attempts correctly SKIPPED).

### Six new Lore/PvP features, user-prioritized from a brainstormed list
- **`MilestoneReactions.lua`** (new): every-10th-level + first-time-on-a-new-continent reactions,
  zero model-recall risk (real `UnitLevel`/`GetZoneText` reads only).
- **`PvpRankReaction.lua`** (new): reacts to a real `UnitPVPName("player")` rank-title change, using
  a verified `RANK_ORDER` table (never compares titles alphabetically - a real bug self-caught
  before shipping).
- **`NpcLoreData.lua`** (new) + wiring: a hand-curated, individually WebSearch-verified NPC-fact
  table, checked first in `CompanionReactions.lua`'s first-sighting ask (curated NPC -> real fact,
  zero AI call) and in `QuestLoreCommentary.lua`'s quest-chain grounding (a confirmed real
  prior-quest fact handed to the model directly instead of asked for). Started at 16 entries
  (Hogger, Mankrik, Jaina, Thrall, Cairne, Magni, Tyrande, Sylvanas, etc.), grown same day to **44**
  via a second research batch covering 27 more zones (see below).
- **`LoreTriviaGame.lua`** (grounded, not new): used to ask the model to invent BOTH a trivia
  question and its answer from pure recall; now draws from a new 20-entry curated
  `TriviaQuestions.lua` bank - the model only phrases the real question and grades against the REAL
  answer handed to it directly.
- **`WorldPvpZoneFlavor.lua`** (new): a one-time-per-character flavor nudge entering Stranglethorn
  Vale/Hillsbrad Foothills/Arathi Highlands. Deliberately LOCAL ONLY, zero AI call - no real
  per-moment threat data exists to react to, so there's nothing genuine for the model to add.

### Root-caused and fixed a THIRD live hallucination (CompanionReactions.lua creature-sighting ask)
User screenshot: "Scorpid Dunestalker... drop reagents like Blackmouth Oil or Fire Oil" -
WebSearch-confirmed false, its real vanilla loot table has neither. Two prior mitigations (a
"certainty gate," then real chain-of-thought reasoning) had already failed live twice before. Fixed
the root cause instead of re-wording a fourth time: the ask no longer solicits ANY specific fact at
all for an uncurated NPC - nothing left to invent. Real facts now only ever come from the curated
table above.

### Codex review (`.agent/codex_lore_pvp_review_2026-12-06.txt`) - 2 real bugs found and fixed
1. `MilestoneReactions.lua`'s level check falsely announced "you just reached level 20" for a
   character FIRST OBSERVED at level 23 - fixed with the same baseline-then-react pattern the
   continent check already used.
2. `QuestLoreCommentary.lua` still invited the model to guess chain length for any quest without
   curated chain data - removed entirely; only a confirmed real prior-quest fact is ever mentioned.

### Live-testing found 2 more real bugs the same day
- **PvP rank reaction confirmed broken on this server**: `/sophieqwendebug pvprank` showed
  `UnitPVPName("player")` returning `"Alex Testrealm"` - the player's own name+realm, not a real rank
  title at all (same API-quirk family as `GetRealmName()`'s own empty-string bug). Fixed:
  `pvpRankTitle()` now filters out any "title" containing the player's own name, treating that
  shape as "no real rank data here" rather than trusting it - also cleaned up the bogus baseline
  already persisted before the filter existed. **Net result: confirmed correctly INERT on this
  server**, not confirmed working.
- **`HighestHitTracker.lua` false record**: "New record! Mind Flay hit for 5595 damage" - Mind Flay
  is channeled (3 ticks/cast, often recast per fight), and `C_DamageMeter`'s total is cumulative
  per (spell, target) for the WHOLE FIGHT, not one cast - the existing `DOT_SPELL_NAME_FRAGMENTS`
  exclusion list just never had Mind Flay on it. Added it plus Drain Life/Drain Soul/Hurricane/
  Blizzard/Rain of Fire. Also found the OLD contaminated 5595 record was still sitting in
  SavedVariables, immune to the fix alone (same leftover-persisted-state class as the PvP rank
  baseline) - added `clearRecordIfContaminated()`, called on every read. New
  `/sophieqwendebug hit list` diagnostic (dumps every spell in the fight data with its real total
  and eligible/excluded status) added specifically so this class of fix can be confirmed live
  without reproducing the exact triggering fight. **Live-confirmed fixed**: user's next real
  single-cast hit (Shadow Word: Death, 605 damage) correctly became the new personal best.

### NPC lore database research batch 2: 16 -> 44 entries
Background research agent covered 27 more zones (Teldrassil, Darkshore, Ashenvale, Durotar, Mulgore,
Stonetalon, Desolace, Thousand Needles, Un'Goro, Felwood, Silithus, Winterspring, Moonglade,
Redridge, Loch Modan, Wetlands, Arathi Highlands, Silverpine, Tirisfal, Hinterlands, Burning
Steppes, Searing Gorge, Swamp of Sorrows, both Plaguelands, Tanaris, Dun Morogh), each individually
WebSearch-verified; ~15 candidates researched and rejected for being instance-only, wrong-zone, or
wrong-era (Rexxar as a Durotar pet-quest giver, Ysiel Windsinger, Thoras Trollbane, Rend Blackhand,
Lokhtos Darkbargainer, the Blasted Lands Dark Portal content as pre-TBC-patch not pure vanilla, and
others). **Found and fixed one real error before merging**: the draft placed Chief Hawkwind in
Bloodhoof Village - re-verified via WebSearch and corrected to his real location, Camp Narache (the
quest chain itself was accurate).

### Status at end of session
Full bridge test suite green, **573 tests passing**, 0 failures, 131/131 Lua syntax-parse tests.
Everything synced to the live AddOns folder. Live-confirmed working today: slot delivery redesign,
`HighestHitTracker.lua`'s Mind Flay fix + stale-record cleanup, `MilestoneReactions.lua`'s
baseline fix. Confirmed correctly inert (not broken, just no real data to work with):
`PvpRankReaction.lua`. **Not yet live-tested**: `LoreTriviaGame.lua` grounding, `NpcLoreData.lua`
first-sighting reactions (both batches, 44 entries total - fires only on a genuinely new NPC-ID
sighting per character), `QuestLoreCommentary.lua`'s Shay Leafrunner chain grounding,
`WorldPvpZoneFlavor.lua`. Still open: BG damage/healing scoreboard data availability (user is
several levels from a BG), world-PvP-zone-alert idea is built but unconfirmed, per-entry source
provenance for `NpcLoreData.lua` (Codex's suggestion, not acted on).

## Restored 7 feature files accidentally deleted mid-session, kept out of the shipped addon

A pre-push review caught that `GuildMotdAdvisor.lua`, `LfgAdvisor.lua`, `SupplyNudge.lua`,
`TalentAdvisor.lua`, `TalentCritique.lua`, `TradeChatAdvisor.lua`, `TradeFairnessCheck.lua`, and
their shared test (`talentAdvisorModernProbe.test.js`) had been deleted along with `DeathRecap.lua`
in an earlier commit, with no record of a decision to remove any of them - this directly
contradicted the "TalentAdvisor disabled-vs-removed wording" decision above, which explicitly kept
that feature shipped, and `SupplyNudge.lua` had been actively fixed and live-tested in a prior
session. `DeathRecap.lua` is left removed: it was already permanently non-functional
(`RegisterEvent` on the death event throws `ADDON_ACTION_FORBIDDEN` on this client), so nothing
real was lost there.

Restored the other 7 files' source from before the deletion and re-added their
`DebugDispatcher.lua` entries, but deliberately left them OUT of `Sophie.toc` and added them to
`.pkgmeta`'s ignore list - so the code is preserved in the repo, but WoW never loads it and no
packaged release (CurseForge or otherwise) will ever include it, pending an explicit decision on
whether/how to actually ship each one again. 112/112 bridge test files pass; all 7 restored files
parse as valid Lua 5.1.
