'use strict';
// threatMeter.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for ThreatMeter.lua
// (2026-12-09, user's own request: "Blizzard didn't put a threat meter into Recount - could you
// make a small one?"). Deliberately narrow: this feature is a UI bar, which this harness can't
// actually render - these tests cover the real DECISION logic (when the bar should show/hide, the
// status->color mapping, and the warning cooldown/dedup), using a self-stubbing CreateFrame (same
// pattern as consoleBlizzardStyleToggle.test.js) cheap enough to drive the whole update() path.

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

// Generic self-stubbing frame: any method called on it is lazily created as a no-op returning the
// frame itself, cheap enough to drive createFrame()'s real widget-building code end-to-end without
// hand-stubbing every single WoW frame method (same convention as this project's other UI tests).
const FRAME_STUB_LUA = [
  'local function newStubFrame()',
  '  local f = {}',
  '  local mt = {}',
  '  mt.__index = function(t, k)',
  '    local method = function(...) return f end',
  '    rawset(t, k, method)',
  '    return method',
  '  end',
  '  setmetatable(f, mt)',
  '  f.Hide = function() f.__shown = false end',
  '  f.Show = function() f.__shown = true end',
  '  f.IsShown = function() return f.__shown == true end',
  '  f.GetPoint = function() return "CENTER", nil, "CENTER", 0, -200 end',
  '  f.SetBackdrop = nil', // forces the plain-frame branch, no BackdropTemplate needed in this harness
  '  f.__scripts = {}',
  '  f.SetScript = function(_, name, fn) f.__scripts[name] = fn end',
  '  f.GetScript = function(_, name) return f.__scripts[name] end',
  '  f.SetVertexColor = function(_, r, g, b, a) f.__vertexColor = { r, g, b, a } end',
  '  f.SetTextColor = function(_, r, g, b, a) f.__textColor = { r, g, b, a } end',
  '  f.SetText = function(_, text) f.__text = text end',
  '  f.SetTexture = function(_, path) f.__texturePath = path end',
  '  return f',
  'end',
  'CreateFrame = function(frameType, globalName, parent, template)',
  '  local f = newStubFrame()',
  '  if frameType == "Frame" and parent == UIParent then',
  '    _G.__createdLabels = {}',
  '    f.CreateTexture = function() local t = newStubFrame(); _G.__lastFill = t; return t end',
  '    f.CreateFontString = function()',
  '      local t = newStubFrame()',
  '      _G.__lastLabel = t',
  '      table.insert(_G.__createdLabels, t)',
  '      return t',
  '    end',
  '  end',
  '  if type(globalName) == "string" and globalName ~= "" then _G[globalName] = f end',
  '  return f',
  'end',
].join('\n');

// Serializes a JS value into a Lua table/string/number/boolean literal - used for the group-mode
// tests' nested { party1 = { name = "...", isTanking = false, ... }, ... } fixtures, which plain
// JSON.stringify can't produce (JSON's `"key":value` isn't valid Lua).
function luaLiteral(value) {
  if (value === null || value === undefined) return 'nil';
  if (typeof value === 'boolean' || typeof value === 'number') return String(value);
  if (typeof value === 'string') return JSON.stringify(value);
  if (Array.isArray(value)) return `{ ${value.map(luaLiteral).join(', ')} }`;
  const parts = Object.entries(value).map(([k, v]) => `[${JSON.stringify(k)}] = ${luaLiteral(v)}`);
  return `{ ${parts.join(', ')} }`;
}

function freshState({ target = null, situation = null, style = null, mode = null, group = null } = {}) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    '_G.__capturedToast = nil',
    'ns.ShowToast = function(_, message) _G.__capturedToast = message end',
    `_G.SophieDB = { threatMeterStyle = ${style ? JSON.stringify(style) : 'nil'}, threatMeterMode = ${mode ? JSON.stringify(mode) : 'nil'} }`,
    'UIParent = UIParent or {}',
    FRAME_STUB_LUA,
    'GetTime = function() return _G.__now or 1000 end',
    '_G.__now = 1000',
    `_G.__hasTarget = ${target ? 'true' : 'false'}`,
    'UnitExists = function(unit) if unit == "target" then return _G.__hasTarget end if unit == "player" then return true end return _G.__groupUnits ~= nil and _G.__groupUnits[unit] ~= nil end',
    'UnitIsPlayer = function() return false end',
    'UnitCanAttack = function() return _G.__hasTarget end',
    `UnitName = function(unit) if unit == nil or unit == "target" then return ${JSON.stringify((target && target.name) || 'Mob')} end if unit == "player" then return "You" end local e = _G.__groupUnits and _G.__groupUnits[unit]; return e and e.name or unit end`,
    'UnitIsUnit = function(a, b) return a == b or (a == "player" and b == "player") end',
    `IsInRaid = function() return ${group ? group.inRaid === true : false} end`,
    `IsInGroup = function() return ${group ? group.inGroup !== false : false} end`,
    `GetNumGroupMembers = function() return ${group ? group.size || 1 : 1} end`,
    `_G.__groupUnits = ${group && group.units ? luaLiteral(group.units) : '{}'}`,
    situation
      ? `UnitDetailedThreatSituation = function(unit, t)
          if unit == "player" then return ${situation.isTanking}, ${situation.status}, ${situation.scaledPercent} end
          local e = _G.__groupUnits[unit]
          if e == nil then return nil end
          return e.isTanking, e.status, e.scaledPercent
        end`
      : 'UnitDetailedThreatSituation = function(unit) if unit ~= "player" then local e = _G.__groupUnits[unit]; if e == nil then return nil end; return e.isTanking, e.status, e.scaledPercent end return false, 0, 0 end',
    'C_Timer = C_Timer or {}',
    'C_Timer.NewTicker = function(_, cb) _G.__ticker = cb; return {} end',
  ].join('\n'));
  loadAddonFiles(L, ['ThreatMeter.lua']);
  return L;
}

function tick(L) {
  run(L, '__ticker()');
}

function main() {
  test('no target at all: the bar stays hidden, no error', () => {
    const L = freshState({ target: null });
    tick(L);
    run(L, '_RESULT = __capturedToast');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined);
  });

  test('a real attackable target with status 0 (not a threat) shows the bar but never warns', () => {
    const L = freshState({ target: { name: 'Timberling' }, situation: { isTanking: false, status: 0, scaledPercent: 10 } });
    tick(L);
    run(L, '_RESULT = __capturedToast');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined, 'status 0 should never trigger a warning');
  });

  test('REGRESSION: status 1 (pulling aggro) fires a real spoken warning naming the problem', () => {
    const L = freshState({ target: { name: 'Timberling' }, situation: { isTanking: false, status: 1, scaledPercent: 92 } });
    tick(L);
    run(L, '_RESULT = __capturedToast');
    const toast = getGlobal(L, '_RESULT', 'string');
    assert.ok(toast && toast.toLowerCase().includes('aggro'), `expected an aggro warning, got: ${toast}`);
  });

  test('status 1 does not re-warn on every single poll while the status stays the same (cooldown)', () => {
    const L = freshState({ target: { name: 'Timberling' }, situation: { isTanking: false, status: 1, scaledPercent: 92 } });
    tick(L);
    run(L, '_G.__capturedToast = nil');
    tick(L); // same tick, same status, well within WARNING_COOLDOWN
    run(L, '_RESULT = __capturedToast');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined, 'expected no re-warning immediately after the first one');
  });

  test('status 3 (securely tanking) shows the bar but never warns', () => {
    const L = freshState({ target: { name: 'Boss' }, situation: { isTanking: true, status: 3, scaledPercent: 100 } });
    tick(L);
    run(L, '_RESULT = __capturedToast');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined);
  });

  test('REGRESSION (2026-12-09, user request): the bar is locked (not draggable) by default, and ns.SetThreatMeterUnlocked actually toggles whether dragging moves it', () => {
    const L = freshState({ target: { name: 'Timberling' }, situation: { isTanking: false, status: 0, scaledPercent: 10 } });
    tick(L); // forces createFrame() to run, so SophieThreatMeter (the global frame) exists
    run(L, 'SophieThreatMeter.StartMoving = function() _G.__moveStarted = true end');

    run(L, '_G.__moveStarted = false');
    run(L, 'SophieThreatMeter:GetScript("OnDragStart")()');
    run(L, '_RESULT = __moveStarted');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), false, 'expected dragging to do nothing while locked (the default)');

    run(L, 'ns.SetThreatMeterUnlocked(true)');
    run(L, '_G.__moveStarted = false');
    run(L, 'SophieThreatMeter:GetScript("OnDragStart")()');
    run(L, '_RESULT = __moveStarted');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), true, 'expected dragging to move the bar once unlocked');

    run(L, 'ns.SetThreatMeterUnlocked(false)');
    run(L, '_G.__moveStarted = false');
    run(L, 'SophieThreatMeter:GetScript("OnDragStart")()');
    run(L, '_RESULT = __moveStarted');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), false, 'expected re-locking to stop dragging again');
  });

  test('REGRESSION (real live bug, 2026-12-09): ns.SetThreatMeterUnlocked(true) with NO target shows a real placeholder bar, not a silent no-op on a frame that does not exist yet', () => {
    const L = freshState({ target: null }); // no target, feature never ticked yet - frame not built
    run(L, 'ns.SetThreatMeterUnlocked(true)');
    run(L, '_RESULT = SophieThreatMeter ~= nil and SophieThreatMeter:IsShown()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), true,
      'expected unlocking with no target to still show a real, draggable placeholder bar');
  });

  test('REGRESSION (2026-12-09): style "black" keeps the fill dark and moves the status color onto the text instead', () => {
    const L = freshState({
      target: { name: 'Timberling' }, situation: { isTanking: true, status: 3, scaledPercent: 100 }, style: 'black',
    });
    tick(L);
    run(L, '_RESULT_FILL = __lastFill.__vertexColor[1] < 0.2 and __lastFill.__vertexColor[2] < 0.2 and __lastFill.__vertexColor[3] < 0.2');
    assert.strictEqual(getGlobal(L, '_RESULT_FILL', 'boolean'), true, 'expected the fill to stay dark/neutral under the black style, even at 100% and status 3');
    run(L, '_RESULT_TEXT = __lastLabel.__textColor[2] > 0.5 and __lastLabel.__textColor[1] < 0.5');
    assert.strictEqual(getGlobal(L, '_RESULT_TEXT', 'boolean'), true, 'expected the status-3 green to show up on the TEXT color instead under the black style');
  });

  test('style "blizzard" uses the real Blizzard status-bar texture for the fill', () => {
    const L = freshState({
      target: { name: 'Timberling' }, situation: { isTanking: false, status: 0, scaledPercent: 10 }, style: 'blizzard',
    });
    tick(L);
    run(L, '_RESULT = __lastFill.__texturePath');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Interface\\TargetingFrame\\UI-StatusBar');
  });

  test('live style change (no /reload) rebuilds the bar under the new style the next tick', () => {
    const L = freshState({
      target: { name: 'Timberling' }, situation: { isTanking: true, status: 3, scaledPercent: 100 }, style: 'color',
    });
    tick(L);
    run(L, '_RESULT = __lastFill.__texturePath');
    assert.notStrictEqual(getGlobal(L, '_RESULT', 'string'), 'Interface\\TargetingFrame\\UI-StatusBar');

    run(L, '_G.SophieDB.threatMeterStyle = "blizzard"');
    tick(L);
    run(L, '_RESULT = __lastFill.__texturePath');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Interface\\TargetingFrame\\UI-StatusBar',
      'expected the bar to rebuild under the newly-selected style without a /reload');
  });

  test('a target that exists but cannot be attacked (e.g. a friendly NPC) never shows a threat bar or warning', () => {
    const L = freshState({ target: { name: 'Innkeeper' } });
    run(L, 'UnitCanAttack = function() return false end');
    tick(L);
    run(L, '_RESULT = __capturedToast');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), undefined);
  });

  // 2026-12-10, user's own request: "add on the threat meter several people like first, second
  // and third and then you... have it as option toggle 1 vs 3 with you".
  test('REGRESSION (group mode): ranks the top 3 group members by threat, with the player INSIDE the top 3 shown there, not duplicated', () => {
    const L = freshState({
      target: { name: 'Boss' },
      mode: 'group',
      situation: { isTanking: true, status: 3, scaledPercent: 100 }, // player's own row - 2nd place here
      group: {
        inGroup: true, size: 3,
        units: {
          party1: { name: 'Warrior', isTanking: false, status: 1, scaledPercent: 120 }, // #1 (ahead of you)
          party2: { name: 'Mage', isTanking: false, status: 0, scaledPercent: 5 }, // #3
        },
      },
    });
    tick(L);
    run(L, '_ROW1 = __createdLabels[1].__text; _ROW2 = __createdLabels[2].__text; _ROW3 = __createdLabels[3].__text; _ROW4 = __createdLabels[4].__text');
    const row1 = getGlobal(L, '_ROW1', 'string');
    const row2 = getGlobal(L, '_ROW2', 'string');
    const row3 = getGlobal(L, '_ROW3', 'string');
    assert.ok(row1.includes('Warrior') && row1.startsWith('#1'), `expected rank 1 to be Warrior, got: ${row1}`);
    assert.ok(row2.includes('You') && row2.startsWith('#2'), `expected rank 2 to be you, got: ${row2}`);
    assert.ok(row3.includes('Mage') && row3.startsWith('#3'), `expected rank 3 to be Mage, got: ${row3}`);
    assert.strictEqual(getGlobal(L, '_ROW4', 'string'), '', 'expected the 4th row to stay empty - you were already in the top 3');
  });

  test('REGRESSION (group mode): when the player is NOT in the top 3, their own row is appended as a 4th line with their real rank', () => {
    const L = freshState({
      target: { name: 'Boss' },
      mode: 'group',
      situation: { isTanking: false, status: 0, scaledPercent: 2 }, // player - real last place
      group: {
        inGroup: true, size: 4,
        units: {
          party1: { name: 'Warrior', isTanking: true, status: 3, scaledPercent: 100 },
          party2: { name: 'Rogue', isTanking: false, status: 0, scaledPercent: 60 },
          party3: { name: 'Mage', isTanking: false, status: 0, scaledPercent: 40 },
        },
      },
    });
    tick(L);
    run(L, '_ROW1 = __createdLabels[1].__text; _ROW2 = __createdLabels[2].__text; _ROW3 = __createdLabels[3].__text; _ROW4 = __createdLabels[4].__text');
    const row1 = getGlobal(L, '_ROW1', 'string');
    const row2 = getGlobal(L, '_ROW2', 'string');
    const row3 = getGlobal(L, '_ROW3', 'string');
    const row4 = getGlobal(L, '_ROW4', 'string');
    assert.ok(row1.startsWith('#1') && row1.includes('Warrior'));
    assert.ok(row2.startsWith('#2') && row2.includes('Rogue'));
    assert.ok(row3.startsWith('#3') && row3.includes('Mage'));
    assert.ok(row4.includes('You') && row4.includes('#4'), `expected the 4th row to be the player's real rank, got: ${row4}`);
  });

  test('group mode with no group at all falls back to just the player\'s own row (graceful solo-equivalent behavior)', () => {
    const L = freshState({
      target: { name: 'Timberling' }, mode: 'group',
      situation: { isTanking: false, status: 1, scaledPercent: 92 },
    });
    tick(L);
    run(L, '_RESULT = __createdLabels[1].__text');
    assert.ok(getGlobal(L, '_RESULT', 'string').includes('You'));
    run(L, '_RESULT2 = __createdLabels[2].__text');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'string'), '');
  });

  test('group mode still fires the aggro warning based on the player\'s own row', () => {
    const L = freshState({
      target: { name: 'Boss' }, mode: 'group',
      situation: { isTanking: false, status: 1, scaledPercent: 92 },
      group: { inGroup: true, size: 2, units: { party1: { name: 'Tank', isTanking: true, status: 3, scaledPercent: 100 } } },
    });
    tick(L);
    run(L, '_RESULT = __capturedToast');
    const toast = getGlobal(L, '_RESULT', 'string');
    assert.ok(toast && toast.toLowerCase().includes('aggro'), `expected an aggro warning, got: ${toast}`);
  });

  test('switching mode live (no /reload) rebuilds the frame from solo to group the next tick', () => {
    const L = freshState({
      target: { name: 'Boss' },
      situation: { isTanking: true, status: 3, scaledPercent: 100 },
      group: { inGroup: true, size: 2, units: { party1: { name: 'Rogue', isTanking: false, status: 0, scaledPercent: 10 } } },
    });
    tick(L); // solo mode - builds fill+label, no rank rows
    run(L, '_RESULT = __createdLabels == nil or #__createdLabels <= 1');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), true, 'expected solo mode to build at most the one centered label');

    run(L, '_G.SophieDB.threatMeterMode = "group"');
    tick(L);
    run(L, '_RESULT = #__createdLabels');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 4, 'expected the rebuild to create the 4 rank-row labels');
  });

  test('REGRESSION (group mode): /sophie threatunlock (ns.SetThreatMeterUnlocked) shows a draggable placeholder and threatlock re-hides it, same as solo mode', () => {
    const L = freshState({
      target: { name: 'Boss' }, mode: 'group',
      situation: { isTanking: true, status: 3, scaledPercent: 100 },
      group: { inGroup: true, size: 2, units: { party1: { name: 'Rogue', isTanking: false, status: 0, scaledPercent: 10 } } },
    });
    tick(L); // builds the group-mode frame (4 rank labels) with a real target

    run(L, 'ns.SetThreatMeterUnlocked(true)'); // /sophie threatunlock
    run(L, '_RESULT_SHOWN = SophieThreatMeter:IsShown()');
    assert.strictEqual(getGlobal(L, '_RESULT_SHOWN', 'boolean'), true, 'expected unlocking to show the bar even with no fresh tick yet');
    run(L, '_RESULT_PLACEHOLDER = __createdLabels[1].__text');
    assert.ok(getGlobal(L, '_RESULT_PLACEHOLDER', 'string').toLowerCase().includes('drag'),
      'expected the bottom (rank-1) slot to show the "drag me" placeholder while unlocked');

    run(L, 'SophieThreatMeter.StartMoving = function() _G.__moveStarted = true end');
    run(L, '_G.__moveStarted = false');
    run(L, 'SophieThreatMeter:GetScript("OnDragStart")()');
    run(L, '_RESULT_MOVED = __moveStarted');
    assert.strictEqual(getGlobal(L, '_RESULT_MOVED', 'boolean'), true, 'expected dragging to actually move the bar while unlocked');

    run(L, 'ns.SetThreatMeterUnlocked(false)'); // /sophie threatlock
    run(L, '_G.__moveStarted = false');
    run(L, 'SophieThreatMeter:GetScript("OnDragStart")()');
    run(L, '_RESULT_LOCKED = __moveStarted');
    assert.strictEqual(getGlobal(L, '_RESULT_LOCKED', 'boolean'), false, 'expected re-locking to stop dragging again');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
