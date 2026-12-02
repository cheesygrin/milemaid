import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/models/work_hours.dart';
import 'package:milemaid/core/services/work_pattern_service.dart';
import 'package:milemaid/features/settings/providers/settings_provider.dart';
import 'package:uuid/uuid.dart';

/// Work pattern settings: work hours (a signal for guessing work drives), the
/// end-of-day summary time, and the purpose filled in on work drives.
class AutoClassifyScreen extends ConsumerStatefulWidget {
  const AutoClassifyScreen({super.key});

  @override
  ConsumerState<AutoClassifyScreen> createState() => _AutoClassifyScreenState();
}

class _AutoClassifyScreenState extends ConsumerState<AutoClassifyScreen> {
  static const _dayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final prefs = WorkPatternService.instance.prefs;

    return Scaffold(
      appBar: AppBar(title: const Text('Work pattern')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const _SectionHeader('Work hours'),
          const Text(
            'Arriving somewhere during these hours counts toward work. '
            'Not set: weekdays 7 AM to 6 PM.',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          if (settings.workHours.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No work hours set.', style: TextStyle(color: Colors.grey)),
            )
          else
            ...settings.workHours.map((wh) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_fmtWorkHours(wh)),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => notifier.setWorkHours(
                      settings.workHours.where((e) => e.id != wh.id).toList(),
                    ),
                  ),
                )),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _addWorkHours,
              icon: const Icon(Icons.add),
              label: const Text('Add work hours'),
            ),
          ),
          const SizedBox(height: 24),
          const _SectionHeader('End-of-day summary'),
          const Text(
            'One notification a day with your drives sorted into work and '
            'personal. Confirm them all with one tap.',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Summary time'),
            trailing: Text(_fmtMinutes(prefs.summaryMinutes)),
            onTap: _pickSummaryTime,
          ),
          const SizedBox(height: 16),
          const _SectionHeader('Work purpose'),
          const Text(
            'Filled in on drives the app labels as work.',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(prefs.workPurpose),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editWorkPurpose,
          ),
          const SizedBox(height: 8),
          const Text(
            'Named places (Settings > Places) also count: mark a place Home, or '
            'give it a default category.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Future<void> _addWorkHours() async {
    final weekdays = <int>{1, 2, 3, 4, 5};
    var start = const TimeOfDay(hour: 9, minute: 0);
    var end = const TimeOfDay(hour: 17, minute: 0);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
          ),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Work hours',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: List.generate(7, (i) {
                    final wd = i + 1;
                    return FilterChip(
                      label: Text(_dayLabels[i]),
                      selected: weekdays.contains(wd),
                      onSelected: (v) =>
                          setModal(() => v ? weekdays.add(wd) : weekdays.remove(wd)),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _TimeButton(
                        label: 'Start',
                        time: start,
                        onTap: () async {
                          final t = await showTimePicker(context: context, initialTime: start);
                          if (t != null) setModal(() => start = t);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _TimeButton(
                        label: 'End',
                        time: end,
                        onTap: () async {
                          final t = await showTimePicker(context: context, initialTime: end);
                          if (t != null) setModal(() => end = t);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                          onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: weekdays.isEmpty
                            ? null
                            : () {
                                final wh = WorkHours(
                                  id: const Uuid().v4(),
                                  weekdays: weekdays.toList()..sort(),
                                  startMinutes: start.hour * 60 + start.minute,
                                  endMinutes: end.hour * 60 + end.minute,
                                );
                                final notifier = ref.read(settingsProvider.notifier);
                                notifier.setWorkHours([
                                  ...ref.read(settingsProvider).workHours,
                                  wh,
                                ]);
                                Navigator.pop(ctx);
                              },
                        child: const Text('Save'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickSummaryTime() async {
    final current = WorkPatternService.instance.prefs;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: current.summaryMinutes ~/ 60,
        minute: current.summaryMinutes % 60,
      ),
    );
    if (picked == null) return;
    await WorkPatternService.instance.savePrefs(WorkPatternPrefs(
      summaryMinutes: picked.hour * 60 + picked.minute,
      workPurpose: current.workPurpose,
    ));
    if (mounted) setState(() {});
  }

  Future<void> _editWorkPurpose() async {
    final current = WorkPatternService.instance.prefs;
    final ctrl = TextEditingController(text: current.workPurpose);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Work purpose'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Business appointment'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null) return;
    await WorkPatternService.instance.savePrefs(WorkPatternPrefs(
      summaryMinutes: current.summaryMinutes,
      workPurpose: value,
    ));
    if (mounted) setState(() {});
  }
}

class _SectionHeader extends StatelessWidget {
  final String text;
  const _SectionHeader(this.text);

  @override
  Widget build(BuildContext context) =>
      Text(text, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16));
}

class _TimeButton extends StatelessWidget {
  final String label;
  final TimeOfDay time;
  final VoidCallback onTap;
  const _TimeButton({required this.label, required this.time, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      child: Text('$label: ${_fmtTime(time)}'),
    );
  }
}

String _fmtMinutes(int m) {
  final h = m ~/ 60;
  final mm = m % 60;
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final ap = h < 12 ? 'AM' : 'PM';
  return '$h12:${mm.toString().padLeft(2, '0')} $ap';
}

String _fmtTime(TimeOfDay t) => _fmtMinutes(t.hour * 60 + t.minute);

String _fmtWorkHours(WorkHours wh) {
  const labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final days = wh.weekdays.map((d) => labels[d - 1]).join(', ');
  return '$days, ${_fmtMinutes(wh.startMinutes)} to ${_fmtMinutes(wh.endMinutes)}';
}