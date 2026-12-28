'use strict';
// Sophie (Qwen build) - generates a minimal valid Windows .ico file on disk, so the tray app
// has an icon without depending on any external art asset or image-encoding library.
// Hand-built per the ICO/BMP-in-ICO spec (32bpp BGRA + AND mask), original code.

const fs = require('fs');

// Builds a solid-color, single-size (16x16, 32bpp RGBA) .ico file as a Buffer.
function buildMinimalIco({ r = 80, g = 170, b = 255, size = 16 } = {}) {
  const width = size;
  const height = size;

  // --- DIB header (BITMAPINFOHEADER, 40 bytes) ---
  const dibHeader = Buffer.alloc(40);
  dibHeader.writeUInt32LE(40, 0); // biSize
  dibHeader.writeInt32LE(width, 4); // biWidth
  // biHeight: per the classic ICO/BMP-in-ICO convention, this must be DOUBLED (the loader divides
  // by 2 to get the real image height, to account for a legacy AND-mask row count). Confirmed by
  // testing against the real Windows loader (System.Drawing.Icon) - without doubling, a 16x16
  // icon was loaded as 16x8. See test/trayIcon.test.js.
  dibHeader.writeInt32LE(height * 2, 8);
  dibHeader.writeUInt16LE(1, 12); // biPlanes
  dibHeader.writeUInt16LE(32, 14); // biBitCount
  dibHeader.writeUInt32LE(0, 16); // biCompression = BI_RGB
  const maskRowBytes = Math.ceil(width / 8 / 4) * 4;
  dibHeader.writeUInt32LE(width * height * 4 + maskRowBytes * height, 20); // biSizeImage (XOR + AND mask)
  // remaining fields (biXPelsPerMeter..biClrImportant) left as zero

  // --- XOR pixel data: BGRA, bottom-up rows ---
  const xorData = Buffer.alloc(width * height * 4);
  for (let row = 0; row < height; row++) {
    for (let col = 0; col < width; col++) {
      const offset = (row * width + col) * 4;
      xorData[offset] = b; // B
      xorData[offset + 1] = g; // G
      xorData[offset + 2] = r; // R
      xorData[offset + 3] = 255; // A (fully opaque)
    }
  }

  // --- AND mask: 1 bit/pixel, rows padded to 4-byte boundary, bottom-up. All zero
  // (fully opaque) - modern Windows uses the alpha channel above instead, this is for
  // legacy compatibility only. ---
  const andMask = Buffer.alloc(maskRowBytes * height, 0x00);

  const imageData = Buffer.concat([dibHeader, xorData, andMask]);

  // --- ICONDIR (6 bytes) + one ICONDIRENTRY (16 bytes) ---
  const iconDir = Buffer.alloc(6);
  iconDir.writeUInt16LE(0, 0); // reserved
  iconDir.writeUInt16LE(1, 2); // type = icon
  iconDir.writeUInt16LE(1, 4); // image count

  const entry = Buffer.alloc(16);
  entry.writeUInt8(width >= 256 ? 0 : width, 0);
  entry.writeUInt8(height >= 256 ? 0 : height, 1);
  entry.writeUInt8(0, 2); // color count (0 = use bit count)
  entry.writeUInt8(0, 3); // reserved
  entry.writeUInt16LE(1, 4); // planes
  entry.writeUInt16LE(32, 6); // bit count
  entry.writeUInt32LE(imageData.length, 8); // bytes in resource
  entry.writeUInt32LE(6 + 16, 12); // offset of image data

  return Buffer.concat([iconDir, entry, imageData]);
}

function ensureIconFile(destPath) {
  if (!fs.existsSync(destPath)) {
    fs.writeFileSync(destPath, buildMinimalIco());
  }
  return destPath;
}

module.exports = { buildMinimalIco, ensureIconFile };
