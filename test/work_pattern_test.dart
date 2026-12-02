import 'package:flutter_test/flutter_test.dart';
import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/services/daily_summary_service.dart';
import 'package:milemaid/core/services/work_pattern.dart';

// Synthetic coordinates only (open country, not real places).
const home = LatLngPoint(latitude: 40.0, longitude: -100.0);
const gas = LatLngPoint(latitude: 40.01, longitude: -100.0);
const siteA = LatLngPoint(latitude: 40.05, longitude: -100.0);
const siteB = LatLngPoint(latitude: 40.10, longitude: -100.05);
const store = LatLngPoint(latitude: 39.97, longitude: -100.02);

Trip drive(
  String id,
  DateTime start,
  DateTime end,
  LatLngPoint from,
  LatLngPoint to, {
  TripCategory category = TripCategory.other,
  bool confirmed = false,
  String? purpose,
}) =>
    Trip(
      id: id,
      startTime: start,
      endTime: end,
      distanceMiles: 5,
      durationMinutes: end.difference(start).inMinutes,
      routePoints: [from, to],
      category: category,
      isConfirmed: confirmed,
      purpose: purpose,
    );

final homePlace = NamedLocation(
  id: 'home',
  name: 'Home',
  latitude: home.latitude,
  longitude: home.longitude,
  createdAt: DateTime(2026, 1, 1),
  isHome: true,
);

DriveFeatures feat({
  required ArrivalBucket arrival,
  required TimeBucket time,
  required PlaceBucket place,
  Duration? dwell,
}) =>
    DriveFeatures(
      startsAtHome: false,
      endsAtHome: false,
      arrival: arrival,
      time: time,
      place: place,
      arrivedAt: DateTime(2026, 12, 1, 8, 56),
      dwellTime: dwell,
    );

void main() {
  group('WorkModel priors', () {
    final m = WorkModel();

    test('weekday arrival near the hour at a new address, long stay -> work', () {
      final p = m.pWork(feat(
        arrival: ArrivalBucket.nearHour,
        time: TimeBucket.workTime,
        place: PlaceBucket.newPlace,
        dwell: const Duration(hours: 2),
      ));
      expect(p, greaterThanOrEqualTo(0.9));
      expect(guessFor(p), WorkGuess.work);
    });

    test('same arrival before the stay is known -> still work', () {
      final p = m.pWork(feat(
        arrival: ArrivalBucket.nearHour,
        time: TimeBucket.workTime,
        place: PlaceBucket.newPlace,
      ));
      expect(guessFor(p), WorkGuess.work);
    });

    test('weekend afternoon at a known personal place -> personal', () {
      final p = m.pWork(feat(
        arrival: ArrivalBucket.offHour,
        time: TimeBucket.offTime,
        place: PlaceBucket.knownPersonal,
      ));
      expect(guessFor(p), WorkGuess.personal);
    });

    test('weekday 12:17 at a new address for 20 min -> not sure', () {
      final p = m.pWork(feat(
        arrival: ArrivalBucket.offHour,
        time: TimeBucket.workTime,
        place: PlaceBucket.newPlace,
        dwell: const Duration(minutes: 20),
      ));
      expect(guessFor(p), WorkGuess.unsure);
    });
  });

  test('learns from confirmed drives', () {
    final m = WorkModel();
    final lunch = feat(
      arrival: ArrivalBucket.offHour,
      time: TimeBucket.workTime,
      place: PlaceBucket.newPlace,
      dwell: const Duration(minutes: 20),
    );
    for (var i = 0; i < 10; i++) {
      m.learn(lunch, isWork: false);
    }
    expect(guessFor(m.pWork(lunch)), WorkGuess.personal);
  });

  test('a workday: fuel stop, two inspections, drive home are all work', () {
    DateTime t(int h, int m) => DateTime(2026, 12, 1, h, m); // a Tuesday
    final trips = [
      drive('fuel', t(8, 20), t(8, 30), home, gas),
      drive('a', t(8, 35), t(8, 56), gas, siteA),
      drive('b', t(11, 30), t(11, 58), siteA, siteB),
      drive('home', t(14, 0), t(14, 30), siteB, home),
    ];
    final ctx = WorkPatternContext(
      trips: trips,
      places: [homePlace],
      home: HomeSpot.fromPlace(homePlace),
    );
    final d = ctx.decide();
    expect(d['a']!.guess, WorkGuess.work);
    expect(d['b']!.guess, WorkGuess.work);
    expect(d['fuel']!.category, TripCategory.business);
    expect(d['fuel']!.purpose, WorkPurposes.betweenJobs);
    expect(d['home']!.category, TripCategory.business);
    expect(d['home']!.purpose, WorkPurposes.returnHome);
    expect(d['a']!.reason, contains('8:56 AM'));
  });

  test('a Saturday errand and the drive home are personal', () {
    DateTime t(int h, int m) => DateTime(2026, 12, 5, h, m); // a Saturday
    final trips = [
      drive('store', t(14, 0), t(14, 20), home, store),
      drive('back', t(14, 50), t(15, 10), store, home),
    ];
    final ctx = WorkPatternContext(
      trips: trips,
      places: [homePlace],
      home: HomeSpot.fromPlace(homePlace),
    );
    final d = ctx.decide();
    expect(d['store']!.category, TripCategory.personal);
    expect(d['back']!.category, TripCategory.personal);
    expect(d['back']!.purpose, isNull);
  });

  test('confirmed drives get no decision and train the model', () {
    DateTime t(int d, int h, int m) => DateTime(2026, 11, d, h, m);
    final trips = [
      drive('old', t(3, 8, 30), t(3, 8, 57), home, siteA,
          category: TripCategory.business, confirmed: true),
      drive('new', t(4, 8, 30), t(4, 8, 55), home, siteB),
    ];
    final ctx = WorkPatternContext(trips: trips, places: const [], home: null);
    expect(ctx.train().workDrives, 1);
    final d = ctx.decide();
    expect(d.containsKey('old'), isFalse);
    expect(d['new']!.guess, WorkGuess.work);
  });

  test('suggests Home where the phone spends the night', () {
    final trips = <Trip>[];
    for (var day = 1; day <= 3; day++) {
      trips.add(drive('in$day', DateTime(2026, 11, day, 17), DateTime(2026, 11, day, 17, 20),
          siteA, home));
      trips.add(drive('out$day', DateTime(2026, 11, day + 1, 7, 30),
          DateTime(2026, 11, day + 1, 7, 50), home, siteB));
    }
    final spot = suggestHome(trips);
    expect(spot, isNotNull);
    expect(spot!.contains(home.latitude, home.longitude), isTrue);
    expect(spot.nights, 3);
    expect(suggestHome(trips, excluded: [spot]), isNull);
  });

  test('purpose overwrite only touches app-filled purposes', () {
    expect(WorkPurposes.isAuto(null, 'Home inspection'), isTrue);
    expect(WorkPurposes.isAuto('Home inspection', 'Home inspection'), isTrue);
    expect(WorkPurposes.isAuto(WorkPurposes.returnHome, 'x'), isTrue);
    expect(WorkPurposes.isAuto('Picked up kids', 'Home inspection'), isFalse);
  });

  group('daily summary', () {
    test('fires today at the set time, or tomorrow once it has passed', () {
      expect(DailySummaryService.nextFireTime(DateTime(2026, 12, 1, 15), 19 * 60),
          DateTime(2026, 12, 1, 19));
      expect(DailySummaryService.nextFireTime(DateTime(2026, 12, 1, 19, 30), 19 * 60),
          DateTime(2026, 12, 2, 19));
    });

    test('counts work and personal miles; flags drives it is unsure about', () {
      DateTime t(int h) => DateTime(2026, 12, 1, h);
      final trips = [
        drive('w1', t(8), t(9), home, siteA, category: TripCategory.business),
        drive('w2', t(11), t(12), siteA, siteB, category: TripCategory.business),
        drive('p1', t(17), t(18), home, store, category: TripCategory.personal),
      ];
      final ok = DailySummaryService.buildText(trips, const {}, t(19));
      expect(ok.title, "Today's drives");
      expect(ok.body, contains('2 work drives (10.0 mi)'));
      expect(ok.body, contains('1 personal drive (5.0 mi)'));
      expect(ok.needsReview, isFalse);

      final unsure = DailySummaryService.buildText(trips, {
        'p1': const DriveDecision(
            tripId: 'p1', pWork: 0.4, guess: WorkGuess.unsure, reason: ''),
      }, t(19));
      expect(unsure.needsReview, isTrue);
      expect(unsure.body, contains('1 needs a look'));
    });
  });
}
