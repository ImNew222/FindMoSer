'use strict';
// Pure validation for submitAttendance. It mirrors the checks the old
// attendance `validScan()` Firestore rule performed, and adds the beacon-code
// check that rules cannot do (rules have no HMAC). No Firebase imports, so it
// is unit-testable with plain objects.
const { STEP_SECONDS, verifyObservations } = require('./beacon_code');

const RSSI_THRESHOLD = -70;
const MIN_DWELL_SECONDS = 15;
const MAX_DWELL_SECONDS = 120;
const SYNC_GRACE_MS = 24 * 60 * 60 * 1000;
// Tolerates a beacon clock that drifted slightly between NTP syncs.
const BEACON_CLOCK_SLACK_MS = 60 * 1000;
const MAX_OBSERVATIONS = 20;

class SubmissionError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const fail = (code, message) => {
  throw new SubmissionError(code, message);
};
const isInt = (v) => Number.isInteger(v);
const isId = (v) => typeof v === 'string' && v.length > 0 && v.length <= 128 && !v.includes('/');

function parseInput(input) {
  if (!input || typeof input !== 'object') fail('invalid-argument', 'Missing attendance data.');
  const { sessionId, deviceId, rssi, dwellSeconds, localTimestampMs, observations } = input;
  if (!isId(sessionId) || !isId(deviceId) || !isInt(rssi) || !isInt(dwellSeconds) ||
      !isInt(localTimestampMs) || !Array.isArray(observations) ||
      observations.length > MAX_OBSERVATIONS) {
    fail('invalid-argument', 'The attendance request is malformed. Update the app and scan again.');
  }
  return { sessionId, deviceId, rssi, dwellSeconds, localTimestampMs, observations };
}

/**
 * @param {object} p
 * @param {string} p.uid             caller's auth uid
 * @param {object} p.input           callable payload (see parseInput)
 * @param {object|null} p.user       users/{uid}
 * @param {object|null} p.binding    device_bindings/{deviceId}
 * @param {object|null} p.session    attendance_sessions/{sessionId}, times in ms
 * @param {Buffer|null} p.beaconKey  beacon_keys/{roomId}.key
 * @param {number} p.nowMs           server time
 * @returns {{recordId: string, record: object}}
 */
function validateSubmission({ uid, input, user, binding, session, beaconKey, nowMs }) {
  const req = parseInput(input);

  if (!user || user.role !== 'student') fail('permission-denied', 'Only student accounts can check in.');
  if (user.deactivated === true) fail('permission-denied', 'This account is paused. Contact the project team.');
  if (user.deviceId !== req.deviceId || !binding || binding.uid !== uid) {
    fail('permission-denied', 'This account is not registered to this phone. Request a device change.');
  }

  if (typeof user.displayName !== 'string' || user.displayName.trim().length === 0) {
    fail('failed-precondition', 'Your account is missing a display name. Contact the project team.');
  }
  if (!session) fail('not-found', 'This attendance session no longer exists.');
  if (typeof session.roomId !== 'string' || session.roomId.trim().length === 0 || session.roomId.includes('/')) {
    fail('failed-precondition', 'This attendance session does not have a valid room.');
  }
  if (session.classId === 'quick_scan') fail('failed-precondition', 'Test scans cannot create attendance.');
  if (nowMs < session.openedAt || nowMs >= session.closesAt + SYNC_GRACE_MS) {
    fail('failed-precondition', 'This attendance session is no longer accepting check-ins.');
  }
  if (!Array.isArray(session.enrolledStudentIds) || !session.enrolledStudentIds.includes(uid)) {
    fail('permission-denied', 'You are not enrolled in this session.');
  }
  if (req.localTimestampMs < session.openedAt || req.localTimestampMs >= session.closesAt) {
    fail('failed-precondition', 'The scan happened outside the attendance window.');
  }
  if (req.rssi < RSSI_THRESHOLD || req.rssi > 0 ||
      req.dwellSeconds < MIN_DWELL_SECONDS || req.dwellSeconds > MAX_DWELL_SECONDS) {
    fail('failed-precondition', 'The scan does not meet the proximity requirement.');
  }

  if (!beaconKey) {
    fail('failed-precondition',
      'This classroom beacon is not set up for verified codes yet. Ask the project team.');
  }
  const counter = verifyObservations({
    key: beaconKey,
    roomId: session.roomId,
    observations: req.observations,
    windowStartMs: session.openedAt - BEACON_CLOCK_SLACK_MS,
    windowEndMs: session.closesAt + BEACON_CLOCK_SLACK_MS,
  });
  if (counter === null) {
    fail('permission-denied',
      'The classroom beacon code could not be verified. Stand near the beacon and scan again.');
  }

  return {
    recordId: `${req.sessionId}_${uid}`,
    record: {
      studentId: uid,
      studentName: user.displayName,
      facultyId: session.facultyId,
      classId: session.classId,
      sessionId: req.sessionId,
      subject: session.subject,
      beaconId: `FindMoSer_${session.roomId}`,
      roomId: session.roomId,
      zoneName: session.roomId,
      rssi: req.rssi,
      dwellSeconds: req.dwellSeconds,
      deviceId: req.deviceId,
      localTimestampMs: req.localTimestampMs,
      date: session.date,
      attendanceStatus: 'present',
      verification: 'beacon-code-v1',
      beaconCounter: counter,
      beaconTimeMs: counter * STEP_SECONDS * 1000,
    },
  };
}

module.exports = { SubmissionError, validateSubmission, RSSI_THRESHOLD, BEACON_CLOCK_SLACK_MS };
