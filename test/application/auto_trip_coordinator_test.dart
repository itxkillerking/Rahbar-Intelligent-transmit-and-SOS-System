import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:rahbar/application/auto_trip_coordinator.dart';
import 'package:rahbar/application/emergency_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/data/local/rahbar_tracking_database.dart';
import 'package:rahbar/data/repositories/sqlite_tracking_repository.dart';
import 'package:rahbar/domain/models/emergency.dart';
import 'package:rahbar/domain/models/emergency_mode.dart';
import 'package:rahbar/domain/models/emergency_status.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/models/routing_models.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/repositories/tracking_persistence_repository.dart';
import 'package:rahbar/domain/services/auto_trip_retention_policy.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/domain/services/reverse_geocoding_service.dart';
import 'package:rahbar/domain/services/route_calculation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MockPersistenceRepo extends Mock
    implements TrackingPersistenceRepository {}

class _FakeRouteCalculationService implements RouteCalculationService {
  int callCount = 0;

  @override
  Future<CalculatedRouteResult?> calculateRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
    String? offlinePackageId,
  }) async {
    callCount++;
    return null;
  }
}

class _FakeReverseGeocodingService implements ReverseGeocodingService {
  @override
  bool get isPermanentStorageEnabled => false;

  @override
  Future<ResolvedPlaceLabel> reverseGeocode({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
    bool offlineDatasetOnly = false,
  }) async {
    return const ResolvedPlaceLabel.unresolved();
  }

  @override
  ResolvedPlaceLabel? getCachedLabel({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
  }) =>
      null;

  @override
  void clearCache() {}
}

class _FakeLocationService implements LocationService {
  final StreamController<LocationFix> _locCtrl =
      StreamController<LocationFix>.broadcast();
  final StreamController<LocationReadinessStatus> _readCtrl =
      StreamController<LocationReadinessStatus>.broadcast();

  LocationReadinessStatus readiness = const LocationReadinessStatus(
    permissionState: LocationPermissionState.grantedFine,
    isLocationEnabled: true,
    hasNotificationPermission: true,
  );

  int startServiceCalls = 0;
  int stopServiceCalls = 0;

  void emitFix(LocationFix fix) {
    _locCtrl.add(fix);
  }

  @override
  Future<LocationReadinessStatus> checkReadiness() async => readiness;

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
  Future<bool> startTrackingService() async {
    startServiceCalls++;
    readiness = readiness.copyWith(isServiceRunning: true, isPaused: false);
    return true;
  }

  @override
  Future<bool> pauseTrackingService() async => true;

  @override
  Future<bool> resumeTrackingService() async => true;

  @override
  Future<bool> stopTrackingService() async {
    stopServiceCalls++;
    readiness = readiness.copyWith(isServiceRunning: false, isPaused: false);
    return true;
  }

  @override
  Stream<LocationFix> get locationStream => _locCtrl.stream;

  @override
  Stream<LocationReadinessStatus> get readinessStream => _readCtrl.stream;

  Future<void> dispose() async {
    await _locCtrl.close();
    await _readCtrl.close();
  }
}

class _StubConnectivity implements ConnectivityService {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const <ConnectivityResult>[ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _TestEmergencyController extends EmergencyController {
  _TestEmergencyController(super.ref);

  void setEmergencyState(EmergencyState next) {
    state = next;
  }
}

class _FakeOneShotTimer implements Timer {
  final void Function() _onExpire;
  bool _active = true;

  _FakeOneShotTimer(this._onExpire);

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) return;
    _active = false;
    _onExpire();
  }
}

LocationFix _fix({
  required double lat,
  required double lng,
  required DateTime timeUtc,
  double speedKmh = 0.0,
}) {
  return LocationFix(
    latitude: lat,
    longitude: lng,
    accuracyMeters: 10.0,
    speedMetersPerSec: speedKmh / 3.6,
    timestamp: timeUtc,
  );
}

Future<void> _pump([int ms = 35]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    registerFallbackValue(
      LocationFix(
        latitude: 0.0,
        longitude: 0.0,
        timestamp: DateTime.utc(2026, 1, 1),
      ),
    );
    registerFallbackValue(DateTime.utc(2026, 1, 1));
    registerFallbackValue(TripStatus.active);
    registerFallbackValue(TripEventType.tripStarted);
    registerFallbackValue(const AutoTripRetentionPolicy());
    registerFallbackValue(const ResolvedPlaceLabel.unresolved());
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  ({
    ProviderContainer container,
    _FakeLocationService locationService,
    _MockPersistenceRepo persistence,
    _FakeRouteCalculationService routeCalc,
  }) createHarness({
    required DateTime Function() clock,
    Timer Function(Duration duration, void Function() onExpire)?
        waitTimerBuilder,
  }) {
    final locationService = _FakeLocationService();
    final routeCalc = _FakeRouteCalculationService();
    final mockPersistence = _MockPersistenceRepo();

    when(() => mockPersistence.resetStaleUploadingOutbox())
        .thenAnswer((_) async => 0);
    when(() => mockPersistence.getOpenTrip()).thenAnswer((_) async => null);
    when(
      () => mockPersistence.reconcileInterruptedTrips(
        isLocationServiceRunning: any(named: 'isLocationServiceRunning'),
      ),
    ).thenAnswer((_) async => const <TripRecord>[]);
    when(
      () => mockPersistence.pruneExpiredAutoTrips(any(), any()),
    ).thenAnswer((_) async => const <String>[]);
    when(() => mockPersistence.loadTripHistory(limit: any(named: 'limit')))
        .thenAnswer((_) async => const <TripHistorySummary>[]);
    when(() => mockPersistence.countPendingOutbox()).thenAnswer((_) async => 0);
    when(() => mockPersistence.markTripSosLocked(any()))
        .thenAnswer((_) async {});
    when(
      () => mockPersistence.createTripAndStartEvent(
        ownerUserId: any(named: 'ownerUserId'),
        startedAtUtc: any(named: 'startedAtUtc'),
        initialFix: any(named: 'initialFix'),
        offlinePackageId: any(named: 'offlinePackageId'),
        originLat: any(named: 'originLat'),
        originLng: any(named: 'originLng'),
        destinationLat: any(named: 'destinationLat'),
        destinationLng: any(named: 'destinationLng'),
        destinationLabel: any(named: 'destinationLabel'),
        isAutoTrip: any(named: 'isAutoTrip'),
      ),
    ).thenAnswer((inv) async {
      final isAuto = inv.namedArguments[#isAutoTrip] as bool? ?? false;
      final now = DateTime.now().toUtc();
      return TripRecord(
        tripId: isAuto ? 'auto-trip-1' : 'manual-trip-1',
        ownerUserId: 'u1',
        status: TripStatus.active,
        startedAtUtc: now,
        isAutoTrip: isAuto,
        createdAtUtc: now,
        updatedAtUtc: now,
      );
    });
    when(
      () => mockPersistence.appendTrackPoint(
        tripId: any(named: 'tripId'),
        fix: any(named: 'fix'),
      ),
    ).thenAnswer((inv) async {
      final f = inv.namedArguments[#fix] as LocationFix;
      return TrackPointRecord(
        pointId: 'pt-1',
        tripId: inv.namedArguments[#tripId] as String,
        sequenceNo: 1,
        capturedAtUtc: f.timestamp.toUtc(),
        latitude: f.latitude,
        longitude: f.longitude,
      );
    });
    when(
      () => mockPersistence.transitionTripStatusAndEvent(
        tripId: any(named: 'tripId'),
        ownerUserId: any(named: 'ownerUserId'),
        nextStatus: any(named: 'nextStatus'),
        eventType: any(named: 'eventType'),
        fix: any(named: 'fix'),
        occurredAtUtc: any(named: 'occurredAtUtc'),
        extraPayload: any(named: 'extraPayload'),
      ),
    ).thenAnswer((inv) async {
      final now = DateTime.now().toUtc();
      return TripRecord(
        tripId: inv.namedArguments[#tripId] as String,
        ownerUserId: 'u1',
        status: inv.namedArguments[#nextStatus] as TripStatus,
        startedAtUtc: now.subtract(const Duration(minutes: 10)),
        endedAtUtc: now,
        isAutoTrip: true,
        createdAtUtc: now,
        updatedAtUtc: now,
      );
    });
    when(
      () => mockPersistence.appendTripEvent(
        tripId: any(named: 'tripId'),
        ownerUserId: any(named: 'ownerUserId'),
        eventType: any(named: 'eventType'),
        occurredAtUtc: any(named: 'occurredAtUtc'),
        fix: any(named: 'fix'),
        oldValue: any(named: 'oldValue'),
        newValue: any(named: 'newValue'),
        routeVersionBefore: any(named: 'routeVersionBefore'),
        routeVersionAfter: any(named: 'routeVersionAfter'),
        extraPayload: any(named: 'extraPayload'),
      ),
    ).thenAnswer((inv) async {
      return TripEventRecord(
        eventId: 'evt-1',
        tripId: inv.namedArguments[#tripId] as String,
        ownerUserId: 'u1',
        eventType: inv.namedArguments[#eventType] as TripEventType,
        occurredAtUtc: DateTime.now().toUtc(),
      );
    });

    final container = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(locationService),
        connectivityServiceProvider.overrideWithValue(_StubConnectivity()),
        trackingPersistenceRepositoryProvider
            .overrideWithValue(mockPersistence),
        routeCalculationServiceProvider.overrideWithValue(routeCalc),
        reverseGeocodingServiceProvider
            .overrideWithValue(_FakeReverseGeocodingService()),
        emergencyControllerProvider
            .overrideWith((ref) => _TestEmergencyController(ref)),
        autoTripCoordinatorProvider.overrideWith(
          (ref) => AutoTripCoordinator(
            ref,
            clock: clock,
            waitTimerBuilder: waitTimerBuilder,
          ),
        ),
      ],
    );

    return (
      container: container,
      locationService: locationService,
      persistence: mockPersistence,
      routeCalc: routeCalc,
    );
  }

  test(
      'passive movement >= 10 km/h over > 150 m starts silent auto-trip with zero Mapbox routing and respects manual trip precedence',
      () async {
    final nowUtc = DateTime.utc(2026, 12, 10, 8, 0);
    final harness = createHarness(clock: () => nowUtc);
    addTearDown(() async {
      harness.container.dispose();
      await harness.locationService.dispose();
    });

    final coordinator =
        harness.container.read(autoTripCoordinatorProvider.notifier);
    harness.container.read(telemetryControllerProvider);
    await _pump();

    harness.locationService.emitFix(
      _fix(lat: 31.4697, lng: 74.2728, timeUtc: nowUtc, speedKmh: 16.0),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.4720, // ~255 m north
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(seconds: 40)),
        speedKmh: 18.0,
      ),
    );
    await _pump();

    expect(coordinator.state.isAutoTripRecording, isTrue);
    final telemetryState = harness.container.read(telemetryControllerProvider);
    expect(telemetryState.activeTripId, 'auto-trip-1');
    expect(telemetryState.isActiveTripAuto, isTrue);
    expect(harness.routeCalc.callCount, 0);

    // Manual trip precedence test on fresh container
    final harness2 = createHarness(clock: () => nowUtc);
    addTearDown(() async {
      harness2.container.dispose();
      await harness2.locationService.dispose();
    });
    final coord2 = harness2.container.read(autoTripCoordinatorProvider.notifier);
    final tel2 = harness2.container.read(telemetryControllerProvider.notifier);
    await _pump();

    final startedManual = await tel2.startTracking();
    expect(startedManual, isTrue);
    await _pump();

    harness2.locationService.emitFix(
      _fix(lat: 31.4697, lng: 74.2728, timeUtc: nowUtc, speedKmh: 20.0),
    );
    harness2.locationService.emitFix(
      _fix(
        lat: 31.4720,
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(seconds: 30)),
        speedKmh: 20.0,
      ),
    );
    await _pump();

    expect(coord2.state.isAutoTripRecording, isFalse);
    expect(
      harness2.container.read(telemetryControllerProvider).isActiveTripAuto,
      isFalse,
    );
  });

  test(
      '5-minute stop shows prompt; confirmArrivedHome ends auto-trip; Wait 15m re-prompts on expiry and cancels on early movement',
      () async {
    var nowUtc = DateTime.utc(2026, 12, 10, 9, 0);
    _FakeOneShotTimer? latestWaitTimer;
    final harness = createHarness(
      clock: () => nowUtc,
      waitTimerBuilder: (_, onExpire) {
        final t = _FakeOneShotTimer(onExpire);
        latestWaitTimer = t;
        return t;
      },
    );
    addTearDown(() async {
      harness.container.dispose();
      await harness.locationService.dispose();
    });

    final coordinator =
        harness.container.read(autoTripCoordinatorProvider.notifier);
    harness.container.read(telemetryControllerProvider);
    await _pump();

    // Start silent auto-trip
    harness.locationService.emitFix(
      _fix(lat: 31.4697, lng: 74.2728, timeUtc: nowUtc, speedKmh: 16.0),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.4720,
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(seconds: 35)),
        speedKmh: 18.0,
      ),
    );
    await _pump();
    expect(coordinator.state.isAutoTripRecording, isTrue);

    // Stop for 5 minutes
    final tStop = nowUtc.add(const Duration(minutes: 1));
    harness.locationService.emitFix(
      _fix(lat: 31.4720, lng: 74.2728, timeUtc: tStop, speedKmh: 0.0),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.47202,
        lng: 74.2728,
        timeUtc: tStop.add(const Duration(minutes: 5)),
        speedKmh: 0.0,
      ),
    );
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isTrue);

    // Select "Still Out / Wait 15m" -> hides prompt, then re-opens on timer expiry
    nowUtc = tStop.add(const Duration(minutes: 5));
    coordinator.selectStillOutWait(const Duration(minutes: 15));
    expect(coordinator.state.isStopPromptVisible, isFalse);
    expect(latestWaitTimer?.isActive, isTrue);

    nowUtc = nowUtc.add(const Duration(minutes: 15));
    latestWaitTimer!.fire();
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isTrue);

    // Wait again, then start moving early -> auto-dismisses & cancels timer
    coordinator.selectStillOutWait(const Duration(minutes: 15));
    expect(latestWaitTimer?.isActive, isTrue);
    harness.locationService.emitFix(
      _fix(
        lat: 31.4730, // > 60 m away & 14 km/h
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(minutes: 2)),
        speedKmh: 14.0,
      ),
    );
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isFalse);
    expect(latestWaitTimer?.isActive, isFalse);
    expect(coordinator.state.isAutoTripRecording, isTrue);

    // Stop 5m again, then confirmArrivedHome -> ends auto-trip
    final tStop2 = nowUtc.add(const Duration(minutes: 3));
    harness.locationService.emitFix(
      _fix(lat: 31.4730, lng: 74.2728, timeUtc: tStop2, speedKmh: 0.0),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.4730,
        lng: 74.2728,
        timeUtc: tStop2.add(const Duration(minutes: 5)),
        speedKmh: 0.0,
      ),
    );
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isTrue);

    final ended = await coordinator.confirmArrivedHome();
    expect(ended, isTrue);
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isFalse);
    expect(coordinator.state.isAutoTripRecording, isFalse);
    expect(
      harness.container.read(telemetryControllerProvider).activeTripId,
      isNull,
    );
  });

  test(
      'activating SOS locks trip permanently, suppresses stop prompt, and blocks endActiveAutoTrip',
      () async {
    final nowUtc = DateTime.utc(2026, 12, 10, 10, 0);
    final harness = createHarness(clock: () => nowUtc);
    addTearDown(() async {
      harness.container.dispose();
      await harness.locationService.dispose();
    });

    final coordinator =
        harness.container.read(autoTripCoordinatorProvider.notifier);
    final emergencyCtrl = harness.container
        .read(emergencyControllerProvider.notifier) as _TestEmergencyController;
    final telemetryCtrl =
        harness.container.read(telemetryControllerProvider.notifier);
    await _pump();

    // Start auto-trip and trigger 5-min prompt
    harness.locationService.emitFix(
      _fix(lat: 31.4697, lng: 74.2728, timeUtc: nowUtc, speedKmh: 16.0),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.4720,
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(seconds: 35)),
        speedKmh: 18.0,
      ),
    );
    await _pump();
    harness.locationService.emitFix(
      _fix(
        lat: 31.4720,
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(minutes: 1)),
        speedKmh: 0.0,
      ),
    );
    harness.locationService.emitFix(
      _fix(
        lat: 31.4720,
        lng: 74.2728,
        timeUtc: nowUtc.add(const Duration(minutes: 6)),
        speedKmh: 0.0,
      ),
    );
    await _pump();
    expect(coordinator.state.isStopPromptVisible, isTrue);

    // Trigger SOS -> hides prompt, marks active trip locked, blocks auto-end
    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-auto-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.emergencyActivated,
          createdAt: nowUtc.add(const Duration(minutes: 7)),
        ),
      ),
    );
    await _pump();

    expect(coordinator.state.isStopPromptVisible, isFalse);
    expect(coordinator.state.snapshot.isSosLocked, isTrue);
    expect(
      harness.container
          .read(telemetryControllerProvider)
          .isActiveTripSosLocked,
      isTrue,
    );
    verify(() => harness.persistence.markTripSosLocked('auto-trip-1'))
        .called(greaterThanOrEqualTo(1));

    final endedBlocked = await telemetryCtrl.endActiveAutoTrip();
    expect(endedBlocked, isFalse);
    expect(
      harness.container.read(telemetryControllerProvider).activeTripId,
      'auto-trip-1',
    );
  });

  test(
      'SQLite v4->v5 upgrade & pruneExpiredAutoTrips deletes expired normal auto-trips while preserving manual, active, and SOS-locked trips',
      () async {
    final tempDir =
        await Directory.systemTemp.createTemp('rahbar_auto_prune_test_');
    final dbPath = p.join(tempDir.path, 'tracking_v4.db');

    // Create a v4 DB without is_auto_trip / is_sos_locked columns first.
    final legacyDb = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE trips (
              trip_id TEXT PRIMARY KEY,
              owner_user_id TEXT NOT NULL,
              status TEXT NOT NULL,
              started_at_utc TEXT NOT NULL,
              ended_at_utc TEXT,
              origin_lat REAL,
              origin_lng REAL,
              origin_label TEXT,
              destination_lat REAL,
              destination_lng REAL,
              destination_label TEXT,
              current_route_version INTEGER NOT NULL DEFAULT 0,
              offline_package_id TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE track_points (
              point_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              sequence_no INTEGER NOT NULL,
              captured_at_utc TEXT NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              accuracy_m REAL,
              speed_mps REAL,
              bearing_deg REAL,
              altitude_m REAL,
              provider TEXT NOT NULL,
              is_mocked INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_routes (
              route_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              version_no INTEGER NOT NULL,
              origin_lat REAL NOT NULL,
              origin_lng REAL NOT NULL,
              destination_lat REAL NOT NULL,
              destination_lng REAL NOT NULL,
              geometry_json TEXT NOT NULL,
              distance_m REAL NOT NULL,
              duration_s REAL NOT NULL,
              router_origin TEXT NOT NULL,
              created_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_events (
              event_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              owner_user_id TEXT NOT NULL,
              event_type TEXT NOT NULL,
              occurred_at_utc TEXT NOT NULL,
              latitude REAL,
              longitude REAL,
              place_label TEXT,
              label_source TEXT NOT NULL DEFAULT 'unresolved',
              resolved_at_utc TEXT,
              old_value TEXT,
              new_value TEXT,
              route_version_before INTEGER,
              route_version_after INTEGER,
              payload_json TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending'
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_outbox (
              outbox_id TEXT PRIMARY KEY,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0,
              next_retry_at_utc TEXT,
              last_error TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
        },
      ),
    );
    await legacyDb.close();

    final trackingDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final repo = SqliteTrackingRepository(database: trackingDb);

    try {
      final db = await trackingDb.database;
      final nowLocal = DateTime(2026, 12, 10, 2, 0);
      final yesterdayUtc = DateTime(2026, 12, 9, 20, 0).toUtc();

      // 1. Expired completed normal auto-trip -> MUST be deleted with children.
      final expiredAuto = await repo.createTripAndStartEvent(
        ownerUserId: 'u1',
        startedAtUtc: yesterdayUtc,
        isAutoTrip: true,
      );
      await repo.appendTrackPoint(
        tripId: expiredAuto.tripId,
        fix: _fix(lat: 31.5, lng: 74.3, timeUtc: yesterdayUtc),
      );
      await repo.transitionTripStatusAndEvent(
        tripId: expiredAuto.tripId,
        ownerUserId: 'u1',
        nextStatus: TripStatus.completed,
        eventType: TripEventType.tripCompleted,
        occurredAtUtc: yesterdayUtc.add(const Duration(minutes: 20)),
      );

      // 2. Old SOS-locked auto-trip -> MUST be preserved permanently.
      final sosAuto = await repo.createTripAndStartEvent(
        ownerUserId: 'u1',
        startedAtUtc: yesterdayUtc,
        isAutoTrip: true,
      );
      await repo.markTripSosLocked(sosAuto.tripId);
      await repo.transitionTripStatusAndEvent(
        tripId: sosAuto.tripId,
        ownerUserId: 'u1',
        nextStatus: TripStatus.completed,
        eventType: TripEventType.tripCompleted,
        occurredAtUtc: yesterdayUtc.add(const Duration(minutes: 30)),
      );

      // 3. Old manual trip -> MUST be preserved.
      final oldManual = await repo.createTripAndStartEvent(
        ownerUserId: 'u1',
        startedAtUtc: yesterdayUtc,
        isAutoTrip: false,
      );
      await repo.transitionTripStatusAndEvent(
        tripId: oldManual.tripId,
        ownerUserId: 'u1',
        nextStatus: TripStatus.completed,
        eventType: TripEventType.tripCompleted,
        occurredAtUtc: yesterdayUtc.add(const Duration(minutes: 15)),
      );

      // 4. Old still-active auto-trip -> MUST be preserved.
      final activeAuto = await repo.createTripAndStartEvent(
        ownerUserId: 'u1',
        startedAtUtc: yesterdayUtc,
        isAutoTrip: true,
      );

      final deleted = await repo.pruneExpiredAutoTrips(
        const AutoTripRetentionPolicy(),
        nowLocal,
      );
      expect(deleted, equals(<String>[expiredAuto.tripId]));

      final remainingRows = await db.query('trips', columns: ['trip_id']);
      final remainingIds =
          remainingRows.map((r) => r['trip_id'] as String).toSet();
      expect(
        remainingIds,
        containsAll(<String>[sosAuto.tripId, oldManual.tripId, activeAuto.tripId]),
      );
      expect(remainingIds.contains(expiredAuto.tripId), isFalse);

      final expiredPoints = await db.query(
        'track_points',
        where: 'trip_id = ?',
        whereArgs: [expiredAuto.tripId],
      );
      expect(expiredPoints, isEmpty);
    } finally {
      await trackingDb.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } on FileSystemException catch (_) {}
      }
    }
  });
}
