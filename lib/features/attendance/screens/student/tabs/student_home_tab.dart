import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../../../../core/app_theme.dart';
import '../../../../../shared/providers/auth_provider.dart';
import '../../../../../shared/services/sound_service.dart';
import '../../../models/attendance_model.dart';
import '../../../providers/attendance_provider.dart';
import '../../../providers/attendance_sessions_provider.dart';
import '../../../providers/campus_clock_provider.dart';
import '../attendance_scan_screen.dart';
import '../../../widgets/attendance_card.dart';
import '../../../widgets/attendance_session_card.dart';
import '../../../widgets/class_picker_sheet.dart';
import '../../../../../shared/widgets/glass_card.dart';
import '../../../widgets/join_class_dialog.dart';

class StudentHomeTab extends ConsumerWidget {
  const StudentHomeTab({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(userProfileStreamProvider).value;
    final sessions = ref.watch(studentSessionsProvider);
    final now = ref.watch(campusClockProvider).value ?? DateTime.now();
    final receipts = ref.watch(studentAttendanceTodayProvider);
    final receiptList = receipts.valueOrNull ?? const <AttendanceRecord>[];
    final bySession = <String, AttendanceRecord>{
      for (final r in receiptList)
        if (r.sessionId.isNotEmpty) r.sessionId: r,
    };
    final activeSessions = (sessions.valueOrNull ?? const [])
        .where((s) => isSessionOpenAt(s, now))
        .toList()
      ..sort((a, b) => a.closesAt.compareTo(b.closesAt));
    final hasUncheckedActive = activeSessions.any((s) {
      final r = bySession[s.id];
      return r == null || (!r.isSynced && r.syncStatus != SyncStatus.pending);
    });
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          'Hello, ${user?.displayName ?? 'Student'}',
          style: Theme.of(context).textTheme.headlineSmall,
        ).animate().fadeIn(duration: 300.ms),
        const SizedBox(height: 8),
        const Text(
          'Your classes and attendance in one place.',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        const SizedBox(height: 24),
        GlassCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.fact_check_outlined,
                size: 36,
                color: AppTheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'Ready for class?',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text(
                'Choose an open session, enter the assigned room, and keep this screen open while your beacon signal is checked.',
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: hasUncheckedActive
                        ? () {
                            unawaited(SoundService.instance.playTap());
                            showClassPickerSheet(context);
                          }
                        : null,
                    icon: const Icon(Icons.bluetooth_searching),
                    label: const Text('Check attendance'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      unawaited(SoundService.instance.playTap());
                      showJoinClassDialog(context);
                    },
                    icon: const Icon(Icons.vpn_key_outlined),
                    label: const Text('Join a class'),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      unawaited(SoundService.instance.playTap());
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const AttendanceScanScreen(
                            facultyId: '',
                            classId: '',
                            subject: 'Test beacon',
                            facultyName:
                                'Diagnostic only • attendance is not submitted',
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.sensors, size: 18),
                    label: const Text('Test beacon'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Text('Open classes', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        sessions.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, __) => TextButton(
            onPressed: () => ref.invalidate(studentSessionsProvider),
            child: const Text('Unable to load classes. Retry'),
          ),
          data: (list) {
            final active = list.where((s) => isSessionOpenAt(s, now)).toList()
              ..sort((a, b) => a.closesAt.compareTo(b.closesAt));
            if (active.isEmpty) {
              return const Text(
                'No open attendance sessions right now. Join a class with the 6-character code from your faculty — they will open the session when class starts.',
              );
            }
            return Column(
              children: active.map((s) {
                final receipt = bySession[s.id];
                if (receipt != null && receipt.isSynced) {
                  return AttendanceSessionCard(
                    session: s,
                    trailing: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          size: 18,
                          color: AppTheme.success,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'Checked in',
                          style: TextStyle(
                            color: AppTheme.success,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                if (receipt != null &&
                    receipt.syncStatus == SyncStatus.pending) {
                  return AttendanceSessionCard(
                    session: s,
                    trailing: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_upload_outlined,
                          size: 18,
                          color: AppTheme.warning,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'Pending upload',
                          style: TextStyle(
                            color: AppTheme.warning,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return AttendanceSessionCard(
                  session: s,
                  actionLabel: 'Check attendance',
                  onAction: () => openAttendanceSession(context, s),
                  onCardTap: () => openAttendanceSession(context, s),
                );
              }).toList(),
            );
          },
        ),
        const SizedBox(height: 24),
        Text('Today’s receipts', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        receipts.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, __) => TextButton(
            onPressed: () => ref.invalidate(studentAttendanceTodayProvider),
            child: const Text('Unable to load receipts. Retry'),
          ),
          data: (list) => list.isEmpty
              ? const Text('No attendance receipts yet.')
              : Column(
                  children:
                      (list.toList()..sort(
                            (a, b) =>
                                b.localTimestamp.compareTo(a.localTimestamp),
                          ))
                          .take(3)
                          .map((r) => AttendanceCard(record: r))
                          .toList(),
                ),
        ),
      ],
    );
  }
}
