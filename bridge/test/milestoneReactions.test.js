'use strict';
// milestoneReactions.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// MilestoneReactions.lua (2026-12-06): reacts to every-10th-level and first-time-on-a-new-
// continent milestones, both read straight from real client APIs (UnitLevel/GetZoneText), never
// guessed. Same ticker-capture technique companionReactionsPrompt.test.js already uses.
//
// CODEX REVIEW FIX 2026-12-06 (codex_lore_pvp_review_2026-12-06.txt, finding 1): the level-
// milestone tests below used to construct a FRESH level-23 character and assert a "just reached
// level 20" prompt fired - which blessed a real bug (a fresh observation at level 23 falsely
// claiming the player "just reached" a milestone crossed long ago). Rewritten per Codex's own
// suggested test shape: a fresh observation at any level is silent (baseline only), and a prompt
// only fires for a milestone crossed AFTER that baseline was established.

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

function freshState({ level = 1, zone = 'Elwynn Forest', storeOverrides = {} } = {}) {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    `local DB = { milestoneReactions = ${luaTableLiteral(storeOverrides)} }`,
    'ns.CharacterStore = function() return DB end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedPrompt = nil',
    'ns.EnqueueAutomaticAsk = function(prompt) _G.__capturedPrompt = prompt end',
    `UnitLevel = function() return ${level} end`,
    `GetZoneText = function() return ${JSON.stringify(zone)} end`,
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['MilestoneReactions.lua']);
  return L;
}

function luaTableLiteral(obj) {
  const parts = [];
  for (const [k, v] of Object.entries(obj)) {
    if (typeof v === 'boolean' || typeof v === 'number') parts.push(`${k} = ${v}`);
    else if (typeof v === 'string') parts.push(`${k} = ${JSON.stringify(v)}`);
    else if (v && typeof v === 'object') {
      const inner = Object.keys(v).map((kk) => `[${JSON.stringify(kk)}] = true`).join(', ');
      parts.push(`${k} = { ${inner} }`);
    }
  }
  return `{ ${parts.join(', ')} }`;
}

function tick(L) {
  run(L, '__ticker()');
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION: a fresh character well below level 10 gets no milestone prompt', () => {
    const L = freshState({ level: 5 });
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION (the real bug Codex caught): a FRESH level-23 character is silent on first observation - it never falsely claims to have "just reached" level 20', () => {
    const L = freshState({ level: 23 });
    assert.strictEqual(tick(L), undefined, 'a fresh observation must only establish a baseline, never announce a milestone crossed before this character was ever seen');
  });

  test('a milestone genuinely crossed AFTER the baseline was established fires a real prompt', () => {
    const L = freshState({ level: 19 });
    tick(L); // establishes the baseline at the level-10 milestone
    run(L, 'UnitLevel = function() return 20 end'); // a genuine crossing
    const prompt = tick(L);
    assert.ok(prompt, 'expected a prompt for genuinely crossing the level-20 milestone');
    assert.ok(prompt.includes('20'), `expected the milestone level 20 mentioned, got: ${prompt}`);
  });

  test('the same milestone never fires twice, even across repeated ticks at the same level', () => {
    const L = freshState({ level: 19 });
    tick(L);
    run(L, 'UnitLevel = function() return 23 end');
    tick(L);
    run(L, '_G.__capturedPrompt = nil');
    const second = tick(L);
    assert.strictEqual(second, undefined, `expected no re-announcement, got: ${second}`);
  });

  test('a persisted lastAnnouncedLevel10+haveLevelBaseline from an earlier session is honored (no re-announce after /reload)', () => {
    const L = freshState({ level: 23, storeOverrides: { lastAnnouncedLevel10: 20, haveLevelBaseline: true } });
    assert.strictEqual(tick(L), undefined);
  });

  test('the starting continent never itself produces a prompt (baseline, not a "new" continent)', () => {
    const L = freshState({ level: 1, zone: 'Elwynn Forest' });
    assert.strictEqual(tick(L), undefined);
  });

  test('REGRESSION: the first time this character reaches a different continent, a real prompt fires naming it', () => {
    const L = freshState({ level: 1, zone: 'Elwynn Forest' });
    tick(L); // establishes the baseline continent (Eastern Kingdoms)
    run(L, 'GetZoneText = function() return "Durotar" end'); // Kalimdor
    const prompt = tick(L);
    assert.ok(prompt, 'expected a prompt for reaching a new continent');
    assert.ok(prompt.includes('Kalimdor'), `expected the real continent name, got: ${prompt}`);
  });

  test('returning to the already-visited starting continent never re-fires', () => {
    const L = freshState({ level: 1, zone: 'Elwynn Forest' });
    tick(L);
    run(L, 'GetZoneText = function() return "Durotar" end');
    tick(L);
    run(L, '_G.__capturedPrompt = nil');
    run(L, 'GetZoneText = function() return "Elwynn Forest" end');
    assert.strictEqual(tick(L), undefined);
  });

  test('an unlisted zone (not in ZONE_CONTINENT) is never guessed at - no crash, no prompt', () => {
    const L = freshState({ level: 1, zone: 'Some Unmapped Instance Zone' });
    assert.strictEqual(tick(L), undefined);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
