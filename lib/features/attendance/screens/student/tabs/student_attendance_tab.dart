import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../../core/app_theme.dart';
import '../../../../../core/campus_time.dart';
import '../../../../../shared/providers/auth_provider.dart';
import '../../../../../shared/services/sound_service.dart';
import '../../../../../shared/widgets/glass_card.dart';
import '../../../models/attendance_model.dart';
import '../../../providers/attendance_provider.dart';
import '../../../providers/campus_clock_provider.dart';
import '../../../services/attendance_analytics.dart';
import '../../../widgets/attendance_card.dart';
import '../../../widgets/class_picker_sheet.dart';

class StudentAttendanceTab extends ConsumerStatefulWidget {
  const StudentAttendanceTab({super.key});

  @override
  ConsumerState<StudentAttendanceTab> createState() =>
      _StudentAttendanceTabState();
}

class _StudentAttendanceTabState extends ConsumerState<StudentAttendanceTab> {
  bool _syncing = false;

  Future<void> _syncNow() async {
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null || _syncing) return;
    unawaited(SoundService.instance.playTap());
    setState(() => _syncing = true);
    try {
      final result = await ref
          .read(attendanceServiceProvider)
          .syncPendingReceipts(uid);
      ref.invalidate(studentAttendanceTodayProvider);
      if (!mounted) return;
      final parts = <String>[
        if (result.synced > 0) '${result.synced} synced',
        if (result.pending > 0) '${result.pending} still pending',
        if (result.failed > 0) '${result.failed} rejected',
      ];
      final summary = parts.isEmpty
          ? 'All receipts are already up to date.'
          : parts.join(', ');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary)),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final attendance = ref.watch(studentAttendanceTodayProvider);
    final marks = ref.watch(studentMarksProvider);
    final history = ref.watch(studentAttendanceHistoryProvider);
    final today = ref.watch(campusDateProvider);
    final summary = AttendanceAnalytics.summarizeStudent(
      records: history.valueOrNull ?? const [],
      marks: marks.valueOrNull ?? const [],
    );
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          'Today’s attendance',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        const Text(
          'Only a confirmed receipt means the server accepted your attendance. Pending uploads stay saved on your phone and can sync up to 24 hours after the session closes.',
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () {
            unawaited(SoundService.instance.playTap());
            showClassPickerSheet(context);
          },
          icon: const Icon(Icons.bluetooth_searching),
          label: const Text('Check attendance'),
        ),
        if (summary.total > 0) ...[
          const SizedBox(height: 20),
          GlassCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Attendance overview',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Text(
                      '${(summary.attendanceRate * 100).round()}%',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Chip(label: Text('${summary.present} present')),
                    Chip(label: Text('${summary.late} late')),
                    Chip(label: Text('${summary.excused} excused')),
                    Chip(label: Text('${summary.absent} absent')),
                  ],
                ),
                if (summary.bySubject.isNotEmpty) ...[
                  const Divider(height: 24),
                  ...summary.bySubject.map(
                    (s) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  s.subject,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (s.needsAttention)
                                Container(
                                  margin: const EdgeInsets.only(right: 8),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.error.withValues(
                                      alpha: 0.12,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Text(
                                    'Needs attention',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppTheme.error,
                                    ),
                                  ),
                                ),
                              Text(
                                '${(s.attendanceRate * 100).round()}%',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.primary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${s.present} present • ${s.late} late • '
                            '${s.excused} excused • ${s.absent} absent',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 24),
        attendance.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Attendance could not be loaded. Check your connection and account permissions.',
              ),
              TextButton(
                onPressed: () => ref.invalidate(studentAttendanceTodayProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
          data: (records) {
            if (records.isEmpty) {
              return const Text('No attendance records for today.');
            }
            final pendingCount = records
                .where((r) => r.syncStatus == SyncStatus.pending)
                .length;
            final sorted = [...records]
              ..sort((a, b) => b.localTimestamp.compareTo(a.localTimestamp));
            return Column(
              children: [
                if (pendingCount > 0)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.neumorphicLight,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.cloud_upload_outlined,
                          color: AppTheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '$pendingCount ${pendingCount == 1 ? 'receipt' : 'receipts'} waiting to sync',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _syncing ? null : _syncNow,
                          child: _syncing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Sync now'),
                        ),
                      ],
                    ),
                  ),
                ...sorted.map((r) => AttendanceCard(record: r)),
              ],
            );
          },
        ),
        marks.when(
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
          data: (items) {
            if (items.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 28),
                Text(
                  'Faculty marks',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Recorded directly by your instructor after a session closed.',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 12),
                ...items.map((mark) {
                  final color = mark.status == 'absent'
                      ? AppTheme.error
                      : mark.status == 'excused'
                      ? AppTheme.primary
                      : AppTheme.warning;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: GlassCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  mark.subject,
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                              ),
                              Text(
                                mark.status.toUpperCase(),
                                style: TextStyle(
                                  color: color,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(mark.reason),
                          const SizedBox(height: 4),
                          Text(
                            '${CampusTime.dateKey(mark.markedAt)} • ${CampusTime.clock12(mark.markedAt)} (Cebu)',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            );
          },
        ),
        history.when(
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
          data: (items) {
            final past = items
                .where((r) => r.date.compareTo(today) < 0)
                .take(30)
                .toList();
            if (past.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 28),
                Text(
                  'Recent history',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                ...past.map((r) => AttendanceCard(record: r)),
              ],
            );
          },
        ),
      ],
    );
  }
}
