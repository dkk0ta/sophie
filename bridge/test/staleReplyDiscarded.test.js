'use strict';
// staleReplyDiscarded.test.js -- regression guard for Core.lua's Sophie_OnReplyChunk discarding a
// reply whose sequence no longer matches the most recently SENT question (outbox.sequence). Real
// bug, seen live: the player asked for a macro, then /reload'd before its reply arrived (the
// macro ask's one-shot delivery timer - see SlotWatcher.lua - gets wiped by the reload before it
// fires), then said "hi" after reload. The macro's reply arrived LATE and still got displayed
// (and chat-printed) as if it were the answer to "hi", with no indication anything was stale.
// Same hard-to-isolate pattern as coreThinkingMarkerDetection.test.js/pveNemesisRelogClock.test.js
// (Sophie_OnReplyChunk is deeply integrated with outbox/replyBuffer/SavedVariables state) - this
// verifies the fix directly against the real source text rather than driving a full Lua-VM
// round-trip through the whole receive pipeline.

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
  const start = source.indexOf('function Sophie_OnReplyChunk');
  const onReplyChunkBody = source.slice(start, source.indexOf('\nend\n', start) + 5);

  test('REGRESSION: a completed reply is discarded when its sequence no longer matches outbox.sequence', () => {
    assert.ok(onReplyChunkBody.length > 0, 'could not locate Sophie_OnReplyChunk in Core.lua - test needs updating');
    assert.ok(/if\s+complete\s+and\s+sequence\s*~=\s*outbox\.sequence\s+then/.test(onReplyChunkBody),
      'Sophie_OnReplyChunk must drop a completed reply whose sequence is not the current outbox.sequence');
  });

  test('REGRESSION: the staleness check runs BEFORE waitingForReply/RecordAskSuccess bookkeeping', () => {
    const staleCheckIndex = onReplyChunkBody.search(/if\s+complete\s+and\s+sequence\s*~=\s*outbox\.sequence\s+then/);
    const bookkeepingIndex = onReplyChunkBody.indexOf('waitingForReply = false');
    assert.ok(staleCheckIndex >= 0 && bookkeepingIndex >= 0, 'both the staleness check and the bookkeeping must exist');
    assert.ok(staleCheckIndex < bookkeepingIndex,
      'a stale reply must never flip waitingForReply/RecordAskSuccess for the CURRENT outstanding question');
  });

  test('REGRESSION: a discarded stale reply resets replyBuffer instead of leaving old parts behind', () => {
    const staleBlock = onReplyChunkBody.slice(
      onReplyChunkBody.search(/if\s+complete\s+and\s+sequence\s*~=\s*outbox\.sequence\s+then/)
    );
    const blockEnd = staleBlock.indexOf('\n  end\n');
    const block = staleBlock.slice(0, blockEnd);
    assert.ok(/replyBuffer\s*=\s*\{\s*\}/.test(block),
      'discarding a stale reply must clear replyBuffer, not just skip display');
    assert.ok(/return/.test(block), 'discarding a stale reply must return before the normal display path runs');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
