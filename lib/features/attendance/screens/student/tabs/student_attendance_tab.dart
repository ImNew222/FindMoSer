import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../../core/app_theme.dart';
import '../../../../../shared/providers/auth_provider.dart';
import '../../../../../shared/services/sound_service.dart';
import '../../../models/attendance_model.dart';
import '../../../providers/attendance_provider.dart';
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
      ],
    );
  }
}
