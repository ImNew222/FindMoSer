import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../../../core/app_constants.dart';
import '../models/attendance_mark_model.dart';
import '../models/attendance_model.dart';
import '../models/attendance_session_model.dart';
import '../models/beacon_code.dart';
import 'attendance_outbox.dart';
import '../../../core/campus_time.dart';

class AttendancePendingException implements Exception {
  const AttendancePendingException();
  @override
  String toString() =>
      'Upload is still pending. Reconnect and check your attendance receipts.';
}

class _ValidatedSession {
  final AttendanceSession session;
  final String deviceId, studentName;
  final int rssiThreshold;
  final DateTime checkedAt;
  _ValidatedSession(
    this.session,
    this.deviceId,
    this.studentName, {
    this.rssiThreshold = AppConstants.attendanceRssiThreshold,
  }) : checkedAt = DateTime.now();
}

/// Delivers one receipt to the server. Resolves only after the server has
/// stored it; throws [FirebaseException] (or a subclass) otherwise.
typedef AttendanceSubmitter = Future<void> Function(AttendanceRecord record);

/// Production submitter: the `submitAttendance` Cloud Function verifies the
/// rotating beacon code and writes the receipt. Clients cannot create
/// attendance documents directly (Firestore rules deny it).
Future<void> submitViaCloudFunction(AttendanceRecord record) async {
  final callable = FirebaseFunctions.instanceFor(
    region: AppConstants.functionsRegion,
  ).httpsCallable('submitAttendance');
  await callable.call<Map<String, dynamic>>({
    'sessionId': record.sessionId,
    'deviceId': record.deviceId,
    'rssi': record.rssi,
    'dwellSeconds': record.dwellSeconds,
    'localTimestampMs': record.localTimestamp.millisecondsSinceEpoch,
    'observations': record.beaconCodes.map((c) => c.toMap()).toList(),
  });
}

/// Server-authorized sessions; durable local receipts never imply acceptance.
class AttendanceService {
  final FirebaseFirestore _db;
  final AttendanceOutbox _outbox;
  final AttendanceSubmitter _submitter;
  final bool _requireBeaconCode;
  final String? Function() _currentUid;
  final _validated = <String, _ValidatedSession>{};
  final _writes = <String, Future<String>>{};
  final _recovering = <String>{};

  AttendanceService({
    FirebaseFirestore? db,
    AttendanceOutbox? outbox,
    String? Function()? currentUid,
    AttendanceSubmitter? submitter,
    bool? requireBeaconCode,
  }) : _db = db ?? FirebaseFirestore.instance,
       _outbox = outbox ?? AttendanceOutbox(),
       _requireBeaconCode =
           requireBeaconCode ?? AppConstants.useCloudFunctionSubmission,
       _currentUid =
           currentUid ?? (() => FirebaseAuth.instance.currentUser?.uid),
       _submitter =
           submitter ??
           (AppConstants.useCloudFunctionSubmission
               ? submitViaCloudFunction
               : (record) => (db ?? FirebaseFirestore.instance)
                     .collection('attendance')
                     .doc(record.id)
                     .set(record.toFirestore()));

  static String recordId(String sessionId, String studentId) =>
      '${sessionId}_$studentId';

  static const _server = GetOptions(source: Source.server);
  static const _cache = GetOptions(source: Source.cache);

  static bool _transient(Object error) =>
      error is TimeoutException ||
      (error is FirebaseException &&
          const {
            'unavailable',
            'deadline-exceeded',
            'network-request-failed',
            // Cloud Functions reports a dropped connection as `internal`.
            'internal',
          }.contains(error.code));

  /// Server-first read with a local cache fallback so scanning keeps working
  /// offline; the server still re-validates the receipt when it syncs.
  /// Returns null when offline and the document was never cached on this phone.
  Future<DocumentSnapshot<Map<String, dynamic>>?> _read(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      // Short server window so every cached fallback still fits inside the
      // preflight budget even when the network hangs instead of erroring,
      // which is common on Wi-Fi portals and house connections.
      return await ref.get(_server).timeout(const Duration(seconds: 4));
    } catch (error) {
      if (!_transient(error)) rethrow;
      try {
        return await ref.get(_cache);
      } catch (_) {
        return null;
      }
    }
  }

  Future<DocumentSnapshot<Map<String, dynamic>>> _readRequired(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    final snapshot = await _read(ref);
    if (snapshot == null) {
      throw StateError(
        'No internet and this phone has not cached this class yet. Connect once, then retry.',
      );
    }
    return snapshot;
  }

  Future<AttendanceSession> preflightSession({
    required String sessionId,
    required String studentId,
    required String deviceId,
  }) async {
    if (_currentUid() != studentId || sessionId.isEmpty) {
      throw StateError('Sign in to check attendance.');
    }
    final profile = (await _readRequired(
      _db.collection('users').doc(studentId),
    )).data();
    final binding = (await _readRequired(
      _db.collection('device_bindings').doc(deviceId),
    )).data();
    if (profile?['role'] != 'student' ||
        profile?['deviceId'] != deviceId ||
        binding?['uid'] != studentId) {
      throw StateError(
        'This account is not registered to this phone. Request a device change from the project team.',
      );
    }
    final doc = await _readRequired(
      _db.collection('attendance_sessions').doc(sessionId),
    );
    if (!doc.exists) {
      throw StateError('This attendance session no longer exists.');
    }
    final session = AttendanceSession.fromFirestore(doc);
    var enrolled = session.isOpen && session.enrolledStudentIds.contains(studentId);
    if (!enrolled && session.isOpen && session.joinCode != null) {
      // A student who joined through the class code after the roster was
      // frozen is welcome the moment the code confirms their membership.
      final memberDoc = await _read(
        _db
            .collection('class_codes')
            .doc(session.joinCode)
            .collection('members')
            .doc(studentId),
      );
      enrolled = memberDoc?.exists ?? false;
    }
    if (!session.isOpen || !enrolled) {
      throw StateError(
        'Attendance is closed or you are not enrolled in this session.',
      );
    }
    final existing = await _read(
      _db.collection('attendance').doc(recordId(sessionId, studentId)),
    );
    if (existing?.exists ?? false) {
      throw StateError(
        'Your attendance is already confirmed for this session.',
      );
    }
    var roomRssiThreshold = AppConstants.attendanceRssiThreshold;
    try {
      final roomDoc = await _read(_db.collection('rooms').doc(session.roomId));
      final rawThreshold = roomDoc?.data()?['rssiThreshold'];
      if (rawThreshold is num) {
        final parsed = rawThreshold.toInt();
        if (parsed >= -127 && parsed <= -20) {
          roomRssiThreshold = parsed;
        }
      }
    } catch (_) {
      // Optional per-room threshold; fall back to unrestricted default.
    }
    _validated[recordId(sessionId, studentId)] = _ValidatedSession(
      session,
      deviceId,
      profile!['displayName'] as String,
      rssiThreshold: roomRssiThreshold,
    );
    return session;
  }

  int rssiThresholdForSession(String sessionId, String studentId) =>
      _validated[recordId(sessionId, studentId)]?.rssiThreshold ??
      AppConstants.attendanceRssiThreshold;

  Future<String> recordAttendance({
    required String sessionId,
    required String studentId,
    required String studentName,
    required String facultyId,
    required String classId,
    required String subject,
    required String beaconId,
    required String roomId,
    required String zoneName,
    required int rssi,
    required int dwellSeconds,
    required String deviceId,
    List<BeaconCode> beaconCodes = const [],
  }) async {
    final id = recordId(sessionId, studentId);
    if (_requireBeaconCode && beaconCodes.isEmpty) {
      throw StateError(
        'No verified code was received from the classroom beacon. Check that '
        'its screen shows CODE (not NOCLK), then scan again.',
      );
    }
    if (_currentUid() != studentId) {
      throw StateError('Your sign-in changed. Start a new scan.');
    }
    if (_writes.containsKey(id)) return _writes[id]!;
    var context = _validated[id];
    if (context == null) {
      await preflightSession(
        sessionId: sessionId,
        studentId: studentId,
        deviceId: deviceId,
      );
      context = _validated[id]!;
    }
    final session = context.session;
    if (DateTime.now().difference(context.checkedAt) >
            const Duration(minutes: 2) ||
        !session.isOpen) {
      throw StateError('Session verification expired. Start a new scan.');
    }
    if (context.deviceId != deviceId ||
        roomId != session.roomId ||
        beaconId != '${AppConstants.blePrefix}${session.roomId}' ||
        facultyId != session.facultyId ||
        classId != session.classId ||
        rssi < context.rssiThreshold ||
        rssi > 0 ||
        dwellSeconds < AppConstants.attendanceDwellSeconds ||
        dwellSeconds > 120) {
      throw StateError(
        'The scan does not match the enrolled classroom or proximity requirement.',
      );
    }
    final localNow = DateTime.now();
    final attendanceStatus = session.isLateAt(localNow) ? 'late' : 'present';
    final record = AttendanceRecord(
      id: id,
      sessionId: sessionId,
      studentId: studentId,
      studentName: context.studentName,
      facultyId: session.facultyId,
      classId: session.classId,
      subject: session.subject,
      beaconId: beaconId,
      roomId: session.roomId,
      zoneName: session.roomId,
      rssi: rssi,
      dwellSeconds: dwellSeconds,
      deviceId: deviceId,
      localTimestamp: localNow,
      date: session.date,
      attendanceStatus: attendanceStatus,
      beaconCodes: beaconCodes,
    );
    await _outbox.put(record);
    return _submit(record);
  }

  Future<String> _submit(AttendanceRecord record) {
    final inFlight = _writes[record.id];
    if (inFlight != null) return inFlight;
    final future = _send(record);
    _writes[record.id] = future;
    return future;
  }

  Future<String> _send(AttendanceRecord record) async {
    try {
      if (_currentUid() != record.studentId) {
        throw StateError('Sign in to the account that submitted this record.');
      }
      try {
        // Resolves only after server acknowledgement. Offline or stalled
        // uploads time out into a durable pending receipt instead of spinning
        // forever; recovery reconciles them later.
        await _submitter(record).timeout(const Duration(seconds: 15));
      } catch (error) {
        // Firestore may have accepted a persisted write before an outbox retry.
        // Read confirmation without rewriting the original scan evidence.
        if (_currentUid() == record.studentId) {
          try {
            final existing = await _db
                .collection('attendance')
                .doc(record.id)
                .get(_server)
                .timeout(const Duration(seconds: 10));
            if (existing.exists &&
                AttendanceRecord.fromFirestore(existing).isSynced) {
              await _removeReceipt(record);
              return record.id;
            }
          } catch (_) {
            /* Preserve the original submission outcome. */
          }
        }
        final transient = _transient(error);
        try {
          await _outbox.put(
            transient
                ? record
                : record.copyWith(
                    syncStatus: SyncStatus.failed,
                    failureReason:
                        'Not confirmed: ${error is FirebaseException ? (error.message ?? error.code) : error.toString().replaceFirst('Bad state: ', '')}',
                  ),
          );
        } catch (localError) {
          debugPrint('Could not update local attendance receipt: $localError');
        }
        if (transient) throw const AttendancePendingException();
        rethrow;
      }
      // Local cleanup must never turn an acknowledged server write into a failure.
      await _removeReceipt(record);
      return record.id;
    } finally {
      _writes.remove(record.id);
      _validated.remove(record.id);
    }
  }

  Future<void> _removeReceipt(AttendanceRecord record) async {
    try {
      await _outbox.remove(record.studentId, record.id);
    } catch (error) {
      // A later server snapshot/restart reconciles this stale local receipt.
      debugPrint(
        'Attendance confirmed; local receipt cleanup deferred: $error',
      );
    }
  }

  /// Restart recovery retries pending receipts only; rejected evidence requires
  /// a fresh scan. Rules recheck the current session and device registration.
  Future<void> _recover(String uid) async {
    if (!_recovering.add(uid)) return;
    try {
      for (final item in await _outbox.read(uid)) {
        if (_currentUid() != uid) return;
        if (item.syncStatus != SyncStatus.pending ||
            _writes.containsKey(item.id)) {
          continue;
        }
        unawaited(_recoverOne(item));
      }
    } catch (error) {
      // Corrupted local data (e.g. FormatException) must not escape as an
      // uncaught zone error; the stream already surfaces outbox read failures.
      debugPrint('Outbox recovery skipped: $error');
    } finally {
      _recovering.remove(uid);
    }
  }

  Future<void> _recoverOne(AttendanceRecord item) async {
    try {
      final server = await _db
          .collection('attendance')
          .doc(item.id)
          .get(const GetOptions(source: Source.server));
      if (server.exists && AttendanceRecord.fromFirestore(server).isSynced) {
        await _outbox.remove(item.studentId, item.id);
      } else if (_currentUid() == item.studentId) {
        await _submit(item);
      }
    } on FirebaseException catch (e) {
      if (!_transient(e)) {
        await _outbox.put(
          item.copyWith(
            syncStatus: SyncStatus.failed,
            failureReason: 'Not confirmed: ${e.message ?? e.code}',
          ),
        );
      }
    } catch (_) {
      /* Pending remains visible if local recovery cannot finish. */
    }
  }

  /// Retries locally queued pending receipts for [uid] and reports how many
  /// synced, remain pending (still offline), or were rejected by the server.
  Future<({int synced, int pending, int failed})> syncPendingReceipts(
    String uid,
  ) async {
    if (_currentUid() != uid) {
      return (synced: 0, pending: 0, failed: 0);
    }
    final items = await _outbox.read(uid);
    final toSync = items
        .where(
          (item) =>
              item.syncStatus == SyncStatus.pending &&
              !_writes.containsKey(item.id),
        )
        .toList();
    final attemptedIds = toSync.map((item) => item.id).toSet();
    for (final item in toSync) {
      if (_currentUid() != uid) break;
      await _recoverOne(item);
    }
    final remaining = await _outbox.read(uid);
    final remainingPending = remaining
        .where(
          (r) =>
              attemptedIds.contains(r.id) && r.syncStatus == SyncStatus.pending,
        )
        .length;
    final newlyFailed = remaining
        .where(
          (r) =>
              attemptedIds.contains(r.id) && r.syncStatus == SyncStatus.failed,
        )
        .length;
    final synced = (attemptedIds.length - remainingPending - newlyFailed)
        .clamp(0, attemptedIds.length);
    return (synced: synced, pending: remainingPending, failed: newlyFailed);
  }

  Stream<AttendanceRecord?> streamRecord(String id) => _db
      .collection('attendance')
      .doc(id)
      .snapshots(includeMetadataChanges: true)
      .map((doc) => doc.exists ? AttendanceRecord.fromFirestore(doc) : null);

  Stream<List<AttendanceRecord>> streamStudentAttendanceToday(
    String studentId, {
    String? date,
  }) {
    final effectiveDate = date ?? CampusTime.dateKey(DateTime.now());
    late StreamController<List<AttendanceRecord>> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? remoteSubscription;
    StreamSubscription<String>? localSubscription;
    var remote = <AttendanceRecord>[];
    Future<void> emit() async {
      try {
        final local = await _outbox.read(studentId);
        // Keep yesterday's pending/rejected receipts visible so the 24-hour
        // sync grace window stays accessible after midnight.
        final records = {
          for (final r in local.where(
            (r) =>
                r.date == effectiveDate ||
                r.syncStatus == SyncStatus.pending ||
                r.syncStatus == SyncStatus.failed,
          ))
            r.id: r,
        };
        for (final record in remote) {
          // Confirmed server evidence wins; failed local receipts survive rollback.
          if (record.isSynced ||
              records[record.id]?.syncStatus != SyncStatus.failed) {
            records[record.id] = record;
          }
        }
        if (!controller.isClosed) {
          controller.add(
            records.values.toList()
              ..sort((a, b) => b.localTimestamp.compareTo(a.localTimestamp)),
          );
        }
      } catch (error, stack) {
        if (!controller.isClosed) controller.addError(error, stack);
      }
    }

    controller = StreamController<List<AttendanceRecord>>(
      onListen: () {
        localSubscription = _outbox.changes
            .where((uid) => uid == studentId)
            .listen((_) => unawaited(emit()));
        remoteSubscription = _query('studentId', studentId, effectiveDate)
            .snapshots(includeMetadataChanges: true)
            .listen((snapshot) {
              remote = snapshot.docs
                  .map(AttendanceRecord.fromFirestore)
                  .toList();
              unawaited(emit());
              if (!snapshot.metadata.isFromCache) {
                unawaited(_recover(studentId));
              }
            }, onError: controller.addError);
        unawaited(emit());
        unawaited(_recover(studentId));
      },
      onCancel: () async {
        await localSubscription?.cancel();
        await remoteSubscription?.cancel();
      },
    );
    return controller.stream;
  }

  Stream<List<AttendanceRecord>> streamStudentAttendanceHistory(
    String studentId,
  ) => _db
      .collection('attendance')
      .where('studentId', isEqualTo: studentId)
      .snapshots(includeMetadataChanges: true)
      .map(
        (s) =>
            s.docs.map(AttendanceRecord.fromFirestore).toList()
              ..sort((a, b) => b.localTimestamp.compareTo(a.localTimestamp)),
      );

  Stream<List<AttendanceMark>> streamStudentMarks(String studentId) => _db
      .collection('attendance_marks')
      .where('studentId', isEqualTo: studentId)
      .snapshots()
      .map(
        (s) =>
            s.docs.map(AttendanceMark.fromFirestore).toList()
              ..sort((a, b) => b.markedAt.compareTo(a.markedAt)),
      );

  Future<bool> hasAttendanceToday({
    required String studentId,
    required String classId,
  }) async =>
      (await _query('studentId', studentId, CampusTime.dateKey(DateTime.now()))
              .where('classId', isEqualTo: classId)
              .limit(1)
              .get(const GetOptions(source: Source.server)))
          .docs
          .isNotEmpty;

  Future<List<AttendanceRecord>> getStudentAttendanceToday(String studentId) =>
      _get(_query('studentId', studentId, CampusTime.dateKey(DateTime.now())));
  Future<List<AttendanceRecord>> getClassAttendance({
    required String facultyId,
    required String classId,
    required String date,
  }) => _get(
    _query('facultyId', facultyId, date).where('classId', isEqualTo: classId),
  );
  Future<List<AttendanceRecord>> getFacultyAttendanceByDate({
    required String facultyId,
    required String date,
  }) => _get(_query('facultyId', facultyId, date));
  Stream<List<AttendanceRecord>> streamClassAttendanceToday({
    required String facultyId,
    String? date,
  }) => _query(
    'facultyId',
    facultyId,
    date ?? CampusTime.dateKey(DateTime.now()),
  )
      .snapshots(includeMetadataChanges: true)
      .map((s) => s.docs.map(AttendanceRecord.fromFirestore).toList());

  Future<List<AttendanceRecord>> getAttendanceForExport({
    required String facultyId,
    required String classId,
    String? sessionId,
    String? fromDate,
    String? toDate,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('attendance')
        .where('facultyId', isEqualTo: facultyId)
        .where('classId', isEqualTo: classId);
    if (sessionId != null) {
      query = query.where('sessionId', isEqualTo: sessionId);
    }
    // Client filtering after an owner-scoped server query avoids a separate
    // inequality index for each export range and never exports stale cache.
    final records = await _get(query);
    return records
        .where(
          (r) =>
              r.isSynced &&
              (fromDate == null || r.date.compareTo(fromDate) >= 0) &&
              (toDate == null || r.date.compareTo(toDate) <= 0),
        )
        .toList()
      ..sort((a, b) => a.localTimestamp.compareTo(b.localTimestamp));
  }

  /// The class's sessions and faculty marks for the same export scope, so the
  /// CSV can include rows that only exist outside the receipts collection.
  /// Owner-scoped queries plus client-side filtering avoid a separate
  /// inequality index for every export range and never read another
  /// faculty's data.
  Future<({List<AttendanceSession> sessions, List<AttendanceMark> marks})>
  getAttendanceContextForExport({
    required String facultyId,
    required String classId,
    String? sessionId,
    String? fromDate,
    String? toDate,
  }) async {
    bool inRange(AttendanceSession s) =>
        s.classId == classId && s.facultyId == facultyId &&
        (fromDate == null || s.date.compareTo(fromDate) >= 0) &&
        (toDate == null || s.date.compareTo(toDate) <= 0);
    List<AttendanceSession> sessions;
    if (sessionId != null) {
      final doc = await _db
          .collection('attendance_sessions')
          .doc(sessionId)
          .get(const GetOptions(source: Source.server));
      if (!doc.exists) {
        sessions = [];
      } else {
        final parsed = AttendanceSession.fromFirestore(doc);
        sessions = [if (inRange(parsed)) parsed];
      }
    } else {
      sessions = (await _db
              .collection('attendance_sessions')
              .where('facultyId', isEqualTo: facultyId)
              .where('classId', isEqualTo: classId)
              .get(const GetOptions(source: Source.server)))
          .docs
          .map(AttendanceSession.fromFirestore)
          .where(inRange)
          .toList();
    }
    sessions.sort((a, b) => a.date.compareTo(b.date));
    final wanted = sessions.map((s) => s.id).toSet();
    final marks = (await _db
            .collection('attendance_marks')
            .where('facultyId', isEqualTo: facultyId)
            .get(const GetOptions(source: Source.server)))
        .docs
        .map(AttendanceMark.fromFirestore)
        .where((m) => wanted.contains(m.sessionId))
        .toList();
    return (sessions: sessions, marks: marks);
  }

  /// Best-effort lookup of student display names and school IDs so CSV exports
  /// fill absent (no receipt) rows cleanly.
  Future<({Map<String, String> names, Map<String, String> schoolIds})>
  getStudentDirectoryForExport() async {
    final names = <String, String>{};
    final schoolIds = <String, String>{};
    try {
      QuerySnapshot<Map<String, dynamic>> snapshot;
      try {
        snapshot = await _db
            .collection('users')
            .where('role', isEqualTo: 'student')
            .get(_server)
            .timeout(const Duration(seconds: 6));
      } catch (error) {
        if (!_transient(error)) rethrow;
        snapshot = await _db
            .collection('users')
            .where('role', isEqualTo: 'student')
            .get(_cache);
      }
      for (final doc in snapshot.docs) {
        final data = doc.data();
        final name = (data['displayName'] as String? ?? '').trim();
        final sid = (data['schoolId'] as String? ?? '').trim();
        if (name.isNotEmpty) names[doc.id] = name;
        if (sid.isNotEmpty) schoolIds[doc.id] = sid;
      }
    } catch (_) {
      // Export remains usable without directory enrichment.
    }
    return (names: names, schoolIds: schoolIds);
  }

  /// Fetches the latest correction audit reason for corrected receipts.
  Future<Map<String, String>> getLatestCorrectionNotes(
    List<AttendanceRecord> records,
  ) async {
    final notes = <String, String>{};
    final corrected = records
        .where((r) => (r.lastCorrectionId ?? '').isNotEmpty)
        .toList();
    if (corrected.isEmpty) return notes;
    await Future.wait(
      corrected.map((record) async {
        try {
          final snap = await _db
              .collection('attendance')
              .doc(record.id)
              .collection('corrections')
              .doc(record.lastCorrectionId!)
              .get(_server)
              .timeout(const Duration(seconds: 5));
          final reason = (snap.data()?['reason'] as String? ?? '').trim();
          if (reason.isNotEmpty) notes[record.id] = reason;
        } catch (_) {
          // Best-effort audit note lookup.
        }
      }),
    );
    return notes;
  }

  /// The complete attendance picture for the exported scope: every receipt,
  /// every faculty mark, and an explicit 'absent (no receipt)' row for every
  /// enrolled student left without proof in each session. The Source column
  /// distinguishes evidence origin, so a mark and a late offline receipt can
  /// never overwrite each other on paper.
  String buildAttendanceCsv({
    required List<AttendanceRecord> records,
    required List<AttendanceSession> sessions,
    required List<AttendanceMark> marks,
    Map<String, String> studentNames = const {},
    Map<String, String> studentSchoolIds = const {},
    Map<String, String> correctionNotes = const {},
  }) {
    final byId = <String, AttendanceRecord>{
      for (final r in records.where((r) => r.isSynced)) r.id: r,
    };
    final bySession = {for (final s in sessions) s.id: s};
    final rows = <List<Object>>[
      [
        'Date (Cebu)',
        'Session ID',
        'Student ID',
        'Student Name',
        'School ID',
        'Subject',
        'Room',
        'Server time (Cebu)',
        'Server time (UTC)',
        'Phone time (UTC)',
        'Signal (dBm)',
        'Dwell (s)',
        'Attendance status',
        'Notes',
        'Source',
      ],
      for (final record in byId.values.toList()
        ..sort((a, b) {
          final byDate = a.date.compareTo(b.date);
          return byDate != 0 ? byDate : a.studentId.compareTo(b.studentId);
        }))
        [
          record.date,
          record.sessionId,
          record.studentId,
          record.studentName,
          studentSchoolIds[record.studentId] ?? '',
          record.subject,
          record.roomId,
          CampusTime.clock12(record.serverTimestamp!),
          record.serverTimestamp!.toUtc().toIso8601String(),
          record.localTimestamp.toUtc().toIso8601String(),
          record.rssi,
          record.dwellSeconds,
          record.attendanceStatus,
          correctionNotes[record.id] ?? '',
          'scan receipt',
        ],
      for (final mark in marks.toList()
        ..sort((a, b) {
          final byDate =
              (bySession[a.sessionId]?.date ?? '').compareTo(
            bySession[b.sessionId]?.date ?? '',
          );
          return byDate != 0 ? byDate : a.studentId.compareTo(b.studentId);
        }))
        if (bySession[mark.sessionId] case final session?)
          [
            session.date,
            mark.sessionId,
            mark.studentId,
            mark.studentName ?? studentNames[mark.studentId] ?? mark.studentId,
            studentSchoolIds[mark.studentId] ?? '',
            session.subject,
            session.roomId,
            CampusTime.clock12(mark.markedAt),
            mark.markedAt.toUtc().toIso8601String(),
            '',
            '',
            '',
            mark.status,
            mark.reason,
            'faculty mark',
          ],
      for (final session in sessions)
        for (final id in session.enrolledStudentIds)
          if (!byId.values.any(
                (r) => r.sessionId == session.id && r.studentId == id,
              ) &&
              !marks.any((m) => m.sessionId == session.id && m.studentId == id))
            [
              session.date,
              session.id,
              id,
              studentNames[id] ?? '',
              studentSchoolIds[id] ?? '',
              session.subject,
              session.roomId,
              '',
              '',
              '',
              '',
              '',
              'absent (no receipt)',
              '',
              'no evidence',
            ],
    ];
    return '${rows.map((row) => row.map(csvCell).join(',')).join('\r\n')}\r\n';
  }

  /// Prepends a UTF-8 BOM so Microsoft Excel preserves special characters.
  static String buildExcelCsv(String csv) => '\uFEFF$csv';

  static String csvCell(Object value) {
    var text = value.toString();
    if (value is String && RegExp(r'^\s*[=+@\-\t\r\n]').hasMatch(text)) {
      text = "'$text";
    }
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<bool> isDeviceBound({
    required String deviceId,
    required String currentUid,
  }) async {
    final doc = await _db
        .collection('device_bindings')
        .doc(deviceId)
        .get(const GetOptions(source: Source.server));
    return doc.exists && doc.data()?['uid'] != currentUid;
  }

  Query<Map<String, dynamic>> _query(String field, String value, String date) =>
      _db
          .collection('attendance')
          .where(field, isEqualTo: value)
          .where('date', isEqualTo: date);
  Future<List<AttendanceRecord>> _get(
    Query<Map<String, dynamic>> query,
  ) async => (await query.get(
    const GetOptions(source: Source.server),
  )).docs.map(AttendanceRecord.fromFirestore).toList();
}
