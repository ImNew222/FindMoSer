# lib/ layout guide

Attendance-first codebase: IoT beacon scanning (ESP32-C3 `FindMoSer_<Room>` with rotating 30-second HMAC-SHA256 codes) + `submitAttendance` Cloud Function (`asia-southeast1`) + Firestore receipts for students, faculty and admin.

## core/
App-wide primitives that every feature may import.
- `app_constants.dart` — collection names, BLE prefix, thresholds (`attendanceDwellSeconds: 15`, unrestricted default RSSI `-127` with optional per-room calibration), rotating beacon code constants (`beaconCodeCompanyId`, `beaconCodeVersion`), `functionsRegion` (`asia-southeast1`), and route durations.
- `app_routes.dart` — the only named routes: splash, login, register, account-access.
- `app_theme.dart` — soft neumorphic theme.
- `campus_time.dart` — Cebu (UTC+8) wall-clock/campus date. All session days/exports use this.
- `firebase_options.dart` — generated Firebase config.
- `user_model.dart` — `AppUser` (role, facultyApproved, deviceId).
- `room_model.dart` — room→beacon mapping.

## features/
- **auth/** — identity and devices: splash/login/register/account-access screens, `auth_service`, the fail-closed `account_access` gate, `device_id_service`, `device_change_service`, profile panel + gradient button.
- **attendance/** — the pilot itself. `models/` (receipt, `attendance_mark_model`, session, `beacon_code` with `BeaconCode`/`BeaconCodeCollector`, schedule/JoinCode), `services/` (`attendance_service` submitting via `cloud_functions` `submitAttendance` with durable outbox retries, dwell tracker, session open/close/correct, BLE scanner), `providers/` (live attendance streams, campus clock, scan notifier collecting rotating codes during dwell), `screens/student/` (dashboard, scan screen, home/attendance/profile tabs), `widgets/` (cards, class picker, join dialog, enrollment sheet, dwell ring, export button).
- **faculty/** — faculty role UI only: dashboard, home/attendance tabs, live roster screen with receipt corrections and post-close audited `attendance_marks`.
- **schedule/** — faculty schedule tab, `roster_service`, dialogs (add/delete class, join code), and `roster_sheet`.
- **assistant/** — student chat that answers "where is this teacher" from `faculty_presence` (Firestore, server-sourced; deterministic, no LLM).
- **presence/** — faculty-side sharing: presence service/provider, `ble_provider` (scanner + `FacultyLocationUpdater`), `location_policy`, forecasts (AVL predictor), sharing settings widget.

## shared/
- `services/firestore_service.dart` — profile/schedule/location facade bridging features.
- `services/sound_service.dart` — UI feedback audio (tap, scan start, success, error).
- `providers/auth_provider.dart` — auth state, current user/profile streams.
- `widgets/` — `app_navigation` (labeled nav/rail), `ble_readiness_banner` (permission stepper), and `glass_card` (shared surface container).

## Cross-feature rules
- Import across features explicitly (`../attendance/services/...`); never reach into another feature's private subfolder.
- Server is authoritative: reads before acting come from `Source.server` (see `auth_service.verifyCurrentSession`, `firestore_faculty_repository`).
- Detailed processes: `docs/attendance-pilot.md`.
