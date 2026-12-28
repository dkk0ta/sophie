'use strict';
// Tests for src/slotPool.js - run with `node test/slotPool.test.js`. Uses a real temp
// directory on disk (this is inherently filesystem code), cleaned up after the run.
//
// REWRITTEN 2026-11-28 (twice tonight - see slotPool.js's own header note): back to a
// pre-created pool, addressed by slot number, overwritten in place - same shape as the ORIGINAL
// design, minus ready.wav/PlaySoundFile (confirmed dead: it only ever checked file existence,
// never content).

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const {
  SLOT_COUNT,
  slotName,
  ensureSlotsExist,
  writeReply,
  clearSlot,
  luaLongBracketEscape,
} = require('../src/slotPool');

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

test('slotName pads to 4 digits and uses the documented prefix', () => {
  assert.strictEqual(slotName(1), 'SophieSlot0001');
  assert.strictEqual(slotName(200), 'SophieSlot0200');
});

test('luaLongBracketEscape picks a bracket level that cannot be closed early by the payload', () => {
  const plain = luaLongBracketEscape('hello world');
  assert.strictEqual(plain.open, '[==[');
  assert.strictEqual(plain.close, ']==]');

  // a payload that contains the default close sequence must bump the level
  const tricky = luaLongBracketEscape('here is a ]==] sequence');
  assert.notStrictEqual(tricky.close, ']==]');
  assert.ok(!('here is a ]==] sequence'.includes(tricky.close)), 'chosen close must not appear in the text');
});

test('ensureSlotsExist creates exactly SLOT_COUNT folders, each with the 2 required files', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slots-'));
  try {
    ensureSlotsExist(tmp);
    const entries = fs.readdirSync(tmp);
    assert.strictEqual(entries.length, SLOT_COUNT);

    const dir1 = path.join(tmp, slotName(1));
    assert.ok(fs.existsSync(path.join(dir1, 'SophieSlot0001.toc')));
    assert.ok(fs.existsSync(path.join(dir1, 'Payload.lua')));

    const payload = fs.readFileSync(path.join(dir1, 'Payload.lua'), 'utf8');
    assert.ok(payload.includes('idle'), 'a freshly-installed slot must hold the idle placeholder, not a real reply');
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('ensureSlotsExist is idempotent and never clobbers a slot that already has a reply written', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slots-'));
  try {
    ensureSlotsExist(tmp);
    writeReply(tmp, 1, 'hello', 1, 0, 1);
    const before = fs.readFileSync(path.join(tmp, slotName(1), 'Payload.lua'), 'utf8');

    ensureSlotsExist(tmp); // re-run installer logic, as if the player reinstalled

    const after = fs.readFileSync(path.join(tmp, slotName(1), 'Payload.lua'), 'utf8');
    assert.strictEqual(before, after, 're-running the installer must not erase a pending reply');
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('writeReply overwrites the slot in place (same file) and embeds the exact reply text', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slots-'));
  try {
    ensureSlotsExist(tmp);
    const payloadPath = path.join(tmp, slotName(42), 'Payload.lua');
    const inoBefore = fs.statSync(payloadPath).ino;

    writeReply(tmp, 42, 'Try the Deadmines for that trinket.', 7, 0, 1);

    assert.strictEqual(fs.statSync(payloadPath).ino, inoBefore, 'Payload.lua must be the SAME file (same inode) before and after - overwritten in place, never deleted/recreated');

    const payload = fs.readFileSync(payloadPath, 'utf8');
    assert.ok(payload.includes('Try the Deadmines for that trinket.'));
    assert.ok(payload.includes('Sophie_OnReplyChunk'));
    assert.ok(payload.includes('7, 0, 1'));
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('writeReply survives a reply that itself contains a Lua long-bracket close sequence', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slots-'));
  try {
    ensureSlotsExist(tmp);
    const trickyText = 'The syntax is weird here: ]==] is not valid Lua on its own.';
    writeReply(tmp, 5, trickyText, 1, 0, 1);
    const payload = fs.readFileSync(path.join(tmp, slotName(5), 'Payload.lua'), 'utf8');
    assert.ok(payload.includes(trickyText), 'the literal text must appear unescaped inside the chosen brackets');
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('clearSlot resets a slot back to idle payload, in place (same file, never deleted)', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-slots-'));
  try {
    ensureSlotsExist(tmp);
    const payloadPath = path.join(tmp, slotName(1), 'Payload.lua');
    const inoAtInstall = fs.statSync(payloadPath).ino;

    writeReply(tmp, 1, 'temporary', 1, 0, 1);
    clearSlot(tmp, 1);

    assert.strictEqual(fs.statSync(payloadPath).ino, inoAtInstall, 'Payload.lua must still be the exact same file as at install time - never deleted');
    const payload = fs.readFileSync(payloadPath, 'utf8');
    assert.ok(!payload.includes('temporary'));
    assert.ok(payload.includes('idle'));
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
