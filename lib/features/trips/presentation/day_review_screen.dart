import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:milemaid/core/constants/app_colors.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/place_matcher.dart';
import 'package:milemaid/core/services/trip_sync_service.dart';
import 'package:milemaid/core/services/work_pattern.dart';
import 'package:milemaid/core/services/work_pattern_service.dart';
import 'package:milemaid/core/utils/date_helpers.dart';
import 'package:milemaid/features/trips/providers/trips_provider.dart';

/// End-of-day review: every unconfirmed drive with the app's guess. Flip any
/// that are wrong, then confirm them all with one tap.
class DayReviewScreen extends ConsumerStatefulWidget {
  const DayReviewScreen({super.key});

  @override
  ConsumerState<DayReviewScreen> createState() => _DayReviewScreenState();
}

class _DayReviewScreenState extends ConsumerState<DayReviewScreen> {
  final Map<String, TripCategory> _flipped = {};
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final trips = ref.watch(tripsProvider).where((t) => !t.isConfirmed).toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    final service = WorkPatternService.instance;
    final decisions = service.decisions();
    final placesById = locationsById(DatabaseService().getAllLocations());
    final home = service.homeSuggestion();

    final children = <Widget>[];
    if (home != null) {
      children.add(_HomeCard(
        spot: home,
        onAnswer: (isHome) async {
          if (isHome) {
            await service.confirmHome(home);
          } else {
            await service.dismissHome(home);
          }
          if (mounted) setState(() {});
        },
      ));
    }

    String? lastDay;
    for (final t in trips) {
      final day = DateHelpers.groupLabel(t.startTime);
      if (day != lastDay) {
        lastDay = day;
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(day, style: Theme.of(context).textTheme.titleSmall),
        ));
      }
      children.add(_DriveRow(
        trip: t,
        decision: decisions[t.id],
        category: _flipped[t.id] ?? t.category,
        from: placeLabel(t.startLocationId, t.startAddress, placesById),
        to: placeLabel(t.endLocationId, t.endAddress, placesById),
        onTap: () => context.push('/trips/${t.id}'),
        onSet: (c) => setState(() => _flipped[t.id] = c),
      ));
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Review drives')),
      body: trips.isEmpty
          ? const Center(child: Text('All drives are confirmed.'))
          : ListView(padding: const EdgeInsets.only(bottom: 100), children: children),
      bottomNavigationBar: trips.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed: _saving ? null : () => _confirmAll(trips),
                  child: Text('Confirm ${trips.length} drive${trips.length == 1 ? '' : 's'}'),
                ),
              ),
            ),
    );
  }

  Future<void> _confirmAll(List<Trip> trips) async {
    setState(() => _saving = true);
    final db = DatabaseService();
    final workPurpose = WorkPatternService.instance.prefs.workPurpose;
    for (final t in trips) {
      final cat = _flipped[t.id] ?? t.category;
      var purpose = t.purpose;
      if (cat != t.category && WorkPurposes.isAuto(purpose, workPurpose)) {
        purpose = cat == TripCategory.business ? workPurpose : null;
      }
      final saved = t.copyWith(category: cat, purpose: purpose, isConfirmed: true);
      await db.saveTrip(saved);
      unawaited(TripSyncService.instance.upsert(saved));
    }
    await WorkPatternService.instance.refresh();
    if (!mounted) return;
    _flipped.clear();
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Confirmed ${trips.length} drives.')),
    );
    if (context.canPop()) context.pop();
  }
}

class _DriveRow extends StatelessWidget {
  const _DriveRow({
    required this.trip,
    required this.decision,
    required this.category,
    required this.from,
    required this.to,
    required this.onTap,
    required this.onSet,
  });

  final Trip trip;
  final DriveDecision? decision;
  final TripCategory category;
  final String from;
  final String to;
  final VoidCallback onTap;
  final ValueChanged<TripCategory> onSet;

  @override
  Widget build(BuildContext context) {
    final isWork = category == TripCategory.business;
    final unsure = decision?.guess == WorkGuess.unsure;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${DateHelpers.formatTime(trip.startTime)} · ${trip.formattedDistance}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (unsure) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Not sure',
                        style: TextStyle(fontSize: 11, color: AppColors.warning),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '$from → $to',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              if (decision != null && decision!.reason.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  decision!.reason,
                  style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
                ),
              ],
              const SizedBox(height: 8),
              SegmentedButton<TripCategory>(
                segments: const [
                  ButtonSegment(
                    value: TripCategory.business,
                    label: Text('Work'),
                    icon: Icon(Icons.work_outline),
                  ),
                  ButtonSegment(
                    value: TripCategory.personal,
                    label: Text('Personal'),
                    icon: Icon(Icons.home_outlined),
                  ),
                ],
                selected: {isWork ? TripCategory.business : TripCategory.personal},
                onSelectionChanged: (s) => onSet(s.first),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeCard extends StatelessWidget {
  const _HomeCard({required this.spot, required this.onAnswer});

  final HomeSpot spot;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final where = spot.address ?? 'where your phone spends the night';
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Is this Home?', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(where, style: const TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 4),
            const Text(
              'Drives home after work will count as business.',
              style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => onAnswer(false),
                  child: const Text('No'),
                ),
                FilledButton(
                  onPressed: () => onAnswer(true),
                  child: const Text('Yes, Home'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
