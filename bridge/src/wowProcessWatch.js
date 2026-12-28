'use strict';
// Sophie (Qwen build) - watches whether the WoW client process is still running, polling on a
// cheap/slow interval (independent of the fast pixel-capture poll), and fires a callback
// exactly once on a running -> not-running transition.
//
// The gap this closes: AI Voice plays via the bridge's own OS process (PowerShell's
// Media.SoundPlayer), fully decoupled from WoW's own client - so quitting WoW mid-line would
// otherwise never stop it. The addon-side PLAYER_LOGOUT event is not a reliable signal for this:
// it fires too close to the client actually closing to reliably get a pixel-channel message back
// across in time. This takes a different approach entirely: watch the WOW PROCESS ITSELF from
// the bridge side - no addon/Lua changes, no race against any in-game event's timing.
//
// SCOPE: a full client exit (quit to desktop), the one case this can detect with total confidence,
// since the process genuinely disappears. Logging out to the character-select screen WITHOUT
// exiting the client keeps the same Wow.exe process alive, so this does not cover that case - that
// would need a real in-game signal instead, the fragile approach already ruled out above for
// timing reasons. Left for a future pass if it turns out to matter in practice.

const { exec } = require('child_process');

const WOW_PROCESS_NAME = 'Wow.exe'; // real process name is "Wow" (tasklist's own IMAGENAME filter wants the .exe)

// Real `tasklist` check, injectable for tests. Calls back with (running: boolean|null, err).
// `null` means "couldn't tell" (e.g. tasklist itself failed) - never treated as a real exit, so a
// flaky single check can't falsely stop audio that's actually fine.
function defaultCheckFn(callback) {
  exec(`tasklist /FI "IMAGENAME eq ${WOW_PROCESS_NAME}" /NH`, (err, stdout) => {
    if (err) {
      callback(null, err);
      return;
    }
    callback(stdout.toLowerCase().includes(WOW_PROCESS_NAME.toLowerCase()), null);
  });
}

// Returns { start(), stop(), poll() }. `onExit()` fires exactly once per true -> false
// transition - never on the very first poll (there's no prior state to transition FROM yet, so an
// already-closed game at bridge startup is not itself an "exit"), and never repeatedly while WoW
// just stays closed afterward.
function createProcessWatch({ checkFn = defaultCheckFn, intervalMs = 5000, onExit } = {}) {
  let timer = null;
  let lastKnownRunning = null; // null = not yet established

  function poll() {
    checkFn((running, err) => {
      if (err || running === null) return; // unknown - don't let a flaky check fire a false exit
      if (lastKnownRunning === true && running === false && typeof onExit === 'function') {
        onExit();
      }
      lastKnownRunning = running;
    });
  }

  function start() {
    if (timer) return;
    poll();
    timer = setInterval(poll, intervalMs);
  }

  function stop() {
    if (timer) {
      clearInterval(timer);
      timer = null;
    }
  }

  return { start, stop, poll }; // `poll` exposed only so tests can drive one tick synchronously
}

module.exports = { createProcessWatch, WOW_PROCESS_NAME };
