'use strict';
// TEST-ONLY mirror of addon/Sophie/PixelCodec.lua's encoder, so codec.test.js can verify
// the real decoder (src/codec.js) against the exact byte-for-byte output the Lua addon would
// produce, without needing a running WoW client. Never imported by the real bridge (src/main.js).

const { crc16, MAGIC, MAX_PAYLOAD_PER_FRAME } = require('../src/codec');

function chunkMessage(text) {
  const bytes = Array.from(Buffer.from(text, 'utf8'));
  const chunks = [];
  let i = 0;
  while (i < bytes.length) {
    let end = Math.min(i + MAX_PAYLOAD_PER_FRAME, bytes.length);
    // don't split a UTF-8 continuation byte (10xxxxxx) away from its lead byte
    while (end > i && end < bytes.length) {
      const nextByte = bytes[end];
      if (nextByte >= 0x80 && nextByte < 0xc0) {
        end -= 1;
      } else {
        break;
      }
    }
    chunks.push(bytes.slice(i, end));
    i = end;
  }
  if (chunks.length === 0) {
    chunks.push([]);
  }
  return chunks;
}

function buildFrame(sequence, frameIndex, frameTotal, payloadBytes) {
  // WIDENED 2026-11-28 (see PixelCodec.lua/codec.js's matching notes): sequence is now 2 bytes
  // (low, then high), shifting the header from 5 to 6 bytes and payload capacity from 57 to 56.
  const frame = new Array(64).fill(0);
  frame[0] = MAGIC;
  frame[1] = sequence % 256;
  frame[2] = Math.floor(sequence / 256) % 256;
  frame[3] = frameIndex % 256;
  frame[4] = frameTotal % 256;
  frame[5] = payloadBytes.length;
  for (let i = 0; i < MAX_PAYLOAD_PER_FRAME; i++) {
    frame[6 + i] = payloadBytes[i] || 0;
  }
  const checksum = crc16(frame, 62);
  frame[62] = Math.floor(checksum / 256) % 256;
  frame[63] = checksum % 256;
  return frame;
}

// Converts a 64-byte frame array into the 64 {r,g,b} cells a screen capture would produce,
// i.e. the exact inverse of src/codec.js's colorToByte - simulates a perfect, noiseless capture.
function frameToCells(frameBytes) {
  return frameBytes.map((byte) => {
    const rLevel = Math.floor(byte / 16) % 16;
    const gLevel = byte % 16;
    return { r: rLevel * 17, g: gLevel * 17, b: 0 };
  });
}

function encodeMessageToFrames(sequence, text) {
  const chunks = chunkMessage(text);
  return chunks.map((payload, idx) => buildFrame(sequence, idx, chunks.length, payload));
}

module.exports = { chunkMessage, buildFrame, frameToCells, encodeMessageToFrames };
