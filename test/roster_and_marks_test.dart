import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:findmoser_app/core/app_theme.dart';
import 'package:findmoser_app/core/user_model.dart';
import 'package:findmoser_app/features/attendance/models/attendance_session_model.dart';
import 'package:findmoser_app/features/attendance/providers/attendance_sessions_provider.dart';
import 'package:findmoser_app/features/attendance/services/attendance_session_service.dart';
import 'package:findmoser_app/features/faculty/screens/attendance_roster_screen.dart';
import 'package:findmoser_app/features/schedule/services/roster_service.dart';

class _StubStudentDirectory extends AttendanceSessionService {
  _StubStudentDirectory(FakeFirebaseFirestore db) : super(db: db);

  @override
  Stream<List<AppUser>> streamStudents() => Stream.value(const [
    AppUser(
      uid: 'student-1',
      displayName: 'Ana Cruz',
      email: 'ana@example.test',
      role: 'student',
      department: 'BSIT',
      schoolId: '2023-00123',
    ),
  ]);
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test(
    'parseCSV handles quoted commas and skips invalid school IDs with slash',
    () {
      final service = RosterService(db: FakeFirebaseFirestore());
      final entries = service.parseCSV(
        'School ID,Student Name\n'
        '2023-00123,"Dela Cruz, Juan"\n'
        '2023/00456,Invalid Slash\n'
        '2023-00789,Maria Santos\n',
      );
      expect(entries, hasLength(2));
      expect(entries[0].schoolId, '2023-00123');
      expect(entries[0].studentName, 'Dela Cruz, Juan');
      expect(entries[1].schoolId, '2023-00789');
      expect(entries[1].studentName, 'Maria Santos');
    },
  );

  test(
    'importRoster preserves existing linked entries and syncLinks matches schoolId',
    () async {
      final db = FakeFirebaseFirestore();
      final service = RosterService(db: db);

      await db.collection('users').doc('student-uid-1').set({
        'displayName': 'Ana Cruz',
        'email': 'ana@example.test',
        'role': 'student',
        'department': 'BSIT',
        'schoolId': '2023-00123',
      });

      await service.importRoster(
        facultyId: 'faculty-1',
        classId: 'class-1',
        entries: const [
          RosterEntry(schoolId: '2023-00123', studentName: 'Ana Cruz'),
          RosterEntry(schoolId: '2023-00999', studentName: 'Unregistered'),
        ],
      );

      final linkedCount = await service.syncLinks(
        facultyId: 'faculty-1',
        classId: 'class-1',
      );
      expect(linkedCount, 1);

      // Re-importing the CSV must keep student-uid-1 linked.
      await service.importRoster(
        facultyId: 'faculty-1',
        classId: 'class-1',
        entries: const [
          RosterEntry(schoolId: '2023-00123', studentName: 'Ana Cruz Updated'),
        ],
      );

      final linkedIds = await service.getLinkedStudentIds(
        'faculty-1',
        'class-1',
      );
      expect(linkedIds, ['student-uid-1']);
      final doc = await db
          .doc('users/faculty-1/class_schedule/class-1/roster/2023-00123')
          .get();
      expect(doc.data()?['status'], 'linked');
      expect(doc.data()?['uid'], 'student-uid-1');
      expect(doc.data()?['studentName'], 'Ana Cruz Updated');
    },
  );

  testWidgets(
    'Save mark button submits after entering a 10+ char reason without changing dropdown',
    (tester) async {
      final db = FakeFirebaseFirestore();
      final session = AttendanceSession(
        id: 'sess-1',
        facultyId: 'faculty-1',
        classId: 'class-1',
        subject: 'IT 101',
        roomId: 'Room305',
        date: '2026-10-07',
        openedAt: DateTime.now().subtract(const Duration(hours: 1)),
        closesAt: DateTime.now().subtract(const Duration(minutes: 10)),
        status: 'closed',
        enrolledStudentIds: const ['student-1'],
      );
      await db.collection('attendance_sessions').doc('sess-1').set({
        'facultyId': 'faculty-1',
        'classId': 'class-1',
        'subject': 'IT 101',
        'roomId': 'Room305',
        'date': '2026-10-07',
        'status': 'closed',
        'enrolledStudentIds': ['student-1'],
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionServiceProvider.overrideWithValue(_StubStudentDirectory(db)),
            facultySessionsProvider.overrideWith(
              (ref) => Stream.value([session]),
            ),
            sessionRecordsProvider('sess-1').overrideWith(
              (ref) => Stream.value(const []),
            ),
            sessionMarksProvider((
              facultyId: 'faculty-1',
              sessionId: 'sess-1',
            )).overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: AttendanceRosterScreen(session: session),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Record attendance'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Record attendance'));
      await tester.pumpAndSettle();

      final reasonField = find.widgetWithText(
        TextFormField,
        'Reason for this mark',
      );
      await tester.enterText(
        reasonField,
        'Student was absent during roll call.',
      );
      await tester.ensureVisible(find.text('Save mark'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save mark'));
      await tester.pumpAndSettle();

      final saved = await db
          .collection('attendance_marks')
          .doc('sess-1_student-1')
          .get();
      expect(saved.exists, isTrue);
      expect(saved.data()?['attendanceStatus'], 'absent');
      expect(saved.data()?['reason'], 'Student was absent during roll call.');
      expect(saved.data()?['studentName'], 'Ana Cruz');
    },
  );

  testWidgets(
    'bulk Mark 1 remaining records an audited mark for remaining student',
    (tester) async {
      final db = FakeFirebaseFirestore();
      final session = AttendanceSession(
        id: 'sess-bulk-ui',
        facultyId: 'faculty-1',
        classId: 'class-1',
        subject: 'IT 101',
        roomId: 'Room305',
        date: '2026-10-07',
        openedAt: DateTime.now().subtract(const Duration(hours: 1)),
        closesAt: DateTime.now().subtract(const Duration(minutes: 10)),
        status: 'closed',
        enrolledStudentIds: const ['student-1'],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionServiceProvider.overrideWithValue(_StubStudentDirectory(db)),
            facultySessionsProvider.overrideWith(
              (ref) => Stream.value([session]),
            ),
            sessionRecordsProvider('sess-bulk-ui').overrideWith(
              (ref) => Stream.value(const []),
            ),
            sessionMarksProvider((
              facultyId: 'faculty-1',
              sessionId: 'sess-bulk-ui',
            )).overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: AttendanceRosterScreen(session: session),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Mark 1 remaining'));
      await tester.tap(find.text('Mark 1 remaining'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Reason for this mark'),
        'Roll call completed with no receipt.',
      );
      await tester.ensureVisible(find.text('Save mark'));
      await tester.tap(find.text('Save mark'));
      await tester.pumpAndSettle();

      final saved = await db
          .collection('attendance_marks')
          .doc('sess-bulk-ui_student-1')
          .get();
      expect(saved.exists, isTrue);
      expect(saved.data()?['attendanceStatus'], 'absent');
      expect(saved.data()?['studentName'], 'Ana Cruz');
    },
  );
}
