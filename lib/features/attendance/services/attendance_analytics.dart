import '../models/attendance_mark_model.dart';
import '../models/attendance_model.dart';
import '../models/attendance_session_model.dart';

class SubjectAttendanceStats {
  final String subject;
  final int present;
  final int late;
  final int excused;
  final int absent;

  const SubjectAttendanceStats({
    required this.subject,
    required this.present,
    required this.late,
    required this.excused,
    required this.absent,
  });

  int get total => present + late + excused + absent;
  double get attendanceRate =>
      total == 0 ? 0 : (present + late + excused) / total;
  bool get needsAttention => absent >= 3;
}

class StudentAttendanceSummary {
  final int present;
  final int late;
  final int excused;
  final int absent;
  final List<SubjectAttendanceStats> bySubject;

  const StudentAttendanceSummary({
    required this.present,
    required this.late,
    required this.excused,
    required this.absent,
    required this.bySubject,
  });

  int get total => present + late + excused + absent;
  double get attendanceRate =>
      total == 0 ? 0 : (present + late + excused) / total;
}

class StudentAbsenceAlert {
  final String studentId;
  final String studentName;
  final int absentCount;
  final int lateCount;
  final int presentCount;
  final int excusedCount;
  final int totalSessions;

  const StudentAbsenceAlert({
    required this.studentId,
    required this.studentName,
    required this.absentCount,
    required this.lateCount,
    required this.presentCount,
    required this.excusedCount,
    required this.totalSessions,
  });
}

class ClassAttendanceSummary {
  final int sessionCount;
  final int totalSlots;
  final int present;
  final int late;
  final int excused;
  final int absent;
  final List<StudentAbsenceAlert> flaggedStudents;

  const ClassAttendanceSummary({
    required this.sessionCount,
    required this.totalSlots,
    required this.present,
    required this.late,
    required this.excused,
    required this.absent,
    required this.flaggedStudents,
  });

  double get averageAttendanceRate =>
      totalSlots == 0 ? 0 : (present + late + excused) / totalSlots;
}

class _MutableCounts {
  int present = 0;
  int late = 0;
  int excused = 0;
  int absent = 0;

  void add(String status) {
    switch (status) {
      case 'present':
        present++;
      case 'late':
        late++;
      case 'excused':
        excused++;
      default:
        absent++;
    }
  }
}

/// Pure analytics helpers for student standing and faculty class summaries.
class AttendanceAnalytics {
  AttendanceAnalytics._();

  static StudentAttendanceSummary summarizeStudent({
    required List<AttendanceRecord> records,
    required List<AttendanceMark> marks,
  }) {
    final bySession = <String, ({String subject, String status})>{};

    // Faculty marks first; synced scan receipts take precedence if both exist.
    for (final mark in marks) {
      final key = mark.sessionId.isNotEmpty ? mark.sessionId : 'mark:${mark.id}';
      bySession[key] = (subject: mark.subject, status: mark.status);
    }
    for (final record in records) {
      if (!record.isSynced) continue;
      final key =
          record.sessionId.isNotEmpty ? record.sessionId : 'rec:${record.id}';
      bySession[key] = (
        subject: record.subject,
        status: record.attendanceStatus,
      );
    }

    final overall = _MutableCounts();
    final subjects = <String, _MutableCounts>{};
    for (final entry in bySession.values) {
      overall.add(entry.status);
      subjects.putIfAbsent(entry.subject, _MutableCounts.new).add(entry.status);
    }

    final subjectStats = subjects.entries
        .map(
          (e) => SubjectAttendanceStats(
            subject: e.key,
            present: e.value.present,
            late: e.value.late,
            excused: e.value.excused,
            absent: e.value.absent,
          ),
        )
        .toList()
      ..sort((a, b) => a.subject.compareTo(b.subject));

    return StudentAttendanceSummary(
      present: overall.present,
      late: overall.late,
      excused: overall.excused,
      absent: overall.absent,
      bySubject: subjectStats,
    );
  }

  static ClassAttendanceSummary summarizeClass({
    required List<AttendanceSession> sessions,
    required List<AttendanceRecord> records,
    required List<AttendanceMark> marks,
    Map<String, String> studentNames = const {},
  }) {
    final closedSessions = sessions
        .where((s) => s.status == 'closed' || !s.isOpen)
        .toList();
    final receiptBySlot = <String, AttendanceRecord>{
      for (final r in records)
        if (r.isSynced && r.sessionId.isNotEmpty)
          '${r.sessionId}_${r.studentId}': r,
    };
    final markBySlot = <String, AttendanceMark>{
      for (final m in marks) '${m.sessionId}_${m.studentId}': m,
    };

    final overall = _MutableCounts();
    final perStudent = <String, _MutableCounts>{};
    final resolvedNames = <String, String>{...studentNames};
    var totalSlots = 0;

    for (final session in closedSessions) {
      final uniqueEnrolled = session.enrolledStudentIds.toSet();
      for (final studentId in uniqueEnrolled) {
        totalSlots++;
        final slotKey = '${session.id}_$studentId';
        final receipt = receiptBySlot[slotKey];
        final mark = markBySlot[slotKey];
        final String status;
        if (receipt != null) {
          status = receipt.attendanceStatus;
          if (receipt.studentName.trim().isNotEmpty) {
            resolvedNames.putIfAbsent(studentId, () => receipt.studentName);
          }
        } else if (mark != null) {
          status = mark.status;
          final markName = mark.studentName?.trim() ?? '';
          if (markName.isNotEmpty) {
            resolvedNames.putIfAbsent(studentId, () => markName);
          }
        } else {
          status = 'absent';
        }
        overall.add(status);
        perStudent.putIfAbsent(studentId, _MutableCounts.new).add(status);
      }
    }

    final flagged = perStudent.entries
        .where((e) => e.value.absent >= 2)
        .map(
          (e) => StudentAbsenceAlert(
            studentId: e.key,
            studentName: resolvedNames[e.key] ?? e.key,
            absentCount: e.value.absent,
            lateCount: e.value.late,
            presentCount: e.value.present,
            excusedCount: e.value.excused,
            totalSessions:
                e.value.present +
                e.value.late +
                e.value.excused +
                e.value.absent,
          ),
        )
        .toList()
      ..sort((a, b) {
        final byAbsences = b.absentCount.compareTo(a.absentCount);
        return byAbsences != 0
            ? byAbsences
            : a.studentName.compareTo(b.studentName);
      });

    return ClassAttendanceSummary(
      sessionCount: closedSessions.length,
      totalSlots: totalSlots,
      present: overall.present,
      late: overall.late,
      excused: overall.excused,
      absent: overall.absent,
      flaggedStudents: flagged,
    );
  }
}
