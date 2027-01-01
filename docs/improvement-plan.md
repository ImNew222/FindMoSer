# FindMoSer improvement plan

Scope: students, faculty and admin only. Everything here serves the thesis: an IoT beacon system (ESP32-C3 classroom beacons advertising rotating 30-second HMAC-SHA256 codes) plus a software app (Flutter + Firebase Auth, Cloud Firestore, and the `submitAttendance` Cloud Function in `asia-southeast1`) for proximity attendance. Locator features stay out of the critical path.

Owner notes: `findmoser-admin` (parent folder, web app) handles faculty approvals (`approveFaculty`/`revokeFaculty`), audited device-change adjudication (`Device Requests`), student soft-deactivation, and atomic force-unbind. `seed-data.js`, `reset-data.js`, and `serviceAccountKey.json` live outside this Git repo — `serviceAccountKey*.json` is git-ignored in both the parent workspace and `FindMoSer`. Never commit the service account key or `esp32/**/beacon_config.h`.

---

## Phase 0 — Clean up and structure the codebase (completed)

Everything else lands cleaner with dead weight removed.

### 0.1 Remove unreachable code
- [x] Delete `lib/screens/student/find_faculty_screen.dart` (removed during restructure).
- [x] Decide on `lib/screens/student/faculty_detail_screen.dart` and `lib/widgets/faculty_card.dart` (removed; only `features/assistant/` remains for student faculty-presence lookup).
- [x] Decide on the notification system as a whole (old dormant `StudentNotificationsTab` and `notification_provider.dart` removed; push/in-app feedback remains tracked in Phase 4).
- [x] Delete dead code (`AuthService.getUserRole`, unused `FacultyProfileTab.onBeforeSignOut`, and dead dashboard named routes — `core/app_routes.dart` now exposes only splash, login, register, and account-access).
- [x] Resolve locator/AI contradiction: deterministic `features/assistant/` lookup kept (no AI/LLM call), old locator map removed, and `README.md` + `docs/legacy-locator-notes.md` updated to match.

### 0.2 Restructure `lib/` for readability
Implemented feature-first layout:

```
lib/
  main.dart
  core/              app_constants, app_routes, app_theme, campus_time,
                     firebase_options, room_model, user_model
  features/
    auth/            screens, services (auth_service, account_access, device_id_service,
                     device_change_service), widgets (account_profile_panel, gradient_button)
    attendance/      models (attendance, attendance_mark, attendance_session, beacon_code, schedule),
                     services (attendance_service, attendance_session_service, attendance_outbox,
                     attendance_dwell_tracker, ble_scanner_service),
                     providers, screens (student tabs, scan screen), widgets
    faculty/         faculty_dashboard, faculty_home_tab, faculty_attendance_tab,
                     attendance_roster_screen
    schedule/        faculty_schedule_tab, roster_service, schedule_dialogs, roster_sheet
    presence/        models, services (presence_service, forecast_service,
                     availability_predictor), providers (ble_provider), widgets (sharing_settings)
    assistant/       ai_chat_screen, chat_bubble, faculty_assistant, firestore_faculty_repository
  shared/            providers (auth_provider), services (firestore_service, sound_service),
                     widgets (app_navigation, ble_readiness_banner, glass_card)
```
- [x] Split the old `lib/widgets/` dumping ground into the feature folders above.
- [x] Co-locate `providers/` with their features.
- [x] Add `lib/README.md` documenting each folder and cross-feature rules.

### 0.3 Fix documentation drift
- [x] Create/update linked docs: `docs/attendance-pilot.md`, `docs/device-binding.md`, `docs/legacy-locator-notes.md`, and `esp32/README.md`.
- [x] Update `README.md` "Current workflow", tech stack, validation commands, and limitations to match reality (including rotating 30-second HMAC beacon codes and `submitAttendance`).

**Validation:** `flutter analyze`, `flutter test`, `npm test --prefix functions`, `npm test --prefix test_rules`.

---

## Phase 1 — Anti-proxy / account integrity

Question from the pilot: "supposedly 1 phone 1 account, but I could log out and switch accounts." Current state:

- `device_bindings/{deviceId}` is **create-only and immutable** under `firestore.rules` (no client update/delete rule exists, so the catch-all denies both; only admin atomic force-unbind can clear a binding with the profile field). Registration creates the user doc and binding atomically; a second registration on the same device hits `permission-denied` and rolls back.
- Signing a second student into a bound phone passes Auth but fails `verifyCurrentSession` (server-sourced `deviceId` match + binding owner check) → restricted screen.
- Attendance receipts are now created **exclusively** by the `submitAttendance` Cloud Function (`asia-southeast1`, Admin SDK). `firestore.rules` sets `allow create: if false;` on `attendance` and denies all client access to `beacon_keys`. The function re-checks student role, `deactivated != true`, `users/{uid}.deviceId == deviceId`, `device_bindings/{deviceId}.uid == uid`, enrollment, session window, RSSI/dwell bounds, and the rotating 30-second HMAC-SHA256 beacon code.

### 1.1 Make the guarantee verifiable
- [ ] Deploy the current `firestore.rules`, `firestore.indexes.json`, and `submitAttendance` Cloud Function to the live Firebase project (Blaze plan required), provision per-room keys (`npm run provision-beacon`), flash the ESP32-C3 beacons, and run the manual regression: register student A and B on one phone → B refused; sign in as B on A's phone → restricted screen; spoofed `FindMoSer_Room305` without rotating code → rejected.
- [x] Automated proxy/binding/spoofing tests: `functions/test/validate.test.js` and `functions/test/beacon_code.test.js` verify device binding, deactivated accounts, forged/missing/wrong-room/replayed beacon codes, and window bounds; `test_rules/attendance.test.mjs` verifies clients cannot create `attendance` receipts directly and cannot read/write `beacon_keys`.

### 1.2 Close the remaining soft spots
- [x] Faculty/student coexistence: documented in `docs/device-binding.md` as a known pilot boundary (faculty accounts are never device-bound).
- [x] `device_change_requests` hardening: `findmoser-admin/js/users.js` provides the Device Requests queue, looks up the new device's current binding owner (`getDeviceBinding`), and runs atomic audited approve/reject batches storing `decidedAt`, `decidedBy`, and `previousDeviceId`.
- [ ] Optional: a separate append-only history collection for past device-change approvals (audit fields currently live on `device_change_requests/{uid}`).

### 1.3 Anti-proxy posture for the thesis
Keep claims honest per `README.md` and `docs/attendance-pilot.md`: rotating 30-second HMAC-SHA256 beacon codes verified server-side now block casual static-name spoofing (e.g., nRF Connect). They do **not** prevent live relay of a real beacon's current 30-second code, phone hand-over, or provide client binary attestation. State this as a limitations subsection, not a hidden weakness.

---

## Phase 2 — Admin flow (integrated with `findmoser-admin`)

The app-side gate (`account_access.dart`) fails closed for pending faculty.

- [x] **Faculty approval loop closure (FindMoSer side):** `RestrictedAccountScreen` auto-rechecks approval every 30 seconds (`Timer.periodic`) and on app resume, in addition to the manual recheck button.
- [x] **Device-change queue in the admin web app:** `findmoser-admin/dashboard.html` + `js/users.js` (`listenToDeviceRequests`, `getDeviceBinding`, `approveDeviceChange`, `rejectDeviceChange`) show pending requests with current binding owner lookup and atomic audited approve/reject batches.
- [x] **Account lookup in the admin app:** `dashboard.html` + `js/users.js` (`searchUsers`) support searching approvals and users by name/email, plus soft-deactivation (`setStudentDeactivated`) and atomic force-unbind (`forceUnbind`).
- [x] **Attendance overview tiles in the admin app:** `dashboard.html` + `js/attendance.js` display today's active session count (`statSessionsToday` / `Active Sessions Today`) and attendance count (`statRecordsToday` / `Attendance Today`).
- [x] **Guard `findmoser-admin` deployment:** `serviceAccountKey*.json` is git-ignored in both repos; `js/auth.js` (`guardPage()`) and `firestore.rules` enforce `role == 'admin'` for admin writes.

---

## Phase 3 — Faculty (teacher) flow improvements

In daily-use priority order:

- [x] **Close attendance from the session card:** `faculty_attendance_tab.dart` renders a `Close attendance` button directly on open session cards.
- [x] **Past sessions view:** `faculty_attendance_tab.dart` displays a `Previous sessions` section (latest 10 earlier sessions) for reviewing rosters, marks, and corrections.
- [x] **Date-range CSV export:** `_ExportRangeCard` + `AttendanceExportButton` in `faculty_attendance_tab.dart` export class attendance history over a selected `fromDate → toDate` range.
- [x] **Mark absent directly (policy decided & implemented):** closed sessions list students without receipts as `absent (no receipt)` in CSV exports with a `Source` column, and allow audited `attendance_marks` (`absent`/`late`/`excused`) without altering scan evidence.
- [x] **Open-attendance defaults + resilience** (`session_enrollment_sheet.dart`):
  - Defaults the attendance window to the class period length (`_defaultMinutes()`, clamped 10–240 min).
  - Preselects previously enrolled students and `class_codes/{code}/members` join-code members.
  - Explicit retry affordance (`Retry class code`) and non-blocking error state when code preparation fails.
  - Re-opening after a partial failure compares against stored enrollment in the transaction.
- [x] **Show the join code on the schedule card:** `faculty_schedule_tab.dart` displays `Class code: <joinCode>`.
- [x] **Time inputs:** `schedule_dialogs.dart` uses `showTimePicker` for start/end times with AM/PM display.
- [ ] **Duplicate class to another weekday:** not yet added in `schedule_dialogs.dart`.
- [ ] **Correction dialog reason-only edit:** same-status no-op is still rejected both client- and rules-side (acceptable for pilot).
- [x] **Delete schedule busy-state:** `_DeleteBlocker` prevents double-tap deletes in `schedule_dialogs.dart`.
- [x] **Silent 200-cap:** `session_enrollment_sheet.dart` displays `Class capacity reached: a session supports at most 200 students.` when full.

---

## Phase 4 — Student flow improvements

- [ ] **Attendance result feedback (push/in-app notifications):** old dormant notification tabs/providers were removed in Phase 0; FCM or in-app event notifications for confirmed/rejected receipts are not yet wired.
- [ ] **Kill the dead-end class picker:** the generic `Check attendance` button on `student_home_tab.dart` is still enabled when no open sessions exist (opens `class_picker_sheet.dart` with an empty state).
- [x] **One enrollment story:** `student_home_tab.dart` aligns copy around joining with the 6-character class code from faculty.
- [x] **Tap targets:** `AttendanceSessionCard` accepts `onCardTap` so the whole session card is tappable.
- [x] **Scan flow (trade-offs, anti-cheat preserved):**
  - `AttendanceDwellTracker` ignores momentary weak-signal dips while still expiring progress after the 3-second `maximumGap`.
  - Backgrounding stops an unfinished scan and `attendance_scan_screen.dart` displays a warning `SnackBar` on resume.
  - `attendance_provider.dart` collects rotating beacon codes during dwell and fails clearly if a beacon is still showing `NOCLK` or `SYNC`.
- [x] **Teachers tab dead ends:** old unreachable locator/detail cards removed; active `assistant/` tab provides deterministic faculty-presence lookup.
- **Startup latency note (by design):** 2.5 s splash + server verification gate every launch (fail-closed). Keep unless the pilot requires cached read-only startup.

---

## Phase 5 — AM/PM (12-hour) time display (completed)

Decision: **storage stays 24-hour `HH:mm`; only the display layer changes.**

- [x] Shared formatter in `core/campus_time.dart` (`CampusTime.clock12` and `CampusTime.hhmm12`).
- [x] Replaced manual `HH:mm` formatting across session cards, roster, `sharing_settings.dart`, `schedule_dialogs.dart`, and `chat_bubble.dart`.
- [x] Schedule input uses `showTimePicker` (follows device 12/24-hour system setting).
- [x] CSV exports keep 24-hour/ISO timestamps intentionally for evidence precision.

---

## Phase 6 — Validation and release hygiene

- [x] Automated validation suites cover all layers:
  - `flutter analyze && flutter test`
  - `npm test --prefix functions`
  - `npm test --prefix test_rules` (against local `demo-findmoser` emulator)
  - ESP32 firmware compile check (`esp32:esp32:esp32c3:PartitionScheme=huge_app` on core `4.0.0`)
- [x] Rules-first discipline maintained (`firestore.rules` denies direct client `attendance` creates and all `beacon_keys` access; tests verify before deploy).
- [ ] Deploy backend (`firebase deploy --only functions,firestore:rules,firestore:indexes` — Blaze plan required), provision room keys, flash ESP32-C3 beacons, build final release APK (`flutter build apk --release`), and collect physical classroom pilot results for Chapter 4.
- [ ] Keep the release signing key stable for the pilot (Android ID depends on it); only change keys with a formal device-binding migration plan.
- [ ] Optional: re-run UI preview capture (`PREVIEW_OUTPUT=/tmp/findmoser-ui-preview flutter test test/attendance_ui_test.dart`) when refreshing screenshots.
