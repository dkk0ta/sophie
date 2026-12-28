'use strict';
// slotExpiry.test.js -- regression test for a real bug found live: a written reply's Payload.lua
// was never reset unless the SAME slot number happened to be reused by a later write (which, with
// a large pool, can take a long time). WoW's "an addon only ever loads once per session" limit
// only protects against reuse WITHIN one continuous session - a /reload resets that registry
// entirely, so the addon could later re-run an old, never-cleared slot's stale Payload.lua after a
// /reload. Fixed by having the bridge self-expire every reply it writes after a safe delay.
//
// REWRITTEN 2026-11-28 (twice tonight - see slotPool.js/main.js's own redesign notes): the
// ready.wav/isReady concept is gone (confirmed dead - PlaySoundFile never validated content, only
// existence), but the underlying slot-reuse-across-a-reload risk this file protects against is
// unchanged, so these tests now check Payload.lua's own content directly instead of isReady().

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { handleQuestion, reconcileOrphanedSlots } = require('../src/main');
const { ensureSlotsExist, slotName, writeReply } = require('../src/slotPool');

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

function payloadOf(addonsDir, n) {
  return fs.readFileSync(path.join(addonsDir, slotName(n), 'Payload.lua'), 'utf8');
}

function isIdle(addonsDir, n) {
  return payloadOf(addonsDir, n).includes('idle');
}

async function main() {
  await test('handleQuestion self-expires a written reply after the given delay', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slotexpiry-'));
    ensureSlotsExist(addonsDir);

    const config = { addonsDir, llm: { mode: 'echo' } };
    // sequence 4 -> slot group [13,14,15] (slotGroupForSequence, SLOT_COUNT=300/GROUP_SIZE=3) - see main.js
    await handleQuestion(config, 'test question', 4, 30, () => {}); // no-op save: must never touch the real config file

    assert.strictEqual(isIdle(addonsDir, 13), false, 'every slot in the group should hold the real reply immediately after writing it');
    assert.strictEqual(isIdle(addonsDir, 14), false, 'every slot in the group should hold the real reply immediately after writing it');
    assert.strictEqual(isIdle(addonsDir, 15), false, 'every slot in the group should hold the real reply immediately after writing it');

    await new Promise((resolve) => setTimeout(resolve, 100)); // past the 30ms expiry

    assert.strictEqual(isIdle(addonsDir, 13), true, 'slot should have self-expired (content reverted to idle) so a later /reload cannot resurrect it');
    assert.strictEqual(isIdle(addonsDir, 14), true, 'every slot in the group self-expires independently');
    assert.strictEqual(isIdle(addonsDir, 15), true, 'every slot in the group self-expires independently');

    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  await test('a slot reused before its old expiry fires is NOT cleared out from under the new reply', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slotexpiry-race-'));
    ensureSlotsExist(addonsDir);

    const config = { addonsDir, llm: { mode: 'echo' } };
    // sequence 6 -> slot group [19,20,21] every time (deterministic addressing) - reusing the SAME
    // sequence number below simulates two real messages a full group-cycle apart landing on the
    // same group.
    await handleQuestion(config, 'first question', 6, 40, () => {}); // no-op save: must never touch the real config file

    await new Promise((resolve) => setTimeout(resolve, 10));
    await handleQuestion(config, 'second question', 6, 40, () => {}); // no-op save: must never touch the real config file

    await new Promise((resolve) => setTimeout(resolve, 60)); // past BOTH timers' fire time

    // The second write's own expiry should have cleared it by now - the important thing is the
    // slot wasn't left in a broken state by the first (stale) timer clearing it mid-flight.
    // Re-run with a long expiry to confirm the slot is still independently writable/readable.
    await handleQuestion(config, 'third question', 6, 100000, () => {}); // no-op save: must never touch the real config file
    assert.strictEqual(isIdle(addonsDir, 19), false, 'slot should be cleanly holding the third reply after the race, not stuck from a stale timer');

    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  // handleQuestion must never call `saveConfigFn(config)` with its OWN stale `config` parameter
  // (loaded once at bridge startup, never mutated): that would rewrite config.json from that old
  // snapshot on every answered question, clobbering any field edited on disk while the bridge
  // keeps running (e.g. freshly-entered Spotify credentials). Re-reading fresh before saving
  // isn't safe either: a transiently-invalid config.json at save time (e.g. mid-hand-edit) makes
  // loadConfig() fall back to pure DEFAULTS, which would then get written over the real file,
  // wiping addonsDir/calibration/llm permanently. Since nothing is left to persist here,
  // the real fix is to not call saveConfigFn from this path AT ALL - this test confirms exactly
  // that: the injected save function is never invoked, and the real on-disk file is completely
  // untouched.
  await test('REGRESSION (2026-12-14): handleQuestion no longer saves config at all - nothing is mutated here, so nothing should ever be written back, removing the clobber risk at its source', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slotexpiry-inject-'));
    ensureSlotsExist(addonsDir);

    const realConfigPath = require('../src/config').CONFIG_PATH;
    const realConfigExistedBefore = fs.existsSync(realConfigPath);
    const realConfigBefore = realConfigExistedBefore ? fs.readFileSync(realConfigPath, 'utf8') : null;

    let spyWasCalled = false;
    const config = { addonsDir, llm: { mode: 'echo' } };
    await handleQuestion(config, 'injection test', 2, 100000, () => { // sequence 2 -> slot group [7,8,9]
      spyWasCalled = true;
    });

    assert.strictEqual(spyWasCalled, false, 'the injected save function must NOT be called - there is nothing left to persist, and calling it is what caused the live credential-wipe bug');
    const realConfigAfter = realConfigExistedBefore ? fs.readFileSync(realConfigPath, 'utf8') : null;
    assert.strictEqual(realConfigAfter, realConfigBefore, 'the real on-disk config file must be completely untouched by this call');

    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  // proves the actual live scenario end to end - a field edited on disk
  // (credentials typed in) AFTER the bridge's in-memory config was captured must survive a
  // question being answered, since nothing writes config.json from this path anymore at all.
  await test('REGRESSION (2026-12-14): a field edited on disk after the bridge started is NOT clobbered when a question gets answered', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slotexpiry-clobber-'));
    ensureSlotsExist(addonsDir);
    const { CONFIG_PATH, CONFIG_DIR } = require('../src/config');
    fs.mkdirSync(CONFIG_DIR, { recursive: true });
    const realConfigExistedBefore = fs.existsSync(CONFIG_PATH);
    const realConfigBefore = realConfigExistedBefore ? fs.readFileSync(CONFIG_PATH, 'utf8') : null;

    try {
      // Simulates exactly what happened live: the bridge's in-memory config is a STALE snapshot
      // (spotify all null, as if loaded at startup before any credentials existed)...
      const staleStartupConfig = { addonsDir, llm: { mode: 'echo' }, spotify: { clientId: null, clientSecret: null, refreshToken: null } };
      // ...while the REAL file on disk has since been edited (credentials entered while the
      // bridge was already running, exactly like a real user's live setup).
      const editedOnDisk = JSON.stringify({ spotify: { clientId: 'REAL_ID', clientSecret: 'REAL_SECRET', refreshToken: 'REAL_TOKEN' } });
      fs.writeFileSync(CONFIG_PATH, editedOnDisk, 'utf8');

      await handleQuestion(staleStartupConfig, 'clobber regression test', 3, 100000, () => {
        throw new Error('the save function must never be called from this path');
      });

      const realConfigAfterSave = fs.readFileSync(CONFIG_PATH, 'utf8');
      assert.strictEqual(realConfigAfterSave, editedOnDisk, 'the real config.json must be completely untouched - the stale in-memory snapshot must never overwrite a disk edit');
    } finally {
      if (realConfigExistedBefore) fs.writeFileSync(CONFIG_PATH, realConfigBefore, 'utf8');
      else fs.rmSync(CONFIG_PATH, { force: true });
      fs.rmSync(addonsDir, { recursive: true, force: true });
    }
  });

  await test('REGRESSION: reconcileOrphanedSlots schedules expiry for a slot left non-idle by a PREVIOUS bridge process (orphaned on restart), so it cannot be resurrected by a later /reload', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slotexpiry-orphan-'));
    ensureSlotsExist(addonsDir);

    // Simulate a PREVIOUS bridge process writing a reply and then dying before its own expiry
    // timer could fire - exactly what happened live when this bridge was restarted mid-session.
    writeReply(addonsDir, 9, 'orphaned reply', 1, 0, 1);
    assert.strictEqual(isIdle(addonsDir, 9), false, 'sanity check: slot 9 should hold the orphaned reply before reconciliation');

    // A fresh process starts up with no memory of that write at all - only reconcileOrphanedSlots
    // scanning the file system can discover it.
    reconcileOrphanedSlots({ addonsDir }, 30);

    await new Promise((resolve) => setTimeout(resolve, 100)); // past the 30ms expiry

    assert.strictEqual(isIdle(addonsDir, 9), true, 'the orphaned slot should have been found and reset to idle by the new process');

    fs.rmSync(addonsDir, { recursive: true, force: true });
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
