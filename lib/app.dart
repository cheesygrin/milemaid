import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:milemaid/core/models/trip.dart';
import 'package:milemaid/core/services/daily_summary_service.dart';
import 'package:milemaid/core/services/database_service.dart';
import 'package:milemaid/core/services/purchase_service.dart';
import 'package:milemaid/core/services/tracking_health_service.dart';
import 'package:milemaid/core/services/tracking_service.dart';
import 'package:milemaid/core/services/trip_enricher.dart';
import 'package:milemaid/core/services/trip_sync_service.dart';
import 'package:milemaid/core/services/work_pattern_service.dart';
import 'package:milemaid/features/dashboard/providers/dashboard_provider.dart';
import 'package:milemaid/features/trips/providers/trips_provider.dart';
import 'package:milemaid/features/auth/presentation/login_screen.dart';
import 'package:milemaid/features/dashboard/presentation/dashboard_screen.dart';
import 'package:milemaid/features/monetization/presentation/paywall_screen.dart';
import 'package:milemaid/features/onboarding/presentation/onboarding_screen.dart';
import 'package:milemaid/features/reports/presentation/pdf_preview_screen.dart';
import 'package:milemaid/features/reports/presentation/reports_screen.dart';
import 'package:milemaid/features/settings/presentation/auto_classify_screen.dart';
import 'package:milemaid/features/settings/presentation/custom_categories_screen.dart';
import 'package:milemaid/features/settings/presentation/places_screen.dart';
import 'package:milemaid/features/settings/presentation/settings_screen.dart';
import 'package:milemaid/features/settings/presentation/vehicles_screen.dart';
import 'package:milemaid/features/settings/presentation/purposes_screen.dart';
import 'package:milemaid/features/settings/providers/settings_provider.dart';
import 'package:milemaid/features/trips/presentation/add_manual_trip_screen.dart';
import 'package:milemaid/features/trips/presentation/day_review_screen.dart';
import 'package:milemaid/features/trips/presentation/review_deck_screen.dart';
import 'package:milemaid/features/trips/presentation/trip_detail_screen.dart';
import 'package:milemaid/features/trips/presentation/trips_list_screen.dart';
import 'package:milemaid/shared/theme/app_theme.dart';

TripCategory? _categoryQuery(GoRouterState state) {
  final q = state.uri.queryParameters['category'];
  for (final c in TripCategory.values) {
    if (c.name == q) return c;
  }
  return null;
}

final _router = GoRouter(
  initialLocation: '/',
  redirect: (context, state) {
    final done = DatabaseService().getSettings().hasCompletedOnboarding;
    final path = state.uri.path;
    final signingIn = path == '/onboarding' || path == '/login';
    if (!done && !signingIn) return '/onboarding';
    if (done && path == '/onboarding') return '/';
    return null;
  },
  routes: [
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) {
        return Scaffold(
          body: navigationShell,
          bottomNavigationBar: NavigationBar(
            selectedIndex: navigationShell.currentIndex,
            onDestinationSelected: navigationShell.goBranch,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home),
                label: 'Home',
              ),
              NavigationDestination(
                icon: Icon(Icons.route_outlined),
                selectedIcon: Icon(Icons.route),
                label: 'Trips',
              ),
              NavigationDestination(
                icon: Icon(Icons.bar_chart_outlined),
                selectedIcon: Icon(Icons.bar_chart),
                label: 'Reports',
              ),
              NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: 'Settings',
              ),
            ],
          ),
        );
      },
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const DashboardScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/trips',
              builder: (context, state) => TripsListScreen(
                reviewOnly: state.uri.queryParameters['review'] == '1',
                initialCategory: _categoryQuery(state),
              ),
              routes: [
                GoRoute(
                  path: ':id',
                  builder: (context, state) =>
                      TripDetailScreen(tripId: state.pathParameters['id']!),
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/reports',
              builder: (context, state) => const ReportsScreen(),
              routes: [
                GoRoute(
                  path: 'pdf-preview',
                  builder: (context, state) => const PdfPreviewScreen(),
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/settings',
              builder: (context, state) => const SettingsScreen(),
              routes: [
                GoRoute(
                  path: 'vehicles',
                  builder: (context, state) => const VehiclesScreen(),
                ),
                GoRoute(
                  path: 'auto-classify',
                  builder: (context, state) => const AutoClassifyScreen(),
                ),
                GoRoute(
                  path: 'custom-categories',
                  builder: (context, state) => const CustomCategoriesScreen(),
                ),
                GoRoute(
                  path: 'places',
                  builder: (context, state) => const PlacesScreen(),
                ),
                GoRoute(
                  path: 'purposes',
                  builder: (context, state) => const PurposesScreen(),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
    GoRoute(
      path: '/onboarding',
      builder: (context, state) => const OnboardingScreen(),
    ),
    GoRoute(
      path: '/review',
      builder: (context, state) => const ReviewDeckScreen(),
    ),
    GoRoute(
      path: '/day-review',
      builder: (context, state) => const DayReviewScreen(),
    ),
    GoRoute(
      path: '/add-manual',
      builder: (context, state) => const AddManualTripScreen(),
    ),
    GoRoute(
      path: '/login',
      builder: (context, state) => const LoginScreen(),
    ),
    GoRoute(
      path: '/upgrade',
      builder: (context, state) => const PaywallScreen(),
    ),
  ],
);

class MileMaidApp extends ConsumerWidget {
  const MileMaidApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final themeMode = _parseThemeMode(settings.themeMode);

    return MaterialApp.router(
      title: 'MileMaid',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      routerConfig: _router,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => _AppBootstrap(child: child ?? const SizedBox()),
    );
  }

  ThemeMode _parseThemeMode(String mode) {
    switch (mode) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }
}

/// Keeps trip UI in sync with Hive and resumes background tracking after relaunch.
class _AppBootstrap extends ConsumerStatefulWidget {
  const _AppBootstrap({required this.child});

  final Widget child;

  @override
  ConsumerState<_AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends ConsumerState<_AppBootstrap>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    DatabaseService().onTripsChanged = () {
      ref.read(tripsProvider.notifier).refresh();
      ref.read(dashboardProvider.notifier).refresh();
    };

    TrackingService().pendingReviewTripId.addListener(_openPendingTrip);
    TrackingService().pendingClassifyTripId.addListener(_openPendingTrip);
    TrackingService().pendingWorkdayPrompt.addListener(_openWorkdayPrompt);
    PurchaseService.instance.isPro.addListener(_syncWhenProStarts);
    DailySummaryService.instance.openReviewRequests
        .addListener(_openDayReviewIfRequested);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumeTrackingIfNeeded();
      // The app may have been launched by tapping a notification.
      _openPendingTrip();
      _openWorkdayPrompt();
      _openDayReviewIfRequested();
      unawaited(
        TrackingHealthService.instance.checkAndAlert(
          trackerRunning: TrackingService().isTracking,
        ),
      );
      // Re-score unconfirmed drives and reschedule the end-of-day summary.
      unawaited(WorkPatternService.instance.refresh());
    });
  }

  int _handledReviewRequests = 0;

  /// The end-of-day summary was tapped: open the day review.
  void _openDayReviewIfRequested() {
    final requests = DailySummaryService.instance.openReviewRequests.value;
    if (requests == _handledReviewRequests) return;
    _handledReviewRequests = requests;
    if (!DatabaseService().getSettings().hasCompletedOnboarding) return;
    _router.push('/day-review');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    TrackingService().pendingReviewTripId.removeListener(_openPendingTrip);
    TrackingService().pendingClassifyTripId.removeListener(_openPendingTrip);
    TrackingService().pendingWorkdayPrompt.removeListener(_openWorkdayPrompt);
    PurchaseService.instance.isPro.removeListener(_syncWhenProStarts);
    DailySummaryService.instance.openReviewRequests
        .removeListener(_openDayReviewIfRequested);
    DatabaseService().onTripsChanged = null;
    super.dispose();
  }

  /// When Pro begins (a purchase, a restore, or a renewal after a lapse) a
  /// signed-in phone catches up with its account straight away.
  Future<void> _syncWhenProStarts() async {
    if (!TripSyncService.instance.available) return;
    await TripSyncService.instance.syncOnSignIn();
    if (!mounted) return;
    ref.read(tripsProvider.notifier).refresh();
    ref.read(dashboardProvider.notifier).refresh();
    ref.invalidate(vehiclesProvider);
  }

  /// Handles a tapped drive notification: the notification itself goes to the
  /// home screen, where the newest drive waits on top as a swipe card; its Edit
  /// button opens the trip's details.
  void _openPendingTrip() {
    final tracking = TrackingService();
    final classifyId = tracking.pendingClassifyTripId.value;
    final reviewId = tracking.pendingReviewTripId.value;
    if (classifyId == null && reviewId == null) return;
    tracking.pendingClassifyTripId.value = null;
    tracking.pendingReviewTripId.value = null;
    if (!DatabaseService().getSettings().hasCompletedOnboarding) return;
    if (reviewId != null) {
      _router.push('/trips/$reviewId');
    } else {
      _router.go('/');
    }
  }

  void _openWorkdayPrompt() {
    final tracking = TrackingService();
    if (!tracking.pendingWorkdayPrompt.value) return;
    tracking.pendingWorkdayPrompt.value = false;
    if (!DatabaseService().getSettings().hasCompletedOnboarding) return;
    _router.go('/');
  }

  /// True while a [TripEnricher.backfill] pass is running, so resume events
  /// never stack a second one on top.
  bool _backfillRunning = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumeTrackingIfNeeded();
      // Close a drive that ended while the app wasn't getting GPS fixes.
      TrackingService().checkForEndedTrip();
      // Pick up a renewal, expiry or refund since the app was last open.
      unawaited(PurchaseService.instance.refreshEntitlement());
      unawaited(WorkPatternService.instance.refresh());
      // Fill in missing addresses in the background (one pass at a time),
      // only for people who turned on "Record addresses": the lookup sends
      // trip endpoints to Apple. Errors are swallowed here: a failed geocoder
      // pass must never crash the app on resume; it just tries again next
      // launch.
      if (!_backfillRunning &&
          DatabaseService().getSettings().geocodingEnabled) {
        _backfillRunning = true;
        TripEnricher.instance
            .backfill()
            .catchError((Object e) {
              debugPrint('TripEnricher.backfill failed: $e');
              return 0;
            })
            .whenComplete(() => _backfillRunning = false);
      }
      ref.read(dashboardProvider.notifier).refresh();
      ref.read(tripsProvider.notifier).refresh();
      unawaited(
        TrackingHealthService.instance.checkAndAlert(
          trackerRunning: TrackingService().isTracking,
        ),
      );
    }
  }

  Future<void> _resumeTrackingIfNeeded() async {
    final settings = DatabaseService().getSettings();
    if (!settings.hasCompletedOnboarding) return;
    if (TrackingService().isTracking) return;
    await TrackingService().startTracking();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
