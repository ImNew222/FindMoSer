/// App-wide constants for FindMoSer
class AppConstants {
  AppConstants._();

  // ─── App Info ───
  static const String appName = 'FindMoSer';
  static const String appTagline = 'Classroom attendance, verified nearby.';
  static const String appVersion = '1.0.0';
  static const String schoolName = 'Cebu Eastern College Inc.';

  // ─── BLE Beacon ───
  static const String blePrefix = 'FindMoSer_';
  static const String bleServiceUUID = '0000FADE-0000-1000-8000-00805F9B34FB';

  /// Rotating beacon code, carried as BLE manufacturer data. Must match the
  /// ESP32 firmware (CODE_COMPANY_ID / CODE_VERSION).
  static const int beaconCodeCompanyId = 0xFFFF;
  static const int beaconCodeVersion = 1;

  /// Keep in sync with REGION in functions/index.js.
  static const String functionsRegion = 'asia-southeast1';

  /// Free Spark plan submits attendance directly to Firestore (validated by
  /// `firestore.rules`). Switch to `true` after upgrading to Blaze and
  /// deploying `functions/` (`submitAttendance`) to enforce rotating HMAC codes.
  static const bool useCloudFunctionSubmission = false;

  // ─── Firestore Collections ───
  static const String usersCollection = 'users';
  static const String roomsCollection = 'rooms';
  static const String locationsCollection = 'locations';
  static const String locationHistoryCollection = 'location_history';
  static const String predictionsCollection = 'predictions';
  static const String attendanceCollection = 'attendance';

  // ─── User Roles ───
  static const String roleStudent = 'student';
  static const String roleFaculty = 'faculty';
  static const String roleAdmin = 'admin';

  // ─── Attendance BLE Settings ───
  /// Default unrestricted RSSI floor (-127 dBm) so brief RF dips or spikes
  /// never reset attendance attempts during testing. Individual rooms may set
  /// an optional calibrated `rssiThreshold` in Firestore (`rooms/{roomId}` /
  /// `beacon_keys/{roomId}`).
  static const int attendanceRssiThreshold = -127;

  /// How many seconds the student must stay near the beacon
  static const int attendanceDwellSeconds = 15;

  /// Scan duration for attendance check (seconds)
  static const int attendanceScanDurationSec = 8;

  // ─── CEC Departments ───
  static const List<String> departments = [
    'BSIT',
    'BSCS',
    'BSBA',
    'BSA',
    'BSED',
    'BEED',
    'BSCrim',
    'BSHM',
    'ABPolSci',
    'Other',
  ];

  // ─── Timing ───
  static const int splashDurationMs = 1200;
  static const int locationUpdateIntervalSec = 30;
  static const int bleeScanDurationSec = 5;
}
