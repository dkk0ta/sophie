'use strict';
// coreThinkingMarkerDetection.test.js -- regression guard for Core.lua's SendMessage detecting the
// `[[sophiethink:1]]` marker and threading it through to SlotWatcher.lua's new two-tier delay (see
// slotWatcherThinkingDelay.test.js's own header for the full story). SendMessage is deeply
// integrated with outbox/Codec/SavedVariables state, so - same established pattern as
// pveNemesisRelogClock.test.js for an equally hard-to-isolate local function - this verifies the
// fix directly against the real source text rather than driving a full Lua-VM round-trip through
// SendMessage's many other side effects.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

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

function main() {
  const source = fs.readFileSync(path.join(__dirname, '..', '..', 'addon', 'Sophie', 'Core.lua'), 'utf8');
  const sendMessageBody = source.slice(
    source.indexOf('local function SendMessage'),
    source.indexOf('function ns.MaybeShowBridgeMissingPopup')
  );

  test('REGRESSION: SendMessage detects the real [[sophiethink:1]] marker text in the outgoing question', () => {
    assert.ok(sendMessageBody.length > 0, 'could not locate SendMessage in Core.lua - test needs updating');
    assert.ok(/text:find\(["'][^"']*sophiethink:1[^"']*["']\)/.test(sendMessageBody),
      'SendMessage must detect the real [[sophiethink:1]] marker used by CompanionReactions.lua/ZoneFactDropper.lua');
  });

  test('REGRESSION: SendMessage passes the detected flag through to Sophie_StartSlotPolling', () => {
    assert.ok(/Sophie_StartSlotPolling\(SlotGroupForSequence\(outbox\.sequence\),\s*\w+,\s*outbox\.sequence\)/.test(sendMessageBody),
      'SendMessage must pass the detected thinking-mode flag and the real sequence to Sophie_StartSlotPolling');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
