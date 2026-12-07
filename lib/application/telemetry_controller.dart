import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/logging/app_logger.dart';
import '../domain/models/location_fix.dart';
import '../domain/models/telemetry_record.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/repositories/tracking_persistence_repository.dart';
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
  final String? activeTripId;
  final int pendingOutboxCount;
  final List<TripHistorySummary> tripHistory;
  final bool isHistoryLoading;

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
    this.activeTripId,
    this.pendingOutboxCount = 0,
    this.tripHistory = const [],
    this.isHistoryLoading = false,
  }) : lastUpdate = lastUpdate ?? DateTime.now();

  /// Honest persistent outbox pending count (never in-memory fake sync status).
  int get pendingSyncCount => pendingOutboxCount;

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
    String? activeTripId,
    bool clearActiveTripId = false,
    int? pendingOutboxCount,
    List<TripHistorySummary>? tripHistory,
    bool? isHistoryLoading,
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
      activeTripId:
          clearActiveTripId ? null : (activeTripId ?? this.activeTripId),
      pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
      tripHistory: tripHistory ?? this.tripHistory,
      isHistoryLoading: isHistoryLoading ?? this.isHistoryLoading,
    );
  }
}

class TelemetryController extends StateNotifier<TelemetryState> {
  final Ref _ref;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<LocationFix>? _locationSubscription;
  StreamSubscription<LocationReadinessStatus>? _readinessSubscription;
  LocationFix? _lastDistanceFix;
  String? _activeOwnerUserId;
  Future<void> _writeQueue = Future<void>.value();
  bool _hasCompletedInitialConnectivityCheck = false;
  late final TrackingPersistenceRepository _persistence;

  TelemetryController(this._ref) : super(TelemetryState()) {
    _persistence = _ref.read(trackingPersistenceRepositoryProvider);
    _init();
  }

  LocationService get _locationService => _ref.read(locationServiceProvider);

  Future<T> _enqueueDbWrite<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeQueue = _writeQueue.catchError((_) {}).then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      } catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    return completer.future;
  }

  Future<void> _init() async {
    _initConnectivity();
    _initLocationStreams();
    await refreshLocationReadiness();
    await _reconcileAndRestorePersistence();
  }

  Future<void> _reconcileAndRestorePersistence() async {
    try {
      final readiness = await _locationService.checkReadiness();
      if (!mounted) return;

      await _enqueueDbWrite(() async {
        final reconciled = await _persistence.reconcileInterruptedTrips(
          isLocationServiceRunning: readiness.isServiceRunning,
        );
        if (reconciled.isNotEmpty) {
          AppLogger.info(
            'Reconciled ${reconciled.length} interrupted tracking session(s).',
          );
        }

        String? restoredTripId;
        String? restoredOwnerId;
        int restoredPointCount = 0;
        double restoredDistanceMeters = 0.0;
        LocationFix? restoredLatestFix;
        LocationFix? restoredAccurateFix;

        if (readiness.isServiceRunning) {
          final openTrip = await _persistence.getOpenTrip();
          if (openTrip != null) {
            restoredTripId = openTrip.tripId;
            restoredOwnerId = openTrip.ownerUserId;
            final points =
                await _persistence.getTrackPointsForTrip(openTrip.tripId);
            restoredPointCount = points.length;
            LocationFix? prevAccurate;
            for (final pt in points) {
              final fix = LocationFix(
                latitude: pt.latitude,
                longitude: pt.longitude,
                accuracyMeters: pt.accuracyMeters,
                altitudeMeters: pt.altitudeMeters,
                speedMetersPerSec: pt.speedMps,
                headingDegrees: pt.bearingDeg,
                timestamp: pt.capturedAtUtc,
                provider: pt.provider,
                isMock: pt.isMocked,
              );
              restoredLatestFix = fix;
              if (!fix.isWeakSignal) {
                if (prevAccurate != null) {
                  restoredDistanceMeters += calculateHaversineMeters(
                    prevAccurate.latitude,
                    prevAccurate.longitude,
                    fix.latitude,
                    fix.longitude,
                  );
                }
                prevAccurate = fix;
                restoredAccurateFix = fix;
              }
            }
            _lastDistanceFix = prevAccurate;
          }
        }

        final pendingCount = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        if (!mounted) return;

        _activeOwnerUserId = restoredOwnerId;
        state = state.copyWith(
          activeTripId: restoredTripId,
          fixesRecordedCount: restoredPointCount,
          sessionDistanceMeters: restoredDistanceMeters,
          latestFix: restoredLatestFix,
          lastAccurateFix: restoredAccurateFix,
          currentLocation: (restoredAccurateFix ?? restoredLatestFix)
                  ?.formattedCoordinates ??
              state.currentLocation,
          pendingOutboxCount: pendingCount,
          tripHistory: history,
        );
      });
    } catch (e) {
      AppLogger.error('SQLite startup reconciliation failed', e);
    }
  }

  void _initConnectivity() {
    final connectivity = _ref.read(connectivityServiceProvider);

    connectivity.checkConnectivity().then((results) {
      _hasCompletedInitialConnectivityCheck = true;
      _updateConnectionStatus(results, recordTripEvent: false);
    });
    _connectivitySubscription = connectivity.onConnectivityChanged.listen(
      (results) => _updateConnectionStatus(
        results,
        recordTripEvent: _hasCompletedInitialConnectivityCheck,
      ),
    );
  }

  void _initLocationStreams() {
    _locationSubscription =
        _locationService.locationStream.listen(_handleStreamFix);
    _readinessSubscription =
        _locationService.readinessStream.listen(_handleStreamReadiness);
  }

  void _updateConnectionStatus(
    List<ConnectivityResult> results, {
    required bool recordTripEvent,
  }) {
    if (!mounted) return;
    final isDisconnected =
        results.contains(ConnectivityResult.none) || results.isEmpty;

    if (isDisconnected) {
      if (state.networkStatus != NetworkStatus.offline) {
        setOffline(recordTripEvent: recordTripEvent);
      }
    } else {
      if (state.networkStatus == NetworkStatus.offline) {
        setOnline(recordTripEvent: recordTripEvent);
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

  Future<void> refreshPersistenceSummary() async {
    try {
      await _enqueueDbWrite(() async {
        final pending = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        if (!mounted) return;
        state = state.copyWith(
          pendingOutboxCount: pending,
          tripHistory: history,
          isHistoryLoading: false,
        );
      });
    } catch (e) {
      AppLogger.error('Failed refreshing local SQLite trip history', e);
    }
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
      _applyFixToMemoryState(fix, accumulateDistance: false, recordEntry: false);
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

  Future<String> _resolveOwnerUserId() async {
    final resolver = _ref.read(trackingOwnerIdResolverProvider);
    final resolved = await resolver();
    return resolved.trim().isNotEmpty ? resolved.trim() : 'local_anonymous';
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

    final ownerUserId = await _resolveOwnerUserId();
    if (!mounted) return false;

    final packageId = _ref
        .read(activeOfflinePackageResolverProvider)(state.displayFix);

    late final TripRecord createdTrip;
    try {
      createdTrip = await _enqueueDbWrite(() async {
        final trip = await _persistence.createTripAndStartEvent(
          ownerUserId: ownerUserId,
          initialFix: state.displayFix,
          offlinePackageId: packageId,
        );
        return trip;
      });
    } catch (e) {
      AppLogger.error('Failed creating SQLite trip session', e);
      state = state.copyWith(trackingStatus: TrackingSessionStatus.error);
      return false;
    }
    if (!mounted) return false;

    _lastDistanceFix = null;
    _activeOwnerUserId = ownerUserId;
    state = state.copyWith(
      readiness: readiness.copyWith(isServiceRunning: true, isPaused: false),
      trackingStatus: TrackingSessionStatus.active,
      activeTripId: createdTrip.tripId,
      sessionDistanceMeters: 0.0,
      fixesRecordedCount: 0,
      isAutoFollowingCamera: true,
    );

    final started = await _locationService.startTrackingService();
    if (!mounted) return false;

    if (!started) {
      await _enqueueDbWrite(() async {
        await _persistence.transitionTripStatusAndEvent(
          tripId: createdTrip.tripId,
          ownerUserId: ownerUserId,
          nextStatus: TripStatus.needsAttention,
          eventType: TripEventType.tripStopped,
          fix: state.displayFix,
          extraPayload: {'reason': 'location_service_start_failed'},
        );
      });
      final refreshed = await _locationService.checkReadiness();
      if (!mounted) return false;
      _activeOwnerUserId = null;
      state = state.copyWith(
        readiness: refreshed,
        clearActiveTripId: true,
        trackingStatus: _deriveStatusFromReadiness(
          refreshed,
          fallbackOnReady: TrackingSessionStatus.error,
        ),
      );
      await refreshPersistenceSummary();
      return false;
    }

    await refreshPersistenceSummary();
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

    final tripId = state.activeTripId;
    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final snapshotFix = state.displayFix;

    state = state.copyWith(
      readiness: state.readiness.copyWith(isPaused: true),
      trackingStatus: TrackingSessionStatus.paused,
    );

    if (tripId != null) {
      await _enqueueDbWrite(() async {
        await _persistence.transitionTripStatusAndEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          nextStatus: TripStatus.paused,
          eventType: TripEventType.tripPaused,
          fix: snapshotFix,
        );
      });
      await refreshPersistenceSummary();
    }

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

    final tripId = state.activeTripId;
    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final snapshotFix = state.displayFix;

    state = state.copyWith(
      readiness: readiness.copyWith(isServiceRunning: true, isPaused: false),
      trackingStatus: TrackingSessionStatus.active,
    );

    if (tripId != null) {
      await _enqueueDbWrite(() async {
        await _persistence.transitionTripStatusAndEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          nextStatus: TripStatus.active,
          eventType: TripEventType.tripResumed,
          fix: snapshotFix,
        );
      });
      await refreshPersistenceSummary();
    }

    AppLogger.info('Live GPS tracking resumed.');
    return true;
  }

  Future<bool> stopTracking() async {
    final tripId = state.activeTripId;
    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final finalFix = state.displayFix;

    await _locationService.stopTrackingService();
    if (!mounted) return false;

    _lastDistanceFix = null;
    _activeOwnerUserId = null;
    final readiness = await _locationService.checkReadiness();
    if (!mounted) return false;

    final stoppedReadiness = readiness.copyWith(
      isServiceRunning: false,
      isPaused: false,
    );
    state = state.copyWith(
      readiness: stoppedReadiness,
      clearActiveTripId: true,
      trackingStatus: _deriveStatusFromReadiness(stoppedReadiness),
    );

    if (tripId != null) {
      await _enqueueDbWrite(() async {
        await _persistence.transitionTripStatusAndEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          nextStatus: TripStatus.stopped,
          eventType: TripEventType.tripStopped,
          fix: finalFix,
        );
      });
      await refreshPersistenceSummary();
    }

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
    final tripId = state.activeTripId;
    // Enforce pause/stop sampling guard: ignore fixes unless tracking is active.
    if (state.trackingStatus != TrackingSessionStatus.active) {
      return;
    }

    _applyFixToMemoryState(fix, accumulateDistance: true, recordEntry: true);

    if (tripId == null) return;
    _enqueueDbWrite(() async {
      // Re-check active trip and sampling status after awaiting prior queue items.
      if (!mounted ||
          state.trackingStatus != TrackingSessionStatus.active ||
          state.activeTripId != tripId) {
        return;
      }
      await _persistence.appendTrackPoint(tripId: tripId, fix: fix);
      if (!mounted) return;
      final pending = await _persistence.countPendingOutbox();
      final history = await _persistence.loadTripHistory(limit: 25);
      if (!mounted) return;
      state = state.copyWith(
        pendingOutboxCount: pending,
        tripHistory: history,
      );
    }).catchError((Object e) {
      if (mounted) {
        AppLogger.error('Failed persisting track point to SQLite', e);
      }
    });
  }

  void _handleStreamReadiness(LocationReadinessStatus eventReadiness) {
    if (!mounted) return;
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

  void _applyFixToMemoryState(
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

    final displayCoord = (nextAccurateFix ?? fix).formattedCoordinates;

    var updatedRecords = state.records;
    if (recordEntry && !isWeak) {
      final entry = TelemetryRecord(
        id: fix.timestamp.millisecondsSinceEpoch.toString(),
        timestamp: fix.timestamp,
        location: fix.formattedCoordinates,
        status: 'Pending',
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

  void _recordNetworkEventIfTripOpen(TripEventType eventType) {
    final tripId = state.activeTripId;
    if (tripId == null) return;
    if (!state.isTrackingActive && !state.isTrackingPaused) return;

    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final fix = state.displayFix;

    _enqueueDbWrite(() async {
      if (!mounted || state.activeTripId != tripId) return;
      await _persistence.appendTripEvent(
        tripId: tripId,
        ownerUserId: ownerId,
        eventType: eventType,
        fix: fix,
      );
      final pending = await _persistence.countPendingOutbox();
      final history = await _persistence.loadTripHistory(limit: 25);
      if (!mounted) return;
      state = state.copyWith(
        pendingOutboxCount: pending,
        tripHistory: history,
      );
    }).catchError((Object e) {
      AppLogger.error('Failed recording connectivity trip event', e);
    });
  }

  void setOffline({bool recordTripEvent = true}) {
    state = state.copyWith(networkStatus: NetworkStatus.offline);
    AppLogger.info('Telemetry state changed: Offline');
    if (recordTripEvent) {
      _recordNetworkEventIfTripOpen(TripEventType.networkLost);
    }
  }

  void setOnline({bool recordTripEvent = true}) async {
    if (state.networkStatus == NetworkStatus.online) return;

    state = state.copyWith(networkStatus: NetworkStatus.reconnecting);
    AppLogger.info('Telemetry state changed: Reconnecting');
    if (recordTripEvent) {
      _recordNetworkEventIfTripOpen(TripEventType.networkRestored);
    }

    await Future.delayed(const Duration(seconds: 1));
    if (!mounted) return;

    // Connectivity restoration must NEVER mark local outbox records as synced.
    state = state.copyWith(networkStatus: NetworkStatus.online);
    AppLogger.info(
      'Telemetry state changed: Online (local outbox records remain pending until server ACK)',
    );
  }

  /// Sync is handled in Batch 8 via per-record backend acknowledgements.
  /// Kept as an honest no-op refresher so existing dev panel callers compile safely.
  Future<void> simulateSync() async {
    await refreshPersistenceSummary();
    AppLogger.info(
      'Batch 8 backend sync not yet implemented; all SQLite outbox rows remain pending.',
    );
  }

  Future<void> addMockTelemetry() async {
    AppLogger.info(
      'Mock telemetry disabled in Batch 6; start a live trip to persist SQLite points.',
    );
  }
}

final telemetryControllerProvider =
    StateNotifierProvider<TelemetryController, TelemetryState>((ref) {
  return TelemetryController(ref);
});
