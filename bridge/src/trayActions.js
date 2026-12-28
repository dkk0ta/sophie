'use strict';
// Sophie (Qwen build) - tray menu actions: a non-technical user's only ongoing "technical"
// surface should be this tray menu, point-and-click, never a terminal. Original code.
//
// calibrateNow() replaces installer/calibrate.js's terminal flow (readline prompt + Enter press)
// with the same two steps via native message boxes instead: show instructions, wait for OK (the
// user runs /sophie calibrate in WoW *before* clicking OK, per the instructions shown), then
// scan and report success/failure - identical underlying logic (runCalibration/captureRawRegion),
// just no terminal required.
//
// restartBridge() replaces "close the terminal, run npm start again" with one click: launch a
// fresh bridge process via the same autostart .vbs the installer already writes (so the restarted
// process gets the exact same no-visible-window launch the installer and Windows login both use),
// then exit this process.
//
// releaseLockFn avoids a timing-dependent race: spawning the new process and then calling
// process.exit(0) on the old one, leaving instanceLock.js's own `process.on('exit',
// releaseLock)` handler to remove the PID lock file as part of that exit, would only work BY
// LUCK. It would rely on the new process's own startup (wscript.exe -> parse the .vbs -> launch
// the real exe -> node runtime init -> reach acquireLock()) consistently losing a race against
// the old process's synchronous unlink. A slow disk, antivirus scanning the new exe, or a
// heavier old-process shutdown path could flip that race, and the new process would see the old
// (not-yet-released) lock, conclude a bridge is already running, and quit - leaving ZERO bridges
// alive with no obvious error for the player. Removing the timing dependency entirely avoids
// this: release the lock explicitly, synchronously, BEFORE spawning the new process at all, so
// the new process can never observe a lock this process still holds. instanceLock.js's
// release() is idempotent (a `released` guard), so the old process's own `process.on('exit',
// releaseLock)` firing a second time right after is a harmless no-op, not a double-release bug.
//
// runSetupAgain() exists alongside installer/sophieSetupEntry.js's handling of the "setup
// re-runs on every launch" case: a normal restart (restartBridge, above) deliberately SKIPS the
// provisioning pass once setup has completed once, so there needs to be an explicit way back
// into it for real repair (AddOns folder moved, want to switch model, etc.) - this is that way
// back in. It can't reuse restartBridge's .vbs relaunch: the .vbs carries no arguments, and
// sophieSetupEntry.js only takes the full provisioning path again when launched with `--setup`.
// Spawns the running exe itself directly instead (process.execPath, packaged) or the dev entry
// point with node (unpackaged) - same packaged-vs-dev branching sophieSetupEntry.js's own
// writeSelfStartupLauncher already uses, duplicated rather than imported so this bridge-side file
// never pulls in the rest of installer/sophieSetupEntry.js (ask()/readline etc.) at require time.

const path = require('path');
const os = require('os');
const { showMessageBox } = require('./popup');

const REGION_SIZE = 150;

async function calibrateNow({
  showMessageBoxFn = showMessageBox,
  captureRawRegionFn,
  loadConfigFn,
  saveConfigFn,
  runCalibrationFn,
} = {}) {
  // Lazy-required so tests can run without a real screen-capture backend unless they ask for one.
  const capture = captureRawRegionFn || require('./capture').captureRawRegion;
  const { loadConfig, saveConfig } = require('./config');
  const load = loadConfigFn || loadConfig;
  const save = saveConfigFn || saveConfig;
  const runCalibration = runCalibrationFn || require('./calibrate').runCalibration;

  showMessageBoxFn(
    'In WoW, type /sophie calibrate now - it shows a pattern on screen for 30 seconds.\n\n' +
      'Do that first, THEN click OK here (you have 30 seconds from running the command).',
    'Sophie - Calibrate'
  );

  try {
    const calibration = await runCalibration({
      captureRawRegionFn: capture,
      regionX: 0,
      regionY: 0,
      regionWidth: REGION_SIZE,
      regionHeight: REGION_SIZE,
      gridSize: 8,
    });

    const config = load();
    config.pixel = config.pixel || {};
    config.pixel.calibration = calibration;
    save(config);

    showMessageBoxFn(
      'Calibration succeeded and was saved.\n\nClick "Restart Bridge" in this menu for it to take effect.',
      'Sophie - Calibrate'
    );
    return { ok: true, calibration };
  } catch (err) {
    showMessageBoxFn(
      `Calibration failed: ${err.message}\n\n` +
        'Make sure WoW is running and visible, and that you ran /sophie calibrate within the ' +
        'last 30 seconds. Click "Calibrate Sophie" again to retry.',
      'Sophie - Calibrate'
    );
    return { ok: false, error: err.message };
  }
}

function getStartupVbsPath(homedir = os.homedir()) {
  return path.join(
    homedir,
    'AppData',
    'Roaming',
    'Microsoft',
    'Windows',
    'Start Menu',
    'Programs',
    'Startup',
    'SophieBridge.vbs'
  );
}

function restartBridge({
  spawnFn = require('child_process').spawn,
  existsSyncFn = require('fs').existsSync,
  vbsPath,
  exitFn = process.exit,
  releaseLockFn,
} = {}) {
  const resolvedVbsPath = vbsPath || getStartupVbsPath();
  if (!existsSyncFn(resolvedVbsPath)) {
    return { ok: false, error: `Autostart launcher not found at ${resolvedVbsPath}` };
  }
  // Must happen BEFORE spawning the new process - see this file's header note on the race this
  // closes. No-op if the caller never had a lock to release (e.g. a dev run with no releaseLock).
  if (typeof releaseLockFn === 'function') {
    releaseLockFn();
  }
  spawnFn('wscript.exe', [resolvedVbsPath], { detached: true, stdio: 'ignore' }).unref();
  exitFn(0);
  return { ok: true };
}

function runSetupAgain({
  spawnFn = require('child_process').spawn,
  isPackaged = !!process.pkg,
  execPath = process.execPath,
  exitFn = process.exit,
  releaseLockFn,
} = {}) {
  // Must happen BEFORE spawning the new process - same race, same fix, as restartBridge above.
  if (typeof releaseLockFn === 'function') {
    releaseLockFn();
  }
  if (isPackaged) {
    spawnFn(execPath, ['--setup'], { detached: true, stdio: 'ignore' }).unref();
  } else {
    const setupEntryPath = path.join(__dirname, '..', '..', 'installer', 'sophieSetupEntry.js');
    spawnFn(execPath, [setupEntryPath, '--setup'], { detached: true, stdio: 'ignore' }).unref();
  }
  exitFn(0);
  return { ok: true };
}

module.exports = { calibrateNow, restartBridge, runSetupAgain, getStartupVbsPath, REGION_SIZE };
