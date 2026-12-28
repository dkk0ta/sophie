'use strict';
// arathiBasinFlagAlert.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// ArathiBasinFlagAlert.lua (user request 2026-12-09: "could Sophie also see if someone tap the
// flag in arathi basin" / "I mean if a horde STARTS capping and not later" / "Like at the flag
// and start the flag 10sec control cast"). Real Blizzard chat events
// (CHAT_MSG_BG_SYSTEM_HORDE/_ALLIANCE), zero AI call, zero combat log.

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

// The frame returned by CreateFrame is only held locally inside the addon file (not exposed as a
// global) - CreateFrame's stub stashes the handler globally so tests can fire events on it.
function freshStateWithFrameAccess(opts) {
  opts = opts || {};
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    `ns.FeatureEnabled = function() return ${opts.featureEnabled === false ? 'false' : 'true'} end`,
    '_G.__capturedToast = nil',
    'ns.ShowToast = function(_, message) _G.__capturedToast = message end',
    `IsInInstance = function() return ${opts.inInstance === false ? 'false' : 'true'}, "pvp" end`,
    `GetInstanceInfo = function() return ${JSON.stringify(opts.instanceName !== undefined ? opts.instanceName : 'Arathi Basin')} end`,
    'GetTime = function() return 1000 end',
    [
      'CreateFrame = function()',
      '  local frame = {}',
      '  function frame:RegisterEvent() end',
      '  function frame:UnregisterEvent() end',
      '  function frame:SetScript(_, handler) _G.__frameHandler = handler end',
      '  return frame',
      'end',
    ].join('\n'),
  ].join('\n'));
  loadAddonFiles(L, ['ArathiBasinFlagAlert.lua']);
  return L;
}

function fireEvent(L, event, message) {
  run(L, `__frameHandler(nil, ${JSON.stringify(event)}, ${JSON.stringify(message)})`);
  run(L, '_RESULT = __capturedToast');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('a Horde assault-start message in Arathi Basin fires a real alert naming Horde and the real node', () => {
    const L = freshStateWithFrameAccess({});
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Gold Mine!');
    assert.ok(toast, 'expected an alert for a real Horde assault-start message');
    assert.ok(toast.includes('Horde'), `expected the faction named, got: ${toast}`);
    assert.ok(toast.includes('Gold Mine'), `expected the real node name extracted, got: ${toast}`);
  });

  test('an Alliance assault-start message fires a real alert naming Alliance and the real node', () => {
    const L = freshStateWithFrameAccess({});
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_ALLIANCE', 'The Alliance has assaulted the Lumber Mill!');
    assert.ok(toast, 'expected an alert for a real Alliance assault-start message');
    assert.ok(toast.includes('Alliance'), `expected the faction named, got: ${toast}`);
    assert.ok(toast.includes('Lumber Mill'), `expected the real node name extracted, got: ${toast}`);
  });

  test('REGRESSION (the exact user ask - "if a horde STARTS capping and not later"): the COMPLETION message ("has taken") never fires an alert, only the assault/start one', () => {
    const L = freshStateWithFrameAccess({});
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has taken the Gold Mine!');
    assert.strictEqual(toast, undefined, 'a completion message must never be mistaken for a capture-start alert');
  });

  test('a battleground system message outside Arathi Basin (e.g. Eye of the Storm) never fires an alert, even with the same wording', () => {
    const L = freshStateWithFrameAccess({ instanceName: 'Eye of the Storm' });
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Draenei Ruins!');
    assert.strictEqual(toast, undefined, 'the same "has assaulted the X!" wording in a different battleground must not fire this Arathi-Basin-only feature');
  });

  test('not currently in any instance at all never fires an alert, even with matching chat text', () => {
    const L = freshStateWithFrameAccess({ inInstance: false, instanceName: 'Arathi Basin' });
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Blacksmith!');
    assert.strictEqual(toast, undefined, 'expected no alert while not actually inside the battleground instance');
  });

  test('the feature disabled in options never fires an alert', () => {
    const L = freshStateWithFrameAccess({ featureEnabled: false });
    const toast = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Stables!');
    assert.strictEqual(toast, undefined, 'expected no alert while the feature is turned off');
  });

  test('a duplicate assault chat line for the same node within the repeat-guard window does not double-alert', () => {
    const L = freshStateWithFrameAccess({});
    const first = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Farm!');
    assert.ok(first, 'sanity: the first assault message alerts');
    run(L, '_G.__capturedToast = nil');
    const second = fireEvent(L, 'CHAT_MSG_BG_SYSTEM_HORDE', 'The Horde has assaulted the Farm!');
    assert.strictEqual(second, undefined, 'expected the duplicate chat line to be suppressed by the repeat guard');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
