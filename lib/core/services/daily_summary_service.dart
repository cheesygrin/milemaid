import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/work_pattern.dart';
import 'package:milemaid/core/services/work_pattern_service.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// One notification a day (default 7 PM) summarizing drives the user hasn't
/// confirmed: "5 work drives (62.4 mi), 2 personal (8.1 mi)". "Looks right"
/// confirms them as shown; tapping opens the day review. This replaces the
/// notification after every drive.
class DailySummaryService {
  DailySummaryService._();
  static final DailySummaryService instance = DailySummaryService._();

  static const int notificationId = 7001;
  static const String okCategory = 'day_summary_ok';
  static const String reviewCategory = 'day_summary_review';
  static const String actionLooksRight = 'looks_right';
  static const String payloadPrefix = 'day:';

  /// Set when the user taps the summary: the app opens the day review.
  final ValueNotifier<int> openReviewRequests = ValueNotifier(0);

  final DatabaseService _db = DatabaseService();
  FlutterLocalNotificationsPlugin? _plugin;
  bool _tzReady = false;

  /// Uses the plugin [TrackingService] already initialized, so a tap on the
  /// summary is delivered to that plugin's response handler.
  void attachNotifications(FlutterLocalNotificationsPlugin? plugin) {
    _plugin = plugin;
  }

  void _ensureTimeZones() {
    if (_tzReady) return;
    tzdata.initializeTimeZones();
    _tzReady = true;
  }

  /// Next time the summary should fire: today at [minutes] past midnight, or
  /// tomorrow if that time has passed.
  static DateTime nextFireTime(DateTime now, int minutes) {
    var at = DateTime(now.year, now.month, now.day, minutes ~/ 60, minutes % 60);
    if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
    return at;
  }

  /// Title/body for the summary of [trips] with their [decisions].
  static ({String title, String body, bool needsReview}) buildText(
    List<Trip> trips,
    Map<String, DriveDecision> decisions,
    DateTime fireAt,
  ) {
    var work = 0, personal = 0, unsure = 0;
    double workMi = 0, personalMi = 0;
    for (final t in trips) {
      final d = decisions[t.id];
      if (d?.guess == WorkGuess.unsure) unsure++;
      if (t.category == TripCategory.business) {
        work++;
        workMi += t.distanceMiles;
      } else {
        personal++;
        personalMi += t.distanceMiles;
      }
    }
    String plural(int n, String w) => '$n $w drive${n == 1 ? '' : 's'}';
    final parts = <String>[
      if (work > 0) '${plural(work, 'work')} (${workMi.toStringAsFixed(1)} mi)',
      if (personal > 0)
        '${plural(personal, 'personal')} (${personalMi.toStringAsFixed(1)} mi)',
    ];
    final allToday = trips.every((t) =>
        t.startTime.year == fireAt.year &&
        t.startTime.month == fireAt.month &&
        t.startTime.day == fireAt.day);
    final title = allToday ? "Today's drives" : 'Drives to confirm';
    final body = unsure > 0
        ? '${parts.join(', ')}. $unsure need${unsure == 1 ? 's' : ''} a look — tap to review.'
        : '${parts.join(', ')}. Look right?';
    return (title: title, body: body, needsReview: unsure > 0);
  }

  /// (Re)schedules the summary for the drives not confirmed yet, or cancels
  /// it when there are none.
  Future<void> reschedule() async {
    try {
      final plugin = _plugin;
      if (plugin == null) return;
      final settings = _db.getSettings();
      final pending = _db.getAllTrips().where((t) => !t.isConfirmed).toList()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
      if (!settings.notificationsEnabled || pending.isEmpty) {
        await plugin.cancel(notificationId);
        return;
      }
      final prefs = WorkPatternService.instance.prefs;
      final fireAt = nextFireTime(DateTime.now(), prefs.summaryMinutes);
      final decisions = WorkPatternService.instance.decisions();
      final text = buildText(pending, decisions, fireAt);
      _ensureTimeZones();
      // fireAt is local wall-clock time. Schedule that instant in UTC so
      // 7 PM means 7 PM on the phone, not 7 PM UTC.
      final fireUtc = fireAt.toUtc();
      final scheduled = tz.TZDateTime.utc(
        fireUtc.year,
        fireUtc.month,
        fireUtc.day,
        fireUtc.hour,
        fireUtc.minute,
      );
      // Only these drives are confirmed by "Looks right", even if more come
      // in before the user answers.
      final payload = '$payloadPrefix${pending.map((t) => t.id).join(',')}';

      await plugin.cancel(notificationId);
      await plugin.zonedSchedule(
        notificationId,
        text.title,
        text.body,
        scheduled,
        NotificationDetails(
          android: AndroidNotificationDetails(
            'milemaid_summary',
            'Daily summary',
            channelDescription: 'End-of-day summary of your drives',
            importance: Importance.high,
            priority: Priority.high,
            actions: text.needsReview
                ? null
                : const <AndroidNotificationAction>[
                    AndroidNotificationAction(
                      actionLooksRight,
                      'Looks right',
                      showsUserInterface: true,
                    ),
                  ],
          ),
          iOS: DarwinNotificationDetails(
            categoryIdentifier: text.needsReview ? reviewCategory : okCategory,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
      );
    } catch (e) {
      debugPrint('DailySummaryService.reschedule failed: $e');
    }
  }

  /// Handles a tap on the summary or its "Looks right" button.
  Future<void> handleResponse(NotificationResponse response) async {
    final payload = response.payload ?? '';
    if (!payload.startsWith(payloadPrefix)) return;
    if (response.actionId == actionLooksRight) {
      final ids = payload
          .substring(payloadPrefix.length)
          .split(',')
          .where((s) => s.isNotEmpty);
      await WorkPatternService.instance.confirm(ids);
    } else {
      openReviewRequests.value++;
    }
  }
}
