'use strict';
// Syntax-checks every addon Lua file with luaparse (a pure-JS Lua parser - not a full VM, so it
// can't catch runtime/API errors, but it catches the typo/mismatched-paren class of mistake
// before ever deploying to a real WoW client, where a broken file silently aborts that one
// chunk's execution with no visible error unless Lua error display is enabled).
// Run with `node test/luaSyntax.test.js`.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const luaparse = require('luaparse');

const ADDON_DIR = path.join(__dirname, '..', '..', 'addon', 'Sophie');
// 2026-11-25: Features.lua/ErrorCapture.lua/AskQueue.lua added (foundation for porting the
// original Sophie/Witchcraft build's 110 feature files onto this one) - this list must be kept
// in sync with Sophie.toc by hand, same as every other file-list duplication in this project;
// a file added to the .toc but not here would silently stop being syntax-checked.
const FILES = ['Features.lua', 'ErrorCapture.lua', 'DebugDispatcher.lua', 'BagItemCache.lua',
  'Core.lua', 'CharacterStore.lua', 'Connections.lua', 'PixelCodec.lua', 'SlotWatcher.lua', 'AskQueue.lua', 'HistoryControl.lua', 'GoldTracker.lua',
  'DurabilityWatcher.lua', 'SelfBuffReminder.lua', 'ItemWatchlist.lua', 'NpcWatch.lua', 'KillTracker.lua',
  'ItemLinkMarker.lua', 'GearGapAdvisor.lua', 'BagJunkAdvisor.lua', 'HighestHitTracker.lua',
  'HighestHealTracker.lua', 'CloseCallDetector.lua', 'DeathFlavorReaction.lua', 'FightRecap.lua',
  'RestedNudge.lua', 'PvpFlagStatus.lua', 'CollectionAlert.lua',
  'ElitePresenceWarning.lua', 'ZoneMapIds.lua', 'ZoneMapAutoDiscovery.lua', 'DirectionArrow.lua',
  'TrainerLevelReference.lua', 'TrainingCheck.lua', 'NearbyQuestNpc.lua',
  'NaturalLanguageCommand.lua', 'GatheringNodePing.lua', 'QuestGroupWarning.lua',
  'WorldBossSighting.lua', 'ProgressNudges.lua', 'ProfessionCooldownReminder.lua',
  'WorldBuffReminder.lua', 'RaidLockoutTracker.lua', 'AuctionScan.lua', 'IncomingGoldAdvisor.lua', 'MarketAdvisor.lua',
  'ProfessionAdvisor.lua', 'LootAdvisor.lua', 'GearsetAdvisor.lua', 'SessionMood.lua', 'SessionGoal.lua',
  'WelcomeBack.lua', 'HolidayLore.lua', 'MilestoneReactions.lua', 'ZoneFactDropper.lua', 'ZoneOverview.lua',
  'ZoneHistoryRecap.lua', 'QuestSummary.lua', 'CompanionOpinion.lua',
  'CompanionDiary.lua', 'CompanionStory.lua', 'CompanionAdvice.lua', 'MailboxGoldTracker.lua', 'SessionRecap.lua',
  'CompanionReactions.lua', 'CompanionChat.lua', 'EnemyNemesis.lua', 'EnemyPlayerAlert.lua',
  'ThreatMeter.lua', 'ArathiBasinFlagAlert.lua',
  'PveNemesis.lua', 'PvpSummary.lua', 'PvpDamageByClass.lua',
  'TalentTooltipReader.lua', 'SpellTooltipReader.lua', 'KeybindAdvisor.lua',
  'PetNameAdvisor.lua', 'CompanionMacro.lua', 'CompanionScript.lua',
  'RoleplayEmoteWriter.lua', 'ItemFlavorText.lua',
  'NemesisWantedPoster.lua', 'TriviaQuestions.lua', 'LoreTriviaGame.lua', 'BetChallenge.lua', 'AuctionDealFinder.lua',
  'PvpRatingAdvisor.lua', 'PvpRankReaction.lua', 'WorldPvpZoneFlavor.lua', 'NpcLoreData.lua', 'PlayerFactIndex.lua', 'ItemAdvisor.lua', 'LootRollAdvisor.lua',
  'QuestAdvisor.lua', 'LanguageCheck.lua',
  'FeedbackCorrection.lua', 'ImplicitPreferenceLearning.lua', 'SessionAnomalyWatcher.lua',
  'AutoVendor.lua', 'QuestLoreCommentary.lua', 'RaidPrepAdvisor.lua',
  'NearbyPlayerActivity.lua', 'GuildBankScanner.lua', 'UiLayoutSwitcher.lua', 'QualityOfLife.lua',
  'InstanceRecap.lua', 'SophieRelay.lua', path.join('DungeonFallback', 'Dungeons.lua'),
  path.join('DungeonFallback', 'Bosses.lua'), path.join('DungeonFallback', 'SharedLoot.lua'),
  path.join('DungeonFallback', 'DungeonAliases.lua'), path.join('DungeonFallback', 'Raids.lua'), 'DungeonBossBriefing.lua',
  'DungeonLookup.lua', 'DungeonRecommendation.lua', 'DungeonQuestOverview.lua', 'WeaponDropFinder.lua', 'SpriteArt.lua', 'SpriteTest.lua',
  'Console.lua', 'CompanionSpriteDataNew.lua', 'CompanionSpriteDataOld.lua', 'UI.lua',
  'CompanionSprite.lua', 'GearBisEnrichment.lua', 'ItemEffectReader.lua', 'SpotifyControl.lua'];

let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

for (const file of FILES) {
  test(`${file} parses as valid Lua 5.1 (WoW's runtime version)`, () => {
    const src = fs.readFileSync(path.join(ADDON_DIR, file), 'utf8');
    assert.doesNotThrow(() => luaparse.parse(src, { luaVersion: '5.1' }));
  });
}

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
