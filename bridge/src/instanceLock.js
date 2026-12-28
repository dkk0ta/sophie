'use strict';
// Sophie (Qwen build) - single-instance guard for the bridge process.
//
// Without this guard, nothing stops two copies of the bridge from running at once: the bridge
// runs as a detached process (so it survives a session restart), but a later debugging session
// can easily forget an earlier one's bridge is still alive and launch a second one on top of it.
//
// Two live bridge processes both poll the same screen, both decode the same pixel message, and
// each has its OWN in-memory `config` object (loaded from disk once at ITS OWN startup) tracking
// slot-number round-robin independently. Each writes its own reply to whichever slot ITS OWN
// counter believes is next, then saves that counter back to the shared config.json - clobbering
// whatever the other process's counter had just written. From either single process's point of
// view, a slot its own round-robin logic never touched can still have been loaded by WoW this
// login, because the OTHER, forgotten process used that exact slot number first.
//
// Fix: claim a PID lock file at startup. If a lock already exists and the PID in it is still
// alive, refuse to start with a clear error instead of silently corrupting shared slot state. A
// lock left behind by a process that crashed or was killed (so its PID is no longer running) is
// safely reclaimed, not treated as a permanent jam.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { CONFIG_DIR } = require('./config');

const LOCK_PATH = path.join(CONFIG_DIR, 'bridge.lock');

// A plain "is some process still using this PID" check isn't enough: if an old bridge died
// without cleanup, Windows can reuse its PID for an unrelated process (e.g. conhost.exe), which
// would otherwise look "alive" and permanently refuse to start a brand-new real bridge. Resolves
// the PID's actual Windows image name via `tasklist` before trusting it - injectable so a test
// never has to actually simulate PID reuse.
function windowsImageName(pid, execFileSyncFn = execFileSync) {
  try {
    const out = execFileSyncFn('tasklist', ['/FI', `PID eq ${pid}`, '/FO', 'CSV', '/NH'], { encoding: 'utf8', windowsHide: true });
    const firstLine = (out || '').split(/\r?\n/).find((line) => line.trim() !== '');
    if (!firstLine) return null; // no row at all for this PID (already gone, or tasklist found nothing)
    const match = firstLine.match(/^"([^"]+)"/); // CSV: "imagename.exe","1234","Console","1","12,345 K"
    return match ? match[1] : null;
  } catch (err) {
    return null; // not on Windows, tasklist unavailable/failed - can't verify either way
  }
}

// `process.kill(pid, 0)` sends no actual signal - it's documented (and works on Windows too, via
// OpenProcess internally) as the standard cross-platform way to test whether a PID is alive
// without affecting it. Alive-by-PID alone is not enough on its own (see the windowsImageName
// note above): a PID can be alive but reused by an unrelated process, so this also requires the
// image name to actually look like node.exe. If the image-name check itself can't be determined
// (non-Windows, tasklist missing/blocked), fall back to the more conservative "alive by PID
// alone" behavior - a false "definitely not node, safe to reclaim" verdict (letting a SECOND real
// bridge start and corrupt shared slot state - the exact bug this whole file exists to prevent)
// is a worse failure than occasionally refusing to start on a genuinely stale lock, so an
// inconclusive answer must never be treated as "not node".
function isProcessAlive(pid, execFileSyncFn = execFileSync) {
  try {
    process.kill(pid, 0);
  } catch (err) {
    return false;
  }
  const imageName = windowsImageName(pid, execFileSyncFn);
  if (imageName === null) return true; // can't verify - keep the original safe default
  return /^node(\.exe)?$/i.test(imageName);
}

// Returns a release() function on success. Throws if another live process already holds the lock.
function acquireLock(lockPath = LOCK_PATH, execFileSyncFn = execFileSync) {
  if (fs.existsSync(lockPath)) {
    const raw = fs.readFileSync(lockPath, 'utf8').trim();
    const existingPid = parseInt(raw, 10);
    if (Number.isInteger(existingPid) && isProcessAlive(existingPid, execFileSyncFn)) {
      throw new Error(
        `another sophie-bridge process is already running (pid ${existingPid}). ` +
          'Running two copies at once corrupts shared slot-numbering state in config.json and ' +
          'causes replies to silently vanish. Stop the other one first (Get-CimInstance ' +
          `Win32_Process -Filter "ProcessId=${existingPid}") - do not delete this lock file by hand.`
      );
    }
    // Stale lock (process no longer alive, or the file held garbage) - safe to reclaim.
  }
  fs.mkdirSync(path.dirname(lockPath), { recursive: true });
  fs.writeFileSync(lockPath, String(process.pid), 'utf8');
  let released = false;
  return function release() {
    if (released) {
      return;
    }
    released = true;
    try {
      if (fs.existsSync(lockPath) && fs.readFileSync(lockPath, 'utf8').trim() === String(process.pid)) {
        fs.unlinkSync(lockPath);
      }
    } catch (err) {
      // Best-effort on shutdown - a leftover lock just gets reclaimed as stale next launch.
    }
  };
}

module.exports = { acquireLock, isProcessAlive, windowsImageName, LOCK_PATH };
