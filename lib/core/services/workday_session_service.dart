import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:milemaid/core/models/named_location.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/workday_session.dart';

/// Persists a closed Home→Home loop so the UI can ask "all business?"
class PendingWorkdayPrompt {
  const PendingWorkdayPrompt({
    required this.tripIds,
    required this.totalMiles,
    required this.closedAt,
    required this.homePlaceId,
  });

  final List<String> tripIds;
  final double totalMiles;
  final DateTime closedAt;
  final String homePlaceId;

  int get driveCount => tripIds.length;

  Map<String, dynamic> toJson() => {
        'tripIds': tripIds,
        'totalMiles': totalMiles,
        'closedAt': closedAt.toIso8601String(),
        'homePlaceId': homePlaceId,
      };

  factory PendingWorkdayPrompt.fromJson(Map<String, dynamic> json) {
    return PendingWorkdayPrompt(
      tripIds: (json['tripIds'] as List<dynamic>? ?? [])
          .map((e) => e as String)
          .toList(),
      totalMiles: (json['totalMiles'] as num?)?.toDouble() ?? 0,
      closedAt: DateTime.parse(
        json['closedAt'] as String? ?? DateTime.now().toIso8601String(),
      ),
      homePlaceId: json['homePlaceId'] as String? ?? '',
    );
  }
}

/// Detects return-Home sessions, stores a pending prompt, and notifies.
class WorkdaySessionService {
  WorkdaySessionService._();
  static final WorkdaySessionService instance = WorkdaySessionService._();

  static const _pendingKey = 'pending_workday_prompt';
  static const _focusKey = 'workday_review_focus_ids';
  static const notificationId = 71001;
  static const payloadOpen = 'workday:review';

  final DatabaseService _db = DatabaseService();
  final ValueNotifier<PendingWorkdayPrompt?> pending =
      ValueNotifier<PendingWorkdayPrompt?>(null);

  /// When set, the review deck only shows these unconfirmed trip ids.
  final ValueNotifier<List<String>?> focusTripIds =
      ValueNotifier<List<String>?>(null);

  FlutterLocalNotificationsPlugin? _notifications;

  void attachNotifications(FlutterLocalNotificationsPlugin? plugin) {
    _notifications = plugin;
  }

  void loadPending() {
    pending.value = _readPending();
    focusTripIds.value = _readFocusIds();
  }

  PendingWorkdayPrompt? _readPending() {
    final raw = _db.readMeta(_pendingKey);
    if (raw == null) return null;
    try {
      return PendingWorkdayPrompt.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writePending(PendingWorkdayPrompt? prompt) async {
    await _db.writeMeta(
      _pendingKey,
      prompt == null ? null : jsonEncode(prompt.toJson()),
    );
    pending.value = prompt;
  }

  List<String>? _readFocusIds() {
    final raw = _db.readMeta(_focusKey);
    if (raw == null) return null;
    try {
      final list = (jsonDecode(raw) as List<dynamic>).cast<String>();
      return list.isEmpty ? null : list;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeFocusIds(List<String>? ids) async {
    await _db.writeMeta(
      _focusKey,
      ids == null || ids.isEmpty ? null : jsonEncode(ids),
    );
    focusTripIds.value = ids == null || ids.isEmpty ? null : ids;
  }

  Future<void> clearPending() => _writePending(null);

  Future<void> clearFocus() => _writeFocusIds(null);

  /// Open the swipe deck on just these drives (and drop the banner).
  Future<void> openFocusedReview(List<String> tripIds) async {
    await _writeFocusIds(tripIds);
    await clearPending();
  }

  /// After a trip is saved (with place ids), close a workday session if this
  /// drive returned to Home. Merges into any existing pending prompt so a
  /// second loop the same day does not drop earlier unconfirmed legs.
  Future<WorkdaySession?> considerTrip(
    Trip saved, {
    bool notificationsEnabled = true,
  }) async {
    final home = homePlace(_db.getAllLocations());
    if (home == null) return null;

    final session = detectReturnHomeSession(
      justEnded: saved,
      allTrips: _db.getAllTrips(),
      home: home,
    );
    if (session == null) return null;

    final unconfirmed = session.unconfirmed;
    // At least one unconfirmed leg is enough when Home is set (work hours may
    // have already confirmed the rest).
    if (unconfirmed.isEmpty) return null;

    final existing = _readPending();
    final mergedIds = <String>{
      ...?existing?.tripIds,
      ...unconfirmed.map((t) => t.id),
    }.toList();

    // Prefer live trip objects for miles; fall back for ids already classified.
    final byId = {for (final t in _db.getAllTrips()) t.id: t};
    var miles = 0.0;
    final stillOpen = <String>[];
    for (final id in mergedIds) {
      final trip = byId[id];
      if (trip == null || trip.isConfirmed) continue;
      stillOpen.add(id);
      miles += trip.distanceMiles;
    }
    if (stillOpen.isEmpty) return null;

    final prompt = PendingWorkdayPrompt(
      tripIds: stillOpen,
      totalMiles: miles,
      closedAt: saved.endTime,
      homePlaceId: home.id,
    );
    await _writePending(prompt);

    if (notificationsEnabled) {
      await _notify(prompt, home);
    }
    return session;
  }

  Future<void> _notify(
    PendingWorkdayPrompt prompt,
    NamedLocation home,
  ) async {
    final miles = prompt.totalMiles.toStringAsFixed(1);
    final count = prompt.driveCount;
    final title = 'Back at ${home.name}';
    final body = count == 1
        ? '1 drive ($miles mi). Was it business?'
        : '$count drives ($miles mi). Were they all business?';

    const android = AndroidNotificationDetails(
      'milemaid_workday',
      'Workday review',
      channelDescription: 'Ask after you return home whether drives were business',
      importance: Importance.high,
      priority: Priority.high,
    );
    const ios = DarwinNotificationDetails();

    await _notifications?.show(
      notificationId,
      title,
      body,
      const NotificationDetails(android: android, iOS: ios),
      payload: payloadOpen,
    );
  }
}
