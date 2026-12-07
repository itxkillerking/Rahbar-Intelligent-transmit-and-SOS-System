import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/logging/app_logger.dart';
import '../domain/models/location_fix.dart';
import '../domain/models/telemetry_record.dart';
import '../domain/services/location_service.dart';
import 'providers.dart';

enum NetworkStatus { online, offline, reconnecting, syncing }

class TelemetryState {
  final NetworkStatus networkStatus;
  final List<TelemetryRecord> records;
  final String currentLocation;
  final DateTime lastUpdate;
  final TrackingSessionStatus trackingStatus;
  final LocationReadinessStatus readiness;
  final LocationFix? latestFix;
  final LocationFix? lastAccurateFix;
  final double sessionDistanceMeters;
  final int fixesRecordedCount;
  final bool isAutoFollowingCamera;

  TelemetryState({
    this.networkStatus = NetworkStatus.online,
    this.records = const [],
    this.currentLocation = 'Waiting for GPS signal...',
    DateTime? lastUpdate,
    this.trackingStatus = TrackingSessionStatus.idle,
    this.readiness = const LocationReadinessStatus(),
    this.latestFix,
    this.lastAccurateFix,
    this.sessionDistanceMeters = 0.0,
    this.fixesRecordedCount = 0,
    this.isAutoFollowingCamera = true,
  }) : lastUpdate = lastUpdate ?? DateTime.now();

  int get pendingSyncCount => records.where((r) => r.status != 'Synced').length;

  LocationFix? get displayFix => lastAccurateFix ?? latestFix;

  bool get isWeakSignal => latestFix?.isWeakSignal ?? false;

  bool get usesPakistanFallback => displayFix == null;

  double get effectiveCameraLatitude =>
      displayFix?.latitude ?? kPakistanFallbackLatitude;

  double get effectiveCameraLongitude =>
      displayFix?.longitude ?? kPakistanFallbackLongitude;

  double get effectiveCameraZoom =>
      displayFix != null ? kLiveGpsZoom : kPakistanFallbackZoom;

  bool get isTrackingActive => trackingStatus == TrackingSessionStatus.active;

  bool get isTrackingPaused => trackingStatus == TrackingSessionStatus.paused;

  TelemetryState copyWith({
    NetworkStatus? networkStatus,
    List<TelemetryRecord>? records,
    String? currentLocation,
    DateTime? lastUpdate,
    TrackingSessionStatus? trackingStatus,
    LocationReadinessStatus? readiness,
    LocationFix? latestFix,
    LocationFix? lastAccurateFix,
    double? sessionDistanceMeters,
    int? fixesRecordedCount,
    bool? isAutoFollowingCamera,
    bool clearFixes = false,
  }) {
    return TelemetryState(
      networkStatus: networkStatus ?? this.networkStatus,
      records: records ?? this.records,
      currentLocation: currentLocation ?? this.currentLocation,
      lastUpdate: lastUpdate ?? this.lastUpdate,
      trackingStatus: trackingStatus ?? this.trackingStatus,
      readiness: readiness ?? this.readiness,
      latestFix: clearFixes ? null : (latestFix ?? this.latestFix),
      lastAccurateFix:
          clearFixes ? null : (lastAccurateFix ?? this.lastAccurateFix),
      sessionDistanceMeters:
          sessionDistanceMeters ?? this.sessionDistanceMeters,
      fixesRecordedCount: fixesRecordedCount ?? this.fixesRecordedCount,
      isAutoFollowingCamera:
          isAutoFollowingCamera ?? this.isAutoFollowingCamera,
    );
  }
}

class TelemetryController extends StateNotifier<TelemetryState> {
  final Ref _ref;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<LocationFix>? _locationSubscription;
  StreamSubscription<LocationReadinessStatus>? _readinessSubscription;
  LocationFix? _lastDistanceFix;

  TelemetryController(this._ref) : super(TelemetryState()) {
    _init();
  }

  LocationService get _locationService => _ref.read(locationServiceProvider);

  Future<void> _init() async {
    _initConnectivity();
    _initLocationStreams();
    await refreshLocationReadiness();
  }

  void _initConnectivity() {
    final connectivity = _ref.read(connectivityServiceProvider);

    connectivity.checkConnectivity().then(_updateConnectionStatus);
    _connectivitySubscription =
        connectivity.onConnectivityChanged.listen(_updateConnectionStatus);
  }

  void _initLocationStreams() {
    _locationSubscription =
        _locationService.locationStream.listen(_handleStreamFix);
    _readinessSubscription =
        _locationService.readinessStream.listen(_handleStreamReadiness);
  }

  void _updateConnectionStatus(List<ConnectivityResult> results) {
    if (!mounted) return;
    if (results.contains(ConnectivityResult.none) || results.isEmpty) {
      if (state.networkStatus != NetworkStatus.offline) {
        setOffline();
      }
    } else {
      if (state.networkStatus == NetworkStatus.offline) {
        setOnline();
      }
    }
  }

  @override
  void dispose() {
    _connectivitySubscription?.cancel();
    _locationSubscription?.cancel();
    _readinessSubscription?.cancel();
    super.dispose();
  }

  Future<void> refreshLocationReadiness({bool fetchSingleFix = false}) async {
    final readiness = await _locationService.checkReadiness();
    if (!mounted) return;

    final nextStatus = _deriveStatusFromReadiness(readiness);
    state = state.copyWith(
      readiness: readiness,
      trackingStatus: nextStatus,
    );

    if (fetchSingleFix &&
        readiness.permissionState == LocationPermissionState.grantedFine &&
        readiness.isLocationEnabled) {
      await updateLocation();
    }
  }

  Future<void> updateLocation() async {
    final fix = await _locationService.getSingleFix();
    if (!mounted) return;
    if (fix != null) {
      _applyFix(fix, accumulateDistance: false, recordEntry: false);
    }
  }

  Future<LocationReadinessStatus> requestLocationPermission() async {
    final readiness = await _locationService.requestTrackingPermissions();
    if (!mounted) return readiness;

    state = state.copyWith(
      readiness: readiness,
      trackingStatus: _deriveStatusFromReadiness(readiness),
    );
    return readiness;
  }

  Future<bool> openPermissionSettings() {
    return _locationService.openAppPermissionSettings();
  }

  Future<bool> openDeviceLocationSettings() {
    return _locationService.openDeviceLocationSettings();
  }

  Future<bool> startTracking() async {
    var readiness = await _locationService.checkReadiness();
    if (!mounted) return false;

    if (!readiness.hasAnyPermission) {
      readiness = await _locationService.requestTrackingPermissions();
      if (!mounted) return false;
    }

    if (!readiness.hasAnyPermission) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.permissionRequired,
      );
      return false;
    }

    if (readiness.isApproximateOnly) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.approximateOnly,
      );
      return false;
    }

    if (!readiness.isLocationEnabled) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.locationDisabled,
      );
      return false;
    }

    if (!readiness.hasNotificationPermission) {
      readiness = await _locationService.ensureNotificationPermissionIfNeeded();
      if (!mounted) return false;
    }

    final started = await _locationService.startTrackingService();
    if (!mounted) return false;

    if (!started) {
      final refreshed = await _locationService.checkReadiness();
      if (!mounted) return false;
      state = state.copyWith(
        readiness: refreshed,
        trackingStatus: _deriveStatusFromReadiness(
          refreshed,
          fallbackOnReady: TrackingSessionStatus.error,
        ),
      );
      return false;
    }

    _lastDistanceFix = null;
    state = state.copyWith(
      readiness: readiness.copyWith(isServiceRunning: true, isPaused: false),
      trackingStatus: TrackingSessionStatus.active,
      sessionDistanceMeters: 0.0,
      fixesRecordedCount: 0,
      isAutoFollowingCamera: true,
    );

    AppLogger.info('Live GPS tracking service started.');
    return true;
  }

  Future<bool> pauseTracking() async {
    if (state.trackingStatus != TrackingSessionStatus.active) {
      return false;
    }

    final paused = await _locationService.pauseTrackingService();
    if (!mounted) return false;
    if (!paused) return false;

    state = state.copyWith(
      readiness: state.readiness.copyWith(isPaused: true),
      trackingStatus: TrackingSessionStatus.paused,
    );
    AppLogger.info('Live GPS tracking paused.');
    return true;
  }

  Future<bool> resumeTracking() async {
    if (state.trackingStatus != TrackingSessionStatus.paused) {
      return false;
    }

    final readiness = await _locationService.checkReadiness();
    if (!mounted) return false;

    if (!readiness.hasAnyPermission) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.permissionRequired,
      );
      return false;
    }
    if (readiness.isApproximateOnly) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.approximateOnly,
      );
      return false;
    }
    if (!readiness.isLocationEnabled) {
      state = state.copyWith(
        readiness: readiness,
        trackingStatus: TrackingSessionStatus.locationDisabled,
      );
      return false;
    }

    final resumed = await _locationService.resumeTrackingService();
    if (!mounted) return false;
    if (!resumed) return false;

    state = state.copyWith(
      readiness: readiness.copyWith(isServiceRunning: true, isPaused: false),
      trackingStatus: TrackingSessionStatus.active,
    );
    AppLogger.info('Live GPS tracking resumed.');
    return true;
  }

  Future<bool> stopTracking() async {
    await _locationService.stopTrackingService();
    if (!mounted) return false;

    _lastDistanceFix = null;
    final readiness = await _locationService.checkReadiness();
    if (!mounted) return false;

    final stoppedReadiness = readiness.copyWith(
      isServiceRunning: false,
      isPaused: false,
    );
    state = state.copyWith(
      readiness: stoppedReadiness,
      trackingStatus: _deriveStatusFromReadiness(stoppedReadiness),
    );
    AppLogger.info('Live GPS tracking stopped.');
    return true;
  }

  void pauseCameraAutoFollow() {
    if (state.isAutoFollowingCamera) {
      state = state.copyWith(isAutoFollowingCamera: false);
    }
  }

  void recenterCamera() {
    if (!state.isAutoFollowingCamera) {
      state = state.copyWith(isAutoFollowingCamera: true);
    }
  }

  void _handleStreamFix(LocationFix fix) {
    if (!mounted) return;
    // Enforce pause/stop sampling guard: ignore fixes unless tracking is active.
    if (state.trackingStatus != TrackingSessionStatus.active) {
      return;
    }
    _applyFix(fix, accumulateDistance: true, recordEntry: true);
  }

  void _handleStreamReadiness(LocationReadinessStatus eventReadiness) {
    if (!mounted) return;
    // Preserve permanentlyDenied classification if coarse/fine both absent.
    final mergedPerm =
        (eventReadiness.permissionState == LocationPermissionState.denied &&
                state.readiness.permissionState ==
                    LocationPermissionState.permanentlyDenied)
            ? LocationPermissionState.permanentlyDenied
            : eventReadiness.permissionState;

    final merged = eventReadiness.copyWith(permissionState: mergedPerm);
    state = state.copyWith(
      readiness: merged,
      trackingStatus: _deriveStatusFromReadiness(merged),
    );
  }

  void _applyFix(
    LocationFix fix, {
    required bool accumulateDistance,
    required bool recordEntry,
  }) {
    final isWeak = fix.isWeakSignal;
    final nextAccurateFix = isWeak ? state.lastAccurateFix : fix;

    double updatedDistance = state.sessionDistanceMeters;
    if (accumulateDistance && !isWeak) {
      if (_lastDistanceFix != null) {
        final delta = calculateHaversineMeters(
          _lastDistanceFix!.latitude,
          _lastDistanceFix!.longitude,
          fix.latitude,
          fix.longitude,
        );
        updatedDistance += delta;
      }
      _lastDistanceFix = fix;
    }

    final displayCoord =
        (nextAccurateFix ?? fix).formattedCoordinates;

    var updatedRecords = state.records;
    if (recordEntry && !isWeak) {
      final entry = TelemetryRecord(
        id: fix.timestamp.millisecondsSinceEpoch.toString(),
        timestamp: fix.timestamp,
        location: fix.formattedCoordinates,
        status: 'Cached Locally',
      );
      updatedRecords = [...state.records, entry];
    }

    state = state.copyWith(
      latestFix: fix,
      lastAccurateFix: nextAccurateFix,
      currentLocation: displayCoord,
      lastUpdate: fix.timestamp,
      sessionDistanceMeters: updatedDistance,
      fixesRecordedCount:
          recordEntry ? state.fixesRecordedCount + 1 : state.fixesRecordedCount,
      records: updatedRecords,
    );
  }

  TrackingSessionStatus _deriveStatusFromReadiness(
    LocationReadinessStatus readiness, {
    TrackingSessionStatus fallbackOnReady = TrackingSessionStatus.idle,
  }) {
    if (!readiness.hasAnyPermission) {
      return TrackingSessionStatus.permissionRequired;
    }
    if (readiness.isApproximateOnly) {
      return TrackingSessionStatus.approximateOnly;
    }
    if (!readiness.isLocationEnabled) {
      return TrackingSessionStatus.locationDisabled;
    }
    if (readiness.isServiceRunning) {
      return readiness.isPaused
          ? TrackingSessionStatus.paused
          : TrackingSessionStatus.active;
    }
    if (readiness.errorCode == 'foreground_start_failed' ||
        readiness.errorCode == 'no_location_provider') {
      return TrackingSessionStatus.error;
    }
    return fallbackOnReady;
  }

  static double calculateHaversineMeters(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const earthRadiusMeters = 6371000.0;
    final dLat = _degToRad(lat2 - lat1);
    final dLon = _degToRad(lon2 - lon1);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_degToRad(lat1)) *
            cos(_degToRad(lat2)) *
            sin(dLon / 2) *
            sin(dLon / 2);
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return earthRadiusMeters * c;
  }

  static double _degToRad(double degrees) => degrees * (pi / 180.0);

  void setOffline() {
    state = state.copyWith(networkStatus: NetworkStatus.offline);
    AppLogger.info('Telemetry state changed: Offline');
  }

  void setOnline() async {
    if (state.networkStatus == NetworkStatus.online) return;

    state = state.copyWith(networkStatus: NetworkStatus.reconnecting);
    AppLogger.info('Telemetry state changed: Reconnecting');

    await Future.delayed(const Duration(seconds: 1));
    if (!mounted) return;

    state = state.copyWith(networkStatus: NetworkStatus.online);
    AppLogger.info('Telemetry state changed: Online (local session)');
  }

  Future<void> simulateSync() async {
    if (state.pendingSyncCount == 0) return;

    state = state.copyWith(networkStatus: NetworkStatus.syncing);
    AppLogger.info('Telemetry state changed: Syncing');

    var intermediateRecords = state.records.map((r) {
      if (r.status == 'Cached Locally') {
        return r.copyWith(status: 'Pending Sync');
      }
      return r;
    }).toList();

    state = state.copyWith(records: intermediateRecords);

    await Future.delayed(const Duration(seconds: 2));
    if (!mounted) return;

    final updatedRecords = state.records.map((r) {
      if (r.status == 'Pending Sync') {
        return r.copyWith(status: 'Synced');
      }
      return r;
    }).toList();

    state = state.copyWith(
      records: updatedRecords,
      networkStatus: NetworkStatus.online,
      lastUpdate: DateTime.now(),
    );
    AppLogger.info('Telemetry state changed: Online (Sync Complete)');
  }

  Future<void> addMockTelemetry() async {
    final recordStatus = state.networkStatus == NetworkStatus.online
        ? 'Synced'
        : 'Cached Locally';

    final newRecord = TelemetryRecord(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      timestamp: DateTime.now(),
      location: state.currentLocation,
      status: recordStatus,
    );

    state = state.copyWith(
      records: [...state.records, newRecord],
      lastUpdate: DateTime.now(),
    );

    AppLogger.info('Mock telemetry added. Status: $recordStatus');
  }
}

final telemetryControllerProvider =
    StateNotifierProvider<TelemetryController, TelemetryState>((ref) {
  return TelemetryController(ref);
});
