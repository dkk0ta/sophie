'use strict';
// Sophie (Qwen build) - system tray icon. This is what makes the bridge invisible: no console
// window, just a small icon with a right-click menu (Status / Open config / Exit).
// Original code, wraps the third-party `systray2` package (MIT-licensed, not Witchcraft-related).
//
// start()'s second parameter, releaseLock, is main()'s own instanceLock.js release() closure for
// THIS running process - threaded through so Restart Bridge / Run Setup Again can release the PID
// lock deterministically before spawning their replacement process, instead of leaving it to
// process.exit()'s own 'exit' handler to race the new process's startup. See trayActions.js's own
// header note for the race this closes.

const path = require('path');
const SysTray = require('systray2').default || require('systray2');
const { ensureIconFile } = require('./trayIcon');
const { CONFIG_PATH } = require('./config');
const { calibrateNow, restartBridge, runSetupAgain } = require('./trayActions');

function start(config, releaseLock) {
  const iconPath = ensureIconFile(path.join(__dirname, '..', 'icon.ico'));

  const itemStatus = {
    title: 'Sophie - running',
    tooltip: 'Bridge status',
    enabled: false,
    checked: false,
  };
  const itemOpenConfig = {
    title: 'Open config folder',
    tooltip: CONFIG_PATH,
    enabled: true,
    checked: false,
    click: () => {
      require('child_process').exec(`explorer "${path.dirname(CONFIG_PATH)}"`);
    },
  };
  const itemCalibrate = {
    title: 'Calibrate Sophie',
    tooltip: 'Re-measure the screen-overlay grid (no terminal needed)',
    enabled: true,
    checked: false,
    click: () => {
      calibrateNow().catch((err) => {
        console.error(`[sophie-bridge] tray calibrate failed: ${err && err.message || err}`);
      });
    },
  };
  const itemRestart = {
    title: 'Restart Bridge',
    tooltip: 'Apply new settings (e.g. after calibrating)',
    enabled: true,
    checked: false,
    click: () => {
      console.log('[sophie-bridge] tray "Restart Bridge" clicked - relaunching.');
      const result = restartBridge({ releaseLockFn: releaseLock });
      if (!result.ok) {
        console.error(`[sophie-bridge] restart failed: ${result.error}`);
      }
    },
  };
  const itemRunSetupAgain = {
    title: 'Run Setup Again',
    tooltip: 'Repair: re-detect AddOns folder, re-check Ollama/model (e.g. after moving WoW or switching models)',
    enabled: true,
    checked: false,
    click: () => {
      console.log('[sophie-bridge] tray "Run Setup Again" clicked - relaunching into setup.');
      const result = runSetupAgain({ releaseLockFn: releaseLock });
      if (!result.ok) {
        console.error(`[sophie-bridge] run-setup-again failed: ${result.error}`);
      }
    },
  };
  const itemExit = {
    title: 'Exit Sophie bridge',
    tooltip: '',
    enabled: true,
    checked: false,
    click: () => {
      // Logged explicitly since this is the only code path in the whole bridge that calls
      // process.exit() outside of a real SIGINT/SIGTERM. systray2 is known to occasionally
      // desync tray click events from menu-item indices, which can fire the wrong item's handler
      // (including this one) from an ordinary hover/click on the icon itself - if this line
      // appears in bridge.log right before an otherwise-unexplained bridge death, that confirms
      // this is the cause.
      console.log('[sophie-bridge] tray "Exit" clicked - shutting down.');
      systray.kill(false);
      process.exit(0);
    },
  };

  const systray = new SysTray({
    menu: {
      icon: iconPath,
      title: 'Sophie',
      tooltip: 'Sophie bridge',
      items: [itemStatus, SysTray.separator, itemCalibrate, itemRestart, itemRunSetupAgain, itemOpenConfig, itemExit],
    },
    debug: false,
    // with copyDir:false,
    // systray2 spawns its bundled helper binary directly from wherever it was loaded from - when
    // the whole bridge is packaged into a single .exe (pkg/SEA), that's a path INSIDE the
    // packager's virtual snapshot filesystem (e.g. C:\snapshot\...), which isn't a real file on
    // disk and can't be spawned - confirmed live: "spawn C:\snapshot\...\tray_windows_release.exe
    // ENOENT". systray2 has a built-in fix for exactly this (see its own getTrayBinPath): with
    // copyDir truthy, it first copies the binary out to a REAL on-disk cache folder
    // (~/.cache/node-systray/<version>) - reading a bundled/snapshotted file to copy it out still
    // works even though spawning it in place doesn't - then spawns from there instead. Harmless in
    // normal (non-packaged) dev runs too, just an extra one-time copy of the same file.
    copyDir: true,
  });

  // systray2's constructor
  // spawns a bundled native helper binary and REJECTS its own internal `_ready` promise if that
  // spawn fails (e.g. an antivirus quarantining an unsigned third-party .exe on first run - a
  // realistic stranger's-first-install scenario). `onClick` is itself async (it awaits `ready()`
  // before attaching its listener), so it RETURNS that same rejecting promise - and nothing here
  // ever caught it, so a tray-start failure was an unhandled rejection that (after the SAME
  // session's other fix, main.js's new top-level unhandledRejection handler) now kills the whole
  // bridge over a tray icon failing to appear - the opposite of what that fix was meant to do.
  //
  // SECOND BUG FOUND THE SAME DAY (live-diagnosed on the laptop, not a guess): `onError` itself
  // does `this._process.on('error', ...)` SYNCHRONOUSLY, but `_process` stays null until the
  // same async init finishes - calling `onError` right after construction (as the first version
  // of this fix did) throws "Cannot read properties of null (reading 'on')" the instant
  // systray2's startup hasn't completed yet, which is the common case, not the rare one.
  //
  // Fixed properly: wait for `systray.ready()` before touching either `onClick` or `onError`, and
  // catch a rejection from `ready()` itself - wiring BOTH to degrade the same way every other
  // non-critical feature in this project already does (log it, keep running) instead of taking
  // the whole bridge down over a tray icon failing to appear.
  const logTrayFailure = (err) => {
    console.error(`[sophie-bridge] tray icon failed to start (bridge keeps running without one): ${err && err.message || err}`);
  };

  systray.ready()
    .then(() => {
      // onClick is itself async (its OWN internal await on ready(), already-resolved by now) and
      // returns a promise - catch it too, since a reject from anything inside it would otherwise
      // be a second unhandled-rejection path even after waiting for ready() up front.
      const clickWired = systray.onClick((action) => {
        if (action.item && typeof action.item.click === 'function') {
          action.item.click();
        }
      });
      if (clickWired && typeof clickWired.catch === 'function') {
        clickWired.catch(logTrayFailure);
      }
      if (typeof systray.onError === 'function') {
        systray.onError(logTrayFailure);
      }
    })
    .catch(logTrayFailure);

  return systray;
}

module.exports = { start };
