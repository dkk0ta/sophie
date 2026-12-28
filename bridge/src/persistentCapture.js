'use strict';
// Sophie (Qwen build) - persistent screen-capture process.
// capture.js's original approach spawns a brand-new powershell.exe for every single poll tick,
// and a PowerShell cold-start routinely takes longer than the poll interval, causing overlapping
// processes and capture failures. This module spawns ONE long-lived PowerShell process at bridge
// startup (keeping .NET's System.Drawing assembly loaded once) and sends it one request line per
// capture over its stdin, reading one response line back over its stdout - no new process per
// poll. Falls back to capture.js's per-call model if the persistent process fails to start.

const { spawn } = require('child_process');
const readline = require('readline');
const fs = require('fs');
const os = require('os');
const path = require('path');

// The persistent PowerShell "server" script: reads one CSV request line at a time from stdin,
// writes one CSV response line to stdout per request, forever, until it reads "EXIT".
const SERVER_SCRIPT = `
Add-Type -AssemblyName System.Drawing
$input_reader = [Console]::In
while ($true) {
  $line = $input_reader.ReadLine()
  if ($line -eq $null -or $line -eq 'EXIT') { break }
  try {
    $parts = $line -split ','
    $originX = [int]$parts[0]
    $originY = [int]$parts[1]
    $cellPitchX = [double]$parts[2]
    $cellPitchY = [double]$parts[3]
    $gridSize = [int]$parts[4]
    $totalWidth = [int][Math]::Ceiling($cellPitchX * $gridSize) + 2
    $totalHeight = [int][Math]::Ceiling($cellPitchY * $gridSize) + 2
    $bmp = New-Object System.Drawing.Bitmap($totalWidth, $totalHeight)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($originX, $originY, 0, 0, (New-Object System.Drawing.Size($totalWidth, $totalHeight)))
    $g.Dispose()
    $sb = New-Object System.Text.StringBuilder
    for ($row = 0; $row -lt $gridSize; $row++) {
      for ($col = 0; $col -lt $gridSize; $col++) {
        $cx = [int][Math]::Round($col * $cellPitchX + $cellPitchX / 2)
        $cy = [int][Math]::Round($row * $cellPitchY + $cellPitchY / 2)
        $px = $bmp.GetPixel($cx, $cy)
        [void]$sb.Append($px.R).Append(',').Append($px.G).Append(',').Append($px.B).Append(';')
      }
    }
    $bmp.Dispose()
    [Console]::Out.WriteLine('OK:' + $sb.ToString())
  } catch {
    [Console]::Out.WriteLine('ERR:' + $_.Exception.Message)
  }
  [Console]::Out.Flush()
}
`.trim();

// Parses one "OK:r,g,b;r,g,b;..." or "ERR:message" response line into the same
// Array<{r,g,b}> shape capture.js's capturePixelGrid resolves with (or throws for ERR:).
function parseResponseLine(line, gridSize) {
  if (line.startsWith('ERR:')) {
    throw new Error(`persistent capture process reported: ${line.slice(4)}`);
  }
  if (!line.startsWith('OK:')) {
    throw new Error(`unexpected response line from persistent capture process: ${line}`);
  }
  const cells = line
    .slice(3)
    .trim()
    .split(';')
    .filter((s) => s.length > 0)
    .map((triple) => {
      const [r, g, b] = triple.split(',').map((n) => parseInt(n, 10));
      return { r, g, b };
    });
  if (cells.length !== gridSize * gridSize) {
    throw new Error(`persistent capture returned ${cells.length} cells, expected ${gridSize * gridSize}`);
  }
  return cells;
}

// Creates a persistent capture handle. Returns { capture(opts) -> Promise<cells>, stop() }.
// `spawnFn` is injectable for testing (defaults to the real child_process.spawn).
//
// the
// first version spawned `powershell.exe -Command -`, intending to feed the server script over
// stdin and then keep writing per-request lines to that same stdin afterwards. That doesn't work:
// `-Command -` makes PowerShell buffer ALL of stdin until EOF before running anything, so the
// script's own ReadLine loop never even started - every capture() call just hung forever waiting
// for a response line that would never come. Fixed by writing the server script to a real .ps1
// temp file and launching it with `-File`, so the script starts running immediately, and stdin is
// then free to be used purely as the live request channel the script's own ReadLine() loop reads.
function createPersistentCapture({ spawnFn = spawn } = {}) {
  const scriptPath = path.join(os.tmpdir(), `sophie-capture-server-${process.pid}.ps1`);
  fs.writeFileSync(scriptPath, SERVER_SCRIPT, 'utf8');

  const child = spawnFn(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', scriptPath],
    { stdio: ['pipe', 'pipe', 'pipe'] }
  );

  const rl = readline.createInterface({ input: child.stdout });
  const pending = []; // FIFO queue of { resolve, reject, gridSize } - one per in-flight request

  // if the process failed to spawn or died BEFORE any
  // request was ever in flight (e.g. powershell.exe missing, or it crashed on startup), the old
  // 'error'/'exit' handlers below fired into an empty `pending` queue and did nothing - the
  // failure was silently discarded. Every future capture() call would then hang forever, since
  // nothing would ever reject or resolve it. Fixed by remembering the failure and having
  // capture() check for it up front, instead of only reacting to events that arrive after a
  // request already exists.
  let deadError = null;

  rl.on('line', (line) => {
    const next = pending.shift();
    if (!next) {
      return; // stray output line with nothing waiting on it - ignore
    }
    try {
      next.resolve(parseResponseLine(line, next.gridSize));
    } catch (err) {
      next.reject(err);
    }
  });

  child.on('error', (err) => {
    deadError = err;
    while (pending.length > 0) {
      pending.shift().reject(err);
    }
  });
  child.on('exit', () => {
    const err = new Error('persistent capture process exited unexpectedly');
    deadError = deadError || err;
    while (pending.length > 0) {
      pending.shift().reject(err);
    }
  });

  // unlike capture.js, this had no fallback for
  // anchorX/anchorY + windowOffset - if `origin` were ever missing (config without a calibration
  // block), this would throw a cryptic "Cannot read property 'x' of undefined" instead of a clear
  // error or a sane default. Matches capture.js's own fallback math now.
  function capture({ anchorX = 4, anchorY = 4, cellPx = 6, windowOffset = { x: 0, y: 0 }, origin = null, cellPitch = null, gridSize = 8 } = {}) {
    if (deadError) {
      return Promise.reject(deadError);
    }
    const originX = origin ? origin.x : windowOffset.x + anchorX;
    const originY = origin ? origin.y : windowOffset.y + anchorY;
    const cellPitchX = cellPitch ? (typeof cellPitch === 'number' ? cellPitch : cellPitch.x) : cellPx;
    const cellPitchY = cellPitch ? (typeof cellPitch === 'number' ? cellPitch : cellPitch.y) : cellPx;
    const requestLine = [originX, originY, cellPitchX, cellPitchY, gridSize].join(',');

    return new Promise((resolve, reject) => {
      pending.push({ resolve, reject, gridSize });
      child.stdin.write(requestLine + '\n', (err) => {
        if (err) {
          // Writing failed outright (e.g. process already gone) - this request will never get a
          // response line, so settle it directly instead of leaving it in the queue forever.
          const idx = pending.findIndex((p) => p.reject === reject);
          if (idx !== -1) {
            pending.splice(idx, 1);
          }
          reject(err);
        }
      });
    });
  }

  function stop() {
    rl.close();
    try {
      child.stdin.write('EXIT\n');
    } catch (err) {
      // already gone - fine, that's what we wanted anyway
    }
    child.kill();
    try {
      fs.unlinkSync(scriptPath);
    } catch (err) {
      // best-effort cleanup only
    }
  }

  return { capture, stop, _child: child }; // _child exposed only for tests
}

module.exports = { createPersistentCapture, parseResponseLine, SERVER_SCRIPT };
