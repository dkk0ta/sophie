'use strict';
// npcLoreDataWiring.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-06 fix: CompanionReactions.lua's "first time seeing this NPC" ask was CONFIRMED to
// fabricate a specific fact three separate times live (Shadowsilk Poacher, Twilight Fire Guard,
// Scorpid Dunestalker), despite a "only if CERTAIN" instruction and later real chain-of-thought
// reasoning. The actual fix: a curated, WebSearch-verified NpcLoreData.lua table is checked FIRST
// (zero AI call, zero fabrication risk for those ~16 NPCs); the AI ask itself no longer solicits
// ANY specific fact at all for anything not in that table - nothing left to invent.
// Also covers QuestLoreCommentary.lua's quest-chain fact grounding (same research batch).

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles, getGlobal } = require('./luaVm');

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

function freshCompanionReactionsState(creatureName) {
  const state = createState();
  state.name = creatureName;
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'local DB = { companionReactions = { haveSeenAnyCreature = true, seenCreatureIds = {}, '
      + 'rarePings = {}, newCreaturesThisSession = 0 } }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedToast = nil',
    '_G.__capturedPrompt = nil',
    'ns.ShowToast = function(title, message) _G.__capturedToast = message end',
    'ns.EnqueueAutomaticAsk = function(prompt, cb) _G.__capturedPrompt = prompt; if cb then cb(true) end end',
    'GetTime = function() return 1000 end',
    'GetZoneText = function() return "Tanaris" end',
    'UnitExists = function(u) return u == "nameplate1" end',
    'UnitIsPlayer = function() return false end',
    'UnitGUID = function() return "Creature-0-1234-5678-90-54321-abcdef" end',
    'strsplit = function(sep, str)',
    '  local out = {}',
    '  for token in string.gmatch(str, "[^" .. sep .. "]+") do out[#out + 1] = token end',
    '  return out[1], out[2], out[3], out[4], out[5], out[6]',
    'end',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    // 2026-12-08: CompanionReactions.lua's session-counter reset now waits for
    // PLAYER_ENTERING_WORLD (real bug fix) instead of running at bare file-load time, so loading
    // the file now calls CreateFrame() once; this test pre-seeds DB directly and doesn't exercise
    // that reset path, so a minimal no-op stub is enough.
    'CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end, UnregisterEvent = function() end } end',
  ].join('\n'));
  loadAddonFiles(L, ['NpcLoreData.lua', 'CompanionReactions.lua']);
  return L;
}

function triggerScan(L) {
  run(L, '__ticker()');
}

function main() {
  test('REGRESSION: a curated NPC (Hogger) gets its real verified fact directly - NO AI call at all', () => {
    const L = freshCompanionReactionsState('Hogger');
    triggerScan(L);
    const toast = getGlobal(L, '__capturedToast', 'string');
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.strictEqual(prompt, undefined, 'a curated NPC must never trigger an AI ask - nothing to invent');
    assert.ok(toast, 'expected a toast with the real curated fact');
    assert.ok(toast.includes('Elwynn Forest'), `expected the real curated fact text, got: ${toast}`);
  });

  test('a creature NOT in the curated table still gets a reaction, via an AI ask', () => {
    const L = freshCompanionReactionsState('Scorpid Dunestalker');
    triggerScan(L);
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.ok(prompt, 'expected an AI ask for an uncurated creature');
    assert.ok(prompt.includes('Scorpid Dunestalker'));
  });

  test('REGRESSION (the actual fix): the AI ask for an uncurated creature no longer solicits any specific fact', () => {
    const L = freshCompanionReactionsState('Scorpid Dunestalker');
    triggerScan(L);
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.ok(!/reagent|drop|recipe|faction|lore/i.test(prompt.split('Do NOT')[0] || ''),
      `the ask-for-a-fact portion must be gone entirely, got: ${prompt}`);
    assert.ok(/do not mention any specific fact/i.test(prompt), `expected an explicit no-facts instruction, got: ${prompt}`);
  });

  test('ns.PreviousQuestInChain returns the real confirmed previous quest for a researched chain', () => {
    const state = createState();
    const L = newWowLuaState(state);
    loadAddonFiles(L, ['NpcLoreData.lua']);
    run(L, '_RESULT = ns.PreviousQuestInChain("Wandering Shay")');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'The Giant Guardian');
  });

  test('REGRESSION: the 2026-12-06 second research batch (Mulgore, Durotar, etc.) merged in correctly - Master Gadrin\'s "Zalazane" chain resolves', () => {
    const state = createState();
    const L = newWowLuaState(state);
    loadAddonFiles(L, ['NpcLoreData.lua']);
    run(L, '_RESULT = ns.PreviousQuestInChain("Zalazane")');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Report to Sen\'jin Village');
    run(L, '_RESULT2 = ns.NPC_LORE_FACTS["Chief Hawkwind"] and ns.NPC_LORE_FACTS["Chief Hawkwind"].fact');
    const hawkwindFact = getGlobal(L, '_RESULT2', 'string');
    assert.ok(hawkwindFact && hawkwindFact.includes('Camp Narache'),
      `expected the corrected Camp Narache location (not the draft\'s original Bloodhoof Village error), got: ${hawkwindFact}`);
  });

  test('ns.PreviousQuestInChain returns nil (never guessed) for a quest with no confirmed chain data', () => {
    const state = createState();
    const L = newWowLuaState(state);
    loadAddonFiles(L, ['NpcLoreData.lua']);
    run(L, '_RESULT = ns.PreviousQuestInChain("Some Random Quest Title")');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined);
  });

  test('REGRESSION: QuestLoreCommentary.lua grounds the chain-fact prompt with the real previous quest when known', () => {
    const state = createState();
    const L = newWowLuaState(state);
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
      '_G.__capturedPrompt = nil',
      'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
      'ns.ShowToast = function() end',
      'GetTime = function() return 1000 end',
      'GetZoneText = function() return "Feralas" end',
      'C_QuestLog = { GetNumQuestLogEntries = function() return 1 end,',
      '  GetInfo = function(i) return { isHeader = false, questID = 42, title = "Wandering Shay" } end }',
      'C_Timer = C_Timer or {}',
      'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    ].join('\n'));
    loadAddonFiles(L, ['NpcLoreData.lua', 'QuestLoreCommentary.lua']);
    run(L, '__ticker()'); // establishes the baseline (empty log) - no quest "accepted" yet
    run(L, [
      'C_QuestLog.GetNumQuestLogEntries = function() return 1 end',
      'C_QuestLog.GetInfo = function(i) return { isHeader = false, questID = 999, title = "Wandering Shay" } end',
    ].join('\n'));
    run(L, '__ticker()');
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.ok(prompt, 'expected a lore-ask prompt for the newly accepted quest');
    assert.ok(prompt.includes('The Giant Guardian'), `expected the real confirmed prior quest named, got: ${prompt}`);
    assert.ok(prompt.toLowerCase().includes('confirmed to follow directly after'), `expected the grounded-fact framing, got: ${prompt}`);
  });

  test('REGRESSION (codex_lore_pvp_review_2026-12-06.txt finding 3): a quest with NO confirmed chain data no longer invites the model to guess chain length', () => {
    const state = createState();
    const L = newWowLuaState(state);
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
      '_G.__capturedPrompt = nil',
      'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
      'ns.ShowToast = function() end',
      'GetTime = function() return 1000 end',
      'GetZoneText = function() return "Westfall" end',
      'C_QuestLog = { GetNumQuestLogEntries = function() return 1 end,',
      '  GetInfo = function(i) return { isHeader = false, questID = 42, title = "Some Unresearched Quest" } end }',
      'C_Timer = C_Timer or {}',
      'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    ].join('\n'));
    loadAddonFiles(L, ['NpcLoreData.lua', 'QuestLoreCommentary.lua']);
    run(L, '__ticker()'); // baseline
    run(L, [
      'C_QuestLog.GetNumQuestLogEntries = function() return 1 end',
      'C_QuestLog.GetInfo = function(i) return { isHeader = false, questID = 999, title = "Some Unresearched Quest" } end',
    ].join('\n'));
    run(L, '__ticker()');
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.ok(prompt, 'expected a lore-ask prompt for the newly accepted quest');
    assert.ok(!/longer chain/i.test(prompt), `must no longer invite a chain-length guess when no chain data is confirmed, got: ${prompt}`);
    assert.ok(!/confirmed to follow directly after/i.test(prompt), 'must not fabricate a grounded-chain clause with no real data behind it');
  });

  test('REGRESSION (real live hallucination 2026-12-07: "A Strange Red Key" in Felwood got a fabricated Lich King/necromancy answer, violating this prompt\'s own explicit no-later-content rule): the prompt no longer invites ANY specific lore fact for a quest without curated chain data', () => {
    const state = createState();
    const L = newWowLuaState(state);
    run(L, [
      'ns = ns or {}',
      'ns.FeatureEnabled = function() return true end',
      'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
      '_G.__capturedPrompt = nil',
      'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
      'ns.ShowToast = function() end',
      'GetTime = function() return 1000 end',
      'GetZoneText = function() return "Felwood" end',
      'C_QuestLog = { GetNumQuestLogEntries = function() return 1 end,',
      '  GetInfo = function(i) return { isHeader = false, questID = 42, title = "A Strange Red Key" } end }',
      'C_Timer = C_Timer or {}',
      'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    ].join('\n'));
    loadAddonFiles(L, ['NpcLoreData.lua', 'QuestLoreCommentary.lua']);
    run(L, '__ticker()'); // baseline
    run(L, [
      'C_QuestLog.GetNumQuestLogEntries = function() return 1 end',
      'C_QuestLog.GetInfo = function(i) return { isHeader = false, questID = 999, title = "A Strange Red Key" } end',
    ].join('\n'));
    run(L, '__ticker()');
    const prompt = getGlobal(L, '__capturedPrompt', 'string');
    assert.ok(prompt, 'expected a lore-ask prompt for the newly accepted quest');
    assert.ok(!/share an interesting lore/i.test(prompt), `must no longer invite ANY specific lore fact, got: ${prompt}`);
    assert.ok(/do not state any specific lore fact/i.test(prompt), `expected the hardened no-specific-fact instruction, got: ${prompt}`);
    assert.ok(/lich king/i.test(prompt), 'expected the explicit no-later-content caveat to still name the Lich King specifically');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
