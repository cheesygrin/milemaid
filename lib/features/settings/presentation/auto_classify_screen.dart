import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/models/work_hours.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/location_service.dart';
import 'package:milemaid/core/services/trip_sync_service.dart';
import 'package:milemaid/features/settings/providers/settings_provider.dart';
import 'package:uuid/uuid.dart';

/// Manage the auto-classification rules: work hours and named places.
/// Places live in the same Hive store as Settings → Places (including Home).
class AutoClassifyScreen extends ConsumerStatefulWidget {
  const AutoClassifyScreen({super.key});

  @override
  ConsumerState<AutoClassifyScreen> createState() => _AutoClassifyScreenState();
}

class _AutoClassifyScreenState extends ConsumerState<AutoClassifyScreen> {
  static const _dayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  List<NamedLocation> _places = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_migrateAndReload());
  }

  Future<void> _migrateAndReload() async {
    final db = DatabaseService();
    final settings = db.getSettings();
    // One-time: copy legacy settings.namedLocations into Hive Places.
    if (settings.namedLocations.isNotEmpty) {
      final existingIds = db.getAllLocations().map((p) => p.id).toSet();
      for (final loc in settings.namedLocations) {
        if (existingIds.contains(loc.id)) continue;
        await db.saveLocation(loc);
        unawaited(TripSyncService.instance.upsertPlace(loc));
      }
      await ref.read(settingsProvider.notifier).setNamedLocations(const []);
    }
    if (mounted) {
      setState(() => _places = db.getAllLocations());
    }
  }

  void _reloadPlaces() {
    setState(() => _places = DatabaseService().getAllLocations());
  }

  List<NamedLocation> get _autoPlaces =>
      _places.where((p) => p.defaultCategory != null).toList();

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final autoPlaces = _autoPlaces;

    return Scaffold(
      appBar: AppBar(title: const Text('Auto-classification')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const _SectionHeader('Work hours'),
          Text(
            homePlaceExists
                ? 'Paused while a Home place is set — return-home grouping asks about the day instead. Remove Home in Places to use work hours again.'
                : 'Drives that start during these hours are marked Business automatically.',
            style: const TextStyle(fontSize: 13, color: Colors.grey),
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
              onPressed: homePlaceExists ? null : _addWorkHours,
              icon: const Icon(Icons.add),
              label: const Text('Add work hours'),
            ),
          ),
          const SizedBox(height: 24),
          const _SectionHeader('Named locations'),
          const Text(
            'Drives that start near these Places are marked with the category you set. Same list as Settings → Places.',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          if (autoPlaces.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No auto-classify places yet. Add one here or set a default category on a Place.',
                style: TextStyle(color: Colors.grey),
              ),
            )
          else
            ...autoPlaces.map((loc) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(loc.isHome ? Icons.home_outlined : Icons.place_outlined),
                  title: Text(loc.name),
                  subtitle: Text(
                    '${loc.defaultCategory!.displayName} • ${loc.radiusMeters.toStringAsFixed(0)} m'
                    '${loc.isHome ? ' • Home' : ''}',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _clearAutoCategory(loc),
                  ),
                )),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _addLocation,
              icon: const Icon(Icons.add),
              label: const Text('Add location'),
            ),
          ),
        ],
      ),
    );
  }

  bool get homePlaceExists => _places.any((p) => p.isHome);

  Future<void> _clearAutoCategory(NamedLocation loc) async {
    final updated = NamedLocation(
      id: loc.id,
      name: loc.name,
      latitude: loc.latitude,
      longitude: loc.longitude,
      radiusMeters: loc.radiusMeters,
      address: loc.address,
      defaultCategory: null,
      defaultPurpose: loc.defaultPurpose,
      isHome: loc.isHome,
      createdAt: loc.createdAt,
    );
    await DatabaseService().saveLocation(updated);
    unawaited(TripSyncService.instance.upsertPlace(updated));
    _reloadPlaces();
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
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  children: List.generate(7, (i) {
                    final day = i + 1;
                    final selected = weekdays.contains(day);
                    return FilterChip(
                      label: Text(_dayLabels[i]),
                      selected: selected,
                      onSelected: (v) => setModal(() {
                        if (v) {
                          weekdays.add(day);
                        } else {
                          weekdays.remove(day);
                        }
                      }),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _TimeButton(
                      label: 'Start',
                      time: start,
                      onTap: () async {
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: start,
                        );
                        if (picked != null) setModal(() => start = picked);
                      },
                    ),
                    const SizedBox(width: 8),
                    _TimeButton(
                      label: 'End',
                      time: end,
                      onTap: () async {
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: end,
                        );
                        if (picked != null) setModal(() => end = picked);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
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
                            final current = ref.read(settingsProvider).workHours;
                            ref
                                .read(settingsProvider.notifier)
                                .setWorkHours([...current, wh]);
                            Navigator.pop(ctx);
                          },
                    child: const Text('Save'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _addLocation() async {
    final nameCtrl = TextEditingController();
    final radiusCtrl = TextEditingController(text: '100');
    var cat = TripCategory.business;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          title: const Text('Add location'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              TextField(
                controller: radiusCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Radius (meters)'),
              ),
              const SizedBox(height: 12),
              const Text('Auto-classify as', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: TripCategory.values.map((c) {
                  return ChoiceChip(
                    label: Text(c.displayName),
                    selected: c == cat,
                    onSelected: (_) => setModal(() => cat = c),
                  );
                }).toList(),
              ),
              const SizedBox(height: 8),
              const Text(
                'Saved at your current position into Places.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true) return;

    final name = nameCtrl.text.trim();
    if (name.isEmpty) return;

    final pos = await LocationService().getCurrentPosition();
    final radius = int.tryParse(radiusCtrl.text.trim()) ?? 100;
    final loc = NamedLocation(
      id: const Uuid().v4(),
      name: name,
      latitude: pos?.latitude ?? 0.0,
      longitude: pos?.longitude ?? 0.0,
      radiusMeters: radius.toDouble(),
      defaultCategory: cat,
      createdAt: DateTime.now(),
    );
    await DatabaseService().saveLocation(loc);
    unawaited(TripSyncService.instance.upsertPlace(loc));
    _reloadPlaces();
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
