'use strict';
// consoleBlizzardStyleToggle.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-09 console-skin feature, built in steps:
//   1. "could you make an function where I can switch from custom Sophie console design to
//      Blizzard UI?" - a Blizzard-standard-template skin (UIPanelButtonTemplate/InputBoxTemplate),
//      originally a single boolean checkbox.
//   2. "Would be a console in this exact style also possible? white and you can see it through and
//      same text type etc" (a geotag-style photo overlay reference image) - a third skin: thin
//      white outline over a transparent background, using a REAL bundled monospace font
//      (Fonts/ShareTechMono-Regular.ttf, SIL OFL) since Classic ships no monospace font at all.
//      The two checkboxes were collapsed into a single db.consoleStyle string setting
//      ("pixel" | "blizzard" | "white") behind one dropdown, since the three skins are mutually
//      exclusive - the earlier boolean (consoleBlizzardStyle) is still migrated for anyone who had
//      already set it under the two-checkbox version.
//   3. "also a black version possible?" - added as a fourth style, then REMOVED the same day: the
//      user tested it live and called it "horrible" (a black outline/text over a transparent
//      background reads as nearly invisible against most of this game's own environments). A
//      regression test below confirms a stale "black" value left over in an old save falls back
//      honestly rather than building that now-unsupported look.
//
// Drives the REAL createConsole() (wired to PLAYER_LOGIN) end to end under all three REMAINING
// skin settings, via a frame stub that actually tracks RegisterEvent/SetScript so PLAYER_LOGIN can
// be fired for real - not just asserting the helper functions exist in isolation.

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

function buildVm() {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    '_G.__db = { console = {} }',
    'SophieDB = _G.__db',
    'StaticPopupDialogs = {}',
    'StaticPopup_Show = function() end',
    'StaticPopup_Hide = function() end',
    'wipe = function(t) for k in pairs(t) do t[k] = nil end return t end',
    'SlashCmdList = SlashCmdList or {}',
    'GameFontHighlight = {}',
    'GameFontNormal = {}',
    'UIParent = { GetScale = function() return 1 end }',
    // Minimap - a real Blizzard core frame, always present by PLAYER_LOGIN in live WoW (created
    // before any addon loads), so Console.lua's minimap-button code (GetWidth/GetCenter/
    // GetEffectiveScale, added 2026-12-18) never sees it as nil there. This VM has no core UI, so
    // it needs its own stub - added here after that fix made Console.lua start calling methods on
    // the global directly instead of only passing it through as CreateFrame\'s parent arg.
    'Minimap = { GetWidth = function() return 140 end, GetCenter = function() return 0, 0 end, GetEffectiveScale = function() return 1 end }',
    '_G.__allFrames = {}',
    '_G.__createdTemplates = {}',
    '_G.__fontPathsUsed = {}',
    '_G.__backdropColors = {}',
    // CreateFont - the "white" style's real monospace font path (Console.lua's consoleMonoFont):
    // confirms the font is actually requested with the real bundled file path, not just that the
    // fallback font silently took over.
    'CreateFont = function(name)',
    '  local font = {}',
    '  font.SetFont = function(self, path, size, flags) table.insert(_G.__fontPathsUsed, path); return true end',
    '  return font',
    'end',
    // A real (if minimal) frame stub: RegisterEvent/SetScript/UnregisterEvent genuinely track
    // state (via GetScript/IsEventRegistered) so PLAYER_LOGIN can actually be fired below, unlike a
    // purely cosmetic no-op stub. Every other method falls back to a no-op returning the frame
    // itself (self-stubbing __index), cheap enough to drive the real createConsole() end to end
    // without hand-stubbing every single Frame/Button/EditBox/FontString/Texture method.
    'local stubFrame',
    'stubFrame = function()',
    '  local frame = { GetStringWidth = function() return 10 end, GetText = function() return "" end }',
    '  local scripts, events = {}, {}',
    '  frame.SetScript = function(self, name, fn) scripts[name] = fn; return frame end',
    '  frame.GetScript = function(self, name) return scripts[name] end',
    '  frame.RegisterEvent = function(self, name) events[name] = true; return frame end',
    '  frame.UnregisterEvent = function(self, name) events[name] = nil; return frame end',
    '  frame.IsEventRegistered = function(self, name) return events[name] == true end',
    '  frame.CreateFontString = function() return stubFrame() end',
    '  frame.CreateTexture = function() return stubFrame() end',
    '  frame.GetFontString = function() return stubFrame() end',
    '  frame.GetPoint = function() return "CENTER", nil, "CENTER", 0, 0 end',
    // Tracks every SetBackdropColor/SetBackdropBorderColor call made anywhere - the one real
    // signal that distinguishes "white" from "black" (both use the same BackdropTemplate/font,
    // differing only in the RGB tint passed here).
    '  frame.SetBackdropColor = function(self, r, g, b, a) table.insert(_G.__backdropColors, { r = r, g = g, b = b, a = a }); return frame end',
    '  frame.SetBackdropBorderColor = function(self, r, g, b, a) table.insert(_G.__backdropColors, { r = r, g = g, b = b, a = a }); return frame end',
    '  table.insert(_G.__allFrames, frame)',
    '  setmetatable(frame, { __index = function(t, k)',
    '    local v = function(...) return frame end',
    '    rawset(t, k, v)',
    '    return v',
    '  end })',
    '  return frame',
    'end',
    'CreateFrame = function(frameType, name, parent, template)',
    '  table.insert(_G.__createdTemplates, template)',
    '  return stubFrame()',
    'end',
    // Fires every frame currently registered for the given event - the real engine\'s job in live
    // play; this VM has no event dispatcher, so this is the test\'s stand-in for it.
    '_G.__fireEvent = function(eventName)',
    '  for _, f in ipairs(_G.__allFrames) do',
    '    if f:IsEventRegistered(eventName) then',
    '      local handler = f:GetScript("OnEvent")',
    '      if handler then handler(f, eventName) end',
    '    end',
    '  end',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['Console.lua']);
  return L;
}

function templatesUsed(L) {
  run(L, '_RESULT = table.concat(__createdTemplates, "||")');
  return getGlobal(L, '_RESULT', 'string') || '';
}

function fontPathsUsed(L) {
  run(L, '_RESULT = table.concat(__fontPathsUsed, "||")');
  return getGlobal(L, '_RESULT', 'string') || '';
}

function anyBackdropColorIs(L, r, g, b) {
  run(L, [
    '_RESULT = "no"',
    'for _, c in ipairs(__backdropColors) do',
    `  if c.r == ${r} and c.g == ${g} and c.b == ${b} then _RESULT = "yes" end`,
    'end',
  ].join('\n'));
  return getGlobal(L, '_RESULT', 'string') === 'yes';
}

function main() {
  test('default ("pixel", no consoleStyle set): PLAYER_LOGIN builds the console using the pixel-style "BackdropTemplate" buttons/edit box, never a Blizzard or mono-font template, and never requests the mono font', () => {
    const L = buildVm();
    run(L, '__fireEvent("PLAYER_LOGIN")');
    const templates = templatesUsed(L);
    assert.ok(templates.includes('BackdropTemplate'), `expected the pixel skin's BackdropTemplate buttons to be built, got: ${templates}`);
    assert.ok(!templates.includes('UIPanelButtonTemplate'), `expected NO Blizzard-style button template under the pixel skin, got: ${templates}`);
    assert.ok(!templates.includes('InputBoxTemplate'), `expected NO Blizzard-style edit box template under the pixel skin, got: ${templates}`);
    assert.strictEqual(fontPathsUsed(L), '', 'expected the mono font to never be requested under the pixel skin');
  });

  test('REGRESSION (2026-12-09): consoleStyle="blizzard" makes PLAYER_LOGIN build the console with Blizzard\'s own "UIPanelButtonTemplate" buttons and "InputBoxTemplate" edit box, with no Lua error', () => {
    const L = buildVm();
    run(L, '__db.consoleStyle = "blizzard"');
    run(L, '__fireEvent("PLAYER_LOGIN")');
    const templates = templatesUsed(L);
    assert.ok(templates.includes('UIPanelButtonTemplate'), `expected the Blizzard-style button template to be used, got: ${templates}`);
    assert.ok(templates.includes('InputBoxTemplate'), `expected the Blizzard-style edit box template to be used, got: ${templates}`);
  });

  test('REGRESSION (2026-12-09, legacy migration): the earlier two-checkbox version\'s boolean (consoleBlizzardStyle=true, no consoleStyle set at all) still resolves to the Blizzard skin, so an existing choice is never silently reverted to pixel', () => {
    const L = buildVm();
    run(L, '__db.consoleBlizzardStyle = true');
    run(L, '__fireEvent("PLAYER_LOGIN")');
    const templates = templatesUsed(L);
    assert.ok(templates.includes('UIPanelButtonTemplate'), `expected the legacy boolean to still resolve to the Blizzard skin, got: ${templates}`);
  });

  test('REGRESSION (2026-12-09, new "white" style - geotag reference photo): consoleStyle="white" builds thin-outline transparent buttons/edit box (BackdropTemplate, same as pixel) but requests the REAL bundled monospace font (Fonts/ShareTechMono-Regular.ttf), not just a recolored pixel skin', () => {
    const L = buildVm();
    run(L, '__db.consoleStyle = "white"');
    run(L, '__fireEvent("PLAYER_LOGIN")');
    const templates = templatesUsed(L);
    assert.ok(!templates.includes('UIPanelButtonTemplate'), `expected NO Blizzard template under the white skin, got: ${templates}`);
    assert.ok(!templates.includes('InputBoxTemplate'), `expected NO Blizzard edit box template under the white skin (plain BackdropTemplate instead), got: ${templates}`);
    const fonts = fontPathsUsed(L);
    assert.ok(fonts.includes('Interface\\AddOns\\Sophie\\Fonts\\ShareTechMono-Regular.ttf'), `expected the real bundled monospace font path to be requested, got: ${fonts}`);
    assert.ok(anyBackdropColorIs(L, 1, 1, 1), 'expected at least one white (1,1,1) backdrop/border color under the white style');
    assert.ok(!anyBackdropColorIs(L, 0, 0, 0), 'expected NO black (0,0,0) backdrop/border color under the white style');
  });

  test('REGRESSION (2026-12-09): a "black" style (added and removed the same day - the user tested it live and called it "horrible" against this game\'s own environments) left over in an old save is never built as-is - Console.lua\'s consoleStyleName falls back honestly rather than building an unstyled/invisible console', () => {
    const L = buildVm();
    run(L, '__db.consoleStyle = "black"');
    run(L, '__fireEvent("PLAYER_LOGIN")');
    const templates = templatesUsed(L);
    assert.ok(templates.includes('BackdropTemplate'), `expected a stale "black" value to fall back to the normal pixel skin, got: ${templates}`);
    // The pixel skin's own fill IS legitimately black (0,0,0) - that's not the regression being
    // guarded against here. What matters is the border: the removed black style's own signature
    // was a BLACK border (its whole point was a black outline), which the normal pixel skin never
    // produces (always a white (1,1,1) border) - confirms this isn't quietly reusing that look.
    assert.ok(anyBackdropColorIs(L, 1, 1, 1), 'expected the normal pixel skin\'s white (1,1,1) border color, not a leftover black-style border');
  });

  test('REGRESSION (2026-12-09): flipping consoleStyle AFTER the console was already built and calling ns.ToggleSophieConsole() rebuilds it under the new skin, with no /reload and no Lua error', () => {
    const L = buildVm();
    run(L, '__fireEvent("PLAYER_LOGIN")'); // built pixel-style first
    assert.ok(!templatesUsed(L).includes('UIPanelButtonTemplate'), 'sanity: pixel-style built first, confirmed no Blizzard template yet');
    run(L, '__db.consoleStyle = "blizzard"');
    run(L, '_G.__createdTemplates = {}'); // reset the log so we only see what the REBUILD creates
    run(L, 'ns.ToggleSophieConsole()'); // console was hidden by default (db.console.open unset) - this call shows it, triggering the skin-mismatch rebuild first
    const templates = templatesUsed(L);
    assert.ok(templates.includes('UIPanelButtonTemplate'), `expected the live toggle to rebuild using the Blizzard-style button template, got: ${templates}`);
    assert.ok(templates.includes('InputBoxTemplate'), `expected the live toggle to rebuild using the Blizzard-style edit box template, got: ${templates}`);
  });

  test('the quick-ask add-button flow (StaticPopupDialogs.SOPHIE_ADD_QUICKASK) still works with no Lua error regardless of which console style is active', () => {
    const L = buildVm();
    run(L, '__db.consoleStyle = "white"');
    run(L, [
      'local fakeEditBox = { GetText = function() return "Test, test phrase" end }',
      'StaticPopupDialogs.SOPHIE_ADD_QUICKASK.OnAccept({ EditBox = fakeEditBox })',
    ].join('\n'));
    run(L, '_RESULT = __db.console.quickAsks and __db.console.quickAsks[#__db.console.quickAsks] and __db.console.quickAsks[#__db.console.quickAsks].label');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Test', 'expected the add-button flow to still work under the white style, no load-time assumption broken');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
