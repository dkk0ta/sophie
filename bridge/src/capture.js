'use strict';
// Sophie (Qwen build) - screen-region pixel capture (Windows only).
// Reads the 8x8 pixel-channel grid off the real screen using GDI+ (System.Drawing), a public
// Windows API, via a short PowerShell one-liner. Original code - not derived from any existing
// WoW-bridge project's capture implementation.
//
// KNOWN LIMITATION (documented, not yet solved - see docs/PROTOCOL.md section 4 "non-goals"):
// this assumes the WoW window's client area starts at a known screen offset. v1 defaults to
// (0,0), i.e. it assumes WoW is running fullscreen/borderless-fullscreen on the primary monitor.
// Auto-detecting the real game window's position (via a Win32 FindWindow/GetWindowRect call,
// also doable from PowerShell) is a real follow-up item, not yet built.

const { execFile } = require('child_process');

const DEFAULT_WINDOW_OFFSET = { x: 0, y: 0 };

// 1 "UI pixel" (the unit addon/Sophie/Core.lua's CELL_PX=6 is specified in) does not reliably map
// to exactly 1 real screen pixel, even with WoW's "Pixel Perfect" option enabled - at 2560x1440,
// for example, the real grid spans 57 physical pixels for 8 cells (7.125px/cell, not 6), starting
// 1px further right/down than requested (origin (5,5), not (4,4)). This is presumably WoW's own
// UI-scale rounding and varies by resolution/settings, so this module takes the MEASURED origin
// and cell pitch as floating-point parameters instead of assuming they equal the Lua side's
// requested UI-pixel values. Core.lua's automatic calibration pass (see its own header comment)
// is what produces these measured values per install, rather than relying on a hardcoded one.

function buildCaptureScript(originX, originY, cellPitchX, cellPitchY, gridSize) {
  const totalWidth = Math.ceil(cellPitchX * gridSize) + 2;
  const totalHeight = Math.ceil(cellPitchY * gridSize) + 2;
  // For each cell, sample the pixel at its measured center (floating-point pitch, rounded to the
  // nearest real pixel only at the end) - robust to a non-integer real pixels-per-cell ratio.
  return `
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap(${totalWidth}, ${totalHeight})
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen(${originX}, ${originY}, 0, 0, (New-Object System.Drawing.Size(${totalWidth}, ${totalHeight})))
$g.Dispose()
$sb = New-Object System.Text.StringBuilder
for ($row = 0; $row -lt ${gridSize}; $row++) {
  for ($col = 0; $col -lt ${gridSize}; $col++) {
    $cx = [int][Math]::Round($col * ${cellPitchX} + ${cellPitchX} / 2)
    $cy = [int][Math]::Round($row * ${cellPitchY} + ${cellPitchY} / 2)
    $px = $bmp.GetPixel($cx, $cy)
    [void]$sb.Append($px.R).Append(',').Append($px.G).Append(',').Append($px.B).Append(';')
  }
}
$bmp.Dispose()
Write-Output $sb.ToString()
`.trim();
}

// Captures the gridSize x gridSize cell grid. `origin` is the MEASURED real screen position of
// the grid's top-left corner (not necessarily equal to windowOffset + the Lua side's requested
// anchor - see the revision note above); `cellPitch` is the MEASURED real pixels per cell, as a
// float. Returns a Promise<Array<{r,g,b}>> of length gridSize*gridSize, row-major (matching
// PROTOCOL.md's cell index 0..63).
function capturePixelGrid({
  anchorX = 4,
  anchorY = 4,
  cellPx = 6,
  gridSize = 8,
  windowOffset = DEFAULT_WINDOW_OFFSET,
  origin = null, // { x, y } - measured grid top-left in real screen pixels; overrides anchor math
  cellPitch = null, // measured real pixels per cell (number or { x, y }); overrides cellPx
} = {}) {
  const originX = origin ? origin.x : windowOffset.x + anchorX;
  const originY = origin ? origin.y : windowOffset.y + anchorY;
  const cellPitchX = cellPitch ? (typeof cellPitch === 'number' ? cellPitch : cellPitch.x) : cellPx;
  const cellPitchY = cellPitch ? (typeof cellPitch === 'number' ? cellPitch : cellPitch.y) : cellPx;
  const script = buildCaptureScript(originX, originY, cellPitchX, cellPitchY, gridSize);

  return new Promise((resolve, reject) => {
    execFile(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      { timeout: 5000, maxBuffer: 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          reject(new Error(`screen capture failed: ${err.message} ${stderr || ''}`.trim()));
          return;
        }
        const cells = stdout
          .trim()
          .split(';')
          .filter((s) => s.length > 0)
          .map((triple) => {
            const [r, g, b] = triple.split(',').map((n) => parseInt(n, 10));
            return { r, g, b };
          });
        if (cells.length !== gridSize * gridSize) {
          reject(
            new Error(
              `screen capture returned ${cells.length} cells, expected ${gridSize * gridSize}`
            )
          );
          return;
        }
        resolve(cells);
      }
    );
  });
}

// For auto-calibration (see calibrate.js): captures EVERY pixel in a rectangular screen region,
// not just the per-cell samples capturePixelGrid takes - needed because calibration has to FIND
// the grid's real position/size in the first place, before any per-cell sampling math can even
// be set up. Same GDI+ mechanism as capturePixelGrid, just reading the whole region instead of
// 64 sampled points.
function buildRawRegionScript(x, y, width, height) {
  return `
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap(${width}, ${height})
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen(${x}, ${y}, 0, 0, (New-Object System.Drawing.Size(${width}, ${height})))
$g.Dispose()
$sb = New-Object System.Text.StringBuilder
for ($row = 0; $row -lt ${height}; $row++) {
  for ($col = 0; $col -lt ${width}; $col++) {
    $px = $bmp.GetPixel($col, $row)
    [void]$sb.Append($px.R).Append(',').Append($px.G).Append(',').Append($px.B).Append(';')
  }
}
$bmp.Dispose()
Write-Output $sb.ToString()
`.trim();
}

// Returns a Promise<Array<{r,g,b}>> of length width*height, row-major, for the given screen
// region. This is a ONE-OFF, slower call (potentially tens of thousands of GetPixel calls) -
// fine for an explicit, manual calibration step; never used in the hot polling path.
function captureRawRegion(x, y, width, height) {
  const script = buildRawRegionScript(x, y, width, height);
  return new Promise((resolve, reject) => {
    execFile(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      { timeout: 20000, maxBuffer: 16 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          reject(new Error(`raw region capture failed: ${err.message} ${stderr || ''}`.trim()));
          return;
        }
        const pixels = stdout
          .trim()
          .split(';')
          .filter((s) => s.length > 0)
          .map((triple) => {
            const [r, g, b] = triple.split(',').map((n) => parseInt(n, 10));
            return { r, g, b };
          });
        if (pixels.length !== width * height) {
          reject(new Error(`raw region capture returned ${pixels.length} pixels, expected ${width * height}`));
          return;
        }
        resolve(pixels);
      }
    );
  });
}

module.exports = { capturePixelGrid, buildCaptureScript, captureRawRegion, buildRawRegionScript, DEFAULT_WINDOW_OFFSET };
