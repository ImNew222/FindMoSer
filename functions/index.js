'use strict';
const { onCall, HttpsError } = require('firebase-functions/v2/https');
const { setGlobalOptions } = require('firebase-functions/v2');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue, Timestamp } = require('firebase-admin/firestore');
const { SubmissionError, validateSubmission } = require('./src/validate');

// Keep in sync with AppConstants.functionsRegion in the Flutter app.
const REGION = 'asia-southeast1';
setGlobalOptions({ region: REGION, maxInstances: 10 });

initializeApp();
const db = getFirestore();

const millis = (t) => (t && typeof t.toMillis === 'function' ? t.toMillis() : null);

/**
 * The only way to create an attendance receipt. Firestore rules deny client
 * creates; this function re-checks everything the old rule checked plus the
 * rotating beacon code, then writes with the Admin SDK.
 */
exports.submitAttendance = onCall({ enforceAppCheck: false }, async (request) => {
  const uid = request.auth && request.auth.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in to check attendance.');
  const input = request.data || {};
  if (typeof input.sessionId !== 'string' || typeof input.deviceId !== 'string' ||
      !input.sessionId || !input.deviceId || input.sessionId.includes('/') || input.deviceId.includes('/')) {
    throw new HttpsError('invalid-argument', 'The attendance request is malformed.');
  }

  try {
    return await db.runTransaction(async (tx) => {
      const sessionRef = db.doc(`attendance_sessions/${input.sessionId}`);
      const recordRef = db.doc(`attendance/${input.sessionId}_${uid}`);
      const markRef = db.doc(`attendance_marks/${input.sessionId}_${uid}`);
      const [userSnap, bindingSnap, sessionSnap, recordSnap, markSnap] = await Promise.all([
        tx.get(db.doc(`users/${uid}`)),
        tx.get(db.doc(`device_bindings/${input.deviceId}`)),
        tx.get(sessionRef),
        tx.get(recordRef),
        tx.get(markRef),
      ]);
      if (recordSnap.exists) {
        throw new SubmissionError('already-exists', 'Your attendance is already confirmed for this session.');
      }
      const s = sessionSnap.exists ? sessionSnap.data() : null;
      const session = s && {
        ...s,
        openedAt: millis(s.openedAt),
        closesAt: millis(s.closesAt),
        closedAt: millis(s.closedAt),
        lateAfterAt: millis(s.lateAfterAt),
      };
      if (session && (session.openedAt === null || session.closesAt === null)) {
        throw new SubmissionError('failed-precondition', 'This attendance session is not open yet.');
      }
      let isCodeMember = false;
      if (
        session &&
        (!Array.isArray(session.enrolledStudentIds) || !session.enrolledStudentIds.includes(uid)) &&
        typeof session.joinCode === 'string' &&
        /^[A-Z0-9]{6}$/.test(session.joinCode)
      ) {
        const memberSnap = await tx.get(db.doc(`class_codes/${session.joinCode}/members/${uid}`));
        isCodeMember = memberSnap.exists;
      }
      let beaconKey = null;
      let rssiThreshold = null;
      if (session && typeof session.roomId === 'string' && session.roomId.trim().length > 0 && !session.roomId.includes('/')) {
        const keySnap = await tx.get(db.doc(`beacon_keys/${session.roomId}`));
        const hex = keySnap.exists ? keySnap.get('keyHex') : null;
        if (typeof hex === 'string' && /^[0-9a-f]{32}$/.test(hex)) beaconKey = Buffer.from(hex, 'hex');
        const rawThreshold = keySnap.exists ? keySnap.get('rssiThreshold') : null;
        if (Number.isInteger(rawThreshold) && rawThreshold >= -127 && rawThreshold <= -20) {
          rssiThreshold = rawThreshold;
        }
      }

      const { recordId, record } = validateSubmission({
        uid,
        input,
        user: userSnap.exists ? userSnap.data() : null,
        binding: bindingSnap.exists ? bindingSnap.data() : null,
        session,
        beaconKey,
        nowMs: Date.now(),
        isCodeMember,
        hasFacultyMark: markSnap.exists,
        rssiThreshold,
      });

      const { localTimestampMs, beaconTimeMs, ...rest } = record;
      tx.create(recordRef, {
        ...rest,
        localTimestamp: Timestamp.fromMillis(localTimestampMs),
        beaconTime: Timestamp.fromMillis(beaconTimeMs),
        serverTimestamp: FieldValue.serverTimestamp(),
      });
      return { recordId, attendanceStatus: record.attendanceStatus };
    });
  } catch (error) {
    if (error instanceof SubmissionError) throw new HttpsError(error.code, error.message);
    if (error instanceof HttpsError) throw error;
    console.error('submitAttendance failed', error);
    throw new HttpsError('internal', 'Attendance could not be saved. Try again.');
  }
});
