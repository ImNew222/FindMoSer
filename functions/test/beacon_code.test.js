'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeTag, verifyObservations, STEP_SECONDS, ROOM_ID_PATTERN } = require('../src/beacon_code');

// Shared test vector. The firmware self-test (findmoser_beacon.ino,
// selfTestTag) and the Dart parser test use the same values.
const KEY = Buffer.from('000102030405060708090a0b0c0d0e0f', 'hex');
const ROOM = 'Room305';
const COUNTER = 58000000;
const TAG = '902d0dc994306ed2';

test('computeTag matches the shared firmware vector', () => {
  assert.equal(computeTag(KEY, ROOM, COUNTER).toString('hex'), TAG);
});

test('tag depends on room, counter and key', () => {
  assert.notEqual(computeTag(KEY, 'Room306', COUNTER).toString('hex'), TAG);
  assert.notEqual(computeTag(KEY, ROOM, COUNTER + 1).toString('hex'), TAG);
  const other = Buffer.alloc(16, 7);
  assert.notEqual(computeTag(other, ROOM, COUNTER).toString('hex'), TAG);
});

test('rejects keys of the wrong size', () => {
  assert.throws(() => computeTag(Buffer.alloc(8), ROOM, 1));
});

const stepMs = (c) => c * STEP_SECONDS * 1000;
const verify = (observations, start = stepMs(COUNTER) - 60000, end = stepMs(COUNTER) + 60000) =>
  verifyObservations({ key: KEY, roomId: ROOM, observations, windowStartMs: start, windowEndMs: end });

test('accepts a genuine code inside the window and returns the newest', () => {
  const next = computeTag(KEY, ROOM, COUNTER + 1).toString('hex');
  assert.equal(verify([{ counter: COUNTER, tag: TAG }]), COUNTER);
  assert.equal(verify([{ counter: COUNTER, tag: TAG }, { counter: COUNTER + 1, tag: next }]), COUNTER + 1);
});

test('rejects forged, malformed, wrong-room and out-of-window codes', () => {
  assert.equal(verify([]), null);
  assert.equal(verify([{ counter: COUNTER, tag: '0000000000000000' }]), null);
  assert.equal(verify([{ counter: COUNTER, tag: TAG.toUpperCase() }]), null);
  assert.equal(verify([{ counter: COUNTER, tag: TAG.slice(0, 8) }]), null);
  assert.equal(verify([{ counter: String(COUNTER), tag: TAG }]), null);
  assert.equal(verify([{ counter: -1, tag: TAG }]), null);
  // Genuine code replayed outside the session window (e.g. yesterday's).
  assert.equal(verify([{ counter: COUNTER, tag: TAG }], stepMs(COUNTER + 10), stepMs(COUNTER + 20)), null);
  const wrongRoom = verifyObservations({
    key: KEY, roomId: 'Room306', observations: [{ counter: COUNTER, tag: TAG }],
    windowStartMs: 0, windowEndMs: Number.MAX_SAFE_INTEGER,
  });
  assert.equal(wrongRoom, null);
});

test('a step that only partly overlaps the window still counts', () => {
  const start = stepMs(COUNTER) + 29000; // last second of the step
  assert.equal(verify([{ counter: COUNTER, tag: TAG }], start, start + 60000), COUNTER);
  assert.equal(verify([{ counter: COUNTER, tag: TAG }], stepMs(COUNTER + 1), stepMs(COUNTER + 3)), null);
});

test('ROOM_ID_PATTERN matches schedule validation and BLE length limit', () => {
  for (const id of ['Room305', 'LAB_1', 'Bldg-2', 'A', '1234567890123456789']) {
    assert.equal(ROOM_ID_PATTERN.test(id), true, `expected valid: ${id}`);
  }
  for (const id of ['', 'Room 305', 'Room/305', 'Room.305', '12345678901234567890']) {
    assert.equal(ROOM_ID_PATTERN.test(id), false, `expected invalid: ${id}`);
  }
});

module.exports = { KEY, ROOM, COUNTER, TAG };
