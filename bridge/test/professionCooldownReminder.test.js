'use strict';
// professionCooldownReminder.test.js -- real Lua-VM regression coverage (luaVm.js/fengari).
//
// "Transmute: Legionite" (Alchemy, ~47h) is a real recipe on this server alongside the standard
// "Transmute: Arcanite"; "Mooncloth" (Tailoring, ~95h) is also a real recipe; but "Salt Shaker"
// (Leatherworking, ~71h) is actually a crafted ITEM sitting in bags, not a trade-skill recipe with
// its own cooldown entry.
//
// GetSpellInfo(name) cannot resolve ANY profession recipe on this server at all (every recipe
// reports "not in your spellbook", even one with a real, directly-observed "Cooldown remaining: 3
// Days 2 Hours" on its tooltip) - recipes live behind the MODERN C_TradeSkillUI API instead (same
// pattern as C_Traits replacing the classic talent API). C_TradeSkillUI.GetRecipeCooldown
// (recipeId)'s first return value is seconds remaining (269719.46875 for Mooncloth - the math
// checks out against its tooltip: 269719/3600 = 74.9h = 3d2.9h). This is the PRIMARY cooldown
// path, resolved via GetAllRecipeIDs() + GetRecipeInfo(id).name; the old GetSpellInfo/
// GetSpellCooldown path is kept only as a harmless fallback.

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

function freshState() {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    // GetTime/ns.CharacterStore - 2026-12-09: the debug command now force-refreshes a real persist
    // via checkRecipe/checkItem (see ProfessionCooldownReminder.lua's own 2026-12-09 note) and
    // prints GetTime()/time() directly, so both need a real stub here even for tests that never
    // touched persistence before.
    'GetTime = function() return 1000 end',
    '_G.__charStore = {}',
    'ns.CharacterStore = function() return _G.__charStore end',
    '_G.__said = {}',
    'ns.ShowToast = function(_, message) table.insert(_G.__said, message) end',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
    'StaticPopupDialogs = {}',
    '_G.__popups = {}',
    'StaticPopup_Show = function(name, arg1) table.insert(_G.__popups, { name = name, arg1 = arg1 }) end',
  ].join('\n'));
  loadAddonFiles(L, ['ProfessionCooldownReminder.lua']);
  return L;
}

// recipes: [{ id, name, secondsRemaining }] - mocks the real C_TradeSkillUI shape confirmed live.
function mockTradeSkill(recipes) {
  const idsLua = recipes.map((r) => r.id).join(', ');
  const infoLua = recipes.map((r) => `[${r.id}] = { name = ${JSON.stringify(r.name)} }`).join(', ');
  const cdLua = recipes.map((r) => `[${r.id}] = ${r.secondsRemaining}`).join(', ');
  return [
    `local RECIPE_INFO = { ${infoLua} }`,
    `local RECIPE_CD = { ${cdLua} }`,
    'C_TradeSkillUI = {',
    `  GetAllRecipeIDs = function() return { ${idsLua} } end,`,
    '  GetRecipeInfo = function(id) return RECIPE_INFO[id] end,',
    '  GetRecipeCooldown = function(id) return RECIPE_CD[id] end,',
    '}',
    '_G.__setRecipeCooldown = function(id, seconds) RECIPE_CD[id] = seconds end',
  ].join('\n');
}

function tick(L) {
  run(L, '__ticker()');
}

function saidMessages(L) {
  run(L, '_RESULT = table.concat(__said, "||")');
  const joined = getGlobal(L, '_RESULT', 'string');
  return joined ? joined.split('||') : [];
}

function main() {
  test('REGRESSION (real live bug, 2026-12-07: Mooncloth genuinely on cooldown on the user\'s priest was not detected): the real cooldown is read via C_TradeSkillUI.GetRecipeCooldown, resolved by name through GetAllRecipeIDs/GetRecipeInfo', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L); // establishes onCooldown = true
    run(L, '__setRecipeCooldown(18560, 0)');
    tick(L); // now reads as off cooldown -> "ready again"
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Mooncloth is ready again.')), `expected a ready-again message for Mooncloth via the trade-skill cooldown path, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION (Codex review, priority 2, 2026-12-08): a recipe at 1,799 seconds remaining (just under the old 30-minute MIN_COOLDOWN_SECONDS threshold) is still reported as on cooldown, never a premature "ready again"', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L); // establishes onCooldown = true
    run(L, '__setRecipeCooldown(18560, 1799)'); // still a real positive remaining-seconds value
    tick(L);
    const said = saidMessages(L);
    assert.ok(!said.some((m) => m.includes('ready again')),
      `expected NO "ready again" message while 1,799 real seconds still remain, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION (Codex review, priority 2, 2026-12-08): a cooldown first observed already inside the old 1,799-second window still establishes an on-cooldown state, not a missed baseline', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 1799 }]));
    tick(L); // first ever observation, already under the old threshold
    run(L, '__setRecipeCooldown(18560, 0)');
    tick(L); // real transition to ready
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Mooncloth is ready again.')),
      `expected the on-cooldown baseline to have been established even at 1,799s, so the real 0-transition still announces ready, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION (user request 2026-12-07, after NpcWatch\'s check-in popup): a cooldown becoming ready also shows a real StaticPopup, not just a toast', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    tick(L); // establishes onCooldown = true
    run(L, '__setRecipeCooldown(18560, 0)');
    tick(L); // ready again
    run(L, '_RESULT = __popups[1] and __popups[1].name');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'SOPHIE_PROFCOOLDOWN_READY', 'expected a real check-in-style popup shown for the ready cooldown');
    run(L, '_RESULT2 = __popups[1].arg1');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'string'), 'Mooncloth', 'expected the popup to carry the real recipe name');
  });

  test('REGRESSION (2026-12-07, user-confirmed real server data): "Transmute: Legionite" is tracked as a recipe cooldown alongside the standard Transmute: Arcanite', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 20009, name: 'Transmute: Legionite', secondsRemaining: 169200 }]));
    tick(L); // establishes onCooldown = true
    run(L, '__setRecipeCooldown(20009, 0)');
    tick(L); // now reads as off cooldown -> "ready again"
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Transmute: Legionite is ready again.')), `expected a ready-again message for Transmute: Legionite, got: ${JSON.stringify(said)}`);
  });

  test('Salt Shaker is no longer tracked as a recipe (moved to item-cooldown tracking) - never appears in the recipe debug listing', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, 'C_Container = { GetContainerNumSlots = function() return 0 end }');
    run(L, '_G.__printed = {}');
    run(L, 'print = function(s) table.insert(_G.__printed, s) end');
    run(L, 'SlashCmdList.SOPHIEPROFCOOLDOWNDEBUG()');
    run(L, '_RESULT = table.concat(__printed, "||")');
    const printed = getGlobal(L, '_RESULT', 'string');
    assert.ok(!printed.includes('[recipe] Salt Shaker'), `expected Salt Shaker never listed as a [recipe], got: ${printed}`);
  });

  test('a known profession item (Salt Shaker) in bags has its REAL item-cooldown checked via bag scan, not the trade-skill recipe path', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 255600, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // establishes onCooldown = true for Salt Shaker
    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 0, 0, 0 end return 0, 0, 0 end');
    tick(L); // now reads as off cooldown -> "ready again"
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Salt Shaker is ready again.')), `expected a ready-again message for Salt Shaker via the item-cooldown path, got: ${JSON.stringify(said)}`);
  });

  test('CODEX REVIEW FIX (priority 2, 2026-12-09): a bag item at 1,799 seconds remaining (just under the old 30-minute MIN_COOLDOWN_SECONDS threshold) is still reported as on cooldown, never a premature "ready again" - the item-cooldown path had the exact same early-ready bug checkRecipe() was already fixed for', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 20000, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // establishes onCooldown = true (remaining = 1000+20000-1000 = 20000)
    run(L, 'GetTime = function() return 19201 end'); // same cooldown instance, time has advanced: remaining = 1000+20000-19201 = 1799
    tick(L);
    const said = saidMessages(L);
    assert.ok(!said.some((m) => m.includes('ready again')),
      `expected NO "ready again" message while 1,799 real seconds still remain on Salt Shaker, got: ${JSON.stringify(said)}`);
  });

  test('CODEX REVIEW FIX (priority 2, 2026-12-09): a bag item first observed already inside the old 1,799-second window still establishes an on-cooldown state, not a missed baseline', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 1799, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // first ever observation, already under the old threshold (remaining = 1000+1799-1000 = 1799)
    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 0, 0, 0 end return 0, 0, 0 end');
    tick(L); // real transition to ready (start <= 0 -> remaining 0)
    const said = saidMessages(L);
    assert.ok(said.some((m) => m.includes('Salt Shaker is ready again.')),
      `expected the on-cooldown baseline to have been established even at 1,799s, so the real 0-transition still announces ready, got: ${JSON.stringify(said)}`);
  });

  test('REGRESSION (real live bug, 2026-12-18): GetContainerItemCooldown\'s `start` field cannot be trusted across a client restart (GetTime() resets to 0 every session, so a cooldown begun in an earlier session has no recoverable elapsed time from `start` alone) - live-confirmed the old ms-interpretation fix (test above, superseded) still produced a wrong "2d 18h" when the tooltip\'s real remaining was "8h 47m" for the exact same start/duration pair. Fix: ignore `start` entirely for ongoing tracking; anchor the first-ever observation off `duration` alone using the real wall-clock time()', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      // real values pasted from the user's own /sophiedebug profcooldown probe - `start` is a huge,
      // untrustworthy number from a prior session; it must be ignored entirely now, not reinterpreted.
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 4090419.056, 255600, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 19671 end',
    ].join('\n'));
    tick(L);
    const said = saidMessages(L);
    assert.ok(!said.some((m) => m.includes('ready again')), `expected no "ready again" (still on cooldown), got: ${JSON.stringify(said)}`);
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"] and __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const readyAt = getGlobal(L, '_RESULT', 'number');
    // time()=1000 (freshState default) + the FULL duration (255600) - never derived from the
    // untrustworthy `start` field at all, so this is exact, not a range.
    assert.strictEqual(readyAt, 1000 + 255600, `expected readyAt anchored on time()+duration alone, got: ${readyAt}`);
  });

  test('REGRESSION (2026-12-18): once a cooldown is already tracked off a real wall-clock readyAt, a later poll never recomputes from the live (untrustworthy) `start` field again - it keeps trusting the persisted value until it actually expires', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 100, 255600, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // first observation: readyAt = time()(1000) + duration(255600) = 256600
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const firstReadyAt = getGlobal(L, '_RESULT', 'number');
    assert.strictEqual(firstReadyAt, 256600, `expected first-observation readyAt = time()+duration, got: ${firstReadyAt}`);
    // Second poll: `start` is now a wildly different/implausible value (as if a new unrelated
    // session's clock) but duration still shows on-cooldown - the persisted readyAt must not move.
    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 9999999, 255600, 1 end return 0, 0, 0 end');
    tick(L);
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const secondReadyAt = getGlobal(L, '_RESULT', 'number');
    assert.strictEqual(secondReadyAt, firstReadyAt, `expected the persisted readyAt to stay untouched across polls, got: ${secondReadyAt}`);
  });

  test('an item not currently in bags is left alone (honest degrade, no false "ready again")', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function() return nil end',
      'C_Container = { GetContainerNumSlots = function() return 0 end }',
    ].join('\n'));
    tick(L);
    const said = saidMessages(L);
    assert.strictEqual(said.length, 0, `expected no message when the item was never found in bags, got: ${JSON.stringify(said)}`);
  });

  test('"/sophiedebug profcooldown" reports the real recipeId and seconds remaining for an on-cooldown recipe, plus the item\'s bag/slot when found', () => {
    const L = freshState();
    run(L, mockTradeSkill([{ id: 18560, name: 'Mooncloth', secondsRemaining: 269719 }]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 255600, 1 end return 0, 0, 0 end,',
      '}',
      '_G.__printed = {}',
      'print = function(s) table.insert(_G.__printed, s) end',
    ].join('\n'));
    run(L, 'SlashCmdList.SOPHIEPROFCOOLDOWNDEBUG()');
    run(L, '_RESULT = table.concat(__printed, "||")');
    const printed = getGlobal(L, '_RESULT', 'string');
    assert.ok(printed.includes('GetContainerItemCooldown exists: true'), `expected item-cooldown API presence reported, got: ${printed}`);
    assert.ok(printed.includes('recipeId=18560') && printed.includes('269719s remaining'), `expected Mooncloth's real recipeId and seconds remaining reported, got: ${printed}`);
    assert.ok(printed.includes('[item] Salt Shaker -> bag=0 slot=1'), `expected Salt Shaker's real bag/slot reported, got: ${printed}`);
  });

  test('a recipe not found via C_TradeSkillUI at all (not learned) is reported honestly, never as "on cooldown"', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, 'C_Container = { GetContainerNumSlots = function() return 0 end }');
    run(L, '_G.__printed = {}');
    run(L, 'print = function(s) table.insert(_G.__printed, s) end');
    run(L, 'SlashCmdList.SOPHIEPROFCOOLDOWNDEBUG()');
    run(L, '_RESULT = table.concat(__printed, "||")');
    const printed = getGlobal(L, '_RESULT', 'string');
    assert.ok(printed.includes('Mooncloth -> not found via C_TradeSkillUI'), `expected an honest "not found" line for Mooncloth, got: ${printed}`);
  });

  test('REGRESSION (real live bug, 2026-12-11: Salt Shaker briefly vanished from the account-wide list for one poll right after being used, then reappeared correctly on the next poll): a single momentary "ready" reading does NOT immediately prune a real, still-active persisted entry', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 255600, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // establishes a real persisted entry (remaining = 255600s)
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"] and __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const readyAtBefore = getGlobal(L, '_RESULT', 'number');
    assert.ok(typeof readyAtBefore === 'number' && readyAtBefore > 0, 'expected a real persisted entry to exist before the glitch');

    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 0, 0, 0 end return 0, 0, 0 end');
    tick(L); // ONE momentary glitch reading - must not prune yet
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"] and __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const readyAtAfterGlitch = getGlobal(L, '_RESULT', 'number');
    assert.strictEqual(readyAtAfterGlitch, readyAtBefore, `expected the persisted entry to survive a single momentary "ready" reading, got: ${readyAtAfterGlitch}`);

    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 255600, 1 end return 0, 0, 0 end');
    tick(L); // the race resolves itself - the real cooldown reading comes back
    run(L, '_RESULT = __charStore.professionCooldowns["Salt Shaker"] and __charStore.professionCooldowns["Salt Shaker"].readyAt');
    const readyAtRecovered = getGlobal(L, '_RESULT', 'number');
    assert.ok(typeof readyAtRecovered === 'number' && readyAtRecovered > 0, `expected the entry to still be correctly persisted once the real reading returns, got: ${readyAtRecovered}`);
  });

  test('a GENUINE completion (two consecutive "ready" readings, ~POLL_SECONDS apart) does clear the persisted entry', () => {
    const L = freshState();
    run(L, mockTradeSkill([]));
    run(L, [
      'ns.GetItemInfo = function(itemId) if itemId == 777 then return "Salt Shaker" end return nil end',
      'C_Container = {',
      '  GetContainerNumSlots = function(bag) if bag == 0 then return 1 else return 0 end end,',
      '  GetContainerItemID = function(bag, slot) if bag == 0 and slot == 1 then return 777 end return nil end,',
      '  GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 1000, 255600, 1 end return 0, 0, 0 end,',
      '}',
      'GetTime = function() return 1000 end',
    ].join('\n'));
    tick(L); // establishes a real persisted entry
    run(L, 'C_Container.GetContainerItemCooldown = function(bag, slot) if bag == 0 and slot == 1 then return 0, 0, 0 end return 0, 0, 0 end');
    tick(L); // first "ready" reading - not cleared yet
    tick(L); // second consecutive "ready" reading - now genuinely confirmed
    run(L, '_RESULT = __charStore.professionCooldowns and __charStore.professionCooldowns["Salt Shaker"] and "present" or "absent"');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'absent', 'expected the entry to be cleared after two consecutive confirmed "ready" readings');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
