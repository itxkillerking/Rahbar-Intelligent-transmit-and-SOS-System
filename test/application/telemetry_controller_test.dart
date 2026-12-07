import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';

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

Future<void> _pumpMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  late FakeLocationService fakeLocationService;
  late FakeConnectivityService fakeConnectivityService;
  late ProviderContainer container;

  setUp(() {
    fakeLocationService = FakeLocationService();
    fakeConnectivityService = FakeConnectivityService();
    container = ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(fakeLocationService),
        connectivityServiceProvider.overrideWithValue(fakeConnectivityService),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await fakeLocationService.dispose();
    await fakeConnectivityService.dispose();
  });

  test('defaults to Pakistan fallback camera until live GPS fix arrives',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();
    await controller.startTracking();

    final fix1 = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 8.5,
      timestamp: DateTime(2026, 12, 7, 10, 1, 0),
      provider: 'gps',
    );
    fakeLocationService.emitFix(fix1);
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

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
    await _pumpMicrotasks();

    state = container.read(telemetryControllerProvider);
    expect(state.isWeakSignal, isFalse);
    expect(state.lastAccurateFix?.latitude, 31.5214);
    expect(state.sessionDistanceMeters, closeTo(111.19, 1.5));
  });

  test('accumulates Haversine distance across accurate sequential fixes',
      () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();

    final state = container.read(telemetryControllerProvider);
    expect(state.fixesRecordedCount, 3);
    expect(state.sessionDistanceMeters, closeTo(222.39, 2.5));
  });

  test('enforces pause, resume, and stop sampling guards', () async {
    final controller = container.read(telemetryControllerProvider.notifier);
    await _pumpMicrotasks();

    // Idle state ignores stream fixes
    fakeLocationService.emitFix(
      LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime(2026, 12, 7, 10, 10, 0),
      ),
    );
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();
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
    await _pumpMicrotasks();

    final started = await controller.startTracking();
    expect(started, isTrue);
    expect(fakeLocationService.ensureNotificationPermissionCalls, 1);
    expect(fakeLocationService.startCalls, 1);
    expect(
      container.read(telemetryControllerProvider).readiness.hasNotificationPermission,
      isTrue,
    );
  });
}
