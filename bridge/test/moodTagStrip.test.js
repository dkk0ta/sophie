'use strict';
// moodTagStrip.test.js -- real live bug found 2026-12-02: the model drifted to almost ALWAYS
// dropping the "[[mood]]" bracket convention and just writing the bare mood word on its own line
// instead (confirmed against real bridge.log samples - "confused  \nSubmarines are..." with no
// brackets at all). main.js's bracket-only regex stopped matching in practice, so voice.js spoke
// the bare mood word aloud as the first word of nearly every reply, and the matching Lua-side
// strip in Core.lua left it as a visible first line in the bubble (same root cause, same fix
// shape, ported separately there since Lua has no shared module to extract a function into -
// verified by hand instead, see that file's own revision note).

const assert = require('assert');
const { stripMoodTag } = require('../src/main');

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
  test('REGRESSION (the actual live bug): a bare mood word on its own line is stripped, not spoken aloud', () => {
    const answer = 'confused  \nSubmarines are underwater ships used for military or exploration purposes.';
    assert.strictEqual(stripMoodTag(answer), 'Submarines are underwater ships used for military or exploration purposes.');
  });

  test('the original bracketed form "[[mood]]" is still stripped (not regressed by the new fallback)', () => {
    const answer = '[[confused]] Submarines are underwater ships.';
    assert.strictEqual(stripMoodTag(answer), 'Submarines are underwater ships.');
  });

  test('REGRESSION (real live bug 2026-12-05): an unbalanced single closing bracket "[[bored]" is still stripped', () => {
    const answer = "[[bored] You're still asking about headgear.";
    assert.strictEqual(stripMoodTag(answer), "You're still asking about headgear.");
  });

  test('REGRESSION (real live bug 2026-12-05, found right after shipping the fix above): a genuine single-bracketed word that is NOT a known mood (e.g. a zone name) is left untouched, not eaten as a false mood tag', () => {
    const answer = '[Durotar] is lovely this time of year.';
    assert.strictEqual(stripMoodTag(answer), answer);
  });

  test('the older "[[mood:X]]" form is still stripped', () => {
    const answer = '[[mood:happy]] Great drop!';
    assert.strictEqual(stripMoodTag(answer), 'Great drop!');
  });

  test('every real mood in the known list is recognized in bare form', () => {
    const moods = ['unimpressed', 'happy', 'pouty', 'smug', 'questioning', 'shocked', 'angry',
      'laughing', 'sleepy', 'bored', 'skeptical', 'confused'];
    for (const mood of moods) {
      const stripped = stripMoodTag(`${mood}\nThe rest of the reply.`);
      assert.strictEqual(stripped, 'The rest of the reply.', `mood "${mood}" should be stripped`);
    }
  });

  test('a bare word is case-insensitive against the known list', () => {
    assert.strictEqual(stripMoodTag('Confused\nReal content here.'), 'Real content here.');
  });

  test('REGRESSION (the false-positive risk this fallback must avoid): a reply that genuinely starts with a mood word as real content, with no newline right after it, is left untouched', () => {
    const answer = 'Happy hour at the inn just started - go grab a drink before it ends.';
    assert.strictEqual(stripMoodTag(answer), answer);
  });

  // CODEX REVIEW 2026-12-02: the test above only proves the SAME-LINE case is safe (no newline
  // right after the word at all) - it does NOT prove the genuinely unproven residual risk: a
  // reply whose first LINE is only one of the 12 mood words, followed by a real newline, where
  // that word is actually intended as real content (e.g. a one-word-answer reply to "what's your
  // honest reaction?" that happens to render as "Confused\n<the rest>"). The system prompt
  // ALWAYS puts an actual mood tag first, so this is low-probability in practice - but it is a
  // REAL, accepted trade-off, not something this fallback can distinguish from the real tag
  // shape, and the test suite shouldn't silently imply more coverage than it has. Documenting it
  // explicitly, asserting the CURRENT (accepted, possibly "wrong" for this one specific shape)
  // behavior, so a future change to this trade-off shows up here as a deliberate decision, not an
  // accidental diff.
  test('ACCEPTED TRADE-OFF, not a proven-safe case: a one-word first line that happens to BE a real mood word, meant as genuine content, is indistinguishable from a real mood tag and gets stripped anyway - documented here on purpose, not asserting this is ideal', () => {
    const answer = 'Confused\nWhen I can\'t tell if a client sandboxes an API or just forgot to implement it.';
    assert.strictEqual(stripMoodTag(answer), 'When I can\'t tell if a client sandboxes an API or just forgot to implement it.');
  });

  test('an unrecognized bare word on its own line (not one of the 12 real moods) is left untouched', () => {
    const answer = 'Greetings\nWelcome back to Azeroth.';
    assert.strictEqual(stripMoodTag(answer), answer);
  });

  test('text with no mood tag at all (echo mode, a failed-LLM placeholder) is returned unchanged', () => {
    const answer = "I couldn't reach my local model just now - is it running?";
    assert.strictEqual(stripMoodTag(answer), answer);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
