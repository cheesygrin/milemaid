import 'dart:math' as math;

import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/models/work_hours.dart';

/// Learns when the user is working from the drives they have confirmed, and
/// guesses Work or Personal for new drives. Pure Dart: no storage, no plugins.
///
/// Signals (each scored from the user's own confirmed history, starting from
/// built-in priors):
///   - arrival near the top of the hour (:40 to :05), typical for appointments
///   - arrival inside work time (the user's Work Hours, or weekdays 7am-6pm)
///   - destination: a new address, a place visited before, or a named place
///   - how long the user stayed (known once the next drive starts)
/// Day rules then link drives: short stops next to work stops are work, and
/// the drive home after work is always work (home office).

/// Purposes the app fills in by itself. A drive whose purpose is one of these
/// (or empty) may be re-labelled; anything else was typed by the user.
class WorkPurposes {
  WorkPurposes._();
  static const String returnHome = 'Return to home office';
  static const String betweenJobs = 'Stop between job sites';
  static const String defaultWork = 'Business appointment';

  static bool isAuto(String? purpose, String workPurpose) {
    if (purpose == null || purpose.trim().isEmpty) return true;
    return purpose == returnHome ||
        purpose == betweenJobs ||
        purpose == defaultWork ||
        purpose == workPurpose;
  }
}

enum WorkGuess { work, personal, unsure }

enum ArrivalBucket { nearHour, offHour }

enum TimeBucket { workTime, offTime }

enum PlaceBucket { knownWork, knownPersonal, visited, newPlace }

enum DwellBucket { long, medium, short }

/// Where the user lives (a confirmed Home place, or a suggested one).
class HomeSpot {
  final double latitude;
  final double longitude;
  final double radiusMeters;
  final bool confirmed;
  final int nights;
  final String? address;

  const HomeSpot({
    required this.latitude,
    required this.longitude,
    this.radiusMeters = 150,
    this.confirmed = false,
    this.nights = 0,
    this.address,
  });

  factory HomeSpot.fromPlace(NamedLocation p) => HomeSpot(
        latitude: p.latitude,
        longitude: p.longitude,
        radiusMeters: p.radiusMeters,
        confirmed: true,
        address: p.address,
      );

  bool contains(double lat, double lng) =>
      metersBetween(lat, lng, latitude, longitude) <= radiusMeters;
}

/// Flat-earth distance in meters; accurate enough at neighbourhood scale.
double metersBetween(double lat1, double lng1, double lat2, double lng2) {
  const metersPerDegree = 111320.0;
  final dLat = (lat1 - lat2) * metersPerDegree;
  final dLng = (lng1 - lng2) *
      metersPerDegree *
      math.cos(((lat1 + lat2) / 2) * math.pi / 180);
  return math.sqrt(dLat * dLat + dLng * dLng);
}

class DriveFeatures {
  final bool startsAtHome;
  final bool endsAtHome;
  final ArrivalBucket arrival;
  final TimeBucket time;
  final PlaceBucket place;
  final String? placeName;

  /// Time parked after this drive; null when the next drive hasn't happened.
  final Duration? dwellTime;
  final DateTime arrivedAt;

  const DriveFeatures({
    required this.startsAtHome,
    required this.endsAtHome,
    required this.arrival,
    required this.time,
    required this.place,
    required this.arrivedAt,
    this.placeName,
    this.dwellTime,
  });

  DwellBucket? get dwell {
    final d = dwellTime;
    if (d == null) return null;
    if (d.inMinutes >= 45) return DwellBucket.long;
    if (d.inMinutes >= 10) return DwellBucket.medium;
    return DwellBucket.short;
  }

  bool get isShortStop => dwellTime != null && dwellTime!.inMinutes < 15;
}

/// The app's call for one unconfirmed drive.
class DriveDecision {
  final String tripId;
  final double pWork;
  final WorkGuess guess;
  final String reason;

  /// Purpose to fill in when the user hasn't typed one; null for personal.
  final String? purpose;

  const DriveDecision({
    required this.tripId,
    required this.pWork,
    required this.guess,
    required this.reason,
    this.purpose,
  });

  TripCategory get category =>
      pWork >= 0.5 ? TripCategory.business : TripCategory.personal;
}

WorkGuess guessFor(double p) {
  if (p >= WorkModel.workThreshold) return WorkGuess.work;
  if (p <= WorkModel.personalThreshold) return WorkGuess.personal;
  return WorkGuess.unsure;
}

/// Naive-Bayes style score over the four signals. Starts from priors that
/// encode "arriving near the hour at a new address on a weekday means work",
/// then adds one count per confirmed drive, so it adapts to the user.
class WorkModel {
  static const double workThreshold = 0.8;
  static const double personalThreshold = 0.2;

  // [work, personal] pseudo-counts per bucket.
  final Map<Enum, List<double>> _counts = {
    ArrivalBucket.nearHour: [8, 1],
    ArrivalBucket.offHour: [2, 6],
    TimeBucket.workTime: [9, 4],
    TimeBucket.offTime: [1, 6],
    PlaceBucket.knownWork: [4, 0.2],
    PlaceBucket.knownPersonal: [0.2, 4],
    PlaceBucket.visited: [2, 5],
    PlaceBucket.newPlace: [6, 2],
    DwellBucket.long: [7, 3],
    DwellBucket.medium: [2, 4],
    DwellBucket.short: [1, 3],
  };

  int workDrives = 0;
  int personalDrives = 0;

  static const List<List<Enum>> _features = [
    ArrivalBucket.values,
    TimeBucket.values,
    PlaceBucket.values,
    DwellBucket.values,
  ];

  List<Enum> _bucketsOf(DriveFeatures f) => [
        f.arrival,
        f.time,
        f.place,
        if (f.dwell != null) f.dwell!,
      ];

  void learn(DriveFeatures f, {required bool isWork}) {
    final i = isWork ? 0 : 1;
    for (final b in _bucketsOf(f)) {
      _counts[b]![i] += 1;
    }
    if (isWork) {
      workDrives++;
    } else {
      personalDrives++;
    }
  }

  double pWork(DriveFeatures f) {
    var logit = math.log((workDrives + 5) / (personalDrives + 5));
    for (final b in _bucketsOf(f)) {
      final siblings = _features.firstWhere((list) => list.contains(b));
      double sumW = 0, sumP = 0;
      for (final s in siblings) {
        sumW += _counts[s]![0];
        sumP += _counts[s]![1];
      }
      final pbW = _counts[b]![0] / sumW;
      final pbP = _counts[b]![1] / sumP;
      logit += math.log(pbW / pbP);
    }
    return 1 / (1 + math.exp(-logit));
  }
}

/// Everything the pattern needs, built once per refresh.
class WorkPatternContext {
  /// All drives, sorted by start time (oldest first).
  final List<Trip> trips;
  final List<NamedLocation> places;
  final HomeSpot? home;
  final List<WorkHours> workHours;
  final String workPurpose;

  late final List<NamedLocation> _otherPlaces =
      places.where((p) => !p.isHome).toList();
  late final Map<String, int> _index = {
    for (var i = 0; i < trips.length; i++) trips[i].id: i,
  };

  WorkPatternContext({
    required List<Trip> trips,
    required this.places,
    required this.home,
    this.workHours = const [],
    this.workPurpose = WorkPurposes.defaultWork,
  }) : trips = List.of(trips)..sort((a, b) => a.startTime.compareTo(b.startTime));

  /// Features for [trip], or null when it has no recorded route.
  DriveFeatures? featuresOf(Trip trip) {
    if (trip.routePoints.isEmpty) return null;
    final i = _index[trip.id];
    if (i == null) return null;
    final start = trip.routePoints.first;
    final end = trip.routePoints.last;
    final home = this.home;

    final arrived = trip.endTime;
    final m = arrived.minute;
    final arrival =
        (m >= 40 || m <= 5) ? ArrivalBucket.nearHour : ArrivalBucket.offHour;

    final inWorkTime = workHours.isNotEmpty
        ? workHours.any((w) => w.covers(arrived))
        : arrived.weekday <= DateTime.friday &&
            arrived.hour >= 7 &&
            arrived.hour < 18;

    PlaceBucket place;
    String? placeName;
    final named = _nearestPlace(end.latitude, end.longitude);
    if (named != null) {
      placeName = named.name;
      place = switch (named.defaultCategory) {
        TripCategory.business => PlaceBucket.knownWork,
        TripCategory.personal => PlaceBucket.knownPersonal,
        _ => PlaceBucket.visited,
      };
    } else {
      place = _visitedBefore(i, end.latitude, end.longitude)
          ? PlaceBucket.visited
          : PlaceBucket.newPlace;
    }

    Duration? dwell;
    if (i + 1 < trips.length) {
      final gap = trips[i + 1].startTime.difference(trip.endTime);
      if (!gap.isNegative) dwell = gap;
    }

    return DriveFeatures(
      startsAtHome: home?.contains(start.latitude, start.longitude) ?? false,
      endsAtHome: home?.contains(end.latitude, end.longitude) ?? false,
      arrival: arrival,
      time: inWorkTime ? TimeBucket.workTime : TimeBucket.offTime,
      place: place,
      placeName: placeName,
      dwellTime: dwell,
      arrivedAt: arrived,
    );
  }

  NamedLocation? _nearestPlace(double lat, double lng) {
    NamedLocation? best;
    var bestMeters = double.infinity;
    for (final p in _otherPlaces) {
      final d = metersBetween(lat, lng, p.latitude, p.longitude);
      if (d <= p.radiusMeters && d < bestMeters) {
        best = p;
        bestMeters = d;
      }
    }
    return best;
  }

  /// True when an earlier drive (within a year) ended within 150 m.
  bool _visitedBefore(int i, double lat, double lng) {
    final cutoff = trips[i].startTime.subtract(const Duration(days: 365));
    for (var j = i - 1; j >= 0; j--) {
      final t = trips[j];
      if (t.startTime.isBefore(cutoff)) break;
      if (t.routePoints.isEmpty) continue;
      final e = t.routePoints.last;
      if (metersBetween(lat, lng, e.latitude, e.longitude) <= 150) return true;
    }
    return false;
  }

  /// Model trained on every confirmed Business/Personal drive of the last year,
  /// except drives home and the app's own linked stops.
  WorkModel train() {
    final model = WorkModel();
    if (trips.isEmpty) return model;
    final cutoff = trips.last.startTime.subtract(const Duration(days: 365));
    for (final t in trips) {
      if (!t.isConfirmed || t.startTime.isBefore(cutoff)) continue;
      if (t.category != TripCategory.business &&
          t.category != TripCategory.personal) {
        continue;
      }
      if (t.purpose == WorkPurposes.returnHome ||
          t.purpose == WorkPurposes.betweenJobs) {
        continue;
      }
      final f = featuresOf(t);
      if (f == null || f.endsAtHome) continue;
      model.learn(f, isWork: t.category == TripCategory.business);
    }
    return model;
  }

  /// Decisions for every unconfirmed drive with a route, using day rules.
  Map<String, DriveDecision> decide({WorkModel? model}) {
    final m = model ?? train();
    final byDay = <String, List<Trip>>{};
    for (final t in trips) {
      byDay.putIfAbsent(_dayKey(t.startTime), () => []).add(t);
    }
    final out = <String, DriveDecision>{};
    for (final day in byDay.values) {
      if (day.every((t) => t.isConfirmed)) continue;
      out.addAll(_decideDay(day, m));
    }
    return out;
  }

  Map<String, DriveDecision> _decideDay(List<Trip> day, WorkModel m) {
    final n = day.length;
    final feats = [for (final t in day) featuresOf(t)];
    final p = List<double?>.filled(n, null);
    final reasons = List<String>.filled(n, '');
    final purposes = List<String?>.filled(n, null);
    // Drives that anchor the work day: confirmed Business, or a likely
    // appointment (not a quick stop).
    final workish = List<bool>.filled(n, false);

    for (var i = 0; i < n; i++) {
      final t = day[i];
      final f = feats[i];
      if (t.isConfirmed) {
        workish[i] = t.category == TripCategory.business;
        continue;
      }
      if (f == null || f.endsAtHome) continue;
      p[i] = m.pWork(f);
      reasons[i] = _reason(f);
      purposes[i] = workPurpose;
      workish[i] = p[i]! >= WorkModel.workThreshold;
    }

    // Short stops next to work count as work (fuel, supplies). Repeat so a
    // chain of stops before or after an appointment is linked too.
    for (var pass = 0; pass < 3; pass++) {
      var changed = false;
      for (var i = 0; i < n; i++) {
        final f = feats[i];
        if (day[i].isConfirmed || f == null || f.endsAtHome) continue;
        if (!f.isShortStop || f.place == PlaceBucket.knownPersonal) continue;
        if (workish[i]) continue;
        final prevWork = i > 0 && workish[i - 1];
        final nextWork = i + 1 < n && workish[i + 1];
        if (prevWork || nextWork) {
          p[i] = math.max(p[i] ?? 0, 0.9);
          reasons[i] = 'Short stop between job sites';
          purposes[i] = WorkPurposes.betweenJobs;
          workish[i] = true;
          changed = true;
        }
      }
      if (!changed) break;
    }

    // Drives ending at Home: after work that day it's the drive back to the
    // home office (always business); otherwise personal.
    for (var i = 0; i < n; i++) {
      final f = feats[i];
      if (day[i].isConfirmed || f == null || !f.endsAtHome) continue;
      final workedEarlier = workish.sublist(0, i).any((w) => w);
      if (workedEarlier && !f.startsAtHome) {
        p[i] = 0.97;
        reasons[i] = 'Drive home after work';
        purposes[i] = WorkPurposes.returnHome;
      } else {
        p[i] = 0.1;
        reasons[i] = 'Ended at Home';
        purposes[i] = null;
      }
    }

    final out = <String, DriveDecision>{};
    for (var i = 0; i < n; i++) {
      final pi = p[i];
      if (pi == null) continue;
      out[day[i].id] = DriveDecision(
        tripId: day[i].id,
        pWork: pi,
        guess: guessFor(pi),
        reason: reasons[i],
        purpose: pi >= 0.5 ? purposes[i] : null,
      );
    }
    return out;
  }

  static String _dayKey(DateTime t) => '${t.year}-${t.month}-${t.day}';

  static String _reason(DriveFeatures f) {
    final parts = <String>[];
    final t = _clock(f.arrivedAt);
    parts.add(f.arrival == ArrivalBucket.nearHour
        ? 'Arrived $t, near the hour'
        : 'Arrived $t');
    parts.add(switch (f.place) {
      PlaceBucket.newPlace => 'new address',
      PlaceBucket.visited =>
        f.placeName != null ? 'at ${f.placeName}' : 'been here before',
      _ => 'at ${f.placeName ?? 'a saved place'}',
    });
    final d = f.dwellTime;
    if (d != null) {
      parts.add(d.inMinutes >= 60
          ? 'stayed ${d.inHours} h ${d.inMinutes % 60} min'
          : 'stayed ${d.inMinutes} min');
    }
    if (f.time == TimeBucket.offTime) parts.add('outside work hours');
    return parts.join(' · ');
  }

  static String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final ap = t.hour < 12 ? 'AM' : 'PM';
    return '$h:${t.minute.toString().padLeft(2, '0')} $ap';
  }
}

/// Suggests Home: the place where the phone most often spends the night
/// (a drive ends, and the next one starts after 3 AM the following morning).
/// Needs at least [minNights] distinct nights; spots in [excluded] are skipped.
HomeSpot? suggestHome(
  List<Trip> trips, {
  int minNights = 2,
  List<HomeSpot> excluded = const [],
}) {
  final sorted = List.of(trips)..sort((a, b) => a.startTime.compareTo(b.startTime));
  final clusters = <_Cluster>[];
  for (var i = 0; i + 1 < sorted.length; i++) {
    final t = sorted[i];
    if (t.routePoints.isEmpty) continue;
    final next = sorted[i + 1];
    var threeAm = DateTime(t.endTime.year, t.endTime.month, t.endTime.day, 3);
    if (!threeAm.isAfter(t.endTime)) threeAm = threeAm.add(const Duration(days: 1));
    final overnight = next.startTime.isAfter(threeAm) &&
        next.startTime.difference(t.endTime).inHours >= 6;
    if (!overnight) continue;
    final e = t.routePoints.last;
    if (excluded.any((x) => x.contains(e.latitude, e.longitude))) continue;
    final night = '${threeAm.year}-${threeAm.month}-${threeAm.day}';
    _Cluster? hit;
    for (final c in clusters) {
      if (metersBetween(e.latitude, e.longitude, c.lat, c.lng) <= 150) {
        hit = c;
        break;
      }
    }
    if (hit == null) {
      clusters.add(_Cluster(e.latitude, e.longitude)
        ..nights.add(night)
        ..address = t.endAddress);
    } else {
      hit.add(e.latitude, e.longitude, night, t.endAddress);
    }
  }
  clusters.sort((a, b) => b.nights.length.compareTo(a.nights.length));
  if (clusters.isEmpty || clusters.first.nights.length < minNights) return null;
  final c = clusters.first;
  return HomeSpot(
    latitude: c.lat,
    longitude: c.lng,
    nights: c.nights.length,
    address: c.address,
  );
}

class _Cluster {
  double lat;
  double lng;
  int points = 1;
  final Set<String> nights = {};
  String? address;

  _Cluster(this.lat, this.lng);

  void add(double la, double lo, String night, String? addr) {
    lat = (lat * points + la) / (points + 1);
    lng = (lng * points + lo) / (points + 1);
    points++;
    nights.add(night);
    if (addr != null && addr.isNotEmpty) address = addr;
  }
}
