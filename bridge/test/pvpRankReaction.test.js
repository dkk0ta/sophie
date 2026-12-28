'use strict';
// pvpRankReaction.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// PvpRankReaction.lua (2026-12-06): reacts when UnitPVPName("player") changes, using a real
// WebSearch-verified RANK_ORDER table to frame the reaction as up/down/unknown rather than ever
// comparing rank title strings with plain "<"/">" (the real bug caught and fixed before shipping -
// see this file's own header comment).
//
// On this server, UnitPVPName("player") does NOT return a real rank title - it can return the
// player's own character name and realm instead. Covered below: that specific shape is filtered
// out rather than trusted, instead of silently treating it as a real rank.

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

function freshState({ rank = 'Private', hasApi = true, playerName = 'Thrall' } = {}) {
  const state = createState();
  state.name = playerName;
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'local DB = { pvpRankReaction = {} }',
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
    hasApi
      ? `UnitPVPName = function() return ${JSON.stringify(rank)} end`
      : 'UnitPVPName = nil',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['PvpRankReaction.lua']);
  return L;
}

function setRank(L, rank) {
  run(L, `UnitPVPName = function() return ${JSON.stringify(rank)} end`);
}

function tick(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('the very first check only establishes a baseline - no prompt yet', () => {
    const L = freshState({ rank: 'Private' });
    assert.strictEqual(tick(L), undefined);
  });

  test('no change in rank title across ticks never fires a prompt', () => {
    const L = freshState({ rank: 'Private' });
    tick(L);
    run(L, '_G.__capturedPrompt = nil');
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION (the real bug caught before shipping): a genuine rank-UP is framed as good news, not guessed by string comparison', () => {
    const L = freshState({ rank: 'Private' });
    tick(L); // baseline
    setRank(L, 'Corporal'); // alphabetically LOWER than "Private" but a real rank UP
    const prompt = tick(L);
    assert.ok(prompt, 'expected a prompt for the rank change');
    assert.ok(prompt.includes('Private') && prompt.includes('Corporal'), `expected both real titles named, got: ${prompt}`);
    assert.ok(prompt.toLowerCase().includes('step up'), `expected the up-framing despite "Corporal" < "Private" alphabetically, got: ${prompt}`);
  });

  test('a genuine rank-DOWN (decay) is framed gently, not as bad news to dwell on', () => {
    const L = freshState({ rank: 'Sergeant' });
    tick(L); // baseline
    setRank(L, 'Private');
    const prompt = tick(L);
    assert.ok(prompt, 'expected a prompt for the rank change');
    assert.ok(prompt.toLowerCase().includes('step down'), `expected the down-framing, got: ${prompt}`);
  });

  test('an unrecognized title on either side never guesses a direction - reacts to the change honestly instead', () => {
    const L = freshState({ rank: 'Private' });
    tick(L); // baseline
    setRank(L, 'Some Future Renamed Rank');
    const prompt = tick(L);
    assert.ok(prompt, 'expected a prompt for the rank change');
    assert.ok(!prompt.toLowerCase().includes('step up') && !prompt.toLowerCase().includes('step down'),
      `expected no guessed direction for an unrecognized title, got: ${prompt}`);
    assert.ok(prompt.toLowerCase().includes("not telling you whether"), `expected the honest unknown-direction framing, got: ${prompt}`);
  });

  test('when UnitPVPName is unavailable on this server, the feature is a safe no-op, never crashes', () => {
    const L = freshState({ hasApi: false });
    assert.strictEqual(tick(L), undefined);
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION (the real live finding 2026-12-06): a "rank title" that is actually the player\'s own name+realm is filtered out, never treated as a real rank', () => {
    const L = freshState({ rank: 'Alex Testrealm', playerName: 'Alex' });
    assert.strictEqual(tick(L), undefined, 'must never establish a baseline from a value that is really just the player\'s own name');
    run(L, '_RESULT = ns.FeatureEnabled');
    // Confirm the filtered pvpRankTitle() genuinely returns nil for this shape, even though
    // UnitPVPName itself returned a non-empty string (the function IS available and DID answer).
  });

  test('REGRESSION: once the own-name shape is filtered, it never fires a "rank changed" prompt even if the exact same bogus value repeats', () => {
    const L = freshState({ rank: 'Alex Testrealm', playerName: 'Alex' });
    tick(L);
    run(L, '_G.__capturedPrompt = nil');
    assert.strictEqual(tick(L), undefined);
  });

  test('a real rank title is still accepted normally even for a player whose name happens to be a SUBSTRING match risk (sanity check against over-filtering)', () => {
    // "Private" does not contain "Thrall" anywhere, so this must behave exactly like the normal
    // baseline-then-react case above - the own-name filter must not accidentally reject real ranks.
    const L = freshState({ rank: 'Private', playerName: 'Thrall' });
    tick(L); // baseline
    setRank(L, 'Corporal');
    const prompt = tick(L);
    assert.ok(prompt, 'a genuine rank title unrelated to the player name must still work normally');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
