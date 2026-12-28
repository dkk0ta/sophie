'use strict';
// zoneGroundingData.test.js -- regression coverage for zoneData.js and its wiring into
// wowtbc/ground.js. A continent/level-range mistake (e.g. Felwood is in Kalimdor, levels 48-55,
// not Eastern Kingdoms levels 40-50) is static game geography, not server-specific tuning, so
// ZoneOverview.lua's on-entry overview is grounded in real sourced data (see zoneData.js's header
// for where it came from), not left to prompt wording alone. This test is pure data/logic - no
// network calls, matching groundQuestion's own no-cache-needed path for this branch.

const assert = require('assert');
const { getZoneInfo } = require('../src/zoneData');
const { groundQuestion } = require('../src/wowtbc/ground');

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

async function asyncTest(name, fn) {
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

async function main() {
  test('REGRESSION (the actual live bug): Felwood resolves to its real continent and level range', () => {
    const info = getZoneInfo('felwood');
    assert.ok(info, 'expected a real grounding string for Felwood');
    assert.ok(info.includes('Kalimdor'), `expected Kalimdor, got: ${info}`);
    assert.ok(info.includes('48-55'), `expected levels 48-55, got: ${info}`);
    assert.ok(!info.includes('Eastern Kingdoms'), `must not say Eastern Kingdoms, got: ${info}`);
  });

  test('getZoneInfo matches a zone name embedded inside a full question', () => {
    const info = getZoneInfo('I just entered the zone "Felwood". Give a short overview.');
    assert.ok(info && info.includes('Kalimdor'), `expected a match, got: ${info}`);
  });

  test('getZoneInfo returns null for a zone not in the table (unknown/Forever-added zone)', () => {
    assert.strictEqual(getZoneInfo('some made-up zone nobody has heard of'), null);
  });

  test('a zone with no standard level range (Moonglade) does not invent a fake range', () => {
    const info = getZoneInfo('moonglade');
    assert.ok(info, 'expected a real grounding string for Moonglade');
    assert.ok(!/\d+-\d+/.test(info), `must not contain a fabricated level range, got: ${info}`);
  });

  await asyncTest('REGRESSION: groundQuestion appends real zone data to a ZoneOverview-style question', async () => {
    const q = 'I just entered the zone "Felwood". Give a short overview for my speech bubble: '
      + 'its lore/history in a sentence or two, its level range, and any dungeons in or near it.';
    const grounded = await groundQuestion(q);
    assert.ok(grounded.includes('Kalimdor') && grounded.includes('48-55'), `expected real data appended, got: ${grounded}`);
  });

  await asyncTest('groundQuestion leaves an unrecognized zone question unchanged (honest fallback)', async () => {
    const q = 'I just entered the zone "Some Made Up Zone". Give a short overview for my speech '
      + 'bubble: its lore/history in a sentence or two, its level range, and any dungeons in or near it.';
    const grounded = await groundQuestion(q);
    assert.strictEqual(grounded, q, 'an unrecognized zone must not get any invented grounding');
  });

  await asyncTest('groundQuestion does not append zone data to an unrelated question that merely names a zone', async () => {
    const q = 'I just died in Felwood to a level 50 enemy.';
    const grounded = await groundQuestion(q);
    assert.strictEqual(grounded, q, 'should not fire outside ZoneOverview.lua\'s own phrasing');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
