import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/application/auto_trip_coordinator.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/domain/models/auto_trip_state.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/repositories/tracking_persistence_repository.dart';
import 'package:rahbar/domain/services/auto_trip_retention_policy.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/presentation/tracking/auto_trip_stop_prompt_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockPersistenceRepo extends Mock
    implements TrackingPersistenceRepository {}

class _StubLocationService implements LocationService {
  @override
  Future<LocationReadinessStatus> checkReadiness() async =>
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedFine,
        isLocationEnabled: true,
        hasNotificationPermission: true,
      );

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() =>
      checkReadiness();

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() =>
      checkReadiness();

  @override
  Future<bool> openAppPermissionSettings() async => true;

  @override
  Future<bool> openDeviceLocationSettings() async => true;

  @override
  Future<LocationFix?> getSingleFix() async => null;

  @override
  Future<String?> getCurrentLocation() async => null;

  @override
  Future<bool> startTrackingService() async => true;

  @override
  Future<bool> pauseTrackingService() async => true;

  @override
  Future<bool> resumeTrackingService() async => true;

  @override
  Future<bool> stopTrackingService() async => true;

  @override
  Stream<LocationFix> get locationStream => const Stream.empty();

  @override
  Stream<LocationReadinessStatus> get readinessStream => const Stream.empty();
}

class _StubConnectivity implements ConnectivityService {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const <ConnectivityResult>[ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _FakeAutoTripCoordinator extends AutoTripCoordinator {
  int confirmArrivedCalls = 0;
  final List<Duration> selectedWaitDurations = <Duration>[];

  _FakeAutoTripCoordinator(super.ref) : super(subscribeToStreams: false);

  void setTestState(AutoTripCoordinatorState next) {
    state = next;
  }

  @override
  Future<bool> confirmArrivedHome() async {
    confirmArrivedCalls++;
    state = const AutoTripCoordinatorState();
    return true;
  }

  @override
  void selectStillOutWait(Duration duration) {
    selectedWaitDurations.add(duration);
    state = state.copyWith(
      snapshot: state.snapshot.copyWith(phase: AutoTripPhase.waiting),
      isStopPromptVisible: false,
      waitUntilUtc: DateTime.now().toUtc().add(duration),
    );
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(const AutoTripRetentionPolicy());
    registerFallbackValue(DateTime.utc(2026, 1, 1));
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  ({
    ProviderContainer container,
    _FakeAutoTripCoordinator coordinator,
  }) buildContainer() {
    final mockPersistence = _MockPersistenceRepo();
    when(() => mockPersistence.resetStaleUploadingOutbox())
        .thenAnswer((_) async => 0);
    when(() => mockPersistence.getOpenTrip()).thenAnswer((_) async => null);
    when(
      () => mockPersistence.reconcileInterruptedTrips(
        isLocationServiceRunning: any(named: 'isLocationServiceRunning'),
      ),
    ).thenAnswer((_) async => const <TripRecord>[]);
    when(() => mockPersistence.pruneExpiredAutoTrips(any(), any()))
        .thenAnswer((_) async => const <String>[]);
    when(() => mockPersistence.loadTripHistory(limit: any(named: 'limit')))
        .thenAnswer((_) async => const <TripHistorySummary>[]);
    when(() => mockPersistence.countPendingOutbox()).thenAnswer((_) async => 0);

    late _FakeAutoTripCoordinator fakeCoord;
    final container = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(_StubLocationService()),
        connectivityServiceProvider.overrideWithValue(_StubConnectivity()),
        trackingPersistenceRepositoryProvider
            .overrideWithValue(mockPersistence),
        autoTripCoordinatorProvider.overrideWith((ref) {
          fakeCoord = _FakeAutoTripCoordinator(ref);
          return fakeCoord;
        }),
      ],
    );
    // Ensure provider initialized cleanly
    container.read(autoTripCoordinatorProvider);
    return (container: container, coordinator: fakeCoord);
  }

  testWidgets(
      'shows stop prompt when visible, handles I am Home, presets, custom wait validation, and auto-dismisses cleanly',
      (WidgetTester tester) async {
    final harness = buildContainer();
    addTearDown(harness.container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(child: Text('Underlying Screen')),
                Positioned.fill(child: AutoTripStopPromptOverlay()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Hidden initially
    expect(find.text('Are you home or still out?'), findsNothing);
    expect(find.text('Underlying Screen'), findsOneWidget);

    // Trigger stop prompt visible
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.awaitingStopConfirmation),
        isStopPromptVisible: true,
        isAutoTripRecording: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Are you home or still out?'), findsOneWidget);

    // Out-of-range custom wait ('2') -> shows validation message without submitting
    await tester.enterText(
      find.byKey(const ValueKey('auto_trip_custom_wait_field')),
      '2',
    );
    await tester.tap(find.text('Set Wait'));
    await tester.pumpAndSettle();
    expect(
      find.text('Please enter a number between 5 and 240 minutes.'),
      findsOneWidget,
    );
    expect(harness.coordinator.selectedWaitDurations, isEmpty);

    // Valid custom wait ('45') -> submits 45 min & dismisses prompt
    await tester.enterText(
      find.byKey(const ValueKey('auto_trip_custom_wait_field')),
      '45',
    );
    await tester.tap(find.text('Set Wait'));
    await tester.pumpAndSettle();
    expect(
      harness.coordinator.selectedWaitDurations,
      equals(<Duration>[const Duration(minutes: 45)]),
    );
    expect(find.text('Are you home or still out?'), findsNothing);

    // Show again and tap 30 min preset
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.awaitingStopConfirmation),
        isStopPromptVisible: true,
        isAutoTripRecording: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    expect(
      harness.coordinator.selectedWaitDurations.last,
      const Duration(minutes: 30),
    );
    expect(find.text('Are you home or still out?'), findsNothing);

    // Show again and simulate early movement or SOS lock flipping flag to false
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.awaitingStopConfirmation),
        isStopPromptVisible: true,
        isAutoTripRecording: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Are you home or still out?'), findsOneWidget);

    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.active),
        isStopPromptVisible: false,
        isAutoTripRecording: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Are you home or still out?'), findsNothing);
    expect(find.text('Underlying Screen'), findsOneWidget);

    // Show again and tap "I'm Home — End Trip"
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.awaitingStopConfirmation),
        isStopPromptVisible: true,
        isAutoTripRecording: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text("I'm Home — End Trip"));
    await tester.pumpAndSettle();
    expect(harness.coordinator.confirmArrivedCalls, 1);
    expect(find.text('Are you home or still out?'), findsNothing);
  });

  testWidgets('AutoTripStatusPill renders silent, waiting, and SOS-locked states',
      (WidgetTester tester) async {
    final harness = buildContainer();
    addTearDown(harness.container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const MaterialApp(
          home: Scaffold(
            body: AutoTripStatusPill(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Auto-Trip Active (Silent)'), findsNothing);

    // Active silent auto-trip
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(phase: AutoTripPhase.active),
        isAutoTripRecording: true,
      ),
    );
    await tester.pump();
    expect(find.text('Auto-Trip Active (Silent)'), findsOneWidget);

    // Waiting with deadline
    final deadlineUtc = DateTime.utc(2026, 12, 10, 12, 30);
    final local = deadlineUtc.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    harness.coordinator.setTestState(
      AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(
          phase: AutoTripPhase.waiting,
          waitUntilUtc: deadlineUtc,
        ),
        isAutoTripRecording: true,
        waitUntilUtc: deadlineUtc,
      ),
    );
    await tester.pump();
    expect(
      find.text('Auto-Trip Paused — Waiting until $hh:$mm'),
      findsOneWidget,
    );

    // SOS locked
    harness.coordinator.setTestState(
      const AutoTripCoordinatorState(
        snapshot: AutoTripSnapshot(
          phase: AutoTripPhase.active,
          isSosLocked: true,
        ),
        isAutoTripRecording: true,
      ),
    );
    await tester.pump();
    expect(find.text('SOS Trip Locked — Permanently Saved'), findsOneWidget);
  });
}
