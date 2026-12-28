'use strict';
// Sophie (Qwen build) - pixel-grid auto-calibration CLI. Run with `node installer/calibrate.js`
// while WoW is running. Original code.
//
// Replaces the hand-measurement step documented as a real gap in BASE_STATUS.md and referenced
// (as "not yet built") by config.js's own comment on the `calibration` field. See
// bridge/src/calibrate.js for the actual detection logic this drives.

const readline = require('readline');
const { loadConfig, saveConfig } = require('../bridge/src/config');
const { captureRawRegion } = require('../bridge/src/capture');
const { runCalibration } = require('../bridge/src/calibrate');

// Generous enough to cover any reasonable UI scale: the grid's requested size is 8 cells * 6
// "UI pixels" = 48, starting near screen (4,4) - the one real measurement taken so far (2560x1440,
// default UI scale) came out to roughly 57 real pixels across, starting near (5,5). 150x150
// leaves comfortable headroom for a notably different scale setting without needing to be huge
// (which would just make each calibration attempt slower, for no benefit).
const REGION_SIZE = 150;

function ask(question) {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((resolve) => {
    rl.question(question, (answer) => {
      rl.close();
      resolve(answer.trim());
    });
  });
}

async function main() {
  console.log('Sophie - pixel-grid calibration\n');
  console.log('In WoW, run:  /sophie calibrate');
  console.log(`This shows a calibration pattern for 30 seconds - you have that long to finish this step.\n`);
  await ask('Press Enter once you have run that command in-game... ');

  console.log('\nScanning the screen for the calibration pattern...');
  try {
    const calibration = await runCalibration({
      captureRawRegionFn: captureRawRegion,
      regionX: 0,
      regionY: 0,
      regionWidth: REGION_SIZE,
      regionHeight: REGION_SIZE,
      gridSize: 8,
    });

    const config = loadConfig();
    config.pixel = config.pixel || {};
    config.pixel.calibration = calibration;
    saveConfig(config);

    console.log('\nCalibration succeeded:');
    console.log(`  origin: (${calibration.originX.toFixed(2)}, ${calibration.originY.toFixed(2)})`);
    console.log(`  cell pitch: ${calibration.cellPitch.x.toFixed(3)} x ${calibration.cellPitch.y.toFixed(3)} px`);
    console.log('\nSaved to the bridge config. Restart the bridge for it to take effect.');
  } catch (err) {
    console.error(`\nCalibration failed: ${err.message}`);
    console.error('Make sure WoW is running, the pixel grid is visible (not covered by another');
    console.error('window), and you ran /sophie calibrate within the last 30 seconds. Re-run');
    console.error('this script to try again.');
    process.exitCode = 1;
  }
}

if (require.main === module) {
  main();
}

module.exports = { main, REGION_SIZE };
