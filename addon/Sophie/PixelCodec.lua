-- Sophie (Qwen build) - Pixel Channel encoder (addon -> bridge).
-- Original implementation of the protocol in ../docs/PROTOCOL.md section 1. No Witchcraft code.

local ns = {}
Sophie_PixelCodec = ns

-- GRID_SIZE/CELL_PX/PAD_PX are not declared here as local constants - Core.lua is the single
-- source of truth for grid geometry, since it's the file that actually renders the grid; a
-- second, unused copy here would just be a maintenance trap (someone could change one copy and
-- assume it took effect everywhere).
--
-- The wire's sequence field is 2 bytes (0-65535), not 1 byte (0-255): it lets the addon/bridge
-- address each reply by a name that is never reused within any realistic session (65536
-- questions), so the delivery mechanism doesn't need to depend on ready.wav/PlaySoundFile for a
-- "has the real content landed yet" signal at all (see SlotWatcher.lua/slotPool.js's own design
-- notes - PlaySoundFile only checks file existence, never content, so it can't answer that
-- question on its own). Costs 1 byte of payload per frame (57 -> 56) - negligible, chunking
-- already absorbs any message length.
local MAX_PAYLOAD_PER_FRAME = 56   -- cells 6..61 inclusive
local MAGIC = 0xA5

-- CRC-16/ARC (poly 0xA001, reflected) over a byte array, using WoW's built-in `bit` library
-- (LuaBitOp, available as a global in the client's Lua 5.1 environment).
-- Replaces an earlier Fletcher-16 design after a bridge-side unit test caught a real blind
-- spot: Fletcher-16's mod-255 arithmetic can't tell a byte flipping between 0x00 and 0xFF
-- from no change at all (255 % 255 == 0). CRC-16 doesn't alias that way. Plain, public,
-- well-known algorithm - not anyone's proprietary code.
local function crc16(bytes, count)
  local crc = 0
  for i = 1, count do
    crc = bit.bxor(crc, bytes[i])
    for _ = 1, 8 do
      if bit.band(crc, 1) == 1 then
        crc = bit.bxor(bit.rshift(crc, 1), 0xA001)
      else
        crc = bit.rshift(crc, 1)
      end
    end
  end
  return crc
end

-- Splits a UTF-8 string into byte-chunks of at most MAX_PAYLOAD_PER_FRAME bytes,
-- WITHOUT splitting a multi-byte UTF-8 codepoint across two chunks.
function ns.ChunkMessage(text)
  local bytes = { string.byte(text, 1, #text) }
  local chunks = {}
  local i = 1
  while i <= #bytes do
    local chunkEnd = math.min(i + MAX_PAYLOAD_PER_FRAME - 1, #bytes)
    -- back off if we'd split a UTF-8 continuation byte (10xxxxxx) away from its lead byte
    while chunkEnd > i and chunkEnd < #bytes do
      local nextByte = bytes[chunkEnd + 1]
      if nextByte and (nextByte >= 0x80 and nextByte < 0xC0) then
        chunkEnd = chunkEnd - 1
      else
        break
      end
    end
    local chunk = {}
    for j = i, chunkEnd do
      chunk[#chunk + 1] = bytes[j]
    end
    chunks[#chunks + 1] = chunk
    i = chunkEnd + 1
  end
  if #chunks == 0 then
    chunks[1] = {} -- empty message still produces one (empty) chunk
  end
  return chunks
end

-- Builds the 64-byte frame array for one chunk of one message.
-- Returns a Lua table of 64 numbers (0-255), index 1..64 matching cell 0..63 in PROTOCOL.md.
function ns.BuildFrame(sequence, frameIndex, frameTotal, payloadBytes)
  local frame = {}
  frame[1] = MAGIC
  frame[2] = sequence % 256
  frame[3] = math.floor(sequence / 256) % 256 -- sequence high byte - see MAX_PAYLOAD_PER_FRAME note
  frame[4] = frameIndex % 256
  frame[5] = frameTotal % 256
  frame[6] = #payloadBytes

  for i = 1, MAX_PAYLOAD_PER_FRAME do
    frame[6 + i] = payloadBytes[i] or 0
  end

  local checksum = crc16(frame, 62) -- cells 0..61 = indices 1..62
  frame[63] = math.floor(checksum / 256) % 256
  frame[64] = checksum % 256

  return frame
end

-- Builds the idle (nothing-to-say) frame.
function ns.BuildIdleFrame()
  return ns.BuildFrame(0, 0, 0, {})
end

-- Converts one byte (0-255) into the two 0-255 RGB channel values that encode it,
-- per PROTOCOL.md section 1.2. Blue is always 0 (unused).
function ns.ByteToColor(byte)
  local rLevel = math.floor(byte / 16) % 16
  local gLevel = byte % 16
  return (rLevel * 17) / 255, (gLevel * 17) / 255, 0 -- WoW textures want 0..1 floats
end

return ns
