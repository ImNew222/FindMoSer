'use strict';
// Rotating beacon code: the server-side twin of computeTag() in
// esp32/findmoser_beacon/findmoser_beacon.ino. Keep both in sync.
//
//   counter = floor(unixSeconds / STEP_SECONDS)
//   tag     = HMAC-SHA256(key, "FMS1" | roomId | counter as uint32 BE)[0..7]
const crypto = require('crypto');

const STEP_SECONDS = 30;
const TAG_BYTES = 8;
const KEY_BYTES = 16;
const DOMAIN = Buffer.from('FMS1', 'ascii');
// Longest room ID that still fits "FindMoSer_<room>" in a 31-byte BLE packet.
const MAX_ROOM_ID_LENGTH = 19;
const ROOM_ID_PATTERN = /^[A-Za-z0-9_-]{1,19}$/;

function computeTag(key, roomId, counter) {
  if (!Buffer.isBuffer(key) || key.length !== KEY_BYTES) {
    throw new Error(`Beacon key must be ${KEY_BYTES} bytes.`);
  }
  const counterBytes = Buffer.alloc(4);
  counterBytes.writeUInt32BE(counter >>> 0);
  return crypto
    .createHmac('sha256', key)
    .update(Buffer.concat([DOMAIN, Buffer.from(roomId, 'ascii'), counterBytes]))
    .digest()
    .subarray(0, TAG_BYTES);
}

/**
 * Returns the newest counter among [observations] whose tag is genuine for
 * this room and whose 30-second step overlaps [windowStartMs, windowEndMs).
 * Returns null when none qualify.
 */
function verifyObservations({ key, roomId, observations, windowStartMs, windowEndMs }) {
  let best = null;
  for (const o of observations) {
    if (!Number.isInteger(o.counter) || o.counter <= 0 || o.counter > 0xffffffff) continue;
    if (typeof o.tag !== 'string' || !/^[0-9a-f]{16}$/.test(o.tag)) continue;
    const stepStart = o.counter * STEP_SECONDS * 1000;
    const stepEnd = stepStart + STEP_SECONDS * 1000;
    if (stepEnd <= windowStartMs || stepStart >= windowEndMs) continue;
    const expected = computeTag(key, roomId, o.counter);
    const given = Buffer.from(o.tag, 'hex');
    if (given.length === TAG_BYTES && crypto.timingSafeEqual(expected, given)) {
      if (best === null || o.counter > best) best = o.counter;
    }
  }
  return best;
}

module.exports = {
  STEP_SECONDS,
  TAG_BYTES,
  KEY_BYTES,
  MAX_ROOM_ID_LENGTH,
  ROOM_ID_PATTERN,
  computeTag,
  verifyObservations,
};
