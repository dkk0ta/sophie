'use strict';
// Tests for src/trayActions.js and src/popup.js (added 2026-12-14, tray-menu "idiot-proof
// install" work). Run with `node test/trayActions.test.js`.

const assert = require('assert');
const { calibrateNow, restartBridge, runSetupAgain, getStartupVbsPath } = require('../src/trayActions');
const { showMessageBox, escapeForPowerShellSingleQuoted } = require('../src/popup');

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

async function testAsync(name, fn) {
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

test('escapeForPowerShellSingleQuoted doubles an embedded single quote', () => {
  assert.strictEqual(escapeForPowerShellSingleQuoted("it's working"), "it''s working");
});

test('showMessageBox spawns powershell hidden with the escaped message and title', () => {
  const calls = [];
  const spawnSyncFn = (cmd, args) => {
    calls.push({ cmd, args });
    return { status: 0 };
  };
  showMessageBox("don't panic", 'Sophie - Test', spawnSyncFn);
  assert.strictEqual(calls.length, 1);
  assert.strictEqual(calls[0].cmd, 'powershell');
  assert.ok(calls[0].args.includes('-WindowStyle'));
  assert.ok(calls[0].args.includes('Hidden'));
  const scriptArg = calls[0].args[calls[0].args.length - 1];
  assert.ok(scriptArg.includes("don''t panic"), 'message should be escaped inside the script');
  assert.ok(scriptArg.includes('Sophie - Test'));
});

(async () => {
  await testAsync('calibrateNow shows instructions, then saves a successful scan to config', async () => {
    const shown = [];
    let saved = null;
    const result = await calibrateNow({
      showMessageBoxFn: (msg) => shown.push(msg),
      captureRawRegionFn: () => ({ width: 1, height: 1, pixels: [] }),
      loadConfigFn: () => ({}),
      saveConfigFn: (cfg) => { saved = cfg; },
      runCalibrationFn: async () => ({ originX: 5, originY: 5, cellPitch: { x: 6, y: 6 } }),
    });
    assert.strictEqual(result.ok, true);
    assert.strictEqual(shown.length, 2, 'should show an instructions box and a success box');
    assert.ok(shown[0].includes('/sophie calibrate'));
    assert.ok(shown[1].includes('succeeded'));
    assert.ok(saved, 'config should have been saved');
    assert.deepStrictEqual(saved.pixel.calibration, { originX: 5, originY: 5, cellPitch: { x: 6, y: 6 } });
  });

  await testAsync('calibrateNow reports failure without saving config when the scan throws', async () => {
    const shown = [];
    let saveCalled = false;
    const result = await calibrateNow({
      showMessageBoxFn: (msg) => shown.push(msg),
      captureRawRegionFn: () => ({}),
      loadConfigFn: () => ({}),
      saveConfigFn: () => { saveCalled = true; },
      runCalibrationFn: async () => { throw new Error('no pattern found'); },
    });
    assert.strictEqual(result.ok, false);
    assert.ok(result.error.includes('no pattern found'));
    assert.strictEqual(saveCalled, false, 'a failed scan must never overwrite saved calibration');
    assert.ok(shown[1].includes('failed'));
  });

  test('restartBridge launches wscript on the autostart .vbs and exits the current process', () => {
    const spawnCalls = [];
    let exitCode = null;
    const result = restartBridge({
      vbsPath: 'C:\\fake\\SophieBridge.vbs',
      existsSyncFn: () => true,
      spawnFn: (cmd, args, opts) => {
        spawnCalls.push({ cmd, args, opts });
        return { unref: () => {} };
      },
      exitFn: (code) => { exitCode = code; },
    });
    assert.strictEqual(result.ok, true);
    assert.strictEqual(spawnCalls.length, 1);
    assert.strictEqual(spawnCalls[0].cmd, 'wscript.exe');
    assert.deepStrictEqual(spawnCalls[0].args, ['C:\\fake\\SophieBridge.vbs']);
    assert.strictEqual(exitCode, 0);
  });

  test('restartBridge reports an error instead of exiting when the launcher is missing', () => {
    let exitCalled = false;
    const result = restartBridge({
      vbsPath: 'C:\\fake\\missing.vbs',
      existsSyncFn: () => false,
      spawnFn: () => { throw new Error('should not spawn'); },
      exitFn: () => { exitCalled = true; },
    });
    assert.strictEqual(result.ok, false);
    assert.ok(result.error.includes('missing.vbs'));
    assert.strictEqual(exitCalled, false, 'must not exit the real bridge process over a missing launcher');
  });

  test('getStartupVbsPath matches the path install.js writes the autostart launcher to', () => {
    const vbsPath = getStartupVbsPath('C:\\Users\\fake');
    assert.strictEqual(
      vbsPath,
      'C:\\Users\\fake\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\SophieBridge.vbs'
    );
  });

  test('restartBridge releases the lock BEFORE spawning the new process, closing the handoff race', () => {
    const order = [];
    restartBridge({
      vbsPath: 'C:\\fake\\SophieBridge.vbs',
      existsSyncFn: () => true,
      releaseLockFn: () => { order.push('release'); },
      spawnFn: () => { order.push('spawn'); return { unref: () => {} }; },
      exitFn: () => { order.push('exit'); },
    });
    assert.deepStrictEqual(order, ['release', 'spawn', 'exit']);
  });

  test('restartBridge never spawns a new process if the launcher is missing, even with a releaseLockFn given', () => {
    let releaseCalled = false;
    const result = restartBridge({
      vbsPath: 'C:\\fake\\missing.vbs',
      existsSyncFn: () => false,
      releaseLockFn: () => { releaseCalled = true; },
      spawnFn: () => { throw new Error('should not spawn'); },
      exitFn: () => {},
    });
    assert.strictEqual(result.ok, false);
    assert.strictEqual(releaseCalled, false, 'must not release a lock this run is about to keep holding');
  });

  test('restartBridge works with no releaseLockFn given (e.g. a dev run with no lock to release)', () => {
    const result = restartBridge({
      vbsPath: 'C:\\fake\\SophieBridge.vbs',
      existsSyncFn: () => true,
      spawnFn: () => ({ unref: () => {} }),
      exitFn: () => {},
    });
    assert.strictEqual(result.ok, true);
  });

  test('runSetupAgain (packaged) relaunches the exe itself with --setup and exits', () => {
    const spawnCalls = [];
    let exitCode = null;
    const result = runSetupAgain({
      isPackaged: true,
      execPath: 'C:\\Program Files\\Sophie\\SophieSetup.exe',
      spawnFn: (cmd, args, opts) => { spawnCalls.push({ cmd, args, opts }); return { unref: () => {} }; },
      exitFn: (code) => { exitCode = code; },
    });
    assert.strictEqual(result.ok, true);
    assert.strictEqual(spawnCalls.length, 1);
    assert.strictEqual(spawnCalls[0].cmd, 'C:\\Program Files\\Sophie\\SophieSetup.exe');
    assert.deepStrictEqual(spawnCalls[0].args, ['--setup']);
    assert.strictEqual(exitCode, 0);
  });

  test('runSetupAgain (dev/unpackaged) relaunches via node + sophieSetupEntry.js --setup', () => {
    const spawnCalls = [];
    runSetupAgain({
      isPackaged: false,
      execPath: 'node.exe',
      spawnFn: (cmd, args, opts) => { spawnCalls.push({ cmd, args, opts }); return { unref: () => {} }; },
      exitFn: () => {},
    });
    assert.strictEqual(spawnCalls[0].cmd, 'node.exe');
    assert.ok(spawnCalls[0].args[0].includes('sophieSetupEntry.js'));
    assert.strictEqual(spawnCalls[0].args[1], '--setup');
  });

  test('runSetupAgain releases the lock BEFORE spawning the new process, closing the same handoff race', () => {
    const order = [];
    runSetupAgain({
      isPackaged: true,
      execPath: 'C:\\x.exe',
      releaseLockFn: () => { order.push('release'); },
      spawnFn: () => { order.push('spawn'); return { unref: () => {} }; },
      exitFn: () => { order.push('exit'); },
    });
    assert.deepStrictEqual(order, ['release', 'spawn', 'exit']);
  });

  console.log(`\n${passed} passed`);
  if (process.exitCode) {
    console.log('SOME TESTS FAILED');
  }
})();
