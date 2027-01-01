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
  const roomId = args.find((a) => !a.startsWith('--'));
  if (!roomId || !ROOM_ID_PATTERN.test(roomId)) {
    console.error(`Usage: npm run provision-beacon -- <RoomId> [--rotate]
  RoomId: letters/digits only, max ${MAX_ROOM_ID_LENGTH} chars, exactly as used in schedules (e.g. Room305).`);
    process.exit(1);
  }

  initializeApp({ credential: applicationDefault(), projectId: process.env.GCLOUD_PROJECT || 'findmoser' });
  const ref = getFirestore().doc(`beacon_keys/${roomId}`);
  const existing = await ref.get();
  if (existing.exists && !rotate) {
    console.error(`beacon_keys/${roomId} already exists. Re-run with --rotate to replace it.
(Rotating invalidates the old key: reflash that beacon immediately.)`);
    process.exit(1);
  }

  const keyHex = crypto.randomBytes(KEY_BYTES).toString('hex');
  await ref.set({
    keyHex,
    roomId,
    version: 1,
    [existing.exists ? 'rotatedAt' : 'createdAt']: FieldValue.serverTimestamp(),
  }, { merge: true });

  console.log(`\n✅ ${existing.exists ? 'Rotated' : 'Created'} key for ${roomId}.`);
  console.log('Paste into esp32/findmoser_beacon/beacon_config.h:\n');
  console.log(`#define BEACON_ROOM_ID  "${roomId}"`);
  console.log(`#define BEACON_KEY_HEX  "${keyHex}"\n`);
  console.log('Do not share this key or commit beacon_config.h.');
}

main().catch((error) => {
  console.error('Provisioning failed:', error.message);
  process.exit(1);
});
