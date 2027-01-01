# Attendance pilot guide

Operational checklist for the FindMoSer BLE attendance pilot at Cebu Eastern College.

## Deploy steps

1. `npm ci --prefix functions && npm test --prefix functions` — all Cloud Functions unit tests must pass.
2. `cd test_rules && npm ci && npm test` — all rule tests must pass against the `demo-findmoser` emulator (requires Java 17 + Node).
3. Deploy Cloud Functions, Firestore rules, and indexes from the app repo root (Firebase **Blaze plan** required for Cloud Functions):

   ```sh
   firebase deploy --only functions,firestore:rules,firestore:indexes
   ```

   Confirm `submitAttendance` is deployed in `asia-southeast1` and that Firestore rules deny direct client creates on `attendance`, block all client access to `beacon_keys`, and include `attendance_marks` and the device-change adjudication branches. The web admin console (`../findmoser-admin`) uses the same project.
4. Build and install the release APK (keep the same signing key — device bindings depend on it):

   ```sh
   flutter build apk --release
   ```

## Beacon setup

- Six ESP32 C3 Mini beacons advertise `FindMoSer_<RoomId>` together with a rotating 30-second HMAC-SHA256 proximity code verified by the `submitAttendance` Cloud Function (`asia-southeast1`). The room ID (`[A-Za-z0-9_-]`, max 19 chars) must match the schedule's Room ID exactly (for example `Room305`).
- Provision one secret key per room from `FindMoSer/functions/` (never commit `beacon_config.h` or `serviceAccountKey.json`):

  ```sh
  GOOGLE_APPLICATION_CREDENTIALS=../../serviceAccountKey.json npm run provision-beacon -- Room305
  ```

- Copy `esp32/findmoser_beacon/beacon_config.example.h` to `beacon_config.h`, paste `BEACON_ROOM_ID` and `BEACON_KEY_HEX` plus 2.4 GHz Wi-Fi credentials, and flash (see [esp32/README.md](../esp32/README.md)). Wi-Fi is used only at boot and every 6 hours for NTP sync.
- Faculty schedules store the exact room string; attendance verifies the room name, rotating 30-second beacon code, and 15 seconds of continuous fresh readings (default RSSI floor is unrestricted `-127 dBm`; add `--rssi <-127..-20>` or `--clear-rssi` to `npm run provision-beacon` to set or clear an optional calibrated threshold per room). Sessions also support an optional automatic Present/Late cutoff.

> **Limitations:** Rotating 30-second HMAC codes block casual beacon-name spoofing (e.g., nRF Connect). Live relay of a real beacon's current 30-second code, phone hand-over, and client binary attestation remain out of scope. Do not claim proxy-proof attendance.

## Accounts

- Bootstrap one admin row in `users` with `role: 'admin'` (service account or console).
- Faculty sign up in-app then an admin approves them via the console (Users → Faculty Approvals).
- Students register in-app; registration atomically binds their phone (16-hex device ID). One phone = one student account.
- Re-runs of classroom data can be reset with `npm run reset` from `../` (monitor folder). `node reset-data.js --devices` also clears bindings so the same phones can re-register. `node reset-data.js --all` additionally deletes every student and teacher account (admins are kept).

## Attendance flow (thesis evidence)

1. Faculty schedule a class with exact room ID. The card shows the Cebu-time window and the 6-character class code.
2. Students join with the code or are bulk-pasted into enrollment (max 200).
3. Faculty open attendance; the default window follows the class period length (10–240 min).
4. Students open the session card, keep the app foregrounded, and submit a receipt; the `submitAttendance` Cloud Function (`asia-southeast1`) verifies the rotating 30-second HMAC beacon code, enrollment, deadline, dwell, RSSI, device binding, and create-only IDs (`sessionId_studentId`), while Firestore rules deny direct client creates on `attendance` and block all client access to `beacon_keys`.
5. Faculty close attendance from the attendance tab. Students without receipts show "Absent (no receipt)" and can be given an auditable faculty mark (absent, late, or excused) — marks never edit scan evidence.
6. Export server-confirmed CSV per session (includes absent rows + marks, with a Source column) or by class over a date range.

## Test cases to record on video

- Duplicate scan attempt is refused (evidence is create-only).
- Wrong room / weak signal / short dwell refused.
- Scan from another session's room fails.
- Offline submission stays pending; connecting confirms with a server timestamp.
- Leaving the app mid-dwell resets scanning and shows the background warning toast on return.
- Closed session: roster shows absent students; faculty mark with a reason; CSV includes the mark.
- A spoofed phone broadcasting `FindMoSer_Room305` (e.g., via nRF Connect) without the rotating 30-second code is rejected.
- Device change request: student files from Profile, admin approves in console, new phone registers, old phone stops working.
