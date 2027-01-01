import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../../core/app_theme.dart';
import '../../../shared/services/sound_service.dart';
import '../services/attendance_service.dart';

/// Neumorphic export button that generates and shares a CSV file.
///
/// Used on the faculty attendance dashboard/roster to export records.
class AttendanceExportButton extends StatefulWidget {
  final String facultyId;
  final String classId;
  final String subject;
  final String? sessionId;
  final String? fromDate;
  final String? toDate;
  final String? label;
  final Future<String> Function()? csvBuilder;

  const AttendanceExportButton({
    super.key,
    required this.facultyId,
    required this.classId,
    required this.subject,
    this.sessionId,
    this.fromDate,
    this.toDate,
    this.label,
    this.csvBuilder,
  });

  @override
  State<AttendanceExportButton> createState() => _AttendanceExportButtonState();
}

class _AttendanceExportButtonState extends State<AttendanceExportButton> {
  bool _exporting = false;

  Future<void> _export() async {
    if (_exporting) return;
    unawaited(SoundService.instance.playTap());
    setState(() => _exporting = true);

    try {
      if (kIsWeb) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'CSV export downloads are available in the Android app.',
              ),
            ),
          );
        }
        return;
      }
      final service = AttendanceService();
      final csv = widget.csvBuilder != null
          ? await widget.csvBuilder!()
          : await _rangeCsv(service);

      if (!_hasData(csv)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No attendance records to export.')),
          );
        }
        return;
      }
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}/attendance_${widget.subject.replaceAll(RegExp(r"[^A-Za-z0-9_-]"), "_")}_${widget.fromDate ?? 'all'}_${DateTime.now().millisecondsSinceEpoch}.csv',
      );
      await file.writeAsString(AttendanceService.buildExcelCsv(csv));

      await Share.shareXFiles([
        XFile(file.path, mimeType: 'text/csv'),
      ], subject: 'Attendance — ${widget.subject}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Range export across sessions: receipts, faculty marks, and explicit
  /// no-evidence rows for enrolled students, all through the shared builder.
  Future<String> _rangeCsv(AttendanceService service) async {
    final records = await service.getAttendanceForExport(
      facultyId: widget.facultyId,
      classId: widget.classId,
      sessionId: widget.sessionId,
      fromDate: widget.fromDate,
      toDate: widget.toDate,
    );
    final context = await service.getAttendanceContextForExport(
      facultyId: widget.facultyId,
      classId: widget.classId,
      sessionId: widget.sessionId,
      fromDate: widget.fromDate,
      toDate: widget.toDate,
    );
    final directory = await service.getStudentDirectoryForExport();
    final correctionNotes = await service.getLatestCorrectionNotes(records);
    return service.buildAttendanceCsv(
      records: records,
      sessions: context.sessions,
      marks: context.marks,
      studentNames: directory.names,
      studentSchoolIds: directory.schoolIds,
      correctionNotes: correctionNotes,
    );
  }

  /// True when the CSV holds at least one data row below the header.
  bool _hasData(String csv) =>
      csv.split('\r\n').where((row) => row.trim().isNotEmpty).length > 1;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: !_exporting,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _exporting ? null : _export,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: AppTheme.neumorphicDecoration(borderRadius: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_exporting)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primary,
                  ),
                )
              else
                const Icon(
                  Icons.file_download_outlined,
                  color: AppTheme.primary,
                  size: 20,
                ),
              const SizedBox(width: 8),
              Text(
                _exporting ? 'Exporting...' : (widget.label ?? 'Export CSV'),
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
