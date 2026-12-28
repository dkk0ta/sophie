'use strict';
// emojiStrip.test.js -- real live bug found 2026-12-03: asked Sophie for a joke, the punchline's
// emoji ("🪜💰" or similar) rendered as visible "tofu" boxes in the speech bubble, since WoW's
// chat/bubble font has no glyphs for them at all. main.js's stripEmoji() removes them
// unconditionally, applied to `answer` before mood-tag extraction/voice/history, so the bubble,
// voice, and history all end up clean from one place.

const assert = require('assert');
const { stripEmoji } = require('../src/main');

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
  test('REGRESSION (the exact live bug): trailing emoji after a joke punchline are removed', () => {
    const answer = 'Why did the warlock bring a ladder to the auction house? To reach the highest bidder! \u{1FA9C}\u{1F4B0}';
    assert.strictEqual(
      stripEmoji(answer),
      'Why did the warlock bring a ladder to the auction house? To reach the highest bidder!'
    );
  });

  test('an emoji in the middle of a sentence is removed, leaving a single space, not a double space', () => {
    assert.strictEqual(stripEmoji('I love this \u{1F600} quest line.'), 'I love this quest line.');
  });

  test('a multi-codepoint emoji sequence (base + zero-width-joiner + variation selector) is fully removed', () => {
    // a real ZWJ sequence, e.g. a flag/family emoji - the orphaned ZWJ/VS16 must not survive alone
    assert.strictEqual(stripEmoji('Nice drop \u{1F600}\u{200D}\u{FE0F}!'), 'Nice drop!');
  });

  test('plain text with no emoji at all is returned unchanged (aside from trim)', () => {
    const answer = 'Submarines are underwater ships used for military or exploration purposes.';
    assert.strictEqual(stripEmoji(answer), answer);
  });

  test('ordinary punctuation and digits are never stripped (not the broader \\p{Emoji} class)', () => {
    const answer = 'You need 40 gold and level 3 skinning, that\'s #1 priority.';
    assert.strictEqual(stripEmoji(answer), answer);
  });

  test('a real mood tag bracket is untouched - emoji stripping runs on ASCII-only text just fine', () => {
    assert.strictEqual(stripEmoji('[[happy]] Great drop!'), '[[happy]] Great drop!');
  });

  test('an emoji on its own line does not leave a stray blank line/trailing whitespace behind', () => {
    assert.strictEqual(stripEmoji('First line.\n\u{1F600} \nSecond line.'), 'First line.\nSecond line.');
  });

  test('non-string input is returned unchanged rather than throwing', () => {
    assert.strictEqual(stripEmoji(null), null);
    assert.strictEqual(stripEmoji(undefined), undefined);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
