# Sophie (Qwen) — port progress from the original Sophie/Witchcraft build

Scope and rules for this port are in `QWEN_MEMO.md`'s "Hard rule — REVISED 2026-11-25" section -
read that first. Short version: `witchcraft/Sophie/*.lua` is the user's own 2-3 weeks of original
work and is being fully ported (logic, behavior, bugfixes and all); `witchcraft/Witchcraft/*`
(the old bridge) is treated as if it doesn't exist, zero reuse.

## Done (2026-11-25)

Foundational infrastructure Sophie needed before any of the 110 feature files could be
ported onto it - none of this existed before today (the build had only a 4-file, 662-line
bare-bones base: pixel transport + a 70-line placeholder bubble).

- **`Features.lua`** - the feature on/off registry (`ns.FeatureEnabled`/`ns.SetFeatureEnabled`/
  `ns.FEATURES`/`ns.FEATURE_GROUPS`). Ported near-verbatim from the original (it never had any
  Witchcraft coupling - only `SophieDB` → `SophieDB`). **`ns.FEATURES` is intentionally empty
  for now** - entries get added here only as each feature file is actually ported, never ahead of
  that, so the options panel never shows a checkbox for something that doesn't exist yet.
- **`ErrorCapture.lua`** - the Tier-0 self-heal layer (`ns.SafeCall`, auto-disable after 3
  failures in 5 minutes, `/sophieqwendebugerrors`). Ported near-verbatim, same reason as above.
- **`AskQueue.lua`** (new) - the single-flight ask gate + automatic-feature FIFO queue
  (`ns.Ask`, `ns.EnqueueAutomaticAsk`, `ns.MarkAskSent`/`MarkReplySeen`/`IsReplyPending`/
  `IsAskInFlight`, stale-queue pruning, `ns.StatusProviders`). Ported from the original Sophie.lua
  section that fixed two real, separately-discovered bugs live (automatic-feature starvation, and
  manual/automatic cross-talk corrupting the single in-flight question) - rewired to call
  `Sophie_Ask`/`Sophie_IsAskPending` (Core.lua's new primitives) instead of
  `witchcraft:Ask`.
- **`Core.lua`** (edited) - added the shared `local _, ns = ...` namespace (didn't exist before -
  this build's files were plain globals), exposed `Sophie_Ask(text)` / `Sophie_IsAskPending()`
  as the gated transport primitive AskQueue.lua drives, hooked `ns.MarkReplySeen()` into the
  existing reply-assembly path, and routed the `/sophieqwen <question>` slash command through
  `ns.Ask` instead of calling `SendMessage` directly (plus added `lock`/`unlock`).
- **`UI.lua`** (rewritten) - the real speech bubble (theme/dark-mode, 7 measured size tiers,
  typewriter reveal with the UTF-8-boundary-safe cut, TL;DR-line extraction, defensive Markdown
  stripping), the toast banner, the reply pipeline (marker-extraction chain - pre-wired with slots
  for waypoint/action/macro/keybind/petname/item-link markers, each safely no-op via `type(...) ==
  "function"` checks until the feature file that defines it is ported), `/sophieqwenstatus`,
  `/sophieqwenquiet`, and a real (small) options panel for what's actually built (toast-to-chat,
  dark mode, large text). Ported from the original Sophie.lua, same "no Witchcraft coupling in the
  first place" situation - it only ever called two callbacks on the Witchcraft object, both gone.
  **Deliberately NOT ported yet**: the pixel-art companion sprite (asset-heavy, own batch), AI
  Voice/Kokoro (needs the daemon-side wiring confirmed working on THIS build before porting, not
  assumed), the console window. None of those are invented substitutes - they're just not done.
- **`Sophie.toc`** updated with correct load order: `Features.lua`, `ErrorCapture.lua`,
  `Core.lua`, `PixelCodec.lua`, `SlotWatcher.lua`, `AskQueue.lua`, `UI.lua`.
- All 7 files (4 existing + 3 new) pass a `luaparse` syntax check.

**Live-tested same day, 2026-11-25 - found and fixed one real regression.** The bubble, lock/
unlock, a real question through the gated path, and `/sophieqwenstatus` were all tried live. The
first question got a real reply correctly. The second got "a reply was lost - ran out of one-time
addon slots" (SlotWatcher.lua's own, already-understood, pre-existing per-login 200-slot limit -
not a bug, see `sophie_reload_vs_relog_and_expiry_tuning_2026_11_24` memory; today's test simply
hit a budget mostly already spent by earlier sessions). The REAL bug: once that happened,
`/sophieqwenstatus` showed `one in flight: true` stuck forever, and every later question just
printed "still waiting on a reply" and was never actually sent.

**Root cause**: `Core.lua`'s `waitingForReply` flag had no reset path when a reply never arrives
other than its 45s timeout, and that timeout only ever PRINTED a warning - it never cleared the
flag. Before today that was harmless (nothing ever checked the flag before sending again); the
moment `AskQueue.lua` started gating every ask on `Sophie_IsAskPending()`, a single lost reply
permanently wedged every future question behind it. **Fixed** in `Core.lua`: the timeout now
actually clears `waitingForReply`, guarded by comparing `outbox.sequence` so an old timer can never
wrongly clear a NEWER question's legitimately-pending flag.

A tempting faster fix (have `SlotWatcher.lua` report the loss to `Core.lua` the instant it detects
an exhausted slot, instead of waiting out the 45s) was tried and deliberately reverted: that sweep
hits every already-loaded slot on its way round-robin, including old slots burned long before the
current question was even asked - it has no way to know whether a given stale slot has anything to
do with the question actually in flight right now, which might still land on a fresh slot further
ahead in the same sweep. Resetting there risked a worse bug (a new question going out while the
real answer to the current one was still genuinely incoming). Documented in `SlotWatcher.lua`'s
own comment at that spot so it isn't "rediscovered" and re-attempted later.

**Known, accepted tradeoff, not re-litigated**: once a login's 200-slot budget is genuinely
exhausted, EVERY later question in that same login will wait out the full 45s before the gate
clears - slow, but safe and correct. The only real fix is relogging (not reloading), which resets
the slot pool. Worth a future nice-to-have: a proactive low-capacity warning before the player
wastes a 45s wait, not built today - noted here, not implemented, to avoid further scope creep
in an already-large session.

**Re-verified live, 2026-11-25, confirmed fixed.** After relogging, asked two questions back to
back: the first deferred the second correctly ("still waiting on a reply"), then the first's reply
was lost (slot exhaustion - today's testing had already burned through the fresh budget again).
The 45s timeout fired, printed its message, and this time ACTUALLY cleared the gate - the deferred
second question then automatically sent, itself also lost a slot, hit its own 45s timeout, and
`/sophieqwenstatus` afterward showed `one in flight: false`. Full self-heal cycle confirmed working
exactly as designed - a lost reply no longer wedges every future question for the rest of the
login.

## Known bug classes to check against, before porting each batch below

Pulled from the original Sophie/Witchcraft build's own "real bug found live" comments (53 of its
110 files carry one) plus this Qwen build's own history (`QWEN_MEMO.md`/`BASE_STATUS.md`). Since
feature files are being copied (not rewritten), most of these travel with the file automatically -
the real risk is in anything that gets REWRITTEN during rewiring, or any NEW glue code:

- **Reload vs. fresh login**: never assume state resets on `/reload` unless it's SavedVariables-
  backed and meant to - sequence counters, "have I shown the welcome-back greeting" flags, etc.
  Hit this bug class 4+ separate times in the original build.
- **Single-flight transport**: this build's transport (like the original) can only track one
  outstanding question at a time - every new caller must go through `ns.Ask`/
  `ns.EnqueueAutomaticAsk`, never `Sophie_Ask` directly, or it risks the cross-talk bug
  AskQueue.lua exists to prevent.
- **Stale automatic-ask backlog**: if the AI backend goes quiet for a while, queued automatic asks
  must expire (`AUTOMATIC_QUEUE_STALE_AFTER`), not all fire at once the moment it's back.
- **UTF-8 byte-vs-character cuts**: any manual `string.sub`-based truncation (typewriter reveal,
  teaser truncation) must nudge to a character boundary, not cut mid-sequence.
- **Double-prefixed toast text**: don't let both the toast title AND the caller's own string both
  bake in "Sophie: ".
- **Event registration that trips `ADDON_ACTION_FORBIDDEN`**: `DeathRecap.lua`'s combat-log/
  PLAYER_DEAD registration is the one feature in the original build that's permanently disabled
  for this reason - do not re-enable it when its turn comes without re-verifying this build's own
  sandbox allows it; assume it doesn't until proven otherwise.
- **`LoadAddOn` returning "DISABLED"**: a batch of new addon folders (loot/slot addons) doesn't
  auto-enable the way a single new addon does - already fixed in this build's `SlotWatcher.lua`/
  installer, just don't reintroduce the old assumption in anything new.
- **Policy risk, unrelated to porting mechanics but worth remembering while touching
  `Multiplayer / Hivemind` category features later**: `GuildReputationSynthesis.lua` (not yet
  ported) carries its own flagged risk - see `sophie_cn_forever_raid_rule_risk_2026_11_25` in the
  shared memory store and `witchcraft/CLAUDE.md`'s matching section. Don't re-enable it by default
  when its turn comes without addressing that flag.

## Feature-file port batches

Plan for each batch (unchanged): copy the file's logic/behavior/comments verbatim, rewire its only
real coupling points (`LibStub("AceAddon-3.0"):GetAddon("Witchcraft", true)`/`witchcraft:Ask(...)`
→ `ns.Ask(...)` manual or `ns.EnqueueAutomaticAsk(...)` automatic; `Sophie:Print`/`Sophie.db` Ace3-
isms → plain `print`/`SophieDB`; slash commands get a `/sophieqwen...` prefix so they can never
collide with the sibling Claude build's own copies of the same command name), add its entry to
`Features.lua`'s `ns.FEATURES`, add the file + its `.toc` line + its `luaSyntax.test.js` entry,
syntax-check.

### Batch 1 (2026-11-25) - done, syntax-checked, synced to the live AddOns folder
- `BagItemCache.lua` - the shared `ns.GetItemInfo`/`ns.GetItemInfoInstant` shim (bare `GetItemInfo`
  doesn't exist on this client) + `ns.AwaitItemInfo`. Zero rewiring needed, verbatim port.
- `GoldTracker.lua` - session earned/spent tally, `/sophieqwengold`.
- `DurabilityWatcher.lua` - low-durability toast, no slash command (passive).
- `DebugDispatcher.lua` (new, ported) - `/sophieqwendebug <name>` consolidator, `ns.DEBUG_NAMES`
  starts empty same as `ns.FEATURES` did, grows per ported file.
- `SelfBuffReminder.lua` - class signature self-buff + custom watch list, `/sophieqwendebug selfbuff`.
- `ItemWatchlist.lua` - "watch for an item, alert on drop" (bag-diff polling, stack-count based).
  Its natural-language trigger ("watch for X") isn't live yet - needs `NaturalLanguageCommand.lua`,
  not ported this batch - but the feature itself, its debug command, and its status line all work
  standalone already.

### Batch 2 (2026-11-25) - done, syntax-checked, synced
- `KillTracker.lua` - target-polling mob/player kill tracker + real BG-scoreboard reader inside a
  battleground, `/sophieqwenkills` + `/sophieqwendebug kills`. One real rewiring: its gank-
  commentary AI call used to gate on `witchcraft and witchcraft.Ask` existing (a separate bridge
  addon that might not be installed) before enqueuing - simplified to just enqueue directly, since
  this build's transport is the same addon, always present, not an optional external one.

### Batch 3 (2026-11-25) - done, syntax-checked, synced
- `ItemLinkMarker.lua` - turns a `[[SOPHIE_ITEM id="X" name="Y" quality="Q"]]` marker into a real
  clickable item link, with correct quality-color handling (8-digit vs 6-digit hex). This fills
  one of `UI.lua`'s pre-wired reply-pipeline slots - item links in replies now actually work.
- `GearGapAdvisor.lua` - empty equip-slot check, `/sophieqwengear`.
- `BagJunkAdvisor.lua` - vendor-value total of junk-quality bag items, `/sophieqwenjunk`.
- `HighestHitTracker.lua` / `HighestHealTracker.lua` - personal-best outgoing hit / healing-done
  tracker (C_DamageMeter, read once combat genuinely ends - debounced against
  `InCombatLockdown`'s known mid-fight flicker). Zero Witchcraft coupling in either.

19 files total now ported/built, all syntax-checked, full bridge test suite still green.

### Batch 4 (2026-11-25) - done, syntax-checked, synced
- `CloseCallDetector.lua` - in-character reaction when you survive a fight after dropping very
  low on health (plain UnitHealth/UnitHealthMax polling, no C_DamageMeter needed).
- `DeathFlavorReaction.lua` - in-character reaction to your own death, with a real "what killed
  you" recap via C_DamageMeter (no combat-log event registration - this server throws
  ADDON_ACTION_FORBIDDEN on that). References `ns.RecentEnemySightings`/`ns.ConfirmNemesisKill`
  from not-yet-ported `EnemyPlayerAlert.lua`/`EnemyNemesis.lua` - already safely type-guarded, so
  this works standalone today and will light up further once those are ported.
- `FightRecap.lua` - on-demand "how'd that fight go" recap + automatic (terser) recap specifically
  after a boss fight. One rewiring: its manual on-demand path used to call `witchcraft:Ask`
  directly - now goes through `ns.Ask` (the gated manual entrypoint), not
  `ns.EnqueueAutomaticAsk` (that's for the automatic boss-recap path only, which already used the
  right call).

22 files total now ported/built, all syntax-checked, full bridge test suite (73 tests across all
files) still green, synced to the live AddOns folder.

**Live-confirmed in-game, same day**: `HighestHitTracker.lua` fired a real "New record!" toast;
`/sophieqwendebug death test` printed the correct diagnostic line and fired a real, honestly-
degraded AI reaction when there was no combat data to read from. Both working exactly as designed.

### Batch 5 (2026-11-25) - done, syntax-checked, synced
- `RestedNudge.lua` - toasts once when rested XP nears its cap.
- `SupplyNudge.lua` - food/water bag-check nudge.
- `PvpFlagStatus.lua` - PvP-flag change alert, with the taxi-flight false-positive fix intact.
- `CollectionAlert.lua` - new uncollected mount/pet bag-drop alert.
- `ElitePresenceWarning.lua` - nearby elite-mob safety warning (nameplate scan), shares
  `ns.WasRecentlyMentioned`/`ns.MarkMentioned` (AskQueue.lua) to avoid double-pinging the same
  sighting once a flavor-ping feature is ported later.

All five were already zero-Witchcraft-coupling in the original - straight ports, only
`SophieDB`→`SophieDB`/color/slash-prefix renames needed.

27 files total now ported/built, all syntax-checked, full bridge test suite (78 tests) still
green, synced to the live AddOns folder.

### Batch 6 (2026-11-25) - done, syntax-checked, synced
- `ZoneMapIds.lua` + `ZoneMapAutoDiscovery.lua` + `DirectionArrow.lua` - the full waypoint system:
  a hand-verified zone->uiMapID seed table, automatic discovery of new zones on first entry
  (persisted, merge-safe across /reload), and the actual direction tracker (native Blizzard
  waypoint arrow when available, a spoken-bearing fallback otherwise). Fills another of `UI.lua`'s
  pre-wired reply-pipeline slots (`ns.ExtractWaypointMarker`/`ns.StartDirectionTracking`) - the AI
  can now actually point the player somewhere via `[[SOPHIE_WAYPOINT ...]]` markers.
  `/sophieqwencancel`, `/sophieqwenwhereami`, `/sophieqwenmapid`. Zero Witchcraft coupling in any
  of the three originals.

30 files total now ported/built, all syntax-checked, full bridge test suite (81 tests) still
green, synced to the live AddOns folder.

### Batch 7 (2026-11-25) - done, syntax-checked, synced
- `TrainerLevelReference.lua` - static vanilla-baseline per-class trainer-spell-by-level data
  (fallback only, never trusted over a live trainer-window read).
- `TrainingCheck.lua` - "what can I train" check, live GetTrainerServiceInfo read when the trainer
  window is open (with the category/rank field-position detection quirk fix intact), offline
  fallback via the table above otherwise. `/sophieqwendebug train [test|raw]`.
- `NearbyQuestNpc.lua` - nameplate scan for rare/quest-boss kill objectives already in your log,
  with the same-quest-grouping nudge and cross-feature double-ping guard. `/sophieqwendebug npc`.

All three zero-Witchcraft-coupling originals, straight ports.

33 files total now ported/built, all syntax-checked, full bridge test suite (84 tests) still
green, synced to the live AddOns folder.

### Batch 8 (2026-11-25) - done, syntax-checked, synced
- `NaturalLanguageCommand.lua` - the big one: the fast local keyword-match router that lets
  `/sophieqwen <question>` resolve to an instant dispatched command (gold, gear, kills, watchlist,
  etc.) instead of always paying a multi-second AI round-trip, plus the passthrough-argument table
  (macros, trade ads, item/buff watch add-remove, talent explain/compare, etc.) and the quest-
  objective question-enrichment helper. **Large but entirely defensive** - every call site already
  guards with `if SlashCmdList.X then` or `type(ns.X) == "function"`, so the ~25 commands not yet
  ported here (recap, mood, advice, story, opinion, nemesis, keybinds, petname, quiz, bet, wanted,
  gearset, lockouts, pvpstats, macro, trade, run, flavor, emote, motd, lfg, prep, session-goal,
  guild-bank/reputation, dungeon-loot, talent explain/compare, auction-deals, itemcheck) safely
  no-op today and will light up automatically as each one is ported later - nothing was invented or
  stubbed to make this "work," it's genuinely wired to call the real thing once it exists.
  Systematically rewired every `SlashCmdList.SOPHIEX` reference to this build's own
  `SOPHIEX`-prefixed names (so they can never collide with the sibling Claude build's copies of
  the same commands later) - `ns.X` function references needed no renaming.
- Wired `ns.TryLocalCommand`/`ns.EnrichQuestQuestion` into `Core.lua`'s `/sophieqwen` slash handler,
  tried before the AI ask (matching the original flow) - an instant local command no longer pays
  AI round-trip latency, and a quest-related question gets real quest-log data attached before
  going out.

34 files total now ported/built, all syntax-checked, full bridge test suite (95 tests) still
green, synced to the live AddOns folder.

**Live-confirmed in-game, same day**: `/sophieqwen my gold` resolved instantly (no AI round-trip)
via `NaturalLanguageCommand.lua`'s GOLD action straight to `GoldTracker.lua`'s real report -
confirms batch 8's router and batch 1's feature are correctly wired end-to-end.

### Batch 9 (2026-11-25) - done, syntax-checked, synced
- `GatheringNodePing.lua` - herb/ore node ping via GameTooltip hook, matched against your actual
  professions. `/sophieqwendebug node`.
- `QuestGroupWarning.lua` - once-per-quest elite/group-quest mention.
- `WorldBossSighting.lua` - outdoor worldboss-classification sighting alert (honestly scoped: a
  sighting, not a spawn-timer prediction - no API exposes that). `/sophieqwendebug worldboss`.
- `ProgressNudges.lua` - reputation-standing-up + near-complete tracked-achievement nudges, with
  the C_Reputation-vs-bare-global fallback pattern intact. `/sophieqwendebug progress`.

All four zero-Witchcraft-coupling originals, straight ports.

38 files total now ported/built, all syntax-checked, full bridge test suite (99 tests) still
green, synced to the live AddOns folder.

### Batch 10 (2026-11-25) - done, syntax-checked, synced
- `ProfessionCooldownReminder.lua` - long-reset profession recipe cooldown reminder (Transmute/
  Mooncloth/etc), unverified API, honest diagnostic command. `/sophieqwendebug profcooldown`.
- `WorldBuffReminder.lua` - pre-raid world-buff check, honestly labeled as unverified whether this
  server even has classic world buffs. `/sophieqwendebug worldbuff`.
- `RaidLockoutTracker.lua` - real saved-instance/lockout display, unverified encounter-info API.
  `/sophieqwenlockouts` + `/sophieqwendebug lockouts` - this unlocks the LOCKOUTS action in
  `NaturalLanguageCommand.lua`.

All three zero-Witchcraft-coupling originals, straight ports.

41 files total now ported/built, all syntax-checked, full bridge test suite (102 tests) still
green, synced to the live AddOns folder.

**Live-confirmed in-game, same day**: `ZoneMapAutoDiscovery.lua` ("Learned 'Kalimdor' (mapId 1414)
just now - waypoints will work here from now on") - batch 6 confirmed working live.

### Batch 11 (2026-11-25) - done, syntax-checked, synced
- `AuctionScan.lua` - Sophie's own auction-house scanner (own `SophieDB.auctionPrices` cache,
  own bag-tooltip price line), `/sophieqwenscan`. Needed one new wiring: `AuctionScan.Attach()`
  called from `UI.lua`'s `ADDON_LOADED` handler (the original called it from `Sophie.lua`'s
  `OnInitialize`).
- `MarketAdvisor.lua` - trade-goods category demand ranking (priciest/cheapest, with a trend vs.
  ~2h ago) built on top of the scan above, `/sophieqwenmarket`.

Both zero-Witchcraft-coupling originals, straight ports.

43 files total now ported/built, all syntax-checked, full bridge test suite (104 tests) still
green, synced to the live AddOns folder.

### Batch 12 (2026-11-25) - done, syntax-checked, synced
- `ProfessionAdvisor.lua` - best-recipe-to-skill-up-with suggestion with reagent cost from the AH
  cache, plus a buy-vs-craft AI verdict when both numbers are known, and a longer-term "which
  recipe's output is worth prioritizing" AI judgment. `/sophieqwencraft [goal]`. Two AI-call sites
  rewired (`witchcraft:Ask` → `ns.Ask`).
- `LootAdvisor.lua` - bag-watch for AH-worth-more and possible-gear-upgrade items (Rare quality and
  above only), plus the missing "how many items did I actually loot" session stat.
  `/sophieqwenbags`. Zero rewiring needed, straight port.

45 files total now ported/built, all syntax-checked, full bridge test suite (106 tests) still
green, synced to the live AddOns folder.

**Automated cross-file consistency sweep run this session** (not just per-file syntax): zero stray
`SophieDB` references, zero real Witchcraft coupling left (only comments confirming its absence),
zero un-prefixed `SOPHIEX` slash commands, `.toc` exactly matches the 45 files on disk (no orphans/
missing), all 20 `DebugDispatcher.lua` entries have a real handler, all 33 `Features.lua` keys are
actually read by `ns.FeatureEnabled()` somewhere. Worth re-running this sweep periodically as more
batches land, not just trusting per-file syntax checks.

### Batch 13 (2026-11-25) - done, syntax-checked, synced
- `SessionMood.lua` - coarse 4-bucket session mood descriptor from existing session counters, no
  new AI calls. `/sophieqwenmood`.
- `SessionGoal.lua` - player-stated session goal + periodic AI check-in against it.
  `/sophieqwendebug goal`. Two AI-call sites rewired (`witchcraft:Ask` existence checks removed,
  now just uses `ns.EnqueueAutomaticAsk` directly).
- `WelcomeBack.lua` - plain local greeting line after a long absence (deliberately NOT an AI round-
  trip - an earlier AI-driven version read as intrusive, per real user feedback).

48 files total now ported/built, all syntax-checked, full bridge test suite (109 tests) still
green, synced to the live AddOns folder.

### Batch 14 (2026-11-25) - done, syntax-checked, synced
- `HolidayLore.lua` - once-per-day holiday-lore AI commentary, unverified calendar API, honest
  diagnostic command. `/sophieqwendebug holiday`.
- `ZoneFactDropper.lua` - recurring ambient zone-lore AI fact-dropper (distinct from a one-time
  zone-entry overview, not yet ported), with semantic dedup (remembers what was actually said per
  zone, tells the AI not to repeat it) and its own outstanding-ask tracking so it can't pile onto
  itself. One simplification while porting: dropped a dead fallback branch that only mattered when
  Witchcraft might not be loaded as a separate addon - not applicable here, `AskQueue.lua` is
  always part of this same addon. `/sophieqwendebug fact`.

50 files total now ported/built, all syntax-checked, full bridge test suite (111 tests) still
green, synced to the live AddOns folder.

### Batch 15 (2026-11-25) - done, syntax-checked, synced
- `ZoneOverview.lua` - once-per-zone-ever AI lore/level-range/dungeon overview on first entry, with
  an instant local reaction line while the real answer is still in flight. This is the file with
  the densest bugfix history in the whole original codebase (several live rounds: reload-spam,
  shared-flag starvation, "ask sent" vs "reply confirmed" marking, first-zone-on-login gap) - all
  of it ported intact, since this is exactly the kind of lesson the port should never have to
  re-learn. Simplified one thing while porting: removed a `witchcraft`-existence check that could
  never meaningfully be false in this build (no separate bridge addon to fail to find).
  `/sophieqwendebug zone [zone name]`, `/sophieqwenzoneforget <zone name>`.

51 files total now ported/built, all syntax-checked, full bridge test suite (112 tests) still
green, synced to the live AddOns folder.

### Batch 16 (2026-11-25) - done, syntax-checked, synced
- `ZoneHistoryRecap.lua` - "look back" reflection on revisiting a zone, grounded ONLY in quests you
  actually completed there (tracked going forward from when this file first ran - no retroactive
  history). The one feature in this port that registers a real game event directly
  (`QUEST_TURNED_IN` - a long-standing, safe event, not in the same risk category as combat-log
  events). `/sophieqwendebug zonehistory`.
- `QuestSummary.lua` - practical (not lore) objective summary on quest accept, grounded in the
  real quest-log objectives already in memory. `/sophieqwendebug summary`. Exposes
  `ns.FormatQuestObjectives` for `NaturalLanguageCommand.lua`'s quest-enrichment helper (already
  ported in batch 8) - that wiring now has real data behind it.

53 files total now ported/built, all syntax-checked, full bridge test suite (114 tests) still
green, synced to the live AddOns folder.

### Batch 17 (2026-11-25) - done, syntax-checked, synced
- `CompanionOpinion.lua` - honest, reasoned AI opinion of your playstyle, grounded in real session
  counters + mood descriptor. `/sophieqwenopinion`.
- `CompanionOrigin.lua` - one-time (persisted) AI-written character origin story from real race/
  class/faction, also available on demand. `/sophieqwenorigin`.
- `CompanionDiary.lua` - Sophie's own session diary entry, in her voice. `/sophieqwendiary`.

All three straight ports (Witchcraft-existence checks simplified to direct `ns.Ask` calls).

56 files total now ported/built, all syntax-checked, full bridge test suite (117 tests) still
green, synced to the live AddOns folder.

### Batch 18 (2026-11-25) - done, syntax-checked, synced
- `CompanionStory.lua` - cross-session narrative chronicle from persisted memory files.
  `/sophieqwenstory`.
- `CompanionAdvice.lua` - holistic "what should I actually do next" AI judgment, grounded in real
  level/zone/quest-log/mood. `/sophieqwenadvice`.
- `SessionRecap.lua` - "what did I get done" summary (time/level/gold plus every other feature's
  own session-scoped counter, only non-zero parts shown). `/sophieqwenrecap`. Several referenced
  getters (`QuestLoreAskedThisSession`, `NemesisEventsThisSession`) aren't ported yet - they
  already read as a safe 0 via the existing defensive `getCount` helper, same honest-degrade
  pattern as everywhere else.

All three straight ports.

59 files total now ported/built, all syntax-checked, full bridge test suite (120 tests) still
green, synced to the live AddOns folder.

### Batch 19 (2026-11-25) - done, syntax-checked, synced
- `CompanionReactions.lua` - the ambient flavor cluster: rare-spawn ping (+ an AI collectible-
  knowledge aside), level-up, achievement-earned, and "never seen this creature before" (persisted
  forever, with an AI fact lookup + randomized local-line fallback). Exposes
  `ns.NewCreaturesThisSession`/`ns.RareSpawnsThisSession`/`ns.AchievementPointsGainedThisSession` -
  `SessionRecap.lua`/`SessionMood.lua`/`CompanionOpinion.lua` (already ported) were reading these
  as a safe 0; they now have real data behind them. `/sophieqwendebug creature`.

60 files total now ported/built, all syntax-checked, full bridge test suite (121 tests) still
green, synced to the live AddOns folder.

**Live-confirmed in-game, same day**: `CompanionOrigin.lua` produced a genuine AI-written
backstory grounded in the character's real race/class/faction (Night Elf Priest) - batch 17
confirmed working live.

### Batch 20 (2026-11-25) - done, syntax-checked, synced
- `CompanionChat.lua` - ambient unprompted AI banter with no specific trigger, smarter than a flat
  timer (detects "stuck in one spot" and "bags nearly full" and fires sooner with the specific
  noticed fact folded in), pet-aware, mood-aware, skipped entirely in combat.
  `/sophieqwendebug chat`.

61 files total now ported/built, all syntax-checked, full bridge test suite (122 tests) still
green, synced to the live AddOns folder.

### Batch 21 (2026-11-25) - done, syntax-checked, synced
- `EnemyNemesis.lua` - remembered enemy-player contacts from approximate (no combat log)
  death/fight proximity, with camping detection, a rivalry flavor line, and real confirmed-kill
  upgrades via `ns.ConfirmNemesisKill` (already called from `DeathFlavorReaction.lua`, batch 4 -
  that wiring now has somewhere real to land). Exposes `ns.NemesisContacts`/
  `ns.NemesisEventsThisSession`/`ns.DeathsThisSession` - `NaturalLanguageCommand.lua`'s
  TOP_ENEMY_PLAYER action (batch 8) and `SessionRecap.lua`/`SessionMood.lua` (batches 13/18) all
  had dormant references to this data; all now live. `/sophieqwennemesis`. Zero Witchcraft coupling
  in the original, straight port.

62 files total now ported/built, all syntax-checked, full bridge test suite (123 tests) still
green, synced to the live AddOns folder.

**Full consistency sweep re-run** (user asked "do you want to check things?"): stray `SophieDB`,
un-prefixed slash commands, `.toc`-vs-disk, debug-handler completeness, feature-key usage - all
clean at 62 files.

### Batch 22 (2026-11-25) - done, syntax-checked, synced (judgment call, not next-in-line)
- `EnemyPlayerAlert.lua` - ported out of order, ahead of continuing sequentially, because
  `EnemyNemesis.lua` (batch 21) depends on this file's `ns.RecentEnemySightings` table and calls
  into `ns.RecordNemesisContact` from here - without it, the nemesis proximity-guess logic had
  nothing to actually read. Nameplate-scan nearby-enemy-player alert (instant/local, no AI), feeds
  sighting data to `EnemyNemesis.lua`, flags simultaneous combat as a stronger "real fight" signal.
  `/sophieqwendebug nemy`. Zero Witchcraft coupling, straight port.

63 files total now ported/built, all syntax-checked, full bridge test suite (124 tests) still
green, synced to the live AddOns folder.

### Batch 23 (2026-11-25) - done, syntax-checked, synced
- `PveNemesis.lua` - PvE counterpart to `EnemyNemesis.lua`: tracks repeated deaths to the same mob
  TYPE (not individual spawn) and asks the AI for real practical fight advice once a threshold is
  hit. Correctly skips its own mob-based guesswork when `EnemyNemesis.lua` already confirmed the
  death as a real PLAYER kill (`ns.LastConfirmedKill`) - a hostile NPC standing nearby during an
  actual PvP death would otherwise produce contradictory advice. `/sophieqwenpvenemesis`. Zero
  Witchcraft coupling, straight port.

64 files total now ported/built, all syntax-checked, full bridge test suite (125 tests) still
green, synced to the live AddOns folder.

### Batch 24 (2026-11-25) - done, syntax-checked, synced
- `PvpSummary.lua` + `PvpDamageByClass.lua` - long-term confirmed-PvP-death/kill class breakdown
  (weekly auto-summary + on-demand ask) and overall damage-taken-by-class tracking. Completes the
  whole PvP-tracking stack built over batches 21-24: `EnemyPlayerAlert.lua` sights ->
  `EnemyNemesis.lua`/`KillTracker.lua` confirm -> `PvpSummary.lua` logs permanently ->
  `NaturalLanguageCommand.lua`'s PVP_SUMMARY action (batch 8) asks for a real, honestly-percentaged
  AI summary. `ns.RecordConfirmedPvpKill`/`ns.RecordConfirmedPvpDeath` (already called from
  `KillTracker.lua`/`EnemyNemesis.lua` since their own batches) now have somewhere real to land.
  `/sophieqwendebug pvpsummary [test]`. Zero Witchcraft coupling, straight port.

66 files total now ported/built, all syntax-checked, full bridge test suite (127 tests) still
green, synced to the live AddOns folder.

### Batch 25 (2026-11-25) - done, syntax-checked, synced
- `KeybindAdvisor.lua` - AI-written keybind layout for empty main-action-bar slots, applied for
  real (SetBinding/SaveBindings) with real safety rails (never steals an existing bind, never
  touches an already-bound slot). `/sophieqwenkeybinds`, `/sophieqwendebug keybind`.
- `PetNameAdvisor.lua` - AI-suggested, AI-applied battle pet rename (cosmetic, trivially
  reversible). `/sophieqwenpetname`.

Both fill pre-wired `UI.lua` reply-pipeline marker slots
(`ExtractBindMarkers`/`ApplySophieBind`, `ExtractPetNameMarker`/`ApplySophiePetName`) that had been
sitting dormant since the foundation was built. Zero Witchcraft coupling in either, straight ports.

68 files total now ported/built, all syntax-checked, full bridge test suite (129 tests) still
green, synced to the live AddOns folder.

### Batch 26 (2026-11-25) - done, syntax-checked, synced
- `CompanionMacro.lua` - AI-written, actually-created WoW macros (single or a full "kit" via
  several markers in one reply), with real undo (single-slot, not a stack) and a code-risk
  (/run, /script, /click) heads-up. `/sophieqwenmacro`. One real adaptation while porting: the
  original's prompt wording worked around Witchcraft's old hard 600-byte outbound cap - checked
  this build's own transport (`PixelCodec.lua`/`Core.lua`) and confirmed it has no such fixed cap
  (just per-frame chunking), so that specific claim was corrected rather than copied uncritically;
  kept the prompt concise anyway since shorter still transmits faster.
- `CompanionScript.lua` - AI-written one-off Lua script, staged and shown in full before an
  explicit separate confirm/cancel - never runs automatically. `/sophieqwenrun`,
  `/sophieqwendebug run`.

Both fill pre-wired `UI.lua` reply-pipeline marker slots. Zero Witchcraft coupling in either
otherwise.

70 files total now ported/built, all syntax-checked, full bridge test suite (131 tests) still
green, synced to the live AddOns folder.

### Batch 27 (2026-11-26) - done, syntax-checked, synced, live-tested
- `GearsetAdvisor.lua` - rates the whole equipped gearset together (not per-slot like
  `GearGapAdvisor.lua`), infers likely spec from gear, names the single weakest piece with a real
  upgrade+source. `/sophieqwengearset`. **Live-confirmed**: correctly read a real Beast Mastery
  Hunter's gear, named the actual weakest slot (Spiritwraith Drape) and a real upgrade
  (Fanged Maw, Blackfathom Deeps).
- `TalentAdvisor.lua` - AI talent-build recommendation, defaults to class/level or takes a free-
  text topic (`/sophieqwentalents current raid build for moonkin`). `/sophieqwentalents`,
  `/sophieqwendebug talents` (API/frame presence diagnostic). Advisory only, never calls
  `LearnTalent()`. The highlight-the-icon half (Zygor-style glow) is still deliberately not built -
  same reasoning as the original: no confirmed frame reference to draw on.
- `TalentCritique.lua` - automatic, timer-based: detects a REAL talent-point change (debounced,
  not per-point), gives a quick take via the automatic-ask queue. Reload-safe (persists its
  baseline signature so a `/reload` can't silently re-baseline an uncritiqued change).
- `TalentTooltipReader.lua` - reads the REAL in-game talent tooltip text
  (`GameTooltip:SetTalent`) instead of trusting any external source for this server's own tuning.
  Exposes `ns.ExplainTalent`/`ns.CompareTalents`, picked up automatically by
  `NaturalLanguageCommand.lua`'s existing (previously defensive no-op) "explain the talent X" /
  "compare talent X vs Y" entries - no NLC changes needed for those two. `/sophieqwendebug
  talentinfo <name>` for a raw lookup.

All four share the classic-era `GetNumTalentTabs`/`GetTalentInfo` API family, load-on-demand via
`Blizzard_TalentUI` the same way `TalentCritique.lua`/`TalentTooltipReader.lua` already did in the
original build.

Wiring: added `gearsetAdvisor`/`talentAdvisor`/`talentCritique` to `Features.lua`;
`talents`/`talentinfo` to `DebugDispatcher.lua`'s `DEBUG_NAMES`; one new
`NaturalLanguageCommand.lua` passthrough entry for "what talents should I [...]" - a matching
entry for gearset rating was **not** added, since `ACTIONS`'s pre-existing `GEARSET` entry (wired
defensively in an earlier batch, before this file existed) already covers it; adding a second would
have been a real duplicate.

**One real bug found live and fixed same session**: `TalentAdvisor.lua`'s prompt had no reply-
length cap (unlike every other advisor ported so far) - "list the talents, one per line, with a
reason" is inherently unbounded, so the model wrote a long enough reply that even the bubble's own
word-boundary truncation still rendered as an overflowing wall of text in both the bubble and
chat - technically cut off cleanly, not remotely skimmable in practice. Same fix pattern
`GearsetAdvisor.lua` already uses: cap the talent COUNT (4-5) and the total character budget (350,
explicit hard limit) in the prompt itself, rather than leaning on the display layer to clean up
after an unbounded answer.

72 files total now ported/built, all syntax-checked (bridge's `luaSyntax.test.js` file list kept in
sync by hand - it does not read the `.toc` automatically), full bridge test suite (131 tests)
still green, synced to the live AddOns folder.

### Batch 28 (2026-11-26) - done, syntax-checked, synced
The "AI writes real public/guild content" family - all five share the same escalating-guardrail
shape already established by `CompanionMacro.lua`/`CompanionScript.lua`/`KeybindAdvisor.lua`/
`PetNameAdvisor.lua`: a `[[SOPHIE_X ...]]` marker parsed out of the reply, a new `UI.lua`
reply-pipeline slot (none of these four were pre-wired dormant slots like the batch-26 pair were -
added fresh this batch), real safety rails sized to how public/irreversible each action is.

- `TradeChatAdvisor.lua` - AI-written Trade channel ad, auto-posts (user's own explicit choice -
  full auto over a draft-review step), real cooldown, only ever targets a channel named "trade".
  `/sophieqwentrade`, `/sophieqwendebug trade`.
- `LfgAdvisor.lua` - same pattern, LookingForGroup channel instead of Trade.
  `/sophieqwenlfg`, `/sophieqwendebug lfg`.
- `GuildMotdAdvisor.lua` - AI-written guild Message of the Day; auto-applies like the two ads
  above (not staged) because `CanEditMOTD()` already gates it on a real officer-rank check, doing
  most of the safety work itself. `/sophieqwenmotd`, `/sophieqwendebug motd`.
- `RoleplayEmoteWriter.lua` - AI-written `/say` or `/emote` line for a described moment. Closer in
  risk to `CompanionScript.lua` than the two ads (reads as the PLAYER speaking/acting, not a
  generic ad), so it gets the same staged-confirm guardrail: shown in full,
  `/sophieqwenemote confirm` actually sends it, `cancel` discards, a 2-minute pending-expiry
  (shorter than a script's) since a stale in-character line stops fitting the moment fast.
- `ItemFlavorText.lua` - invents short Blizzard-style flavor text for an item that doesn't have
  any; fires automatically (low chance + cooldown) on a freshly-looted item via the same bag-diff
  technique `LootAdvisor.lua` uses, plus `/sophieqwenflavor <item>` as a manual on-demand fallback.
  No marker, no staging - a flavor-text aside carries no real risk, same posture as every other
  pure-commentary automatic feature.

Wiring: all 5 feature keys added to `Features.lua`; `trade`/`lfg`/`motd`/`emote` added to
`DebugDispatcher.lua`'s `DEBUG_NAMES` (`ItemFlavorText.lua` has no dedicated debug command, same
as the original); 4 new reply-pipeline marker slots added to `UI.lua`'s `showReply()`. Zero NLC
changes needed - all five slash commands were already pre-wired as defensive no-op passthrough
entries in `NaturalLanguageCommand.lua` from an earlier batch ("trade ad", "lfg ad", "guild motd",
"flavor text for", "write me a roleplay line"/"write an emote") and light up automatically now
that the real handlers exist.

**One real bug caught before it ever reached the live AddOns folder** (self-caught during the
port, not found live): `ItemFlavorText.lua`'s automatic/ambient path was first written calling
`ns.Ask(...)` directly - the MANUAL entrypoint - instead of `ns.EnqueueAutomaticAsk(...)`. Caught
by checking how other already-ported ambient features (`CompanionChat.lua`,
`CompanionReactions.lua`) actually call the AI before syncing, rather than assuming the original
file's `witchcraft:Ask()` call mapped 1:1 to `ns.Ask()` for every caller. Using the manual gate
from an automatic/timer-driven feature would have reintroduced the exact starvation/cross-talk bug
class `AskQueue.lua` was built specifically to prevent (see `QWEN_MEMO.md`'s "single-flight gate"
history) - fixed before syncing, not after.

77 files total now ported/built, all syntax-checked (`luaSyntax.test.js` list kept in sync by
hand), full bridge test suite (140 tests) still green, synced to the live AddOns folder.
Not yet live-tested in-game.

### Batch 29 (2026-11-26) - done, syntax-checked, synced
Small, mostly standalone "fun/flavor + one data-gap-honest advisor" batch, all five pre-wired in
`NaturalLanguageCommand.lua`'s `ACTIONS`/`PASSTHROUGH_COMMANDS` tables from an earlier batch and
lighting up automatically now that real handlers exist.

- `NemesisWantedPoster.lua` - dramatic "wanted poster" bounty text for a real remembered rival,
  built on `EnemyNemesis.lua`'s existing tracking (no new detection). `/sophieqwenwanted [name]`.
- `LoreTriviaGame.lua` - WoW lore trivia minigame, informal session score via an embedded
  `[[SOPHIE_TRIVIA result="..."]]` marker the AI grades itself. Required one `Core.lua` change:
  added the `ns.TriviaAwaitingAnswer()`/`ns.SubmitTriviaAnswer()` hook to the main `/sophieqwen`
  handler (checked before lock/calibrate/local-command dispatch) - a genuinely new wiring point,
  not something a previous batch pre-wired, since nothing before this used the "next message IS
  the answer" pattern. `/sophieqwenquiz`, `/sophieqwenquiz cancel`.
- `BetChallenge.lua` - timed bet on killing a nearby nameplate mob, purely mechanical/local (no AI
  round trip for the core loop). `/sophieqwenbet`, `/sophieqwendebug bet`.
- `AuctionDealFinder.lua` - natural-language "find auction deals"/"check the AH for X" entry point
  over `AuctionScan.lua`'s own scan engine, pure client-side math (no AI). **One real adaptation
  while porting**: the original called `witchcraft:RunAuctionScan(onDone)`; this build's own
  `AuctionScan.lua` (ported earlier) exposes the equivalent as `ns.AuctionScan.Scan(onDone,
  onProgress)` - same callback shape, swapped transport, confirmed by reading that file's actual
  exposed interface rather than assuming a 1:1 rename. No dedicated feature key of its own (same
  as the original) - gated indirectly through `AuctionScan.Scan`'s own `auctionScan` flag check.
  `/sophieqwendebug auctiondeals`.
- `PvpRatingAdvisor.lua` - honor/rated-PvP progress commentary. Carries over the original's
  already-honest finding that Forever has no rated arena/BGs and no readable honor currency on
  this client - says so plainly rather than re-discovering or re-guessing it.
  `/sophieqwenpvpstats`, `/sophieqwendebug pvpstats`.

Wiring: 4 new feature keys in `Features.lua` (`nemesisWantedPoster`, `loreTriviaGame`,
`betChallenge`, `pvpRatingAdvisor`); `bet`/`auctiondeals`/`pvpstats` added to
`DebugDispatcher.lua`'s `DEBUG_NAMES`; one new `UI.lua` reply-pipeline marker slot
(`ExtractTriviaMarker`). Zero `NaturalLanguageCommand.lua` changes needed - all five were already
pre-wired. Caught and corrected one of my own mistakes before syncing: first added a
`auctionScanDealFinder` feature key to `Features.lua` for `AuctionDealFinder.lua`, then noticed
the file (matching the original) never actually reads it - removed before it could trip the
"every feature key is actually read" consistency sweep.

82 files total now ported/built, all syntax-checked (`luaSyntax.test.js` list kept in sync by
hand), full bridge test suite (145 tests) still green, synced to the live AddOns folder. Not yet
live-tested in-game.

### Batch 30 (2026-11-26) - done, syntax-checked, synced
The "real-stats item/quest judgment" family, plus the foundational fact store they (optionally)
read from.

- `PlayerFactIndex.lua` - a small structured key->value fact table about this character
  (class/race/faction/level/professions, auto-refreshed), folded into AI prompts only when a
  question sounds like it's asking Sophie to recall something ("what do you know about me").
  Foundational for this batch - `ItemAdvisor.lua` optionally reads from it. `/sophieqwendebug
  facts`.
- `ItemAdvisor.lua` - real-stats item advice for any item (shift-click, plain name, or ask "what's
  your take on" an item - the latter already pre-wired in `NaturalLanguageCommand.lua`). Exposes
  `ns.FormatItemStats`/`ns.CurrentlyEquippedDescription`, which `QuestAdvisor.lua` (this same
  batch) reuses rather than duplicating. `/sophieqwenitemcheck`.
- `LootRollAdvisor.lua` - honest need/greed/pass/disenchant read when a group loot roll starts,
  never rolls for you. Gated to Rare+ quality so a plain green crafting-mat roll doesn't spend a
  live AI ask. `GetLootRollItemInfo`'s exact return shape is genuinely unverified on this server -
  `/sophieqwendebug lootroll` next time a roll happens to confirm it.
- `TradeFairnessCheck.lua` - automatic fairness read on an open player trade, debounced so
  dragging several items doesn't trigger an ask per item. Gold reading is best-effort
  (`GetPlayerTradeMoney`/`GetTargetTradeMoney` unverified on this server).
  `/sophieqwendebug tradecheck`.
- `QuestAdvisor.lua` - real-stats quest reward comparison against currently-equipped gear (manual
  `/sophieqwenquest` + an automatic, AI-free OFFER on turn-in that only runs the real check if the
  player says yes). **Required a second genuinely new `Core.lua` wiring point** (after batch 29's
  trivia-answer hook): `ns.TryAnswerQuestOffer(msg)`, checked right after the trivia check and
  before lock/calibrate/local-command dispatch - unlike trivia, this one does NOT always consume
  the next message, only a real affirmative does.

Wiring: 5 new feature keys in `Features.lua` (`factIndex`, `itemAdvisor`, `lootRollAdvisor`,
`tradeFairnessCheck`, `questRewardAdvisor`); `facts`/`lootroll`/`tradecheck` added to
`DebugDispatcher.lua`'s `DEBUG_NAMES`; two new `Core.lua` hooks (the quest-offer check above, and
`ns.EnrichFactQuestion` added alongside the existing `ns.EnrichQuestQuestion` outgoing-message
enrichment). Zero `NaturalLanguageCommand.lua` changes needed for `ItemAdvisor.lua` - its
item-link detection and "what's your take on" passthrough were already pre-wired from an earlier
batch, confirmed by reading that file's own comment anticipating this exact port.

87 files total now ported/built, all syntax-checked (`luaSyntax.test.js` list kept in sync by
hand), full bridge test suite (150 tests) still green, synced to the live AddOns folder. Not yet
live-tested in-game.

### Batches 31-35 (2026-11-26) - PORT COMPLETE (with 3 deliberate exclusions, see below)
The rest of `witchcraft/Sophie/*.lua`, all in one extended session on the user's explicit "finish
it" request: `LanguageCheck.lua`, `DeathRecap.lua` (ported but kept `DISABLED = true` - see its
own header, two confirmed `ADDON_ACTION_FORBIDDEN` incidents on the original build, never safe to
guess-fix), `FeedbackCorrection.lua`, `ImplicitPreferenceLearning.lua`,
`SessionAnomalyWatcher.lua`, `AutoVendor.lua`, `QuestLoreCommentary.lua`, `RaidPrepAdvisor.lua`,
`ScamWhisperDetector.lua`, `NearbyPlayerActivity.lua`, `GuildBankScanner.lua`,
`UiLayoutSwitcher.lua`, `QualityOfLife.lua`, `InstanceRecap.lua`, `SophieRelay.lua`,
`DungeonBossBriefing.lua`, `DungeonLookup.lua` (+ the `DungeonFallback/` subfolder's 4 static
data files, copied verbatim - pure data, zero Witchcraft coupling, confirmed by grep before
copying), `DungeonQuestOverview.lua`, `SpriteArt.lua`, `SpriteTest.lua`, `Console.lua`.

**Real adaptations, not straight copies:**
- `FeedbackCorrection.lua`'s "bad tip" path originally asked the live Claude session to write a
  correction into this character's own memory files - this build's qwen3:8b model has no file
  access or persistent memory at all, so that premise is false here. Reworded honestly: the AI
  still acknowledges the correction for this one reply, but nothing is actually recorded anywhere
  beyond that - documented in the file's own header rather than silently keeping a claim that
  doesn't hold on this build.
- `AuctionDealFinder.lua`-style lesson repeated: `ImplicitPreferenceLearning.lua` calls
  `ns.RecordJunkDisposal`, which `AutoVendor.lua` (ported same batch) now calls too - checked the
  real hook signature in both files before wiring them together, not assumed.
- `Console.lua` had the most real adaptation of this whole port: the original calls
  `ns.Addon:HandleSlash(text)` and polls a Witchcraft addon object for online/thinking/offline
  status - this build has neither (`Core.lua`'s `/sophieqwen` is a plain function, not an Ace3
  addon method, and there's no local signal at all for "is the external bridge process running").
  Adapted to call `SlashCmdList["SOPHIE"](text)` directly and simplified the status dot to two
  honest states (thinking vs idle) rather than inventing a fake third "offline" state with nothing
  real behind it.
- `Core.lua` needed zero new wiring for this whole batch - `UI.lua`'s reply pipeline needed one
  new marker slot (`ExtractScamCheckMarker`, caught by grepping all 23 new files for
  `function ns.Extract` before assuming none needed it - only `ScamWhisperDetector.lua` did).
- Built the previously-missing per-feature options-panel checkbox list (`UI.lua`'s
  `registerFeatureSettings`) - one subcategory under Sophie's own category, grouped by category
  header, one checkbox per non-`hidden` `ns.FEATURES` entry (~85 of them now). Deliberately
  simpler than the original build's full separate-tab-per-category system
  (`ns.FEATURE_GROUPS`/`TABS`/hivemind-ideas machinery, read from `Sophie.lua` for reference) -
  that extra structure isn't needed to reach the same real goal, every feature individually
  toggleable, and wasn't worth rebuilding for this build.

**Deliberately NOT ported, with reasons (not oversights):**
- `BlizzardTracker.lua` - its entire premise is asking the AI to fetch 2 real RSS feeds and
  classify real post titles. The original build's live Claude session could genuinely attempt a
  real web fetch; this build's local `qwen3:8b` via Ollama has no tool-use/web-fetch capability at
  all. Porting this as-is would make Sophie confidently invent fake Blizzard patch notes when
  asked to "fetch" something she structurally cannot fetch - a worse failure mode than simply not
  having the feature. Belongs on the Claude build (`.sophie_claude`) instead, if that build's own
  session has a working web-fetch tool - not evaluated here.
- `GuildReputationSynthesis.lua` - flagged policy risk (see `witchcraft/CLAUDE.md`), was already
  excluded from the original build's own port plan too. Unchanged.
- `Sophie.lua` - the original build's own monolith (bubble/toast/ask-queue/typewriter
  infrastructure). Audited (`grep -oE "function ns\.[A-Za-z]+" Sophie.lua`): every `ns.X` function
  it still defines (`EnqueueAutomaticAsk`, `IsReplyPending`, `MarkAskSent`, `MarkMentioned`,
  `MarkReplySeen`, `WasRecentlyMentioned`) already has a real equivalent in this build's own
  `AskQueue.lua`, built from scratch on 2026-11-25. Nothing left to port from it.

**Quality control**: all 23 new files + edited files syntax-checked (`luaSyntax.test.js`'s
hand-maintained list, now 114 entries, kept in sync). Consistency sweeps clean: `.toc`-vs-disk
(including the `DungeonFallback/` subfolder), no duplicate `SLASH_`/`SlashCmdList`, no un-prefixed
commands, no stray `SophieDB` (vs `SophieDB`) refs, every new feature key actually read, every
one of 61 `DebugDispatcher.lua` entries resolves to a real handler (checked by script, not by
eye). Full bridge test suite: 175 tests, all green (one `persistentCapture.test.js` "REAL
INTEGRATION" screen-capture test flaked once under load, confirmed to pass cleanly in isolation -
not a regression, unrelated to any Lua change). Synced to the live AddOns folder.

**105 of 108 original feature files now ported** (108 minus the 3 deliberate exclusions above =
105 - full count matches). Not yet live-tested in-game - this batch covers a very wide range of
trigger conditions (merchant windows, dungeon bosses, guild banks, player trades, whispers, Edit
Mode layouts, the console UI) that need real play to exercise meaningfully.

## Not yet started
Nothing from the original file-by-file port remains, by design (see the 3 exclusions above).
Genuinely open future work, not part of "porting the original build": live-testing the large
backlog of automatic/event-driven features above; building a real sprite-rendering consumer for
`SpriteArt.lua`'s data (currently inert - see that file's own header); the Console's
clickable-sprite entry point (currently only reachable via "open console"/NLC, no sprite to click
yet); AI Voice hookup (never attempted on this build); window-position auto-detection for the
pixel-grid capture (still assumes fullscreen at screen (0,0)); and whatever real bugs live testing
turns up next.
