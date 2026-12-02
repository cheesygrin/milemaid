import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/models/trip.dart';

/// A Home → … → Home loop of drives (may span midnight).
class WorkdaySession {
  const WorkdaySession({
    required this.homePlaceId,
    required this.trips,
  });

  final String homePlaceId;

  /// Chronological legs from leaving Home through returning Home.
  final List<Trip> trips;

  List<String> get tripIds => trips.map((t) => t.id).toList();

  List<Trip> get unconfirmed =>
      trips.where((t) => !t.isConfirmed).toList();

  double get totalMiles =>
      trips.fold<double>(0, (sum, t) => sum + t.distanceMiles);

  int get driveCount => trips.length;
}

/// How long a leave-Home → return-Home loop may span (covers overnight).
const Duration workdaySessionMaxSpan = Duration(hours: 36);

/// The single Home place, if the user marked one.
NamedLocation? homePlace(List<NamedLocation> places) {
  for (final place in places) {
    if (place.isHome) return place;
  }
  return null;
}

bool tripStartsAt(Trip trip, NamedLocation home) =>
    trip.startLocationId == home.id;

bool tripEndsAt(Trip trip, NamedLocation home) =>
    trip.endLocationId == home.id;

/// When [justEnded] finishes at Home, find the leave-Home → return-Home
/// session that closed with it. Pure: no Hive, no notifications.
///
/// The leave leg is the latest trip that started at Home at or before this
/// return, within [maxSpan] (default 36 hours). Calendar day is ignored so
/// overnight loops still match.
WorkdaySession? detectReturnHomeSession({
  required Trip justEnded,
  required List<Trip> allTrips,
  required NamedLocation home,
  Duration maxSpan = workdaySessionMaxSpan,
}) {
  if (!tripEndsAt(justEnded, home)) return null;

  final windowStart = justEnded.endTime.subtract(maxSpan);
  final candidates = allTrips
      .where(
        (t) =>
            !t.startTime.isBefore(windowStart) &&
            !t.startTime.isAfter(justEnded.startTime),
      )
      .toList()
    ..sort((a, b) => a.startTime.compareTo(b.startTime));

  if (!candidates.any((t) => t.id == justEnded.id)) {
    candidates.add(justEnded);
    candidates.sort((a, b) => a.startTime.compareTo(b.startTime));
  }

  Trip? leave;
  for (final trip in candidates) {
    if (trip.startTime.isAfter(justEnded.startTime)) break;
    if (tripStartsAt(trip, home)) leave = trip;
  }
  if (leave == null) return null;

  final session = candidates
      .where(
        (t) =>
            !t.startTime.isBefore(leave!.startTime) &&
            !t.startTime.isAfter(justEnded.startTime),
      )
      .toList();

  if (session.length < 2) return null;
  if (session.last.id != justEnded.id) return null;

  return WorkdaySession(homePlaceId: home.id, trips: session);
}
