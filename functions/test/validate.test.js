'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { validateSubmission } = require('../src/validate');
const { computeTag, STEP_SECONDS } = require('../src/beacon_code');

const KEY = Buffer.from('000102030405060708090a0b0c0d0e0f', 'hex');
const NOW = Date.UTC(2026, 11, 28, 1, 0, 0); // 09:00 Cebu
const COUNTER = Math.floor(NOW / 1000 / STEP_SECONDS);
const tagFor = (c, room = 'Room305') => computeTag(KEY, room, c).toString('hex');

function base(overrides = {}) {
  return {
    uid: 'alice',
    nowMs: NOW,
    beaconKey: KEY,
    user: { role: 'student', displayName: 'Alice', deviceId: 'dev1' },
    binding: { uid: 'alice' },
    session: {
      facultyId: 'teacher', classId: 'class1', subject: 'IT 101', roomId: 'Room305',
      date: '2026-12-28', openedAt: NOW - 5 * 60000, closesAt: NOW + 10 * 60000,
      enrolledStudentIds: ['alice'],
    },
    input: {
      sessionId: 'session1', deviceId: 'dev1', rssi: -60, dwellSeconds: 15,
      localTimestampMs: NOW, observations: [{ counter: COUNTER, tag: tagFor(COUNTER) }],
    },
    ...overrides,
  };
}
const withInput = (patch) => { const b = base(); b.input = { ...b.input, ...patch }; return b; };
const withSession = (patch) => { const b = base(); b.session = { ...b.session, ...patch }; return b; };
const rejects = (params, code) => assert.throws(() => validateSubmission(params), (e) => e.code === code);

test('a genuine scan produces the receipt the old rule allowed', () => {
  const { recordId, record } = validateSubmission(base());
  assert.equal(recordId, 'session1_alice');
  assert.equal(record.studentName, 'Alice');
  assert.equal(record.beaconId, 'FindMoSer_Room305');
  assert.equal(record.attendanceStatus, 'present');
  assert.equal(record.beaconCounter, COUNTER);
  assert.equal(record.verification, 'beacon-code-v1');
});

test('copying only the beacon name (no or fake code) is rejected', () => {
  rejects(withInput({ observations: [] }), 'permission-denied');
  rejects(withInput({ observations: [{ counter: COUNTER, tag: '0123456789abcdef' }] }), 'permission-denied');
  // A real code from another room cannot be reused here.
  rejects(withInput({ observations: [{ counter: COUNTER, tag: tagFor(COUNTER, 'Room306') }] }), 'permission-denied');
});

test('a genuine code from outside the session window is rejected', () => {
  const old = COUNTER - 60; // 30 minutes earlier
  rejects(withInput({ observations: [{ counter: old, tag: tagFor(old) }] }), 'permission-denied');
});

test('a room without a provisioned key fails closed', () => {
  rejects(base({ beaconKey: null }), 'failed-precondition');
});

test('identity and device binding are enforced', () => {
  rejects(base({ user: null }), 'permission-denied');
  rejects(base({ user: { role: 'faculty', displayName: 'T', deviceId: 'dev1' } }), 'permission-denied');
  rejects(base({ user: { role: 'student', displayName: 'Alice', deviceId: 'dev1', deactivated: true } }), 'permission-denied');
  rejects(base({ binding: { uid: 'bob' } }), 'permission-denied');
  rejects(base({ binding: null }), 'permission-denied');
  rejects(withInput({ deviceId: 'dev2' }), 'permission-denied');
});

test('session, enrollment and window rules carry over from Firestore rules', () => {
  rejects(base({ session: null }), 'not-found');
  rejects(withSession({ enrolledStudentIds: ['bob'] }), 'permission-denied');
  rejects(withSession({ classId: 'quick_scan' }), 'failed-precondition');
  rejects(withSession({ openedAt: NOW + 1000 }), 'failed-precondition');
  rejects(withSession({ closesAt: NOW - 25 * 3600000, openedAt: NOW - 26 * 3600000 }), 'failed-precondition');
  rejects(withInput({ localTimestampMs: NOW - 10 * 60000 }), 'failed-precondition');
});

test('offline receipts synced after close are accepted within 24h', () => {
  const openedAt = NOW - 3 * 3600000;
  const closesAt = openedAt + 15 * 60000;
  const scanAt = openedAt + 5 * 60000;
  const c = Math.floor(scanAt / 1000 / STEP_SECONDS);
  const p = base();
  p.session = { ...p.session, openedAt, closesAt };
  p.input = { ...p.input, localTimestampMs: scanAt, observations: [{ counter: c, tag: tagFor(c) }] };
  assert.equal(validateSubmission(p).record.beaconCounter, c);
});

test('scan time at the exact window edges is half-open', () => {
  const b = base();
  const { openedAt, closesAt } = b.session;
  assert.ok(validateSubmission(withInput({ localTimestampMs: openedAt })));
  rejects(withInput({ localTimestampMs: closesAt }), 'failed-precondition');
});

test('proximity evidence limits match the app and default unrestricted RSSI', () => {
  // Default threshold is unrestricted (-127 dBm) so dips do not fail testing.
  assert.equal(validateSubmission(withInput({ rssi: -85 })).record.rssi, -85);
  for (const patch of [{ rssi: -128 }, { rssi: 3 }, { dwellSeconds: 14 }, { dwellSeconds: 121 }]) {
    rejects(withInput(patch), 'failed-precondition');
  }
  for (const patch of [{ rssi: -60.5 }, { dwellSeconds: '15' }, { sessionId: 'a/b' }, { observations: 'x' }]) {
    rejects(withInput(patch), 'invalid-argument');
  }
  rejects(withInput({ observations: new Array(21).fill({ counter: COUNTER, tag: tagFor(COUNTER) }) }), 'invalid-argument');
});

test('optional calibrated per-room rssiThreshold is enforced when configured', () => {
  const weak = withInput({ rssi: -71 });
  rejects({ ...weak, rssiThreshold: -70 }, 'failed-precondition');
  const edge = withInput({ rssi: -70 });
  assert.equal(validateSubmission({ ...edge, rssiThreshold: -70 }).record.rssi, -70);
});

test('lateAfterAt automatically marks check-ins present or late based on beacon time', () => {
  const beaconMs = COUNTER * STEP_SECONDS * 1000;
  const before = withSession({ lateAfterAt: beaconMs + 1000 });
  assert.equal(validateSubmission(before).record.attendanceStatus, 'present');

  const atCutoff = withSession({ lateAfterAt: beaconMs });
  assert.equal(validateSubmission(atCutoff).record.attendanceStatus, 'late');

  const after = withSession({ lateAfterAt: beaconMs - 60000 });
  assert.equal(validateSubmission(after).record.attendanceStatus, 'late');
});

test('user.displayName and session.roomId must be valid non-empty strings', () => {
  for (const displayName of [undefined, null, '', '   ', 123]) {
    rejects(base({ user: { role: 'student', displayName, deviceId: 'dev1' } }), 'failed-precondition');
  }
  for (const roomId of [undefined, null, '', '   ', 'Room/305', 305]) {
    rejects(withSession({ roomId }), 'failed-precondition');
  }
});

test('late join-code members can check in; non-members are still rejected', () => {
  const p = withSession({ enrolledStudentIds: ['bob'], joinCode: 'ABC123' });
  rejects({ ...p, isCodeMember: false }, 'permission-denied');
  const result = validateSubmission({ ...p, isCodeMember: true });
  assert.equal(result.recordId, 'session1_alice');
});

test('early-closed session enforces closedAt for scan time and beacon codes', () => {
  const closedAt = NOW - 2 * 60000;
  const beforeCloseMs = closedAt - 60000;
  const beforeCounter = Math.floor(beforeCloseMs / 1000 / STEP_SECONDS);
  const afterCloseMs = closedAt + 2 * 60000;
  const afterCounter = Math.floor(afterCloseMs / 1000 / STEP_SECONDS);

  const earlySession = {
    status: 'closed',
    closedAt,
    openedAt: NOW - 10 * 60000,
    closesAt: NOW + 10 * 60000,
  };

  // Scan made at/after closedAt is rejected even though closesAt is in the future.
  const lateScan = withSession(earlySession);
  lateScan.input = { ...lateScan.input, localTimestampMs: closedAt };
  rejects(lateScan, 'failed-precondition');

  // Beacon code only valid after closedAt + clock slack is rejected.
  const lateCode = withSession(earlySession);
  lateCode.input = {
    ...lateCode.input,
    localTimestampMs: beforeCloseMs,
    observations: [{ counter: afterCounter, tag: tagFor(afterCounter) }],
  };
  rejects(lateCode, 'permission-denied');

  // Offline sync of a scan taken before closedAt still succeeds.
  const validOffline = withSession(earlySession);
  validOffline.input = {
    ...validOffline.input,
    localTimestampMs: beforeCloseMs,
    observations: [{ counter: beforeCounter, tag: tagFor(beforeCounter) }],
  };
  assert.equal(validateSubmission(validOffline).record.beaconCounter, beforeCounter);
});

test('submission is rejected when faculty already recorded a mark', () => {
  rejects(base({ hasFacultyMark: true }), 'failed-precondition');
});
