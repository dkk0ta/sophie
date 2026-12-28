'use strict';
// Sophie (Qwen build) - Pixel Channel decoder (bridge side).
// Mirrors addon/Sophie/PixelCodec.lua exactly - see docs/PROTOCOL.md section 1.
// Original implementation. No Witchcraft/Geraldlol code.

const GRID_SIZE = 8;
// See PixelCodec.lua's matching note: the wire's sequence field is 2 bytes, at the cost of 1
// payload byte per frame, so replies can be addressed by a name that's never reused within any
// realistic session instead of depending on PlaySoundFile for a content-readiness signal (which
// only ever checks file existence, not content, on this client).
const MAX_PAYLOAD_PER_FRAME = 56;
const MAGIC = 0xa5;

// CRC-16/ARC (poly 0xA001, reflected) over the first `count` bytes of `bytes`.
// Chosen over Fletcher-16 after a unit test caught a real blind spot: Fletcher-16's mod-255
// arithmetic makes a single byte flipping between 0x00 and 0xFF invisible to the checksum
// (255 % 255 === 0). CRC-16 doesn't have that aliasing - any single-byte change always
// changes the result. Plain, public, well-known algorithm - not anyone's proprietary code.
function crc16(bytes, count) {
  let crc = 0x0000;
  for (let i = 0; i < count; i++) {
    crc ^= bytes[i];
    for (let bit = 0; bit < 8; bit++) {
      if (crc & 0x0001) {
        crc = (crc >>> 1) ^ 0xa001;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return crc & 0xffff;
}

// Converts one captured (r,g,b) triple (0-255 each) back into the byte it encodes.
// Inverse of PixelCodec.lua's ByteToColor. Rounds to the nearest of 16 levels per
// channel (spaced 17 apart) so a few percent of capture noise never causes ambiguity.
function colorToByte(r, g, b) {
  const rLevel = Math.max(0, Math.min(15, Math.round(r / 17)));
  const gLevel = Math.max(0, Math.min(15, Math.round(g / 17)));
  return (rLevel << 4) | gLevel;
}

// `cells` is an array of 64 {r,g,b} objects (already sampled from the screen capture,
// one per grid cell, in row-major order matching the Lua side's cell index 1..64).
// Returns { ok: false } if the checksum doesn't validate, otherwise the decoded frame.
function decodeFrame(cells) {
  if (!cells || cells.length !== GRID_SIZE * GRID_SIZE) {
    return { ok: false, reason: 'wrong-cell-count' };
  }

  const bytes = cells.map((c) => colorToByte(c.r, c.g, c.b));

  const magic = bytes[0];
  const sequence = bytes[1] | (bytes[2] << 8); // low byte, then high byte - see PixelCodec.lua
  const frameIndex = bytes[3];
  const frameTotal = bytes[4];
  const payloadLen = bytes[5];

  if (magic !== MAGIC) {
    return { ok: false, reason: 'bad-magic' };
  }
  if (payloadLen > MAX_PAYLOAD_PER_FRAME) {
    return { ok: false, reason: 'bad-length' };
  }

  const expectedChecksum = crc16(bytes, 62); // cells 0..61 => bytes[0..61]
  const actualChecksum = (bytes[62] << 8) | bytes[63];
  if (expectedChecksum !== actualChecksum) {
    return { ok: false, reason: 'checksum-mismatch' };
  }

  const payload = bytes.slice(6, 6 + payloadLen);
  return {
    ok: true,
    sequence,
    frameIndex,
    frameTotal,
    payload, // array of byte values, length payloadLen
  };
}

// Stateful assembler: feed it decoded frames (the `ok: true` output of decodeFrame),
// and it tells you when a full message is ready. One instance per bridge process.
function createAssembler() {
  let currentSequence = -1;
  let lastHandledSequence = -1;
  let parts = new Map(); // frameIndex -> payload byte array
  let expectedTotal = 0;
  let firstFrameSeenAt = null; // Date.now() of the CURRENT in-progress message's first frame
  let lastCompletedFirstFrameSeenAt = null; // same, but for the most recently COMPLETED message

  return {
    // Returns the assembled UTF-8 string once complete, otherwise null.
    feed(frame) {
      if (!frame.ok) {
        return null;
      }
      if (frame.frameTotal === 0) {
        return null; // idle frame, nothing to do
      }
      if (frame.sequence === lastHandledSequence) {
        return null; // already fully handled this message, ignore repeats
      }
      if (frame.sequence !== currentSequence) {
        currentSequence = frame.sequence;
        parts = new Map();
        expectedTotal = frame.frameTotal;
        firstFrameSeenAt = Date.now();
      }
      parts.set(frame.frameIndex, frame.payload);

      for (let i = 0; i < expectedTotal; i++) {
        if (!parts.has(i)) {
          return null; // still waiting on at least one chunk
        }
      }

      const allBytes = [];
      for (let i = 0; i < expectedTotal; i++) {
        allBytes.push(...parts.get(i));
      }
      lastHandledSequence = frame.sequence;
      parts = new Map();
      lastCompletedFirstFrameSeenAt = firstFrameSeenAt;
      firstFrameSeenAt = null;
      return Buffer.from(allBytes).toString('utf8');
    },
    // the moment the message feed() JUST returned
    // actually STARTED arriving (its first pixel frame), not when it finished assembling. A
    // multi-chunk question can take several real seconds to fully transmit over the pixel
    // channel - anchoring voice sync to "fully assembled" instead of "started arriving" made
    // voice drift progressively later the longer the player's question was, since the in-game
    // text bubble's own delivery timer (SlotWatcher.lua) starts counting from Lua's SendMessage()
    // call, completely unaffected by how long transmission takes. Only meaningful immediately
    // after a call to feed() that returned a non-null message; returns null otherwise/before any
    // message has ever completed.
    lastMessageFirstFrameSeenAt() {
      return lastCompletedFirstFrameSeenAt;
    },
  };
}

module.exports = {
  GRID_SIZE,
  MAX_PAYLOAD_PER_FRAME,
  MAGIC,
  crc16,
  colorToByte,
  decodeFrame,
  createAssembler,
};
