import 'dart:async';

import 'package:flutter/material.dart';
import '../../../core/app_theme.dart';
import '../../../core/campus_time.dart';
import '../../attendance/models/schedule_model.dart';
import '../../attendance/services/attendance_session_service.dart';
import '../../../shared/services/firestore_service.dart';

class ScheduleDialogs {
  ScheduleDialogs._();

  static const _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  static Future<void> showAddClass({
    required BuildContext context,
    required String facultyId,
    required String selectedDay,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ClassFormDialog(facultyId: facultyId, day: selectedDay),
  );

  static Future<void> showEditClass({
    required BuildContext context,
    required String facultyId,
    required ClassSchedule schedule,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ClassFormDialog(
      facultyId: facultyId,
      day: schedule.dayOfWeek,
      existing: schedule,
    ),
  );

  static Future<void> showDuplicateClass({
    required BuildContext context,
    required String facultyId,
    required ClassSchedule schedule,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DuplicateClassDialog(
      facultyId: facultyId,
      source: schedule,
    ),
  );

  static Future<void> confirmDelete({
    required BuildContext context,
    required String facultyId,
    required ClassSchedule schedule,
    required String selectedDay,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete scheduled class?'),
        content: Text(
          'Remove ${schedule.subject} from $selectedDay? Previously opened attendance sessions and receipts will remain.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final done = Completer<void>();
    final blocker = showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DeleteBlocker(done: done),
    );
    try {
      await FirestoreService().deleteClassSchedule(
        facultyId: facultyId,
        scheduleId: schedule.id,
        joinCode: schedule.joinCode,
      );
      done.complete();
      await blocker;
    } catch (_) {
      done.completeError(StateError('delete failed'));
      await blocker;
    }
  }
}

class _DeleteBlocker extends StatefulWidget {
  final Completer<void> done;
  const _DeleteBlocker({required this.done});
  @override
  State<_DeleteBlocker> createState() => _DeleteBlockerState();
}

class _DeleteBlockerState extends State<_DeleteBlocker> {
  @override
  void initState() {
    super.initState();
    widget.done.future.then(
      (_) {
        if (mounted) Navigator.of(context).pop();
      },
      onError: (Object _) {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'The class could not be deleted. Check your connection and retry.',
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator());
}

class _ClassFormDialog extends StatefulWidget {
  final String facultyId;
  final String day;
  final ClassSchedule? existing;
  const _ClassFormDialog({
    required this.facultyId,
    required this.day,
    this.existing,
  });
  @override
  State<_ClassFormDialog> createState() => _ClassFormDialogState();
}

class _ClassFormDialogState extends State<_ClassFormDialog> {
  static const _fallbackRooms = [
    'Room305',
    'CL1',
    'CL2',
    'CL3',
    'CL4',
    'CL5',
    'DeanOffice',
    'Library',
  ];

  final _form = GlobalKey<FormState>();
  late final TextEditingController _subject;
  late final TextEditingController _room;
  late TimeOfDay _start;
  late TimeOfDay _end;
  late String _day;
  List<String> _quickRooms = _fallbackRooms;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _subject = TextEditingController(text: existing?.subject ?? '');
    _room = TextEditingController(text: existing?.roomName ?? '');
    _day = existing?.dayOfWeek ?? widget.day;
    _start = _parseTime(existing?.startTime) ?? const TimeOfDay(hour: 8, minute: 0);
    _end = _parseTime(existing?.endTime) ?? const TimeOfDay(hour: 9, minute: 0);
    _loadRooms();
  }

  TimeOfDay? _parseTime(String? value) {
    final match = RegExp(r'^([01][0-9]|2[0-3]):([0-5][0-9])$').firstMatch(value ?? '');
    if (match == null) return null;
    return TimeOfDay(hour: int.parse(match[1]!), minute: int.parse(match[2]!));
  }

  Future<void> _loadRooms() async {
    try {
      final rooms = await FirestoreService().getRooms();
      final ids = rooms
          .map((r) => r.id.trim())
          .where((id) => RegExp(r'^[A-Za-z0-9_-]{1,19}$').hasMatch(id))
          .toSet()
          .toList()
        ..sort();
      if (ids.isNotEmpty && mounted) {
        setState(() => _quickRooms = ids);
      }
    } catch (_) {
      // Keep fallback room chips when offline or rooms collection is empty.
    }
  }

  @override
  void dispose() {
    _subject.dispose();
    _room.dispose();
    super.dispose();
  }

  static String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pick({required bool start}) async {
    final initial = start ? _start : _end;
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: start ? 'Class starts (AM/PM)' : 'Class ends (AM/PM)',
    );
    if (picked != null) {
      setState(() => start ? _start = picked : _end = picked);
    }
  }

  String _display(TimeOfDay t) => CampusTime.hhmm12(_hhmm(t));

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    if (_hhmm(_start).compareTo(_hhmm(_end)) >= 0) {
      setState(() => _error = 'End time must be later than start time.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final firestore = FirestoreService();
      final sessionService = AttendanceSessionService();
      final existing = widget.existing;
      if (existing != null) {
        final updated = ClassSchedule(
          id: existing.id,
          dayOfWeek: _day,
          startTime: _hhmm(_start),
          endTime: _hhmm(_end),
          roomName: _room.text.trim(),
          subject: _subject.text.trim(),
          joinCode: existing.joinCode.isNotEmpty
              ? existing.joinCode
              : JoinCode.generate(),
        );
        await firestore.updateClassSchedule(
          facultyId: widget.facultyId,
          schedule: updated,
        );
        try {
          await sessionService.ensureJoinCode(
            facultyId: widget.facultyId,
            classId: existing.id,
          );
        } catch (_) {
          // Class code publication retries when Enrollment or Open Attendance opens.
        }
      } else {
        final newId = await firestore.addClassSchedule(
          facultyId: widget.facultyId,
          schedule: ClassSchedule(
            id: '',
            dayOfWeek: _day,
            startTime: _hhmm(_start),
            endTime: _hhmm(_end),
            roomName: _room.text.trim(),
            subject: _subject.text.trim(),
            joinCode: JoinCode.generate(),
          ),
        );
        try {
          await sessionService.ensureJoinCode(
            facultyId: widget.facultyId,
            classId: newId,
          );
        } catch (_) {
          // Class code publication retries when Enrollment or Open Attendance opens.
        }
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error =
              'Could not save class. Check your connection and faculty approval.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(_isEdit ? 'Edit class' : 'Add $_day class'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_isEdit) ...[
                DropdownButtonFormField<String>(
                  initialValue: _day,
                  decoration: const InputDecoration(labelText: 'Day of week'),
                  items: ScheduleDialogs._weekdays
                      .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                      .toList(),
                  onChanged: _saving
                      ? null
                      : (v) {
                          if (v != null) setState(() => _day = v);
                        },
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: _subject,
                enabled: !_saving,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'Subject'),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? 'Enter the subject.' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _room,
                enabled: !_saving,
                maxLength: 19,
                decoration: const InputDecoration(
                  labelText: 'Exact beacon room ID',
                  hintText: 'Room305',
                  helperText: 'Max 19 chars. For FindMoSer_Room305, enter Room305.',
                  helperMaxLines: 2,
                ),
                validator: (v) =>
                    v == null || !RegExp(r'^[A-Za-z0-9_-]{1,19}$').hasMatch(v.trim())
                    ? 'Use 1–19 letters, digits, _ or - (no spaces).'
                    : null,
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Quick select beacon room:',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: _quickRooms
                    .map(
                      (room) => ActionChip(
                        label: Text(room, style: const TextStyle(fontSize: 11)),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        onPressed: _saving
                            ? null
                            : () => setState(() => _room.text = room),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Starts'),
                      subtitle: Text(_display(_start)),
                      enabled: !_saving,
                      onTap: () => _pick(start: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Ends'),
                      subtitle: Text(_display(_end)),
                      enabled: !_saving,
                      onTap: () => _pick(start: false),
                    ),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppTheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : (_isEdit ? 'Save changes' : 'Save class')),
        ),
      ],
    ),
  );
}

class _DuplicateClassDialog extends StatefulWidget {
  final String facultyId;
  final ClassSchedule source;
  const _DuplicateClassDialog({
    required this.facultyId,
    required this.source,
  });
  @override
  State<_DuplicateClassDialog> createState() => _DuplicateClassDialogState();
}

class _DuplicateClassDialogState extends State<_DuplicateClassDialog> {
  final _selectedDays = <String>{};
  bool _saving = false;
  String? _error;

  Future<void> _duplicate() async {
    if (_selectedDays.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final firestore = FirestoreService();
      final sessionService = AttendanceSessionService();
      for (final day in ScheduleDialogs._weekdays.where(_selectedDays.contains)) {
        final newId = await firestore.addClassSchedule(
          facultyId: widget.facultyId,
          schedule: ClassSchedule(
            id: '',
            dayOfWeek: day,
            startTime: widget.source.startTime,
            endTime: widget.source.endTime,
            roomName: widget.source.roomName,
            subject: widget.source.subject,
            joinCode: JoinCode.generate(),
          ),
        );
        try {
          await sessionService.ensureJoinCode(
            facultyId: widget.facultyId,
            classId: newId,
          );
        } catch (_) {}
      }
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Copied ${widget.source.subject} to ${_selectedDays.length} day(s).',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not duplicate class. Check your connection and retry.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final otherDays = ScheduleDialogs._weekdays
        .where((d) => d != widget.source.dayOfWeek)
        .toList();
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Duplicate class'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Copy "${widget.source.subject}" (${CampusTime.hhmm12(widget.source.startTime)}–${CampusTime.hhmm12(widget.source.endTime)} • ${widget.source.roomName}) to:',
              ),
              const SizedBox(height: 12),
              for (final day in otherDays)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _selectedDays.contains(day),
                  title: Text(day),
                  onChanged: _saving
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            _selectedDays.add(day);
                          } else {
                            _selectedDays.remove(day);
                          }
                        }),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppTheme.error),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _saving || _selectedDays.isEmpty ? null : _duplicate,
            child: Text(_saving ? 'Copying…' : 'Duplicate'),
          ),
        ],
      ),
    );
  }
}
