'use strict';
// cleanForSpeech.test.js -- two real live bugs found 2026-12-02: (1) "WoW" was spelled out
// letter-by-letter by Kokoro instead of pronounced as a word, confirmed live by the user
// ("she still saying W o W"); (2) a real spell name containing a colon ("Shadow Word: Death",
// confirmed in a real live answer about a Shadow Priest's own abilities) was audibly read with
// the colon itself, not sounding fluent. cleanForSpeech is the one existing text-cleanup
// function voice.js already runs every reply through (it already turns "/" into " or" for the
// same reason) - exported here specifically so these fixes are unit-testable without mocking
// kokoro-js/PowerShell, the same reasoning this project already applied to stripMoodTag/
// stripMarkdownForSpeech in main.js.

const assert = require('assert');
const { cleanForSpeech } = require('../src/voice');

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
  test('REGRESSION (the actual live bug): "WoW" is expanded to "World of Warcraft", not spelled out letter-by-letter', () => {
    assert.strictEqual(cleanForSpeech('Is there flying in WoW Forever?'), 'Is there flying in World of Warcraft Forever?');
  });

  test('a genuine lowercase "wow!" (an excited interjection) is left alone - Kokoro already pronounces that correctly', () => {
    assert.strictEqual(cleanForSpeech('wow, that drop rate is amazing!'), 'wow, that drop rate is amazing!');
  });

  test('REGRESSION (the other actual live bug): a colon in a real spell name is replaced with a comma, not read aloud', () => {
    assert.strictEqual(
      cleanForSpeech("abilities like Shadow Word: Death and Mind Flay"),
      'abilities like Shadow Word, Death and Mind Flay'
    );
  });

  test('the existing "/" to "or" handling still works, unaffected by the new rules', () => {
    assert.strictEqual(cleanForSpeech('need/greed/pass'), 'need or greed or pass');
  });

  test('all three rules compose correctly on one real-shaped sentence', () => {
    assert.strictEqual(
      cleanForSpeech('In WoW Forever, try Shadow Word: Pain and pick need/greed.'),
      'In World of Warcraft Forever, try Shadow Word, Pain and pick need or greed.'
    );
  });

  test('plain text with none of these patterns is returned unchanged (aside from trim)', () => {
    assert.strictEqual(cleanForSpeech('  Turn in the quest at the Alliance commander.  '), 'Turn in the quest at the Alliance commander.');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
