import 'package:flutter_test/flutter_test.dart';
import 'package:findmoser_app/features/attendance/models/attendance_mark_model.dart';
import 'package:findmoser_app/features/attendance/models/attendance_model.dart';
import 'package:findmoser_app/features/attendance/models/attendance_session_model.dart';
import 'package:findmoser_app/features/attendance/services/attendance_analytics.dart';

AttendanceRecord _record({
  required String sessionId,
  required String studentId,
  String studentName = 'Ana',
  String subject = 'IT 101',
  String status = 'present',
  bool synced = true,
}) => AttendanceRecord(
  id: '${sessionId}_$studentId',
  studentId: studentId,
  studentName: studentName,
  facultyId: 'fac-1',
  classId: 'cls-1',
  sessionId: sessionId,
  subject: subject,
  beaconId: 'FindMoSer_Room305',
  roomId: 'Room305',
  zoneName: 'Room305',
  rssi: -65,
  dwellSeconds: 15,
  deviceId: 'dev-1',
  localTimestamp: DateTime.utc(2026, 10, 7, 1),
  serverTimestamp: synced ? DateTime.utc(2026, 10, 7, 1) : null,
  syncStatus: synced ? SyncStatus.synced : SyncStatus.pending,
  date: '2026-10-07',
  attendanceStatus: status,
);

AttendanceMark _mark({
  required String sessionId,
  required String studentId,
  String studentName = 'Ana',
  String subject = 'IT 101',
  String status = 'absent',
}) => AttendanceMark(
  id: '${sessionId}_$studentId',
  facultyId: 'fac-1',
  studentId: studentId,
  sessionId: sessionId,
  subject: subject,
  status: status,
  reason: 'Recorded after session closed.',
  markedAt: DateTime.utc(2026, 10, 7, 2),
  studentName: studentName,
);

AttendanceSession _session(
  String id,
  List<String> enrolled, {
  String status = 'closed',
}) => AttendanceSession(
  id: id,
  facultyId: 'fac-1',
  classId: 'cls-1',
  subject: 'IT 101',
  roomId: 'Room305',
  date: '2026-10-07',
  openedAt: DateTime.utc(2026, 10, 7, 1),
  closesAt: DateTime.utc(2026, 10, 7, 2),
  status: status,
  enrolledStudentIds: enrolled,
);

void main() {
  test(
    'summarizeStudent prefers synced receipts over marks and flags 3+ absences per subject',
    () {
      final summary = AttendanceAnalytics.summarizeStudent(
        records: [
          _record(sessionId: 's1', studentId: 'u1', status: 'present'),
          _record(sessionId: 's2', studentId: 'u1', status: 'late'),
          // Unsynced record should be ignored so mark remains visible.
          _record(
            sessionId: 's3',
            studentId: 'u1',
            status: 'present',
            synced: false,
          ),
        ],
        marks: [
          // Should be overridden by synced receipt s1.
          _mark(sessionId: 's1', studentId: 'u1', status: 'absent'),
          _mark(sessionId: 's3', studentId: 'u1', status: 'absent'),
          _mark(
            sessionId: 's4',
            studentId: 'u1',
            subject: 'Math',
            status: 'absent',
          ),
          _mark(
            sessionId: 's5',
            studentId: 'u1',
            subject: 'Math',
            status: 'absent',
          ),
          _mark(
            sessionId: 's6',
            studentId: 'u1',
            subject: 'Math',
            status: 'absent',
          ),
        ],
      );

      expect(summary.present, 1);
      expect(summary.late, 1);
      expect(summary.excused, 0);
      expect(summary.absent, 4);
      expect(summary.total, 6);
      expect(summary.attendanceRate, closeTo(2 / 6, 0.0001));

      final it = summary.bySubject.singleWhere((s) => s.subject == 'IT 101');
      final math = summary.bySubject.singleWhere((s) => s.subject == 'Math');
      expect(it.needsAttention, isFalse);
      expect(math.needsAttention, isTrue);
      expect(math.absent, 3);
    },
  );

  test(
    'summarizeClass counts receipts, marks, no-evidence absences, and flags 2+ absences',
    () {
      final summary = AttendanceAnalytics.summarizeClass(
        sessions: [
          _session('s1', ['a', 'b', 'c']),
          _session('s2', ['a', 'b', 'c']),
        ],
        records: [
          _record(
            sessionId: 's1',
            studentId: 'a',
            studentName: 'Alice',
            status: 'present',
          ),
          _record(
            sessionId: 's2',
            studentId: 'a',
            studentName: 'Alice',
            status: 'late',
          ),
          _record(
            sessionId: 's1',
            studentId: 'b',
            studentName: 'Bob',
            status: 'excused',
          ),
        ],
        marks: [
          _mark(
            sessionId: 's1',
            studentId: 'c',
            studentName: 'Charlie',
            status: 'absent',
          ),
        ],
        studentNames: const {'b': 'Bob', 'c': 'Charlie'},
      );

      expect(summary.sessionCount, 2);
      expect(summary.totalSlots, 6);
      expect(summary.present, 1);
      expect(summary.late, 1);
      expect(summary.excused, 1);
      expect(summary.absent, 3); // b: s2 no receipt; c: s1 mark + s2 no receipt
      expect(summary.averageAttendanceRate, closeTo(3 / 6, 0.0001));
      expect(summary.flaggedStudents, hasLength(1));
      expect(summary.flaggedStudents.single.studentId, 'c');
      expect(summary.flaggedStudents.single.studentName, 'Charlie');
      expect(summary.flaggedStudents.single.absentCount, 2);
    },
  );
}
