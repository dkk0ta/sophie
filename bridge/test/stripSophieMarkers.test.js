'use strict';
// stripSophieMarkers.test.js -- CompanionMacro.lua's macro-generation prompt (and 12 other real
// [[SOPHIE_X ...]] action markers) go through the completely ordinary LLM pipeline, so without
// this strip, a macro's raw slash-command body (or any other marker's structured content) would
// be read aloud verbatim by Kokoro - a genuine LLM reply whose CONTENT is structured data, not
// prose, and shouldn't be spoken as such.

const assert = require('assert');
const { stripSophieMarkers } = require('../src/main');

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
  test('REGRESSION (the actual bug Codex found): a macro block, including its real slash-command body, is fully stripped', () => {
    const answer = '[[SOPHIE_MACRO name="Fireball"]]\n/cast Fire Blast\n/cast Fireball\n[[/SOPHIE_MACRO]]';
    assert.strictEqual(stripSophieMarkers(answer), '');
  });

  test('a macro block WITH surrounding conversational text only strips the block, keeping the real prose', () => {
    const answer = 'Here\'s a burst macro for you. [[SOPHIE_MACRO name="Burst"]]\n/cast Fireball\n[[/SOPHIE_MACRO]] Use it on cooldown.';
    assert.strictEqual(stripSophieMarkers(answer), 'Here\'s a burst macro for you. Use it on cooldown.');
  });

  test('a reply that is ONLY a single-line marker (SOPHIE_ACTION, never any prose) ends up empty', () => {
    assert.strictEqual(stripSophieMarkers('[[SOPHIE_ACTION name="RECAP"]]'), '');
  });

  test('a single-line marker trailing real text (SOPHIE_WAYPOINT) strips just the marker, keeping the sentence', () => {
    const answer = 'Heading to Ironforge. [[SOPHIE_WAYPOINT mapId=87 x=0.452 y=0.618 label="Ironforge"]]';
    assert.strictEqual(stripSophieMarkers(answer), 'Heading to Ironforge.');
  });

  test('an inline marker (SOPHIE_ITEM) embedded mid-sentence is stripped, not read as raw attribute syntax', () => {
    const answer = 'your weakest piece is [[SOPHIE_ITEM id="1234" name="Ephemeral Choker" quality="1"]] at ilvl 18.';
    assert.strictEqual(stripSophieMarkers(answer), 'your weakest piece is at ilvl 18.');
  });

  test('a trivia-grading reply keeps its real prose and only drops the trailing result marker', () => {
    const answer = 'Correct! Thrall is indeed the former Warchief of the Horde.\n[[SOPHIE_TRIVIA result="correct"]]';
    assert.strictEqual(stripSophieMarkers(answer), 'Correct! Thrall is indeed the former Warchief of the Horde.');
  });

  test('two different marker types in the same reply each match only their own closing tag, never the other\'s', () => {
    const answer = '[[SOPHIE_MACRO name="A"]]\nbody A\n[[/SOPHIE_MACRO]] and [[SOPHIE_SCRIPT]]\nbody B\n[[/SOPHIE_SCRIPT]]';
    assert.strictEqual(stripSophieMarkers(answer), 'and');
  });

  test('plain text with no marker at all is returned unchanged (aside from trim)', () => {
    assert.strictEqual(stripSophieMarkers('  Turn in the quest at the Alliance commander.  '), 'Turn in the quest at the Alliance commander.');
  });

  test('an echo-mode / failed-LLM placeholder answer (no marker, real text) is untouched', () => {
    const answer = "I couldn't reach my local model just now - is it running?";
    assert.strictEqual(stripSophieMarkers(answer), answer);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
