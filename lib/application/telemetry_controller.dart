import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/logging/app_logger.dart';
import '../domain/models/location_fix.dart';
import '../domain/models/place_label.dart';
import '../domain/models/sync_models.dart';
import '../domain/models/telemetry_record.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/repositories/tracking_persistence_repository.dart';
import '../domain/services/location_service.dart';
import '../domain/services/reverse_geocoding_service.dart';
import 'locale_controller.dart';
import 'providers.dart';
import 'sync_worker.dart';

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

  // Batch 7 reverse geocoding & offline gazetteer context
  final ResolvedPlaceLabel? currentPlaceLabel;
  final String? offlineAreaContext;
  final Map<String, ResolvedPlaceLabel> ephemeralEventLabels;

  // Batch 8 cloud sync worker status
  final bool isSyncing;
  final SyncRunStatus syncRunStatus;
  final DateTime? lastSyncedAtUtc;
  final String? lastSyncError;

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
    this.currentPlaceLabel,
    this.offlineAreaContext,
    this.ephemeralEventLabels = const {},
    this.isSyncing = false,
    this.syncRunStatus = SyncRunStatus.idle,
    this.lastSyncedAtUtc,
    this.lastSyncError,
  }) : lastUpdate = lastUpdate ?? DateTime.now();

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
    ResolvedPlaceLabel? currentPlaceLabel,
    bool clearCurrentPlaceLabel = false,
    String? offlineAreaContext,
    bool clearOfflineAreaContext = false,
    Map<String, ResolvedPlaceLabel>? ephemeralEventLabels,
    bool? isSyncing,
    SyncRunStatus? syncRunStatus,
    DateTime? lastSyncedAtUtc,
    String? lastSyncError,
    bool clearLastSyncError = false,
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
      currentPlaceLabel: clearCurrentPlaceLabel
          ? null
          : (currentPlaceLabel ?? this.currentPlaceLabel),
      offlineAreaContext: clearOfflineAreaContext
          ? null
          : (offlineAreaContext ?? this.offlineAreaContext),
      ephemeralEventLabels: ephemeralEventLabels ?? this.ephemeralEventLabels,
      isSyncing: isSyncing ?? this.isSyncing,
      syncRunStatus: syncRunStatus ?? this.syncRunStatus,
      lastSyncedAtUtc: lastSyncedAtUtc ?? this.lastSyncedAtUtc,
      lastSyncError:
          clearLastSyncError ? null : (lastSyncError ?? this.lastSyncError),
    );
  }
}

class TelemetryController extends StateNotifier<TelemetryState> {
  static const double _liveGeocodeMinDistanceMeters = 75.0;
  static const Duration _liveGeocodeCooldown = Duration(seconds: 30);
  static const double _fallbackSpeedMinDistanceMeters = 3.0;
  static const double _fallbackSpeedMaxMps = 55.0;
  static const Set<TripEventType> _keyGeocodeEventTypes = <TripEventType>{
    TripEventType.tripStarted,
    TripEventType.destinationChanged,
    TripEventType.routeDeviation,
    TripEventType.routeRecalculated,
    TripEventType.tripPaused,
    TripEventType.tripResumed,
    TripEventType.tripStopped,
    TripEventType.tripCompleted,
    TripEventType.sosActivated,
    TripEventType.networkLost,
    TripEventType.networkRestored,
  };

  final Ref _ref;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<LocationFix>? _locationSubscription;
  StreamSubscription<LocationReadinessStatus>? _readinessSubscription;
  LocationFix? _lastDistanceFix;
  LocationFix? _lastLiveGeocodedFix;
  DateTime? _lastLiveGeocodeAtUtc;
  String? _activeOwnerUserId;
  Future<void> _writeQueue = Future<void>.value();
  bool _hasCompletedInitialConnectivityCheck = false;
  bool _disposed = false;
  final Set<String> _inFlightEventGeocodes = <String>{};

  late final TrackingPersistenceRepository _persistence;
  late final ReverseGeocodingService _reverseGeocoding;
  late final SyncWorker _syncWorker;

  TelemetryController(this._ref, {TelemetryState? initialState})
      : super(initialState ?? TelemetryState()) {
    _persistence = _ref.read(trackingPersistenceRepositoryProvider);
    _reverseGeocoding = _ref.read(reverseGeocodingServiceProvider);
    _syncWorker = _ref.read(syncWorkerProvider);
    _init();
  }

  LocationService get _locationService => _ref.read(locationServiceProvider);

  Future<T> _enqueueDbWrite<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeQueue = _writeQueue.catchError((_) {}).then((_) async {
      if (_disposed) {
        if (!completer.isCompleted) {
          completer.completeError(StateError('TelemetryController disposed'));
        }
        return;
      }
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

        await _persistence.resetStaleUploadingOutbox();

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
        final restoredDisplayFix = restoredAccurateFix ?? restoredLatestFix;
        state = state.copyWith(
          activeTripId: restoredTripId,
          fixesRecordedCount: restoredPointCount,
          sessionDistanceMeters: restoredDistanceMeters,
          latestFix: restoredLatestFix,
          lastAccurateFix: restoredAccurateFix,
          currentLocation:
              restoredDisplayFix?.formattedCoordinates ?? state.currentLocation,
          pendingOutboxCount: pendingCount,
          tripHistory: history,
        );

        if (restoredDisplayFix != null) {
          unawaited(_maybeResolveLiveDisplayLabel(restoredDisplayFix));
        }
      });

      if (!mounted) return;
      if (state.networkStatus != NetworkStatus.offline &&
          state.pendingOutboxCount > 0) {
        unawaited(syncPendingRecords());
      }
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
    _disposed = true;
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
      unawaited(_maybeResolveLiveDisplayLabel(fix));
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

    final packageId =
        _ref.read(activeOfflinePackageResolverProvider)(state.displayFix);
    final initialFix = state.displayFix;

    late final TripRecord createdTrip;
    try {
      createdTrip = await _enqueueDbWrite(() async {
        final trip = await _persistence.createTripAndStartEvent(
          ownerUserId: ownerUserId,
          initialFix: initialFix,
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
          fix: initialFix,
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
    _scheduleLatestEventGeocode(createdTrip.tripId, TripEventType.tripStarted);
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
      _scheduleLatestEventGeocode(tripId, TripEventType.tripPaused);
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
      _scheduleLatestEventGeocode(tripId, TripEventType.tripResumed);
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
      await _geocodeLatestEventForTrip(tripId, TripEventType.tripStopped);
      if (mounted && state.networkStatus != NetworkStatus.offline) {
        unawaited(syncPendingRecords());
      }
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

  LocationFix _resolveEffectiveStreamFix(LocationFix fix) {
    if (fix.speedMetersPerSec != null) return fix;
    if (fix.accuracyMeters == null ||
        fix.accuracyMeters! > kWeakAccuracyThresholdMeters) {
      return fix;
    }

    final prev = _lastDistanceFix;
    if (prev == null) return fix;

    final deltaSeconds =
        fix.timestamp.difference(prev.timestamp).inMilliseconds / 1000.0;
    if (deltaSeconds < 1.0 || deltaSeconds > 30.0) {
      return fix;
    }

    final distanceMeters = calculateHaversineMeters(
      prev.latitude,
      prev.longitude,
      fix.latitude,
      fix.longitude,
    );
    if (distanceMeters < _fallbackSpeedMinDistanceMeters) {
      return fix;
    }

    final derivedMps = distanceMeters / deltaSeconds;
    if (derivedMps > _fallbackSpeedMaxMps) {
      return fix;
    }

    return fix.copyWith(speedMetersPerSec: derivedMps);
  }

  void _handleStreamFix(LocationFix rawFix) {
    if (!mounted) return;
    final tripId = state.activeTripId;
    if (state.trackingStatus != TrackingSessionStatus.active) {
      return;
    }

    final effectiveFix = _resolveEffectiveStreamFix(rawFix);
    _applyFixToMemoryState(
      effectiveFix,
      accumulateDistance: true,
      recordEntry: true,
    );
    unawaited(_maybeResolveLiveDisplayLabel(effectiveFix));

    if (tripId == null) return;
    _enqueueDbWrite(() async {
      if (!mounted ||
          state.trackingStatus != TrackingSessionStatus.active ||
          state.activeTripId != tripId) {
        return;
      }
      await _persistence.appendTrackPoint(tripId: tripId, fix: effectiveFix);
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
    final areaHint = _ref.read(offlineAreaContextResolverProvider)(
      nextAccurateFix ?? fix,
    );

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
      offlineAreaContext: areaHint,
      clearOfflineAreaContext: areaHint == null,
      lastUpdate: fix.timestamp,
      sessionDistanceMeters: updatedDistance,
      fixesRecordedCount:
          recordEntry ? state.fixesRecordedCount + 1 : state.fixesRecordedCount,
      records: updatedRecords,
    );
  }

  Future<void> _maybeResolveLiveDisplayLabel(LocationFix fix) async {
    if (!mounted) return;
    if (fix.isWeakSignal && state.lastAccurateFix != null) return;

    final nowUtc = DateTime.now().toUtc();
    final isFirstLookup = state.currentPlaceLabel == null;
    final upgradeOfflineWhenOnline = state.networkStatus == NetworkStatus.online &&
        state.currentPlaceLabel?.source == PlaceLabelSource.approvedDataset;

    if (!isFirstLookup && !upgradeOfflineWhenOnline && _lastLiveGeocodedFix != null) {
      final movedMeters = calculateHaversineMeters(
        _lastLiveGeocodedFix!.latitude,
        _lastLiveGeocodedFix!.longitude,
        fix.latitude,
        fix.longitude,
      );
      final elapsed = _lastLiveGeocodeAtUtc == null
          ? _liveGeocodeCooldown
          : nowUtc.difference(_lastLiveGeocodeAtUtc!);
      if (movedMeters < _liveGeocodeMinDistanceMeters ||
          elapsed < _liveGeocodeCooldown) {
        return;
      }
    }

    _lastLiveGeocodedFix = fix;
    _lastLiveGeocodeAtUtc = nowUtc;

    final preferUrdu = _readPreferUrdu();
    final label = await _reverseGeocoding.reverseGeocode(
      latitude: fix.latitude,
      longitude: fix.longitude,
      preferUrdu: preferUrdu,
    );
    if (!mounted) return;

    state = state.copyWith(currentPlaceLabel: label);
  }

  void _scheduleLatestEventGeocode(String tripId, TripEventType eventType) {
    unawaited(_geocodeLatestEventForTrip(tripId, eventType));
  }

  Future<void> _geocodeLatestEventForTrip(
    String tripId,
    TripEventType eventType,
  ) async {
    if (!mounted || !_keyGeocodeEventTypes.contains(eventType)) return;
    try {
      final details = await _enqueueDbWrite(() => _persistence.getTripDetails(tripId));
      if (!mounted || details == null) return;

      TripEventRecord? target;
      for (final evt in details.events.reversed) {
        if (evt.eventType == eventType &&
            evt.latitude != null &&
            evt.longitude != null) {
          target = evt;
          break;
        }
      }
      if (target == null) return;
      await _resolveAndApplyEventLabel(target);
    } catch (e) {
      AppLogger.error('Event reverse geocoding lookup failed', e);
    }
  }

  Future<void> resolveTripEventLabelsForDisplay(String tripId) async {
    if (!mounted) return;
    final summary =
        await _enqueueDbWrite(() => _persistence.getTripDetails(tripId));
    if (!mounted || summary == null) return;

    var resolvedCount = 0;
    for (final evt in summary.events) {
      final isConnectivityOfflineEvent =
          evt.eventType == TripEventType.networkLost ||
          evt.eventType == TripEventType.networkRestored;
      if (!isConnectivityOfflineEvent && resolvedCount >= 6) continue;
      if (!_keyGeocodeEventTypes.contains(evt.eventType)) continue;
      if (evt.latitude == null || evt.longitude == null) continue;
      if (evt.placeLabel != null &&
          evt.placeLabel!.isNotEmpty &&
          (evt.labelSource == PlaceLabelSource.permanentMapbox.dbValue ||
              isConnectivityOfflineEvent)) {
        continue;
      }
      if (!isConnectivityOfflineEvent &&
          evt.placeLabel != null &&
          evt.placeLabel!.isNotEmpty &&
          (!_reverseGeocoding.isPermanentStorageEnabled ||
              state.networkStatus == NetworkStatus.offline)) {
        continue;
      }
      if (!isConnectivityOfflineEvent &&
          state.ephemeralEventLabels.containsKey(evt.eventId) &&
          !_reverseGeocoding.isPermanentStorageEnabled) {
        continue;
      }

      await _resolveAndApplyEventLabel(evt);
      if (!isConnectivityOfflineEvent) {
        resolvedCount++;
      }
    }
  }

  Future<void> _resolveDeferredKeyEventsSweep() async {
    if (!mounted) return;
    try {
      final unresolved = await _enqueueDbWrite(
        () => _persistence.getUnresolvedKeyEvents(limit: 5),
      );
      for (final evt in unresolved) {
        if (!mounted) return;
        await _resolveAndApplyEventLabel(evt);
      }
    } catch (e) {
      AppLogger.error('Deferred key-event geocoding sweep failed', e);
    }
  }

  Future<void> _resolveAndApplyEventLabel(TripEventRecord event) async {
    if (!mounted || event.latitude == null || event.longitude == null) return;
    if (_inFlightEventGeocodes.contains(event.eventId)) return;

    _inFlightEventGeocodes.add(event.eventId);
    try {
      final bool offlineDatasetOnly =
          event.eventType == TripEventType.networkLost ||
          event.eventType == TripEventType.networkRestored;
      final resolved = await _reverseGeocoding.reverseGeocode(
        latitude: event.latitude!,
        longitude: event.longitude!,
        preferUrdu: _readPreferUrdu(),
        offlineDatasetOnly: offlineDatasetOnly,
      );
      if (!mounted || !resolved.isResolved) return;

      if (resolved.canPersistToDatabase) {
        await _enqueueDbWrite(() async {
          await _persistence.updateEventPlaceLabel(
            eventId: event.eventId,
            resolvedLabel: resolved,
          );
          final pending = await _persistence.countPendingOutbox();
          final history = await _persistence.loadTripHistory(limit: 25);
          if (!mounted) return;
          state = state.copyWith(
            pendingOutboxCount: pending,
            tripHistory: history,
          );
        });
      } else {
        // Temporary online Mapbox lookup: strictly RAM-only display, never SQLite.
        final updatedEphemeral = Map<String, ResolvedPlaceLabel>.from(
          state.ephemeralEventLabels,
        );
        updatedEphemeral[event.eventId] = resolved;
        state = state.copyWith(
          ephemeralEventLabels:
              Map<String, ResolvedPlaceLabel>.unmodifiable(updatedEphemeral),
        );
      }
    } finally {
      _inFlightEventGeocodes.remove(event.eventId);
    }
  }

  bool _readPreferUrdu() {
    if (!_ref.exists(localeProvider)) return false;
    try {
      return _ref.read(localeProvider);
    } catch (_) {
      return false;
    }
  }

  static TrackingSessionStatus deriveStatusFromReadiness(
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

  TrackingSessionStatus _deriveStatusFromReadiness(
    LocationReadinessStatus readiness, {
    TrackingSessionStatus fallbackOnReady = TrackingSessionStatus.idle,
  }) {
    return deriveStatusFromReadiness(
      readiness,
      fallbackOnReady: fallbackOnReady,
    );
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
      final created = await _persistence.appendTripEvent(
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
      if (created.latitude != null && created.longitude != null) {
        unawaited(_resolveAndApplyEventLabel(created));
      }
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

    // Connectivity restoration must NEVER mark local outbox records as synced:
    // keep them pending until authenticated backend returns per-UUID ACK.
    state = state.copyWith(networkStatus: NetworkStatus.online);
    AppLogger.info(
      'Telemetry state changed: Online (checking deferred sync & geocoding)',
    );

    if (state.displayFix != null) {
      unawaited(_maybeResolveLiveDisplayLabel(state.displayFix!));
    }
    if (_reverseGeocoding.isPermanentStorageEnabled) {
      await _resolveDeferredKeyEventsSweep();
    }
    if (mounted && state.pendingOutboxCount > 0) {
      unawaited(syncPendingRecords());
    }
  }

  Future<SyncRunSummary> syncNow() {
    return syncPendingRecords(forceRetry: true);
  }

  Future<SyncRunSummary> syncPendingRecords({bool forceRetry = false}) async {
    if (state.networkStatus == NetworkStatus.offline) {
      final snapshot = await _enqueueDbWrite(() async {
        final pending = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        return (pending: pending, history: history);
      });
      if (mounted) {
        state = state.copyWith(
          pendingOutboxCount: snapshot.pending,
          tripHistory: snapshot.history,
          syncRunStatus: SyncRunStatus.deferredOffline,
        );
      }
      return SyncRunSummary(
        status: SyncRunStatus.deferredOffline,
        syncedCount: 0,
        retryCount: 0,
        pendingRemaining: snapshot.pending,
        completedAtUtc: DateTime.now().toUtc(),
      );
    }

    state = state.copyWith(
      isSyncing: true,
      syncRunStatus: SyncRunStatus.syncing,
      networkStatus: NetworkStatus.syncing,
      clearLastSyncError: true,
    );

    late final SyncRunSummary summary;
    ({int pending, List<TripHistorySummary> history})? postSyncSnapshot;
    try {
      summary = await _syncWorker.runSync(forceRetry: forceRetry);
    } finally {
      if (!_disposed && mounted) {
        try {
          postSyncSnapshot = await _enqueueDbWrite(() async {
            final pending = await _persistence.countPendingOutbox();
            final history = await _persistence.loadTripHistory(limit: 25);
            return (pending: pending, history: history);
          });
        } catch (e) {
          AppLogger.error('Failed reloading post-sync SQLite state', e);
        }
      }
    }

    if (!mounted) return summary;

    final connectivityNow =
        await _ref.read(connectivityServiceProvider).checkConnectivity();
    final stillOnline = connectivityNow.isNotEmpty &&
        !connectivityNow.contains(ConnectivityResult.none);

    if (!mounted) return summary;
    final actualPending =
        postSyncSnapshot?.pending ?? summary.pendingRemaining;
    final updatedHistory = postSyncSnapshot?.history ?? state.tripHistory;
    final resolvedSyncStatus =
        (actualPending > 0 && summary.status == SyncRunStatus.synced)
            ? SyncRunStatus.retryScheduled
            : summary.status;

    state = state.copyWith(
      isSyncing: false,
      syncRunStatus: resolvedSyncStatus,
      networkStatus: stillOnline ? NetworkStatus.online : NetworkStatus.offline,
      pendingOutboxCount: actualPending,
      tripHistory: updatedHistory,
      isHistoryLoading: false,
      lastSyncedAtUtc: (summary.syncedCount > 0 ||
              resolvedSyncStatus == SyncRunStatus.synced)
          ? summary.completedAtUtc
          : state.lastSyncedAtUtc,
      lastSyncError: summary.lastError,
      clearLastSyncError: summary.lastError == null,
    );
    return SyncRunSummary(
      status: resolvedSyncStatus,
      syncedCount: summary.syncedCount,
      retryCount: summary.retryCount,
      pendingRemaining: actualPending,
      lastError: summary.lastError,
      completedAtUtc: summary.completedAtUtc,
    );
  }

  Future<void> addMockTelemetry() async {
    AppLogger.info(
      'Mock telemetry disabled; start a live trip to persist SQLite points.',
    );
  }
}

final telemetryControllerProvider =
    StateNotifierProvider<TelemetryController, TelemetryState>((ref) {
  return TelemetryController(ref);
});
