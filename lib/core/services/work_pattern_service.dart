import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/services/daily_summary_service.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/trip_enricher.dart';
import 'package:milemaid/core/services/trip_sync_service.dart';
import 'package:milemaid/core/services/work_pattern.dart';
import 'package:uuid/uuid.dart';

/// User choices for the work pattern, stored as JSON in the settings box.
class WorkPatternPrefs {
  /// Time of the end-of-day summary, minutes after midnight (default 7 PM).
  final int summaryMinutes;

  /// Purpose filled in on drives the app labels as work.
  final String workPurpose;

  const WorkPatternPrefs({
    this.summaryMinutes = 19 * 60,
    this.workPurpose = WorkPurposes.defaultWork,
  });

  Map<String, dynamic> toJson() =>
      {'summaryMinutes': summaryMinutes, 'workPurpose': workPurpose};

  factory WorkPatternPrefs.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const WorkPatternPrefs();
    final purpose = (j['workPurpose'] as String?)?.trim();
    return WorkPatternPrefs(
      summaryMinutes: (j['summaryMinutes'] as int?) ?? 19 * 60,
      workPurpose: (purpose == null || purpose.isEmpty)
          ? WorkPurposes.defaultWork
          : purpose,
    );
  }
}

/// Applies the work pattern to drives the user hasn't confirmed yet: each one
/// gets the app's best guess (category and purpose) but stays unconfirmed
/// until the user confirms it in the end-of-day review.
class WorkPatternService {
  WorkPatternService._();
  static final WorkPatternService instance = WorkPatternService._();

  static const String _prefsKey = 'work_pattern';
  static const String _dismissedHomeKey = 'home_dismissed';

  final DatabaseService _db = DatabaseService();
  Future<void>? _running;

  WorkPatternPrefs get prefs => WorkPatternPrefs.fromJson(_db.getJson(_prefsKey));

  Future<void> savePrefs(WorkPatternPrefs p) async {
    await _db.putJson(_prefsKey, p.toJson());
    await refresh();
  }

  /// Confirmed Home place, if the user has one.
  NamedLocation? get homePlace =>
      _db.getAllLocations().where((p) => p.isHome).firstOrNull;

  List<HomeSpot> get _dismissedHomes {
    final j = _db.getJson(_dismissedHomeKey);
    final list = (j?['spots'] as List<dynamic>?) ?? const [];
    return [
      for (final e in list)
        HomeSpot(
          latitude: (e['lat'] as num).toDouble(),
          longitude: (e['lng'] as num).toDouble(),
        ),
    ];
  }

  /// A suggested Home when none is set (shown once in the day review).
  HomeSpot? homeSuggestion() {
    if (homePlace != null) return null;
    return suggestHome(_db.getAllTrips(), excluded: _dismissedHomes);
  }

  HomeSpot? get _home {
    final place = homePlace;
    if (place != null) return HomeSpot.fromPlace(place);
    // Use a suggested home for scoring before the user confirms it.
    return homeSuggestion();
  }

  Future<void> confirmHome(HomeSpot spot) async {
    final place = NamedLocation(
      id: const Uuid().v4(),
      name: 'Home',
      latitude: spot.latitude,
      longitude: spot.longitude,
      address: spot.address,
      createdAt: DateTime.now(),
      isHome: true,
    );
    await _db.saveLocation(place);
    unawaited(TripSyncService.instance.upsertPlace(place));
    await TripEnricher.instance.rematchAll();
    await refresh();
  }

  Future<void> dismissHome(HomeSpot spot) async {
    final j = _db.getJson(_dismissedHomeKey) ?? {};
    final list = List<dynamic>.from((j['spots'] as List<dynamic>?) ?? const []);
    list.add({'lat': spot.latitude, 'lng': spot.longitude});
    await _db.putJson(_dismissedHomeKey, {'spots': list});
    await refresh();
  }

  WorkPatternContext _context() {
    final settings = _db.getSettings();
    return WorkPatternContext(
      trips: _db.getAllTrips(),
      places: _db.getAllLocations(),
      home: _home,
      workHours: settings.workHours,
      workPurpose: prefs.workPurpose,
    );
  }

  /// Current decisions for unconfirmed drives (for the review screen).
  Map<String, DriveDecision> decisions() => _context().decide();

  /// Re-scores unconfirmed drives, writes the guesses, and reschedules the
  /// end-of-day summary. Safe to call often; only one run at a time.
  Future<void> refresh() {
    final running = _running;
    if (running != null) return running;
    final f = _refresh().whenComplete(() => _running = null);
    _running = f;
    return f;
  }

  Future<void> _refresh() async {
    try {
      await _migrateLegacyPlaces();
      final workPurpose = prefs.workPurpose;
      final decisions = _context().decide();
      final trips = {for (final t in _db.getAllTrips()) t.id: t};
      for (final d in decisions.values) {
        final t = trips[d.tripId];
        if (t == null || t.isConfirmed || t.customCategoryLabel != null) continue;
        final keepPurpose = !WorkPurposes.isAuto(t.purpose, workPurpose);
        final purpose = keepPurpose ? t.purpose : d.purpose;
        if (t.category == d.category && t.purpose == purpose) continue;
        final updated = t.copyWith(category: d.category, purpose: purpose);
        await _db.saveTrip(updated);
        unawaited(TripSyncService.instance.upsert(updated));
      }
    } catch (e) {
      debugPrint('WorkPatternService.refresh failed: $e');
    }
    await DailySummaryService.instance.reschedule();
  }

  /// Confirms drives as shown (category/purpose already stored).
  Future<void> confirm(Iterable<String> tripIds) async {
    final trips = {for (final t in _db.getAllTrips()) t.id: t};
    for (final id in tripIds) {
      final t = trips[id];
      if (t == null || t.isConfirmed) continue;
      final updated = t.copyWith(isConfirmed: true);
      await _db.saveTrip(updated);
      unawaited(TripSyncService.instance.upsert(updated));
    }
    await refresh();
  }

  /// Earlier builds kept auto-classify places in UserSettings.namedLocations,
  /// separate from the Places list. Move them into Places once.
  Future<void> _migrateLegacyPlaces() async {
    final settings = _db.getSettings();
    if (settings.namedLocations.isEmpty) return;
    for (final p in settings.namedLocations) {
      if (!_db.hasLocation(p.id)) {
        await _db.saveLocation(p);
        unawaited(TripSyncService.instance.upsertPlace(p));
      }
    }
    await _db.updateSettings(settings.copyWith(namedLocations: const []));
  }
}
