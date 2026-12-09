import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rahbar/application/emergency_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/data/local/rahbar_tracking_database.dart';
import 'package:rahbar/data/repositories/sqlite_tracking_repository.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/models/routing_models.dart';
import 'package:rahbar/domain/models/sync_models.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/destination_search_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/domain/services/reverse_geocoding_service.dart';
import 'package:rahbar/domain/services/route_calculation_service.dart';
import 'package:rahbar/domain/services/trip_sync_gateway.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeLocationService implements LocationService {
  LocationReadinessStatus readiness = const LocationReadinessStatus(
    permissionState: LocationPermissionState.grantedFine,
    isLocationEnabled: true,
    hasNotificationPermission: true,
  );
  LocationReadinessStatus? permissionRequestResult;
  LocationFix? singleFixResult;

  final StreamController<LocationFix> _locationController =
      StreamController<LocationFix>.broadcast();
  final StreamController<LocationReadinessStatus> _readinessController =
      StreamController<LocationReadinessStatus>.broadcast();

  int startCalls = 0;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;
  int requestPermissionCalls = 0;
  int ensureNotificationPermissionCalls = 0;
  bool grantNotificationOnEnsure = true;

  bool nextStartResult = true;
  bool nextPauseResult = true;
  bool nextResumeResult = true;

  void emitFix(LocationFix fix) {
    _locationController.add(fix);
  }

  void emitReadiness(LocationReadinessStatus status) {
    readiness = status;
    _readinessController.add(status);
  }

  @override
  Future<LocationReadinessStatus> checkReadiness() async => readiness;

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() async {
    requestPermissionCalls++;
    if (permissionRequestResult != null) {
      readiness = permissionRequestResult!;
    }
    return readiness;
  }

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() async {
    ensureNotificationPermissionCalls++;
    if (grantNotificationOnEnsure) {
      readiness = readiness.copyWith(hasNotificationPermission: true);
    }
    return readiness;
  }

  @override
  Future<bool> openAppPermissionSettings() async => true;

  @override
  Future<bool> openDeviceLocationSettings() async => true;

  @override
  Future<LocationFix?> getSingleFix() async => singleFixResult;

  @override
  Future<String?> getCurrentLocation() async =>
      singleFixResult?.formattedCoordinates;

  @override
  Future<bool> startTrackingService() async {
    startCalls++;
    if (nextStartResult) {
      readiness = readiness.copyWith(isServiceRunning: true, isPaused: false);
    }
    return nextStartResult;
  }

  @override
  Future<bool> pauseTrackingService() async {
    pauseCalls++;
    if (nextPauseResult) {
      readiness = readiness.copyWith(isServiceRunning: true, isPaused: true);
    }
    return nextPauseResult;
  }

  @override
  Future<bool> resumeTrackingService() async {
    resumeCalls++;
    if (nextResumeResult) {
      readiness = readiness.copyWith(isServiceRunning: true, isPaused: false);
    }
    return nextResumeResult;
  }

  @override
  Future<bool> stopTrackingService() async {
    stopCalls++;
    readiness = readiness.copyWith(isServiceRunning: false, isPaused: false);
    return true;
  }

  @override
  Stream<LocationFix> get locationStream => _locationController.stream;

  @override
  Stream<LocationReadinessStatus> get readinessStream =>
      _readinessController.stream;

  Future<void> dispose() async {
    await _locationController.close();
    await _readinessController.close();
  }
}

class FakeConnectivityService implements ConnectivityService {
  List<ConnectivityResult> currentResults = [ConnectivityResult.wifi];
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();

  void emit(List<ConnectivityResult> results) {
    currentResults = results;
    _controller.add(results);
  }

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => currentResults;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  Future<void> dispose() async {
    await _controller.close();
  }
}

class FakeReverseGeocodingService implements ReverseGeocodingService {
  @override
  bool isPermanentStorageEnabled = false;

  int lookupCount = 0;
  int offlineOnlyLookupCount = 0;
  bool? lastOfflineDatasetOnly;
  ResolvedPlaceLabel nextLabel = ResolvedPlaceLabel(
    displayLabel: 'Near Liberty Market, Lahore',
    city: 'Lahore',
    source: PlaceLabelSource.temporaryDisplay,
    resolvedAtUtc: DateTime.utc(2026, 12, 8, 10, 0, 0),
  );
  ResolvedPlaceLabel nextOfflineDatasetLabel = ResolvedPlaceLabel(
    displayLabel: 'Near Garhi Shahu, Lahore',
    neighborhood: 'Garhi Shahu',
    city: 'Lahore',
    source: PlaceLabelSource.approvedDataset,
    resolvedAtUtc: DateTime.utc(2026, 12, 8, 10, 0, 0),
  );

  @override
  ResolvedPlaceLabel? getCachedLabel({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
  }) =>
      null;

  @override
  Future<ResolvedPlaceLabel> reverseGeocode({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
    bool offlineDatasetOnly = false,
  }) async {
    lookupCount++;
    lastOfflineDatasetOnly = offlineDatasetOnly;
    if (offlineDatasetOnly) {
      offlineOnlyLookupCount++;
      return nextOfflineDatasetLabel;
    }
    return nextLabel;
  }

  @override
  void clearCache() {}
}

class FakeTelemetryTripSyncGateway implements TripSyncGateway {
  bool authenticated = false;
  String? currentUserId = 'owner-uuid-123';
  int upsertCalls = 0;
  int pointBatchCalls = 0;
  int eventBatchCalls = 0;

  @override
  Future<bool> hasActiveSession() async => authenticated;

  @override
  Future<String?> getCurrentAuthenticatedUserId() async => currentUserId;

  @override
  Future<TripSyncAckResponse> upsertTrip(Map<String, dynamic> tripPayload) async {
    upsertCalls++;
    final id = tripPayload['trip_id'].toString();
    return TripSyncAckResponse(tripId: id, acceptedIds: [id]);
  }

  @override
  Future<TripSyncAckResponse> uploadTrackPointsBatch(
    String tripId,
    List<Map<String, dynamic>> points,
  ) async {
    pointBatchCalls++;
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: points.map((p) => p['point_id'].toString()).toList(),
    );
  }

  @override
  Future<TripSyncAckResponse> uploadTripEventsBatch(
    String tripId,
    List<Map<String, dynamic>> events,
  ) async {
    eventBatchCalls++;
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: events.map((e) => e['event_id'].toString()).toList(),
    );
  }

  @override
  Future<TripSyncAckResponse> uploadTripRoutesBatch(
    String tripId,
    List<Map<String, dynamic>> routes,
  ) async {
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: routes.map((r) => r['route_id'].toString()).toList(),
    );
  }
}

class FakeDestinationSearchService implements DestinationSearchService {
  @override
  Future<List<DestinationSuggestion>> suggest({
    required String query,
    double? proximityLat,
    double? proximityLng,
    int limit = 6,
  }) async =>
      const [];

  @override
  Future<SelectedDestination?> retrieve(DestinationSuggestion suggestion) async =>
      null;

  @override
  void resetSession() {}
}

class FakeRouteCalculationService implements RouteCalculationService {
  int routeCalls = 0;
  CalculatedRouteResult? nextRoute;

  @override
  Future<CalculatedRouteResult?> calculateRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
    String? offlinePackageId,
  }) async {
    routeCalls++;
    return nextRoute;
  }
}

Future<void> _pumpMicrotasks([TelemetryController? controller]) async {
  await Future<void>.delayed(const Duration(milliseconds: 25));
  if (controller != null) {
    await controller.refreshPersistenceSummary();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final channelName in const [
    'com.example.rahbar/widget_channel',
    'com.example.rahbar/hardware_trigger',
    'com.llfbandit.record/messages',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(channelName),
      (MethodCall call) async {
        if (call.method == 'hasPermission' ||
            call.method == 'isRecording' ||
            call.method == 'isPaused') {
          return false;
        }
        return null;
      },
    );
  }
  setUpAll(() {
    sqfliteFfiInit();
  });

  late FakeLocationService fakeLocationService;
  late FakeConnectivityService fakeConnectivityService;
  late FakeReverseGeocodingService fakeReverseGeocoding;
  late FakeTelemetryTripSyncGateway fakeTripSyncGateway;
  late Directory tempDir;
  late String dbPath;
  late ProviderContainer container;

  ProviderContainer createTestContainer({
    String ownerUserId = 'owner-uuid-123',
    String? offlinePackageId = 'pk-punjab-lahore',
  }) {
    return ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(fakeLocationService),
        connectivityServiceProvider.overrideWithValue(fakeConnectivityService),
        reverseGeocodingServiceProvider.overrideWithValue(fakeReverseGeocoding),
        tripSyncGatewayProvider.overrideWithValue(fakeTripSyncGateway),
        trackingDatabaseProvider.overrideWith((ref) {
          final db = RahbarTrackingDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: dbPath,
          );
          ref.onDispose(db.close);
          return db;
        }),
        trackingOwnerIdResolverProvider.overrideWithValue(
          () async => ownerUserId,
        ),
        activeOfflinePackageResolverProvider.overrideWithValue(
          (_) => offlinePackageId,
        ),
      ],
    );
  }

  setUp(() async {
    fakeLocationService = FakeLocationService();
    fakeConnectivityService = FakeConnectivityService();
    fakeReverseGeocoding = FakeReverseGeocodingService();
    fakeTripSyncGateway = FakeTelemetryTripSyncGateway();
    tempDir =
        await Directory.systemTemp.createTemp('rahbar_telemetry_ctrl_test_');
    dbPath = p.join(tempDir.path, 'telemetry_ctrl.db');
    container = createTestContainer();
  });

  tearDown(() async {
    container.dispose();
    // Allow async SQLite close in ref.onDispose to settle before deleting dir.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await fakeLocationService.dispose();
    await fakeConnectivityService.dispose();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } on FileSystemException catch (_) {}
  });

  test('defaults to Pakistan fallback camera until live GPS fix arrives',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    var state = container.read(telemetryControllerProvider);
    expect(state.usesPakistanFallback, isTrue);
    expect(state.effectiveCameraLatitude, kPakistanFallbackLatitude);
    expect(state.effectiveCameraLongitude, kPakistanFallbackLongitude);
    expect(state.effectiveCameraZoom, kPakistanFallbackZoom);

    final started = await controller.startTracking();
    expect(started, isTrue);

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 33.6844,
        longitude: 73.0479,
        accuracyMeters: 9.0,
        timestamp: DateTime(2026, 12, 7, 10, 0, 0),
        provider: 'fused',
      ),
    );
    await _pumpMicrotasks(controller);

    state = container.read(telemetryControllerProvider);
    expect(state.usesPakistanFallback, isFalse);
    expect(state.effectiveCameraLatitude, 33.6844);
    expect(state.effectiveCameraLongitude, 73.0479);
    expect(state.effectiveCameraZoom, kLiveGpsZoom);
    expect(state.isAutoFollowingCamera, isTrue);

    controller.pauseCameraAutoFollow();
    expect(
      container.read(telemetryControllerProvider).isAutoFollowingCamera,
      isFalse,
    );

    controller.recenterCamera();
    expect(
      container.read(telemetryControllerProvider).isAutoFollowingCamera,
      isTrue,
    );
  });

  test('handles permission denied, approximate-only, and GPS-off transitions',
      () async {
    fakeLocationService.readiness = const LocationReadinessStatus(
      permissionState: LocationPermissionState.denied,
      isLocationEnabled: true,
    );
    fakeLocationService.permissionRequestResult = const LocationReadinessStatus(
      permissionState: LocationPermissionState.permanentlyDenied,
      isLocationEnabled: true,
    );

    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.permissionRequired,
    );

    var started = await controller.startTracking();
    expect(started, isFalse);
    expect(fakeLocationService.requestPermissionCalls, 1);
    expect(fakeLocationService.startCalls, 0);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.permissionRequired,
    );
    expect(
      container.read(telemetryControllerProvider).readiness.permissionState,
      LocationPermissionState.permanentlyDenied,
    );

    // Switch to Approximate Only
    fakeLocationService.emitReadiness(
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedApproximate,
        isLocationEnabled: true,
      ),
    );
    await _pumpMicrotasks(controller);

    started = await controller.startTracking();
    expect(started, isFalse);
    expect(fakeLocationService.startCalls, 0);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.approximateOnly,
    );

    // Switch to Fine Permission granted, but device GPS / Location disabled
    fakeLocationService.emitReadiness(
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedFine,
        isLocationEnabled: false,
      ),
    );
    await _pumpMicrotasks(controller);

    started = await controller.startTracking();
    expect(started, isFalse);
    expect(fakeLocationService.startCalls, 0);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.locationDisabled,
    );

    // Enable GPS -> startTracking succeeds cleanly
    fakeLocationService.emitReadiness(
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedFine,
        isLocationEnabled: true,
      ),
    );
    await _pumpMicrotasks(controller);

    started = await controller.startTracking();
    expect(started, isTrue);
    expect(fakeLocationService.startCalls, 1);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.active,
    );
  });

  test('weak GPS (>35m) keeps previous accurate fix and skips distance delta',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);
    await controller.startTracking();

    final fix1 = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 8.5,
      timestamp: DateTime(2026, 12, 7, 10, 1, 0),
      provider: 'gps',
    );
    fakeLocationService.emitFix(fix1);
    await _pumpMicrotasks(controller);

    var state = container.read(telemetryControllerProvider);
    expect(state.isWeakSignal, isFalse);
    expect(state.lastAccurateFix?.latitude, 31.5204);
    expect(state.currentLocation, fix1.formattedCoordinates);

    // Emit noisy 68m weak fix far away
    final weakFix = LocationFix(
      latitude: 31.5900,
      longitude: 74.4100,
      accuracyMeters: 68.0,
      timestamp: DateTime(2026, 12, 7, 10, 1, 10),
      provider: 'network',
    );
    fakeLocationService.emitFix(weakFix);
    await _pumpMicrotasks(controller);

    state = container.read(telemetryControllerProvider);
    expect(state.isWeakSignal, isTrue);
    expect(state.latestFix?.accuracyMeters, 68.0);
    expect(state.lastAccurateFix?.latitude, 31.5204);
    expect(state.displayFix?.latitude, 31.5204);
    expect(state.currentLocation, fix1.formattedCoordinates);
    expect(state.sessionDistanceMeters, 0.0);

    // Subsequent accurate fix recovers cleanly
    final fix2 = LocationFix(
      latitude: 31.5214,
      longitude: 74.3587,
      accuracyMeters: 10.0,
      timestamp: DateTime(2026, 12, 7, 10, 1, 20),
      provider: 'gps',
    );
    fakeLocationService.emitFix(fix2);
    await _pumpMicrotasks(controller);

    state = container.read(telemetryControllerProvider);
    expect(state.isWeakSignal, isFalse);
    expect(state.lastAccurateFix?.latitude, 31.5214);
    expect(state.sessionDistanceMeters, closeTo(111.19, 1.5));
  });

  test('accumulates Haversine distance across accurate sequential fixes',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);
    await controller.startTracking();

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 6.0,
        timestamp: DateTime(2026, 12, 7, 10, 5, 0),
      ),
    );
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5214,
        longitude: 74.3587,
        accuracyMeters: 6.0,
        timestamp: DateTime(2026, 12, 7, 10, 5, 10),
      ),
    );
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5224,
        longitude: 74.3587,
        accuracyMeters: 6.0,
        timestamp: DateTime(2026, 12, 7, 10, 5, 20),
      ),
    );
    await _pumpMicrotasks(controller);

    final state = container.read(telemetryControllerProvider);
    expect(state.fixesRecordedCount, 3);
    expect(state.sessionDistanceMeters, closeTo(222.39, 2.5));
  });

  test('enforces pause, resume, and stop sampling guards', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    // Idle state ignores stream fixes
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 0),
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).fixesRecordedCount, 0);
    expect(container.read(telemetryControllerProvider).latestFix, isNull);

    // Active state records fixes
    await controller.startTracking();
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 10),
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).fixesRecordedCount, 1);

    // Pause ignores fixes until resumed
    final paused = await controller.pauseTracking();
    expect(paused, isTrue);
    expect(fakeLocationService.pauseCalls, 1);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.paused,
    );

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5300,
        longitude: 74.3700,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 20),
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).fixesRecordedCount, 1);
    expect(container.read(telemetryControllerProvider).sessionDistanceMeters, 0.0);

    // Resume accepts fixes again
    final resumed = await controller.resumeTracking();
    expect(resumed, isTrue);
    expect(fakeLocationService.resumeCalls, 1);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.active,
    );

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5214,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 30),
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).fixesRecordedCount, 2);
    expect(
      container.read(telemetryControllerProvider).sessionDistanceMeters,
      closeTo(111.19, 1.5),
    );

    // Stop ignores subsequent fixes
    final stopped = await controller.stopTracking();
    expect(stopped, isTrue);
    expect(fakeLocationService.stopCalls, 1);
    expect(
      container.read(telemetryControllerProvider).trackingStatus,
      TrackingSessionStatus.idle,
    );

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5500,
        longitude: 74.3900,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 40),
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).fixesRecordedCount, 2);
  });

  test(
      'pre-checks notification permission when location was previously granted without notifications',
      () async {
    fakeLocationService.readiness = const LocationReadinessStatus(
      permissionState: LocationPermissionState.grantedFine,
      isLocationEnabled: true,
      hasNotificationPermission: false,
    );

    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    final started = await controller.startTracking();
    expect(started, isTrue);
    expect(fakeLocationService.ensureNotificationPermissionCalls, 1);
    expect(fakeLocationService.startCalls, 1);
    expect(
      container.read(telemetryControllerProvider).readiness.hasNotificationPermission,
      isTrue,
    );
  });

  test(
      'persists trip lifecycle, weak raw fixes, offline connectivity events, and never marks outbox synced on reconnect',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    expect(await controller.startTracking(), isTrue);
    final tripId = container.read(telemetryControllerProvider).activeTripId;
    expect(tripId, isNotNull);

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 7.5,
        timestamp: DateTime.utc(2026, 12, 7, 10, 0, 10),
        provider: 'fused',
      ),
    );
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5900,
        longitude: 74.4100,
        accuracyMeters: 65.0,
        timestamp: DateTime.utc(2026, 12, 7, 10, 0, 20),
        provider: 'network',
      ),
    );
    await _pumpMicrotasks(controller);

    expect(container.read(telemetryControllerProvider).sessionDistanceMeters, 0.0);

    expect(await controller.pauseTracking(), isTrue);
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5300,
        longitude: 74.3700,
        accuracyMeters: 5.0,
        timestamp: DateTime.utc(2026, 12, 7, 10, 0, 30),
      ),
    );
    await _pumpMicrotasks(controller);

    fakeConnectivityService.emit([ConnectivityResult.none]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fakeConnectivityService.emit([ConnectivityResult.wifi]);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await controller.syncNow();

    expect(await controller.resumeTracking(), isTrue);
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5214,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime.utc(2026, 12, 7, 10, 1, 0),
        provider: 'fused',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(await controller.stopTracking(), isTrue);
    await _pumpMicrotasks(controller);

    final verifyDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final verifyRepo = SqliteTrackingRepository(database: verifyDb);
    try {
      final details = await verifyRepo.getTripDetails(tripId!);
      expect(details, isNotNull);
      expect(details!.trip.ownerUserId, 'owner-uuid-123');
      expect(details.trip.offlinePackageId, 'pk-punjab-lahore');
      expect(details.trip.status, TripStatus.stopped);
      expect(details.pointCount, 3);
      expect(
        details.events.map((e) => e.eventType).toList(),
        containsAllInOrder([
          TripEventType.tripStarted,
          TripEventType.tripPaused,
          TripEventType.networkLost,
          TripEventType.networkRestored,
          TripEventType.tripResumed,
          TripEventType.tripStopped,
        ]),
      );

      final outbox = await verifyRepo.getOutboxItemsForTrip(tripId);
      expect(
        outbox.every((item) => item.status == SyncOutboxStatus.pending),
        isTrue,
      );
      expect(
        container.read(telemetryControllerProvider).pendingOutboxCount,
        outbox.length,
      );
    } finally {
      await verifyDb.close();
    }
  });

  test(
      'survives simulated process restart/reboot and reconciles interrupted open trip on next startup',
      () async {
    final controller1 = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller1);

    expect(await controller1.startTracking(), isTrue);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;

    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5851,
        longitude: 74.3488,
        accuracyMeters: 9.0,
        timestamp: DateTime.utc(2026, 12, 7, 12, 0, 10),
      ),
    );
    await _pumpMicrotasks(controller1);
    final pendingBeforeKill =
        container.read(telemetryControllerProvider).pendingOutboxCount;
    expect(pendingBeforeKill, greaterThan(0));

    // Simulate process death or phone reboot without calling stopTracking.
    container.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    fakeLocationService.readiness = const LocationReadinessStatus(
      permissionState: LocationPermissionState.grantedFine,
      isLocationEnabled: true,
      hasNotificationPermission: true,
      isServiceRunning: false,
    );

    container = createTestContainer();
    final controller2 = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller2);

    final stateAfterRestart = container.read(telemetryControllerProvider);
    expect(stateAfterRestart.activeTripId, isNull);
    expect(stateAfterRestart.tripHistory.length, 1);
    expect(stateAfterRestart.tripHistory.first.trip.tripId, tripId);
    expect(
      stateAfterRestart.tripHistory.first.trip.status,
      TripStatus.needsAttention,
    );
    expect(stateAfterRestart.tripHistory.first.pointCount, 1);
    expect(stateAfterRestart.pendingOutboxCount, pendingBeforeKill + 1);
  });

  test(
      'serialized SQLite write queue drops delayed stream fix if pause races immediately after emission',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    expect(await controller.startTracking(), isTrue);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;

    // Emit fix and immediately call pause before microtask delivery finishes.
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime.utc(2026, 12, 7, 13, 0, 1),
      ),
    );
    expect(await controller.pauseTracking(), isTrue);
    await _pumpMicrotasks(controller);

    final verifyDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final verifyRepo = SqliteTrackingRepository(database: verifyDb);
    try {
      final points = await verifyRepo.getTrackPointsForTrip(tripId);
      expect(points, isEmpty);
    } finally {
      await verifyDb.close();
    }
  });

  test('Bug Fix 2: computes safe Haversine fallback speed only on valid accurate fixes without hardware speed', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);
    expect(await controller.startTracking(), isTrue);

    final t0 = DateTime.utc(2026, 12, 8, 10, 0, 0);
    // First fix -> no speed yet
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        speedMetersPerSec: null,
        timestamp: t0,
        provider: 'fused',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).latestFix?.speedMetersPerSec, isNull);

    // 10s later, ~111m north -> ~11.1 m/s computed!
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5214,
        longitude: 74.3587,
        accuracyMeters: 7.0,
        speedMetersPerSec: null,
        timestamp: t0.add(const Duration(seconds: 10)),
        provider: 'fused',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(
      container.read(telemetryControllerProvider).latestFix?.speedMetersPerSec,
      closeTo(11.12, 0.25),
    );

    // Hardware Doppler speed 0.0 must be preserved (never overwritten)
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5224,
        longitude: 74.3587,
        accuracyMeters: 7.0,
        speedMetersPerSec: 0.0,
        timestamp: t0.add(const Duration(seconds: 15)),
        provider: 'gps',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(
      container.read(telemetryControllerProvider).latestFix?.speedMetersPerSec,
      0.0,
    );

    // Weak GPS (> 35m) must NOT compute speed
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5234,
        longitude: 74.3587,
        accuracyMeters: 52.0,
        speedMetersPerSec: null,
        timestamp: t0.add(const Duration(seconds: 20)),
        provider: 'network',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(
      container.read(telemetryControllerProvider).latestFix?.speedMetersPerSec,
      isNull,
    );

    // Unrealistic spike (> 55 m/s) is ignored
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5400,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        speedMetersPerSec: null,
        timestamp: t0.add(const Duration(seconds: 22)),
        provider: 'fused',
      ),
    );
    await _pumpMicrotasks(controller);
    expect(
      container.read(telemetryControllerProvider).latestFix?.speedMetersPerSec,
      isNull,
    );
  });

  test('Batch 7 & 8: temporary Mapbox stays in RAM, offline GeoNames/permanent persist, and manual Sync Now drains outbox on ACK', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    fakeLocationService.singleFixResult = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 8.0,
      timestamp: DateTime.utc(2026, 12, 8, 11, 0, 0),
    );
    await controller.updateLocation();
    await _pumpMicrotasks(controller);

    expect(
      container.read(telemetryControllerProvider).currentPlaceLabel?.displayLabel,
      'Near Liberty Market, Lahore',
    );

    expect(await controller.startTracking(), isTrue);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;
    await _pumpMicrotasks(controller);

    // Temporary display result stays only in ephemeral RAM, NOT SQLite
    final midDetails =
        container.read(telemetryControllerProvider).tripHistory.firstWhere(
              (t) => t.trip.tripId == tripId,
            );
    final midStartEvent = midDetails.events.first;
    expect(midStartEvent.placeLabel, isNull);
    expect(midStartEvent.labelSource, 'unresolved');
    expect(
      container
          .read(telemetryControllerProvider)
          .ephemeralEventLabels[midStartEvent.eventId]
          ?.displayLabel,
      'Near Liberty Market, Lahore',
    );

    // Stop trip while offline/unauthenticated -> keeps outbox pending, then authenticated syncNow drains to 0
    await controller.stopTracking();
    await _pumpMicrotasks(controller);
    expect(container.read(telemetryControllerProvider).pendingOutboxCount, greaterThan(0));

    fakeTripSyncGateway.authenticated = true;
    final syncSummary = await controller.syncNow();
    expect(syncSummary.status, SyncRunStatus.synced);
    expect(syncSummary.pendingRemaining, 0);
    expect(container.read(telemetryControllerProvider).pendingOutboxCount, 0);
    expect(fakeTripSyncGateway.upsertCalls, greaterThanOrEqualTo(1));
    expect(fakeTripSyncGateway.eventBatchCalls, greaterThanOrEqualTo(1));

    final verifyDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final verifyRepo = SqliteTrackingRepository(database: verifyDb);
    try {
      final details = await verifyRepo.getTripDetails(tripId);
      final startEvent = details!.events.first;
      expect(startEvent.placeLabel, isNull);
      expect(startEvent.labelSource, 'unresolved');
      expect(startEvent.syncStatus, SyncOutboxStatus.synced);
    } finally {
      await verifyDb.close();
    }
  });

  test('network_lost and network_restored resolve via offline GeoNames with zero Mapbox network calls', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    fakeLocationService.singleFixResult = LocationFix(
      latitude: 31.5642,
      longitude: 74.3612,
      accuracyMeters: 6.0,
      timestamp: DateTime.utc(2026, 12, 8, 12, 0, 0),
      provider: 'gps',
    );
    await controller.updateLocation();
    expect(await controller.startTracking(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 45));
    await _pumpMicrotasks(controller);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;

    fakeReverseGeocoding.lookupCount = 0;
    fakeReverseGeocoding.offlineOnlyLookupCount = 0;

    controller.setOffline();
    await _pumpMicrotasks(controller);
    await Future<void>.delayed(const Duration(milliseconds: 60));

    controller.setOnline();
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    await _pumpMicrotasks(controller);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await controller.refreshPersistenceSummary();

    expect(fakeReverseGeocoding.offlineOnlyLookupCount, greaterThanOrEqualTo(2));

    final summary = container
        .read(telemetryControllerProvider)
        .tripHistory
        .firstWhere((t) => t.trip.tripId == tripId);
    final lostEvent = summary.events.firstWhere(
      (e) => e.eventType == TripEventType.networkLost,
    );
    final restoredEvent = summary.events.firstWhere(
      (e) => e.eventType == TripEventType.networkRestored,
    );
    expect(lostEvent.placeLabel, 'Near Garhi Shahu, Lahore');
    expect(lostEvent.labelSource, 'approved_dataset');
    expect(restoredEvent.placeLabel, 'Near Garhi Shahu, Lahore');
    expect(restoredEvent.labelSource, 'approved_dataset');
  });

  test('syncPendingRecords reloads SQLite outbox count and tripHistory atomically after sync', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    fakeLocationService.singleFixResult = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 6.0,
      timestamp: DateTime.utc(2026, 12, 8, 12, 5, 0),
      provider: 'gps',
    );
    expect(await controller.startTracking(), isTrue);
    await _pumpMicrotasks(controller);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;

    // Stop trip with gateway unauthenticated -> records stay pending > 0
    await controller.stopTracking();
    await _pumpMicrotasks(controller);
    expect(
      container.read(telemetryControllerProvider).pendingOutboxCount,
      greaterThan(0),
    );

    // Partial failure / unauthenticated keeps actual SQLite count & matching trip pendingOutboxCount
    fakeTripSyncGateway.authenticated = false;
    final deferred = await controller.syncNow();
    expect(deferred.pendingRemaining, greaterThan(0));
    expect(
      container.read(telemetryControllerProvider).pendingOutboxCount,
      deferred.pendingRemaining,
    );
    final preAckSummary = container
        .read(telemetryControllerProvider)
        .tripHistory
        .firstWhere((t) => t.trip.tripId == tripId);
    expect(preAckSummary.pendingOutboxCount, deferred.pendingRemaining);

    // Authenticated sync drains outbox and updates both pendingOutboxCount & tripHistory simultaneously
    fakeTripSyncGateway.authenticated = true;
    final synced = await controller.syncNow();
    expect(synced.status, SyncRunStatus.synced);
    expect(synced.pendingRemaining, 0);
    expect(container.read(telemetryControllerProvider).pendingOutboxCount, 0);
    final postAckSummary = container
        .read(telemetryControllerProvider)
        .tripHistory
        .firstWhere((t) => t.trip.tripId == tripId);
    expect(postAckSummary.pendingOutboxCount, 0);
  });

  test('Batch 9 & 10: append-only route versioning, mid-trip destination change, 3-fix deviation reroute, SOS hook, and completeTrip', () async {
    final fakeSearch = FakeDestinationSearchService();
    final fakeRouting = FakeRouteCalculationService();
    final routePoints = <LatLngPoint>[
      const LatLngPoint(latitude: 31.5200, longitude: 74.3500),
      const LatLngPoint(latitude: 31.5300, longitude: 74.3500),
    ];
    fakeRouting.nextRoute = CalculatedRouteResult(
      coordinates: routePoints,
      geometryJson: CalculatedRouteResult.encodeLineStringGeometry(routePoints),
      distanceMeters: 1500.0,
      durationSeconds: 180.0,
      routerOrigin: 'mapbox_directions_v5',
    );

    final routedContainer = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(fakeLocationService),
        connectivityServiceProvider.overrideWithValue(fakeConnectivityService),
        reverseGeocodingServiceProvider.overrideWithValue(fakeReverseGeocoding),
        destinationSearchServiceProvider.overrideWithValue(fakeSearch),
        routeCalculationServiceProvider.overrideWithValue(fakeRouting),
        tripSyncGatewayProvider.overrideWithValue(fakeTripSyncGateway),
        trackingDatabaseProvider.overrideWith((ref) {
          final db = RahbarTrackingDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: dbPath,
          );
          ref.onDispose(db.close);
          return db;
        }),
        trackingOwnerIdResolverProvider.overrideWithValue(
          () async => 'owner-uuid-123',
        ),
        activeOfflinePackageResolverProvider.overrideWithValue(
          (_) => 'pk-punjab-lahore',
        ),
      ],
    );

    try {
      final controller = routedContainer.read(telemetryControllerProvider.notifier);
      await _pumpMicrotasks(controller);

      final t0 = DateTime.utc(2026, 12, 8, 13, 0, 0);
      fakeLocationService.singleFixResult = LocationFix(
        latitude: 31.5200,
        longitude: 74.3500,
        accuracyMeters: 6.0,
        timestamp: t0,
        provider: 'gps',
      );
      await controller.updateLocation();

      // Pre-trip destination -> startTracking persists route v1
      await controller.setOrChangeDestination(
        const SelectedDestination(
          name: 'Liberty Market',
          displayLabel: 'Liberty Market, Lahore',
          latitude: 31.5300,
          longitude: 74.3500,
        ),
      );
      expect(await controller.startTracking(), isTrue);
      await _pumpMicrotasks(controller);
      final tripId = routedContainer.read(telemetryControllerProvider).activeTripId!;
      expect(routedContainer.read(telemetryControllerProvider).currentRouteVersion, 1);

      // Mid-trip destination change -> appends route v2 + destination_changed event
      final changedPoints = <LatLngPoint>[
        const LatLngPoint(latitude: 31.5200, longitude: 74.3500),
        const LatLngPoint(latitude: 31.5400, longitude: 74.3500),
      ];
      fakeRouting.nextRoute = CalculatedRouteResult(
        coordinates: changedPoints,
        geometryJson:
            CalculatedRouteResult.encodeLineStringGeometry(changedPoints),
        distanceMeters: 2200.0,
        durationSeconds: 260.0,
        routerOrigin: 'mapbox_directions_v5',
      );
      await controller.setOrChangeDestination(
        const SelectedDestination(
          name: 'Al Khan Restaurant',
          displayLabel: 'Al Khan Restaurant, Shalimar',
          latitude: 31.5400,
          longitude: 74.3500,
        ),
      );
      await _pumpMicrotasks(controller);
      expect(routedContainer.read(telemetryControllerProvider).currentRouteVersion, 2);

      // 3 consecutive accurate off-route fixes (>75m east) trigger route_deviation + auto-recalc v3
      final reroutedPoints = <LatLngPoint>[
        const LatLngPoint(latitude: 31.5250, longitude: 74.3530),
        const LatLngPoint(latitude: 31.5400, longitude: 74.3500),
      ];
      fakeRouting.nextRoute = CalculatedRouteResult(
        coordinates: reroutedPoints,
        geometryJson:
            CalculatedRouteResult.encodeLineStringGeometry(reroutedPoints),
        distanceMeters: 1900.0,
        durationSeconds: 220.0,
        routerOrigin: 'mapbox_directions_v5',
      );
      for (int i = 1; i <= 3; i++) {
        fakeLocationService.emitFix(
          LocationFix(
            latitude: 31.5250,
            longitude: 74.3530,
            accuracyMeters: 8.0,
            timestamp: t0.add(Duration(seconds: 10 + i * 3)),
            provider: 'gps',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _pumpMicrotasks(controller);
      expect(routedContainer.read(telemetryControllerProvider).currentRouteVersion, 3);

      // Non-invasive SOS activation hook logs sos_activated & syncs when online
      fakeTripSyncGateway.authenticated = true;
      await routedContainer
          .read(emergencyControllerProvider.notifier)
          .startSilentDangerEmergency();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _pumpMicrotasks(controller);

      // Complete trip
      expect(await controller.completeTrip(), isTrue);
      await _pumpMicrotasks(controller);

      final summary = routedContainer
          .read(telemetryControllerProvider)
          .tripHistory
          .firstWhere((t) => t.trip.tripId == tripId);
      expect(summary.trip.status, TripStatus.completed);
      expect(summary.trip.currentRouteVersion, 3);
      expect(summary.routes.map((r) => r.versionNo).toList(), [1, 2, 3]);

      final eventTypes = summary.events.map((e) => e.eventType).toSet();
      expect(eventTypes, contains(TripEventType.tripStarted));
      expect(eventTypes, contains(TripEventType.destinationChanged));
      expect(eventTypes, contains(TripEventType.routeDeviation));
      expect(eventTypes, contains(TripEventType.routeRecalculated));
      expect(eventTypes, contains(TripEventType.sosActivated));
      expect(eventTypes, contains(TripEventType.tripCompleted));
    } finally {
      await routedContainer
          .read(telemetryControllerProvider.notifier)
          .refreshPersistenceSummary();
      routedContainer.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });

  test('GPS watchdog sets isGpsSignalLost, logs single gps_lost, and logs gps_restored on fresh fix', () async {
    final watchdogContainer = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(fakeLocationService),
        connectivityServiceProvider.overrideWithValue(fakeConnectivityService),
        reverseGeocodingServiceProvider.overrideWithValue(fakeReverseGeocoding),
        tripSyncGatewayProvider.overrideWithValue(fakeTripSyncGateway),
        trackingDatabaseProvider.overrideWith((ref) {
          final db = RahbarTrackingDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: dbPath,
          );
          ref.onDispose(db.close);
          return db;
        }),
        trackingOwnerIdResolverProvider.overrideWithValue(
          () async => 'owner-uuid-123',
        ),
        activeOfflinePackageResolverProvider.overrideWithValue(
          (_) => 'pk-punjab-lahore',
        ),
        telemetryControllerProvider.overrideWith(
          (ref) => TelemetryController(
            ref,
            gpsLossTimeout: const Duration(milliseconds: 180),
          ),
        ),
      ],
    );

    try {
      final controller = watchdogContainer.read(telemetryControllerProvider.notifier);
      await _pumpMicrotasks(controller);

      final t0 = DateTime.utc(2026, 12, 9, 10, 0, 0);
      fakeLocationService.singleFixResult = LocationFix(
        latitude: 31.5200,
        longitude: 74.3500,
        accuracyMeters: 6.0,
        timestamp: t0,
        provider: 'gps',
      );
      await controller.updateLocation();
      expect(await controller.startTracking(), isTrue);
      await _pumpMicrotasks(controller);
      final tripId = watchdogContainer.read(telemetryControllerProvider).activeTripId!;

      // Wait past 180ms watchdog timeout without new fixes
      await Future<void>.delayed(const Duration(milliseconds: 230));
      await _pumpMicrotasks(controller);
      expect(watchdogContainer.read(telemetryControllerProvider).isGpsSignalLost, isTrue);

      // Waiting further must not emit duplicate gps_lost events
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await _pumpMicrotasks(controller);

      // Fresh valid fix clears banner, resets watchdog, and logs gps_restored
      fakeLocationService.emitFix(
        LocationFix(
          latitude: 31.5818,
          longitude: 74.3510,
          accuracyMeters: 7.0,
          timestamp: t0.add(const Duration(seconds: 12)),
          provider: 'gps',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 45));
      await _pumpMicrotasks(controller);

      expect(watchdogContainer.read(telemetryControllerProvider).isGpsSignalLost, isFalse);

      final summary = watchdogContainer
          .read(telemetryControllerProvider)
          .tripHistory
          .firstWhere((t) => t.trip.tripId == tripId);
      final lostEvents = summary.events
          .where((e) => e.eventType == TripEventType.gpsLost)
          .toList();
      final restoredEvents = summary.events
          .where((e) => e.eventType == TripEventType.gpsRestored)
          .toList();

      expect(lostEvents.length, 1);
      expect(lostEvents.single.latitude, 31.5200);
      expect(lostEvents.single.longitude, 74.3500);
      expect(restoredEvents.length, 1);
      expect(restoredEvents.single.latitude, 31.5818);
      expect(restoredEvents.single.longitude, 74.3510);
    } finally {
      watchdogContainer.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });

  test('offline approved_dataset trip events upgrade to osm_nominatim in SQLite on reconnect', () async {
    fakeReverseGeocoding.nextOfflineDatasetLabel = ResolvedPlaceLabel(
      displayLabel: 'Lahore, Punjab',
      city: 'Lahore',
      source: PlaceLabelSource.approvedDataset,
      resolvedAtUtc: DateTime.utc(2026, 12, 9, 10, 5, 0),
    );
    fakeReverseGeocoding.nextLabel = ResolvedPlaceLabel(
      displayLabel: 'Near Sultanpura Station, Lahore',
      neighborhood: 'Sultanpura Station',
      city: 'Lahore',
      source: PlaceLabelSource.osmNominatim,
      resolvedAtUtc: DateTime.utc(2026, 12, 9, 10, 6, 0),
    );

    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks(controller);

    fakeConnectivityService.currentResults = [ConnectivityResult.none];
    controller.setOffline();
    await _pumpMicrotasks(controller);

    fakeLocationService.singleFixResult = LocationFix(
      latitude: 31.5818,
      longitude: 74.3510,
      accuracyMeters: 6.0,
      timestamp: DateTime.utc(2026, 12, 9, 10, 5, 0),
      provider: 'gps',
    );
    await controller.updateLocation();
    expect(await controller.startTracking(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 45));
    await _pumpMicrotasks(controller);
    final tripId = container.read(telemetryControllerProvider).activeTripId!;

    final offlineSummary = container
        .read(telemetryControllerProvider)
        .tripHistory
        .firstWhere((t) => t.trip.tripId == tripId);
    final offlineStart = offlineSummary.events.firstWhere(
      (e) => e.eventType == TripEventType.tripStarted,
    );
    expect(offlineStart.placeLabel, 'Lahore, Punjab');
    expect(offlineStart.labelSource, 'approved_dataset');

    // Reconnect and sync -> upgrades offline approved_dataset event to osm_nominatim
    fakeConnectivityService.currentResults = [ConnectivityResult.wifi];
    controller.setOnline();
    await controller.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await controller.refreshPersistenceSummary();

    final upgradedSummary = container
        .read(telemetryControllerProvider)
        .tripHistory
        .firstWhere((t) => t.trip.tripId == tripId);
    final upgradedStart = upgradedSummary.events.firstWhere(
      (e) => e.eventType == TripEventType.tripStarted,
    );
    expect(upgradedStart.placeLabel, 'Near Sultanpura Station, Lahore');
    expect(upgradedStart.labelSource, 'osm_nominatim');
  });

  test('selectDestinationByCoordinates sets destination & route pre-trip and logs destination_changed mid-trip', () async {
    final fakeSearch = FakeDestinationSearchService();
    final fakeRouting = FakeRouteCalculationService();
    final initialRoutePoints = <LatLngPoint>[
      const LatLngPoint(latitude: 31.5200, longitude: 74.3500),
      const LatLngPoint(latitude: 31.5300, longitude: 74.3500),
    ];
    fakeRouting.nextRoute = CalculatedRouteResult(
      coordinates: initialRoutePoints,
      geometryJson: CalculatedRouteResult.encodeLineStringGeometry(
        initialRoutePoints,
      ),
      distanceMeters: 1400.0,
      durationSeconds: 170.0,
      routerOrigin: 'mapbox_directions_v5',
    );
    fakeReverseGeocoding.nextLabel = ResolvedPlaceLabel(
      displayLabel: 'Near Liberty Market, Lahore',
      city: 'Lahore',
      source: PlaceLabelSource.osmNominatim,
      resolvedAtUtc: DateTime.utc(2026, 12, 9, 12, 0, 0),
    );

    final pinContainer = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(fakeLocationService),
        connectivityServiceProvider.overrideWithValue(fakeConnectivityService),
        reverseGeocodingServiceProvider.overrideWithValue(fakeReverseGeocoding),
        destinationSearchServiceProvider.overrideWithValue(fakeSearch),
        routeCalculationServiceProvider.overrideWithValue(fakeRouting),
        tripSyncGatewayProvider.overrideWithValue(fakeTripSyncGateway),
        trackingDatabaseProvider.overrideWith((ref) {
          final db = RahbarTrackingDatabase(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: dbPath,
          );
          ref.onDispose(db.close);
          return db;
        }),
        trackingOwnerIdResolverProvider.overrideWithValue(
          () async => 'owner-uuid-pin',
        ),
        activeOfflinePackageResolverProvider.overrideWithValue(
          (_) => 'pk-punjab-lahore',
        ),
      ],
    );

    try {
      final controller = pinContainer.read(telemetryControllerProvider.notifier);
      await _pumpMicrotasks(controller);

      fakeLocationService.singleFixResult = LocationFix(
        latitude: 31.5200,
        longitude: 74.3500,
        accuracyMeters: 6.0,
        timestamp: DateTime.utc(2026, 12, 9, 12, 0, 0),
        provider: 'gps',
      );
      await controller.updateLocation();

      // Pre-trip map pin selection resolves label and previews route
      final preSelected = await controller.selectDestinationByCoordinates(
        31.5300,
        74.3500,
      );
      expect(preSelected.displayLabel, 'Near Liberty Market, Lahore');
      expect(
        pinContainer.read(telemetryControllerProvider).selectedDestination?.latitude,
        31.5300,
      );
      expect(
        pinContainer.read(telemetryControllerProvider).activeRoute?.distanceMeters,
        1400.0,
      );

      // Start trip -> appends v1 route
      expect(await controller.startTracking(), isTrue);
      await _pumpMicrotasks(controller);
      final tripId = pinContainer.read(telemetryControllerProvider).activeTripId!;
      expect(pinContainer.read(telemetryControllerProvider).currentRouteVersion, 1);

      // Mid-trip map pin drop with unresolved label -> uses honest Pinned location fallback + appends v2
      fakeReverseGeocoding.nextLabel = const ResolvedPlaceLabel.unresolved();
      final changedRoutePoints = <LatLngPoint>[
        const LatLngPoint(latitude: 31.5200, longitude: 74.3500),
        const LatLngPoint(latitude: 31.5450, longitude: 74.3600),
      ];
      fakeRouting.nextRoute = CalculatedRouteResult(
        coordinates: changedRoutePoints,
        geometryJson: CalculatedRouteResult.encodeLineStringGeometry(
          changedRoutePoints,
        ),
        distanceMeters: 2600.0,
        durationSeconds: 310.0,
        routerOrigin: 'mapbox_directions_v5',
      );

      final midSelected = await controller.selectDestinationByCoordinates(
        31.5450,
        74.3600,
      );
      await _pumpMicrotasks(controller);

      expect(midSelected.name, 'Pinned location');
      expect(midSelected.displayLabel, 'Pinned location (31.5450, 74.3600)');
      expect(pinContainer.read(telemetryControllerProvider).currentRouteVersion, 2);

      final summary = pinContainer
          .read(telemetryControllerProvider)
          .tripHistory
          .firstWhere((t) => t.trip.tripId == tripId);
      expect(summary.routes.map((r) => r.versionNo).toList(), [1, 2]);
      expect(
        summary.events.where((e) => e.eventType == TripEventType.destinationChanged).length,
        2,
      );
    } finally {
      await pinContainer
          .read(telemetryControllerProvider.notifier)
          .refreshPersistenceSummary();
      pinContainer.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });
}
