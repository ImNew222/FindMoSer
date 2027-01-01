import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../core/user_model.dart';

/// Roster entry for a class — represents one expected student.
class RosterEntry {
  final String schoolId;
  final String studentName;
  final String? uid;
  final String status; // 'pending' or 'linked'
  final DateTime? addedAt;

  const RosterEntry({
    required this.schoolId,
    required this.studentName,
    this.uid,
    this.status = 'pending',
    this.addedAt,
  });

  factory RosterEntry.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    return RosterEntry(
      schoolId: doc.id,
      studentName: data['studentName'] as String? ?? '',
      uid: data['uid'] as String?,
      status: data['status'] as String? ?? 'pending',
      addedAt: (data['addedAt'] as Timestamp?)?.toDate(),
    );
  }

  Map<String, dynamic> toFirestore() => {
    'schoolId': schoolId,
    'studentName': studentName,
    'uid': uid,
    'status': status,
    'addedAt': addedAt != null
        ? Timestamp.fromDate(addedAt!)
        : FieldValue.serverTimestamp(),
  };
}

/// Manages class rosters — CSV import, manual add, faculty-side link sync, and streaming.
class RosterService {
  final FirebaseFirestore _db;
  RosterService({FirebaseFirestore? db})
    : _db = db ?? FirebaseFirestore.instance;

  DocumentReference _rosterDoc(
    String facultyId,
    String classId,
    String schoolId,
  ) => _db.doc('users/$facultyId/class_schedule/$classId/roster/$schoolId');

  CollectionReference _rosterCollection(
    String facultyId,
    String classId,
  ) => _db.collection('users/$facultyId/class_schedule/$classId/roster');

  /// Split a single delimited line following RFC 4180 quote handling so
  /// values like `"Dela Cruz, Juan"` stay intact as one column.
  List<String> _splitLine(String line, String delimiter) {
    final fields = <String>[];
    final current = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          current.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == delimiter && !inQuotes) {
        fields.add(current.toString().trim());
        current.clear();
      } else {
        current.write(ch);
      }
    }
    fields.add(current.toString().trim());
    return fields;
  }

  /// Parse CSV content into roster entries.
  /// Expects at least two columns: School ID and Student Name.
  /// Handles common delimiters (comma, tab, semicolon) and quoted fields.
  List<RosterEntry> parseCSV(String content) {
    final lines = content
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return [];

    // Detect delimiter
    final firstLine = lines.first;
    String delimiter;
    if (firstLine.contains('\t')) {
      delimiter = '\t';
    } else if (firstLine.contains(';')) {
      delimiter = ';';
    } else {
      delimiter = ',';
    }

    // Check if first line looks like a header
    final firstCols = _splitLine(firstLine, delimiter)
        .map((c) => c.toLowerCase())
        .toList();
    final hasHeader = firstCols.any((c) =>
        c.contains('id') ||
        c.contains('name') ||
        c.contains('student') ||
        c.contains('school'));
    final startIndex = hasHeader ? 1 : 0;

    final entries = <RosterEntry>[];
    for (var i = startIndex; i < lines.length; i++) {
      final cols = _splitLine(lines[i], delimiter);
      if (cols.length < 2) continue;
      final schoolId = cols[0].trim();
      final name = cols[1].trim();
      if (schoolId.isEmpty ||
          name.isEmpty ||
          schoolId.contains('/') ||
          schoolId.length > 50) {
        continue;
      }
      entries.add(RosterEntry(schoolId: schoolId, studentName: name));
    }
    return entries;
  }

  /// Add a single roster entry manually.
  Future<void> addRosterEntry({
    required String facultyId,
    required String classId,
    required String schoolId,
    required String studentName,
  }) async {
    final normalized = schoolId.trim();
    if (normalized.isEmpty) throw ArgumentError('School ID is required.');
    if (normalized.contains('/') || normalized.length > 50) {
      throw ArgumentError('School ID must be 1–50 characters without "/".');
    }
    if (studentName.trim().isEmpty) {
      throw ArgumentError('Student name is required.');
    }

    final entry = RosterEntry(
      schoolId: normalized,
      studentName: studentName.trim(),
    );
    await _rosterDoc(facultyId, classId, normalized).set(entry.toFirestore());
  }

  /// Batch import roster entries from CSV, preserving existing links.
  Future<int> importRoster({
    required String facultyId,
    required String classId,
    required List<RosterEntry> entries,
  }) async {
    if (entries.isEmpty) return 0;
    if (entries.length > 200) {
      throw ArgumentError('A class supports at most 200 roster entries.');
    }

    final existingSnapshot = await _rosterCollection(facultyId, classId).get();
    final existingById = {
      for (final doc in existingSnapshot.docs)
        doc.id: doc.data() as Map<String, dynamic>? ?? {},
    };

    final batch = _db.batch();
    for (final entry in entries) {
      final normalized = entry.schoolId.trim();
      if (normalized.isEmpty ||
          normalized.contains('/') ||
          normalized.length > 50) {
        continue;
      }
      final ref = _rosterDoc(facultyId, classId, normalized);
      final existing = existingById[normalized];
      final alreadyLinked =
          existing?['status'] == 'linked' && existing?['uid'] is String;
      final data = <String, dynamic>{
        'schoolId': normalized,
        'studentName': entry.studentName.trim(),
        'uid': alreadyLinked ? existing!['uid'] as String : entry.uid,
        'status': alreadyLinked ? 'linked' : entry.status,
        'addedAt': entry.addedAt != null
            ? Timestamp.fromDate(entry.addedAt!)
            : (existing?['addedAt'] ?? FieldValue.serverTimestamp()),
      };
      batch.set(ref, data, SetOptions(merge: true));
    }
    await batch.commit();
    return entries.length;
  }

  /// Links pending roster entries to registered student accounts by matching
  /// School Student ID (case-insensitive). Returns the number of newly linked
  /// entries.
  Future<int> syncLinks({
    required String facultyId,
    required String classId,
    List<AppUser>? students,
  }) async {
    final rosterSnapshot = await _rosterCollection(facultyId, classId).get();
    final pending = rosterSnapshot.docs
        .map(RosterEntry.fromFirestore)
        .where((e) => e.status != 'linked' || e.uid == null || e.uid!.isEmpty)
        .toList();
    if (pending.isEmpty) return 0;

    final studentList = students ??
        (await _db
                .collection('users')
                .where('role', isEqualTo: 'student')
                .get())
            .docs
            .map(AppUser.fromFirestore)
            .toList();

    final bySchoolId = <String, String>{};
    for (final s in studentList) {
      final sid = s.schoolId?.trim().toLowerCase() ?? '';
      if (sid.isNotEmpty) bySchoolId[sid] = s.uid;
    }
    if (bySchoolId.isEmpty) return 0;

    final batch = _db.batch();
    var linkedCount = 0;
    for (final entry in pending) {
      final matchedUid = bySchoolId[entry.schoolId.trim().toLowerCase()];
      if (matchedUid == null) continue;
      batch.update(_rosterDoc(facultyId, classId, entry.schoolId), {
        'uid': matchedUid,
        'status': 'linked',
      });
      linkedCount++;
    }
    if (linkedCount > 0) await batch.commit();
    return linkedCount;
  }

  /// Stream the roster for real-time UI updates.
  Stream<List<RosterEntry>> streamRoster(
    String facultyId,
    String classId,
  ) => _rosterCollection(facultyId, classId)
      .snapshots()
      .map((s) => s.docs.map(RosterEntry.fromFirestore).toList()
        ..sort((a, b) => a.studentName.compareTo(b.studentName)));

  /// Delete a single roster entry.
  Future<void> deleteRosterEntry({
    required String facultyId,
    required String classId,
    required String schoolId,
  }) => _rosterDoc(facultyId, classId, schoolId).delete();

  /// Get UIDs of all linked students for session enrollment.
  Future<List<String>> getLinkedStudentIds(
    String facultyId,
    String classId,
  ) async {
    final snapshot = await _rosterCollection(facultyId, classId)
        .where('status', isEqualTo: 'linked')
        .get();
    return snapshot.docs
        .map((doc) => (doc.data() as Map<String, dynamic>)['uid'] as String?)
        .where((uid) => uid != null)
        .cast<String>()
        .toList();
  }
}
