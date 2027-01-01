#!/usr/bin/env node
'use strict';
// Creates (or rotates) the secret key for one classroom beacon.
//
//   GOOGLE_APPLICATION_CREDENTIALS=../../serviceAccountKey.json \
//     npm run provision-beacon -- Room305 [--rotate]
//
// Stores beacon_keys/<RoomId> in Firestore (readable only by the Admin SDK,
// i.e. the Cloud Function) and prints the lines to paste into the beacon's
// esp32/findmoser_beacon/beacon_config.h.
const crypto = require('crypto');
const { initializeApp, applicationDefault } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const { KEY_BYTES, ROOM_ID_PATTERN, MAX_ROOM_ID_LENGTH } = require('../src/beacon_code');

async function main() {
  const args = process.argv.slice(2);
  const rotate = args.includes('--rotate');
  const clearRssi = args.includes('--clear-rssi');
  const rssiIndex = args.indexOf('--rssi');
  let rssiThreshold = null;
  if (rssiIndex !== -1) {
    const raw = args[rssiIndex + 1];
    const parsed = Number(raw);
    if (!Number.isInteger(parsed) || parsed < -127 || parsed > -20) {
      console.error('Invalid --rssi value. Provide an integer between -127 and -20 (e.g. --rssi -78).');
      process.exit(1);
    }
    rssiThreshold = parsed;
  }
  const roomId = args.find((a, i) => !a.startsWith('--') && i !== rssiIndex + 1);
  if (!roomId || !ROOM_ID_PATTERN.test(roomId)) {
    console.error(`Usage: npm run provision-beacon -- <RoomId> [--rotate] [--rssi <-127..-20> | --clear-rssi]
  RoomId: letters/digits/_/- only, max ${MAX_ROOM_ID_LENGTH} chars, exactly as used in schedules (e.g. Room305).`);
    process.exit(1);
  }

  initializeApp({ credential: applicationDefault(), projectId: process.env.GCLOUD_PROJECT || 'findmoser' });
  const db = getFirestore();
  const ref = db.doc(`beacon_keys/${roomId}`);
  const roomRef = db.doc(`rooms/${roomId}`);
  const existing = await ref.get();
  const rssiRequested = rssiThreshold !== null || clearRssi;

  if (existing.exists && !rotate && !rssiRequested) {
    console.error(`beacon_keys/${roomId} already exists. Re-run with --rotate to replace it, or --rssi / --clear-rssi to update threshold.
(Rotating invalidates the old key: reflash that beacon immediately.)`);
    process.exit(1);
  }

  if (existing.exists && !rotate && rssiRequested) {
    const rssiUpdate = clearRssi
      ? { rssiThreshold: FieldValue.delete() }
      : { rssiThreshold };
    await Promise.all([
      ref.set(rssiUpdate, { merge: true }),
      roomRef.set({ roomName: roomId, beaconId: `FindMoSer_${roomId}`, ...rssiUpdate }, { merge: true }),
    ]);
    console.log(clearRssi
      ? `\n✅ Cleared calibrated rssiThreshold for ${roomId} (back to unrestricted default -127 dBm).`
      : `\n✅ Updated rssiThreshold for ${roomId} to ${rssiThreshold} dBm (key unchanged).`);
    return;
  }

  const keyHex = crypto.randomBytes(KEY_BYTES).toString('hex');
  const keyDoc = {
    keyHex,
    roomId,
    version: 1,
    [existing.exists ? 'rotatedAt' : 'createdAt']: FieldValue.serverTimestamp(),
  };
  if (rssiThreshold !== null) {
    keyDoc.rssiThreshold = rssiThreshold;
  } else if (clearRssi) {
    keyDoc.rssiThreshold = FieldValue.delete();
  }
  await ref.set(keyDoc, { merge: true });
  if (rssiRequested) {
    const rssiUpdate = clearRssi
      ? { rssiThreshold: FieldValue.delete() }
      : { rssiThreshold };
    await roomRef.set({ roomName: roomId, beaconId: `FindMoSer_${roomId}`, ...rssiUpdate }, { merge: true });
  }

  console.log(`\n✅ ${existing.exists ? 'Rotated' : 'Created'} key for ${roomId}.`);
  if (rssiThreshold !== null) console.log(`Calibrated rssiThreshold: ${rssiThreshold} dBm`);
  if (clearRssi) console.log('Calibrated rssiThreshold cleared (default -127 dBm).');
  console.log('Paste into esp32/findmoser_beacon/beacon_config.h:\n');
  console.log(`#define BEACON_ROOM_ID  "${roomId}"`);
  console.log(`#define BEACON_KEY_HEX  "${keyHex}"\n`);
  console.log('Do not share this key or commit beacon_config.h.');
}

main().catch((error) => {
  console.error('Provisioning failed:', error.message);
  process.exit(1);
});
