import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/logging/app_logger.dart';
import '../domain/models/emergency_status.dart';
import '../domain/models/location_fix.dart';
import '../domain/models/place_label.dart';
import '../domain/models/routing_models.dart';
import '../domain/models/sync_models.dart';
import '../domain/models/telemetry_record.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/repositories/tracking_persistence_repository.dart';
import '../domain/services/auto_trip_retention_policy.dart';
import '../domain/services/destination_search_service.dart';
import '../domain/services/location_service.dart';
import '../domain/services/movement_dwell_detector.dart';
import '../domain/services/reverse_geocoding_service.dart';
import '../domain/services/route_calculation_service.dart';
import '../domain/services/route_deviation_detector.dart';
import 'emergency_controller.dart';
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

  // Batch 9 & 10 destination search, routing, deviation & arrival
  final SelectedDestination? selectedDestination;
  final CalculatedRouteResult? activeRoute;
  final int currentRouteVersion;
  final bool isCalculatingRoute;
  final bool isOffRoute;
  final String? routeNoticeKey;
  final bool isNearDestination;
  final double? remainingRouteDistanceMeters;
  final double? remainingRouteDurationSeconds;
  final List<DestinationSuggestion> searchSuggestions;
  final bool isSearchingDestination;
  final TravelMode travelMode;
  final bool isGpsSignalLost;
  final bool isActiveTripAuto;
  final bool isActiveTripSosLocked;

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
    this.selectedDestination,
    this.activeRoute,
    this.currentRouteVersion = 0,
    this.isCalculatingRoute = false,
    this.isOffRoute = false,
    this.routeNoticeKey,
    this.isNearDestination = false,
    this.remainingRouteDistanceMeters,
    this.remainingRouteDurationSeconds,
    this.searchSuggestions = const [],
    this.isSearchingDestination = false,
    this.travelMode = TravelMode.autoArrow,
    this.isGpsSignalLost = false,
    this.isActiveTripAuto = false,
    this.isActiveTripSosLocked = false,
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
    SelectedDestination? selectedDestination,
    bool clearSelectedDestination = false,
    CalculatedRouteResult? activeRoute,
    bool clearActiveRoute = false,
    int? currentRouteVersion,
    bool? isCalculatingRoute,
    bool? isOffRoute,
    String? routeNoticeKey,
    bool clearRouteNoticeKey = false,
    bool? isNearDestination,
    double? remainingRouteDistanceMeters,
    double? remainingRouteDurationSeconds,
    bool clearRemainingMetrics = false,
    List<DestinationSuggestion>? searchSuggestions,
    bool? isSearchingDestination,
    TravelMode? travelMode,
    bool? isGpsSignalLost,
    bool? isActiveTripAuto,
    bool? isActiveTripSosLocked,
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
      selectedDestination: clearSelectedDestination
          ? null
          : (selectedDestination ?? this.selectedDestination),
      activeRoute: clearActiveRoute ? null : (activeRoute ?? this.activeRoute),
      currentRouteVersion: currentRouteVersion ?? this.currentRouteVersion,
      isCalculatingRoute: isCalculatingRoute ?? this.isCalculatingRoute,
      isOffRoute: isOffRoute ?? this.isOffRoute,
      routeNoticeKey: clearRouteNoticeKey
          ? null
          : (routeNoticeKey ?? this.routeNoticeKey),
      isNearDestination: isNearDestination ?? this.isNearDestination,
      remainingRouteDistanceMeters: clearRemainingMetrics
          ? null
          : (remainingRouteDistanceMeters ?? this.remainingRouteDistanceMeters),
      remainingRouteDurationSeconds: clearRemainingMetrics
          ? null
          : (remainingRouteDurationSeconds ??
              this.remainingRouteDurationSeconds),
      searchSuggestions: searchSuggestions ?? this.searchSuggestions,
      isSearchingDestination:
          isSearchingDestination ?? this.isSearchingDestination,
      travelMode: travelMode ?? this.travelMode,
      isGpsSignalLost: isGpsSignalLost ?? this.isGpsSignalLost,
      isActiveTripAuto: isActiveTripAuto ?? this.isActiveTripAuto,
      isActiveTripSosLocked:
          isActiveTripSosLocked ?? this.isActiveTripSosLocked,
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
    TripEventType.gpsLost,
    TripEventType.gpsRestored,
    TripEventType.movementStopped,
    TripEventType.movementResumed,
  };

  final Ref _ref;
  final Duration _gpsLossTimeout;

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
  final RouteDeviationDetector _deviationTracker = RouteDeviationDetector();
  final MovementDwellDetector _movementDwellDetector = MovementDwellDetector();
  Timer? _searchDebounceTimer;
  Timer? _gpsWatchdogTimer;
  bool _gpsOutageRecorded = false;
  bool _isHandlingReroute = false;
  final Completer<void> _persistenceReadyCompleter = Completer<void>();
  Future<void> _sosTransitionQueue = Future<void>.value();
  final Set<String> _recordedSosActivatedIds = <String>{};
  final Set<String> _recordedSosResolvedIds = <String>{};
  String? _lastSosTripId;
  DateTime? _lastLiveSyncAtUtc;

  late final TrackingPersistenceRepository _persistence;
  late final ReverseGeocodingService _reverseGeocoding;
  late final SyncWorker _syncWorker;
  late final DestinationSearchService _destinationSearch;
  late final RouteCalculationService _routeCalculator;

  TelemetryController(
    this._ref, {
    TelemetryState? initialState,
    Duration gpsLossTimeout = const Duration(seconds: 10),
  })  : _gpsLossTimeout = gpsLossTimeout,
        super(initialState ?? TelemetryState()) {
    _persistence = _ref.read(trackingPersistenceRepositoryProvider);
    _reverseGeocoding = _ref.read(reverseGeocodingServiceProvider);
    _syncWorker = _ref.read(syncWorkerProvider);
    _destinationSearch = _ref.read(destinationSearchServiceProvider);
    _routeCalculator = _ref.read(routeCalculationServiceProvider);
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

  static const String _travelModePrefsKey = 'rahbar_travel_mode';

  Future<void> _init() async {
    unawaited(_loadSavedTravelMode());
    _initConnectivity();
    _initLocationStreams();
    _initEmergencyHook();
    await refreshLocationReadiness();
    await _reconcileAndRestorePersistence();
  }

  Future<void> _loadSavedTravelMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedKey = prefs.getString(_travelModePrefsKey);
      if (savedKey != null && mounted) {
        final mode = TravelMode.fromKey(savedKey);
        if (state.travelMode != mode) {
          state = state.copyWith(travelMode: mode);
        }
      }
    } catch (_) {
      // Safe fallback when SharedPreferences is unmocked in isolated unit tests.
    }
  }

  Future<void> setTravelMode(TravelMode mode) async {
    if (state.travelMode == mode) return;
    state = state.copyWith(travelMode: mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_travelModePrefsKey, mode.key);
    } catch (_) {}
  }

  void _initEmergencyHook() {
    try {
      bool isSosActiveStatus(EmergencyStatus? status) =>
          status == EmergencyStatus.emergencyActivated ||
          status == EmergencyStatus.sending ||
          status == EmergencyStatus.sent ||
          status == EmergencyStatus.offlinePending;

      final initialEmergency = _ref.read(emergencyControllerProvider).activeEmergency;
      if (initialEmergency != null && isSosActiveStatus(initialEmergency.status)) {
        unawaited(
          recordSosActivationEvent(emergencyId: initialEmergency.emergencyId),
        );
      }

      _ref.listen<EmergencyState>(emergencyControllerProvider, (prev, next) {
        final active = next.activeEmergency;
        if (active == null) return;
        final status = active.status;
        final prevStatus = prev?.activeEmergency?.status;
        final isActivatedNow = isSosActiveStatus(status);
        final wasInactive = prevStatus == null ||
            prevStatus == EmergencyStatus.idle ||
            prevStatus == EmergencyStatus.triggerDetected ||
            prevStatus == EmergencyStatus.awaitingConfirmation;
        if (isActivatedNow && wasInactive) {
          unawaited(recordSosActivationEvent(emergencyId: active.emergencyId));
        } else if (status == EmergencyStatus.resolved &&
            prevStatus != EmergencyStatus.resolved) {
          unawaited(recordSosResolvedEvent(emergencyId: active.emergencyId));
        }
      });
    } catch (_) {
      // Safe fallback in isolated test scopes.
    }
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
        SelectedDestination? restoredDestination;
        CalculatedRouteResult? restoredRoute;
        int restoredRouteVersion = 0;
        bool restoredIsAutoTrip = false;
        bool restoredIsSosLocked = false;

        if (readiness.isServiceRunning) {
          final openTrip = await _persistence.getOpenTrip();
          if (openTrip != null) {
            restoredTripId = openTrip.tripId;
            restoredOwnerId = openTrip.ownerUserId;
            restoredRouteVersion = openTrip.currentRouteVersion;
            restoredIsAutoTrip = openTrip.isAutoTrip;
            restoredIsSosLocked = openTrip.isSosLocked;
            if (openTrip.destinationLat != null &&
                openTrip.destinationLng != null) {
              final label = openTrip.destinationLabel?.trim();
              restoredDestination = SelectedDestination(
                name: (label != null && label.isNotEmpty)
                    ? label
                    : 'Destination',
                displayLabel: (label != null && label.isNotEmpty)
                    ? label
                    : 'Destination',
                latitude: openTrip.destinationLat!,
                longitude: openTrip.destinationLng!,
              );
              final tripDetails =
                  await _persistence.getTripDetails(openTrip.tripId);
              final latestRoute =
                  (tripDetails != null && tripDetails.routes.isNotEmpty)
                      ? tripDetails.routes.last
                      : null;
              if (latestRoute != null) {
                final coords = CalculatedRouteResult.decodeGeometryCoordinates(
                  latestRoute.geometryJson,
                );
                if (coords.length >= 2) {
                  restoredRoute = CalculatedRouteResult(
                    coordinates: coords,
                    geometryJson: latestRoute.geometryJson,
                    distanceMeters: latestRoute.distanceMeters,
                    durationSeconds: latestRoute.durationSeconds,
                    routerOrigin: latestRoute.routerOrigin,
                  );
                }
              }
            }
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

        try {
          await _persistence.pruneExpiredAutoTrips(
            const AutoTripRetentionPolicy(),
            DateTime.now(),
          );
        } catch (_) {
          // Safe fallback in isolated tests where prune mock isn't stubbed.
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
          isActiveTripAuto: restoredIsAutoTrip,
          isActiveTripSosLocked: restoredIsSosLocked,
          selectedDestination: restoredDestination ?? state.selectedDestination,
          activeRoute: restoredRoute ?? state.activeRoute,
          currentRouteVersion: restoredRouteVersion > 0
              ? restoredRouteVersion
              : state.currentRouteVersion,
          remainingRouteDistanceMeters:
              restoredRoute?.distanceMeters ?? state.remainingRouteDistanceMeters,
          remainingRouteDurationSeconds:
              restoredRoute?.durationSeconds ??
                  state.remainingRouteDurationSeconds,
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
    } finally {
      if (!_persistenceReadyCompleter.isCompleted) {
        _persistenceReadyCompleter.complete();
      }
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
    if (!_persistenceReadyCompleter.isCompleted) {
      _persistenceReadyCompleter.complete();
    }
    _searchDebounceTimer?.cancel();
    _gpsWatchdogTimer?.cancel();
    _connectivitySubscription?.cancel();
    _locationSubscription?.cancel();
    _readinessSubscription?.cancel();
    super.dispose();
  }

  void _startOrResetGpsWatchdog(String tripId) {
    _gpsWatchdogTimer?.cancel();
    if (_disposed) return;
    _gpsWatchdogTimer = Timer(_gpsLossTimeout, () {
      unawaited(_onGpsWatchdogExpired(tripId));
    });
  }

  void _cancelGpsWatchdog() {
    _gpsWatchdogTimer?.cancel();
    _gpsWatchdogTimer = null;
  }

  Future<void> _onGpsWatchdogExpired(String expectedTripId) async {
    if (!mounted ||
        _disposed ||
        state.trackingStatus != TrackingSessionStatus.active ||
        state.activeTripId != expectedTripId ||
        _gpsOutageRecorded) {
      return;
    }
    _gpsOutageRecorded = true;
    state = state.copyWith(isGpsSignalLost: true);
    AppLogger.warning('GPS signal lost during active trip; attempting recovery.');

    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final lastKnownFix = state.displayFix;
    try {
      final created = await _enqueueDbWrite(() async {
        if (!mounted ||
            state.activeTripId != expectedTripId ||
            state.trackingStatus != TrackingSessionStatus.active) {
          return null;
        }
        final evt = await _persistence.appendTripEvent(
          tripId: expectedTripId,
          ownerUserId: ownerId,
          eventType: TripEventType.gpsLost,
          fix: lastKnownFix,
        );
        final pending = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        if (mounted) {
          state = state.copyWith(
            pendingOutboxCount: pending,
            tripHistory: history,
          );
        }
        return evt;
      });
      if (created != null &&
          created.latitude != null &&
          created.longitude != null) {
        unawaited(_resolveAndApplyEventLabel(created));
      }
    } catch (e) {
      AppLogger.error('Failed recording gps_lost event', e);
    }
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

    return _startTripSession(
      readiness: readiness,
      isAutoTrip: false,
    );
  }

  /// Starts a silent passive auto-trip with zero Mapbox routing/directions API
  /// calls. Safely no-ops if a manual or auto-trip is already active.
  Future<bool> startSilentAutoTrip() async {
    if (state.activeTripId != null ||
        state.isTrackingActive ||
        state.isTrackingPaused) {
      return false;
    }

    final readiness = await _locationService.checkReadiness();
    if (!mounted) return false;
    if (!readiness.hasAnyPermission ||
        readiness.isApproximateOnly ||
        !readiness.isLocationEnabled) {
      return false;
    }

    return _startTripSession(
      readiness: readiness,
      isAutoTrip: true,
    );
  }

  /// Completes the active trip ONLY if it is an auto-trip that is not
  /// SOS-locked. Never terminates manual trips or SOS-locked emergencies.
  Future<bool> endActiveAutoTrip() async {
    if (state.activeTripId == null ||
        !state.isActiveTripAuto ||
        state.isActiveTripSosLocked) {
      return false;
    }
    return completeTrip();
  }

  Future<void> markActiveTripSosLocked() async {
    final tripId = state.activeTripId;
    if (tripId == null) return;
    state = state.copyWith(isActiveTripSosLocked: true);
    try {
      await _enqueueDbWrite(() => _persistence.markTripSosLocked(tripId));
    } catch (e) {
      AppLogger.error('Failed marking active trip SOS-locked', e);
    }
  }

  Future<List<String>> pruneExpiredAutoTrips([
    AutoTripRetentionPolicy policy = const AutoTripRetentionPolicy(),
    DateTime? nowLocal,
  ]) async {
    try {
      final deleted = await _enqueueDbWrite(
        () => _persistence.pruneExpiredAutoTrips(
          policy,
          nowLocal ?? DateTime.now(),
        ),
      );
      if (deleted.isNotEmpty && mounted) {
        await refreshPersistenceSummary();
      }
      return deleted;
    } catch (e) {
      AppLogger.error('Failed pruning expired auto-trips', e);
      return const <String>[];
    }
  }

  Future<bool> _startTripSession({
    required LocationReadinessStatus readiness,
    required bool isAutoTrip,
  }) async {
    final ownerUserId = await _resolveOwnerUserId();
    if (!mounted) return false;

    final packageId =
        _ref.read(activeOfflinePackageResolverProvider)(state.displayFix);
    final initialFix = state.displayFix;
    final preDest = isAutoTrip ? null : state.selectedDestination;
    final preRoute = isAutoTrip ? null : state.activeRoute;
    _deviationTracker.reset();
    _movementDwellDetector.reset();

    late final TripRecord createdTrip;
    try {
      createdTrip = await _enqueueDbWrite(() async {
        final trip = await _persistence.createTripAndStartEvent(
          ownerUserId: ownerUserId,
          initialFix: initialFix,
          offlinePackageId: packageId,
          destinationLat: preDest?.latitude,
          destinationLng: preDest?.longitude,
          destinationLabel: preDest?.displayLabel,
          isAutoTrip: isAutoTrip,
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
      isOffRoute: false,
      isNearDestination: false,
      isActiveTripAuto: isAutoTrip,
      isActiveTripSosLocked: false,
      clearSelectedDestination: isAutoTrip,
      clearActiveRoute: isAutoTrip,
      clearRemainingMetrics: isAutoTrip,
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
        isActiveTripAuto: false,
        isActiveTripSosLocked: false,
        trackingStatus: _deriveStatusFromReadiness(
          refreshed,
          fallbackOnReady: TrackingSessionStatus.error,
        ),
      );
      await refreshPersistenceSummary();
      return false;
    }

    if (preDest != null && preRoute != null && preRoute.coordinates.isNotEmpty) {
      final originPt = preRoute.coordinates.first;
      final inserted = await _enqueueDbWrite(() {
        return _persistence.appendRouteSnapshotAndEvent(
          tripId: createdTrip.tripId,
          ownerUserId: ownerUserId,
          eventType: TripEventType.destinationChanged,
          originLat: initialFix?.latitude ?? originPt.latitude,
          originLng: initialFix?.longitude ?? originPt.longitude,
          destinationLat: preDest.latitude,
          destinationLng: preDest.longitude,
          destinationLabel: preDest.displayLabel,
          geometryJson: preRoute.geometryJson,
          distanceMeters: preRoute.distanceMeters,
          durationSeconds: preRoute.durationSeconds,
          routerOrigin: preRoute.routerOrigin,
          fix: initialFix,
          oldValue: 'none',
          newValue: preDest.displayLabel,
        );
      });
      if (mounted) {
        state = state.copyWith(currentRouteVersion: inserted.versionNo);
      }
    }

    await refreshPersistenceSummary();
    _gpsOutageRecorded = false;
    _startOrResetGpsWatchdog(createdTrip.tripId);
    _scheduleLatestEventGeocode(createdTrip.tripId, TripEventType.tripStarted);
    if (mounted && state.networkStatus == NetworkStatus.online) {
      _lastLiveSyncAtUtc = DateTime.now().toUtc();
      unawaited(syncPendingRecords());
    }
    AppLogger.info(
      isAutoTrip
          ? 'Silent auto-trip tracking started.'
          : 'Live GPS tracking service started.',
    );
    return true;
  }

  Future<bool> pauseTracking() async {
    if (state.trackingStatus != TrackingSessionStatus.active) {
      return false;
    }

    final paused = await _locationService.pauseTrackingService();
    if (!mounted) return false;
    if (!paused) return false;

    _cancelGpsWatchdog();
    _gpsOutageRecorded = false;
    _movementDwellDetector.reset();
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
      if (mounted && state.networkStatus == NetworkStatus.online) {
        _lastLiveSyncAtUtc = DateTime.now().toUtc();
        unawaited(syncPendingRecords());
      }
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
      _gpsOutageRecorded = false;
      state = state.copyWith(isGpsSignalLost: false);
      _startOrResetGpsWatchdog(tripId);
      _scheduleLatestEventGeocode(tripId, TripEventType.tripResumed);
      if (mounted && state.networkStatus == NetworkStatus.online) {
        _lastLiveSyncAtUtc = DateTime.now().toUtc();
        unawaited(syncPendingRecords());
      }
    }

    AppLogger.info('Live GPS tracking resumed.');
    return true;
  }

  Future<bool> stopTracking() async {
    return _finishTripWithStatus(
      nextStatus: TripStatus.stopped,
      eventType: TripEventType.tripStopped,
    );
  }

  Future<bool> completeTrip() async {
    return _finishTripWithStatus(
      nextStatus: TripStatus.completed,
      eventType: TripEventType.tripCompleted,
    );
  }

  Future<bool> _finishTripWithStatus({
    required TripStatus nextStatus,
    required TripEventType eventType,
  }) async {
    final tripId = state.activeTripId;
    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final finalFix = state.displayFix;

    await _locationService.stopTrackingService();
    if (!mounted) return false;

    _lastDistanceFix = null;
    _activeOwnerUserId = null;
    _cancelGpsWatchdog();
    _gpsOutageRecorded = false;
    _deviationTracker.reset();
    _movementDwellDetector.reset();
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
      clearSelectedDestination: true,
      clearActiveRoute: true,
      currentRouteVersion: 0,
      isOffRoute: false,
      isGpsSignalLost: false,
      isNearDestination: false,
      isActiveTripAuto: false,
      isActiveTripSosLocked: false,
      clearRouteNoticeKey: true,
      clearRemainingMetrics: true,
      searchSuggestions: const [],
    );

    if (tripId != null) {
      await _enqueueDbWrite(() async {
        await _persistence.transitionTripStatusAndEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          nextStatus: nextStatus,
          eventType: eventType,
          fix: finalFix,
        );
      });
      await refreshPersistenceSummary();
      await _geocodeLatestEventForTrip(tripId, eventType);
      if (mounted && state.networkStatus != NetworkStatus.offline) {
        unawaited(syncPendingRecords());
      }
    }

    AppLogger.info(
      nextStatus == TripStatus.completed
          ? 'Trip completed cleanly.'
          : 'Live GPS tracking stopped.',
    );
    return true;
  }

  void searchDestinations(String query) {
    _searchDebounceTimer?.cancel();
    final trimmed = query.trim();
    if (trimmed.length < 2) {
      state = state.copyWith(
        searchSuggestions: const [],
        isSearchingDestination: false,
      );
      return;
    }

    state = state.copyWith(isSearchingDestination: true);
    _searchDebounceTimer = Timer(const Duration(milliseconds: 350), () async {
      final fix = state.displayFix;
      final results = await _destinationSearch.suggest(
        query: trimmed,
        proximityLat: fix?.latitude,
        proximityLng: fix?.longitude,
        limit: 6,
      );
      if (!mounted) return;
      state = state.copyWith(
        searchSuggestions: results,
        isSearchingDestination: false,
      );
    });
  }

  void clearSearchSuggestions() {
    _searchDebounceTimer?.cancel();
    _destinationSearch.resetSession();
    state = state.copyWith(
      searchSuggestions: const [],
      isSearchingDestination: false,
    );
  }

  Future<bool> selectDestinationSuggestion(
    DestinationSuggestion suggestion,
  ) async {
    state = state.copyWith(
      searchSuggestions: const [],
      isSearchingDestination: false,
    );
    final selected = await _destinationSearch.retrieve(suggestion);
    if (!mounted) return false;
    if (selected == null) {
      state = state.copyWith(routeNoticeKey: 'destination_lookup_failed');
      return false;
    }
    await setOrChangeDestination(selected);
    return true;
  }

  Future<SelectedDestination> selectDestinationByCoordinates(
    double lat,
    double lng,
  ) async {
    _searchDebounceTimer?.cancel();
    _destinationSearch.resetSession();
    final isOffline = state.networkStatus == NetworkStatus.offline;
    state = state.copyWith(
      searchSuggestions: const [],
      isSearchingDestination: false,
      isCalculatingRoute: true,
      clearRouteNoticeKey: true,
    );

    final resolved = await _reverseGeocoding.reverseGeocode(
      latitude: lat,
      longitude: lng,
      preferUrdu: _readPreferUrdu(),
      offlineDatasetOnly: isOffline,
    );

    final fallbackLabel =
        'Pinned location (${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)})';
    final resolvedText = resolved.displayLabel?.trim();
    final hasReadableLabel =
        resolved.isResolved && resolvedText != null && resolvedText.isNotEmpty;
    final destination = SelectedDestination(
      name: hasReadableLabel ? resolvedText : 'Pinned location',
      displayLabel: hasReadableLabel ? resolvedText : fallbackLabel,
      latitude: lat,
      longitude: lng,
      isOfflineResult:
          isOffline || resolved.source == PlaceLabelSource.approvedDataset,
    );

    if (!mounted) return destination;
    await setOrChangeDestination(destination);
    return destination;
  }

  Future<void> setOrChangeDestination(SelectedDestination? destination) async {
    _deviationTracker.reset();
    final tripId = state.activeTripId;
    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final previousDestination = state.selectedDestination;

    if (destination == null) {
      state = state.copyWith(
        clearSelectedDestination: true,
        clearActiveRoute: true,
        isOffRoute: false,
        isNearDestination: false,
        isCalculatingRoute: false,
        clearRouteNoticeKey: true,
        clearRemainingMetrics: true,
      );
      if (tripId != null) {
        await _enqueueDbWrite(() async {
          await _persistence.clearTripDestination(
            tripId: tripId,
            ownerUserId: ownerId,
            fix: state.displayFix,
            oldValue: previousDestination?.displayLabel,
          );
        });
        await refreshPersistenceSummary();
        await _geocodeLatestEventForTrip(
          tripId,
          TripEventType.destinationChanged,
        );
        if (mounted && state.networkStatus != NetworkStatus.offline) {
          unawaited(syncPendingRecords());
        }
      }
      return;
    }

    state = state.copyWith(
      selectedDestination: destination,
      isCalculatingRoute: true,
      isOffRoute: false,
      isNearDestination: false,
      clearRouteNoticeKey: true,
      searchSuggestions: const [],
    );

    LocationFix? originFix = state.displayFix;
    originFix ??= await _locationService.getSingleFix();
    if (!mounted) return;

    CalculatedRouteResult? route;
    if (originFix != null) {
      final packageId =
          _ref.read(activeOfflinePackageResolverProvider)(originFix);
      route = await _routeCalculator.calculateRoute(
        originLat: originFix.latitude,
        originLng: originFix.longitude,
        destLat: destination.latitude,
        destLng: destination.longitude,
        offlinePackageId: packageId,
      );
      if (!mounted) return;
    }

    if (route != null) {
      final calculated = route;
      state = state.copyWith(
        selectedDestination: destination,
        activeRoute: calculated,
        isCalculatingRoute: false,
        remainingRouteDistanceMeters: calculated.distanceMeters,
        remainingRouteDurationSeconds: calculated.durationSeconds,
        clearRouteNoticeKey: true,
      );

      if (tripId != null) {
        final originLat = originFix?.latitude ?? calculated.coordinates.first.latitude;
        final originLng = originFix?.longitude ?? calculated.coordinates.first.longitude;
        final inserted = await _enqueueDbWrite(() {
          return _persistence.appendRouteSnapshotAndEvent(
            tripId: tripId,
            ownerUserId: ownerId,
            eventType: TripEventType.destinationChanged,
            originLat: originLat,
            originLng: originLng,
            destinationLat: destination.latitude,
            destinationLng: destination.longitude,
            destinationLabel: destination.displayLabel,
            geometryJson: calculated.geometryJson,
            distanceMeters: calculated.distanceMeters,
            durationSeconds: calculated.durationSeconds,
            routerOrigin: calculated.routerOrigin,
            fix: originFix,
            oldValue: previousDestination?.displayLabel ?? 'none',
            newValue: destination.displayLabel,
          );
        });
        if (!mounted) return;
        state = state.copyWith(currentRouteVersion: inserted.versionNo);
        await refreshPersistenceSummary();
        await _geocodeLatestEventForTrip(
          tripId,
          TripEventType.destinationChanged,
        );
        if (mounted && state.networkStatus != NetworkStatus.offline) {
          unawaited(syncPendingRecords());
        }
      }
      return;
    }

    // Route unavailable (e.g. offline without routing coverage): never block tracking!
    state = state.copyWith(
      selectedDestination: destination,
      clearActiveRoute: true,
      isCalculatingRoute: false,
      clearRemainingMetrics: true,
      routeNoticeKey: 'route_unavailable_offline',
    );
    if (tripId != null) {
      await _enqueueDbWrite(() async {
        await _persistence.appendTripEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          eventType: TripEventType.destinationChanged,
          fix: originFix,
          oldValue: previousDestination?.displayLabel ?? 'none',
          newValue: destination.displayLabel,
          routeVersionBefore: state.currentRouteVersion > 0
              ? state.currentRouteVersion
              : null,
          routeVersionAfter: state.currentRouteVersion > 0
              ? state.currentRouteVersion
              : null,
        );
      });
      await refreshPersistenceSummary();
      await _geocodeLatestEventForTrip(
        tripId,
        TripEventType.destinationChanged,
      );
    }
  }

  Future<void> _enqueueSosTransition(Future<void> Function() action) {
    final next = _sosTransitionQueue.catchError((_) {}).then((_) async {
      if (_disposed || !mounted) return;
      await action();
    });
    _sosTransitionQueue = next;
    return next;
  }

  Future<String?> _ensureActiveTripForSos(LocationFix? initialFix) async {
    if (!_persistenceReadyCompleter.isCompleted) {
      try {
        await _persistenceReadyCompleter.future.timeout(
          const Duration(seconds: 3),
        );
      } catch (_) {}
    }
    if (!mounted || _disposed) return null;

    final existingTripId = state.activeTripId;
    if (existingTripId != null &&
        (state.isTrackingActive || state.isTrackingPaused)) {
      return existingTripId;
    }

    final started = await startTracking();
    if (!mounted || _disposed) return null;
    if (started && state.activeTripId != null) {
      return state.activeTripId;
    }

    final ownerUserId = await _resolveOwnerUserId();
    if (!mounted || _disposed) return null;

    final effectiveFix = initialFix ?? state.displayFix;
    final packageId =
        _ref.read(activeOfflinePackageResolverProvider)(effectiveFix);

    final createdTrip = await _enqueueDbWrite(() async {
      final trip = await _persistence.createTripAndStartEvent(
        ownerUserId: ownerUserId,
        initialFix: effectiveFix,
        offlinePackageId: packageId,
        destinationLat: state.selectedDestination?.latitude,
        destinationLng: state.selectedDestination?.longitude,
        destinationLabel: state.selectedDestination?.displayLabel,
        isAutoTrip: false,
      );
      await _persistence.markTripSosLocked(trip.tripId);
      return trip;
    });
    if (!mounted || _disposed) return null;

    _activeOwnerUserId = ownerUserId;
    state = state.copyWith(
      trackingStatus: TrackingSessionStatus.active,
      activeTripId: createdTrip.tripId,
      isActiveTripAuto: false,
      isActiveTripSosLocked: true,
    );
    return createdTrip.tripId;
  }

  Future<void> _triggerUrgentSosSync() async {
    if (!mounted || _disposed) return;
    _lastLiveSyncAtUtc = DateTime.now().toUtc();

    if (state.networkStatus == NetworkStatus.offline) {
      try {
        final results =
            await _ref.read(connectivityServiceProvider).checkConnectivity();
        final onlineNow = results.isNotEmpty &&
            !results.contains(ConnectivityResult.none);
        if (onlineNow && mounted) {
          state = state.copyWith(networkStatus: NetworkStatus.online);
        }
      } catch (_) {}
    }

    if (!mounted || _disposed) return;
    if (state.networkStatus == NetworkStatus.offline) {
      return;
    }

    try {
      if (_syncWorker.isRunning) {
        await _syncWorker.runSync(forceRetry: true);
      }
      if (!mounted || _disposed) return;
      await syncPendingRecords(forceRetry: true, skipDeferredGeocode: true);
    } catch (e) {
      AppLogger.error('Urgent SOS sync failed', e);
    }
  }

  Future<void> recordSosActivationEvent({required String emergencyId}) {
    return _enqueueSosTransition(() async {
      if (!mounted || _disposed) return;
      if (_recordedSosActivatedIds.contains(emergencyId)) return;

      LocationFix? fix = state.displayFix;
      if (fix == null) {
        try {
          fix = await _locationService.getSingleFix();
        } catch (_) {}
      }
      if (!mounted || _disposed) return;

      final tripId = await _ensureActiveTripForSos(fix);
      if (tripId == null || !mounted || _disposed) return;

      _recordedSosActivatedIds.add(emergencyId);
      _lastSosTripId = tripId;
      final ownerId = _activeOwnerUserId ?? await _resolveOwnerUserId();
      if (!mounted || _disposed) return;

      final created = await _enqueueDbWrite(() async {
        final evt = await _persistence.appendTripEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          eventType: TripEventType.sosActivated,
          fix: fix ?? state.displayFix,
          extraPayload: <String, dynamic>{'emergency_id': emergencyId},
        );
        try {
          await _persistence.markTripSosLocked(tripId);
        } catch (_) {}
        final pending = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        if (mounted) {
          state = state.copyWith(
            pendingOutboxCount: pending,
            tripHistory: history,
            isActiveTripSosLocked: true,
          );
        }
        return evt;
      });

      unawaited(_triggerUrgentSosSync());
      if (created.latitude != null && created.longitude != null) {
        unawaited(_resolveAndApplyEventLabel(created));
      }
    });
  }

  Future<void> recordSosResolvedEvent({
    required String emergencyId,
    String resolutionNote = 'Resolved by user',
  }) {
    return _enqueueSosTransition(() async {
      if (!mounted || _disposed) return;
      if (!_persistenceReadyCompleter.isCompleted) {
        try {
          await _persistenceReadyCompleter.future.timeout(
            const Duration(seconds: 3),
          );
        } catch (_) {}
      }
      if (!mounted || _disposed) return;
      if (_recordedSosResolvedIds.contains(emergencyId)) return;

      String? candidateTripId = state.activeTripId ?? _lastSosTripId;
      candidateTripId ??= await _enqueueDbWrite(() async {
        final openTrip = await _persistence.getOpenTrip();
        if (openTrip != null) return openTrip.tripId;
        final history = await _persistence.loadTripHistory(limit: 10);
        for (final item in history) {
          if (item.trip.sosStatus == TripSosStatus.active ||
              item.trip.isSosLocked) {
            return item.trip.tripId;
          }
        }
        return null;
      });
      if (candidateTripId == null || !mounted || _disposed) return;
      final String resolvedTripId = candidateTripId;

      _recordedSosResolvedIds.add(emergencyId);
      final ownerId = _activeOwnerUserId ?? await _resolveOwnerUserId();
      if (!mounted || _disposed) return;
      final fix = state.displayFix;

      final created = await _enqueueDbWrite(() async {
        final evt = await _persistence.appendTripEvent(
          tripId: resolvedTripId,
          ownerUserId: ownerId,
          eventType: TripEventType.sosResolved,
          fix: fix,
          newValue: resolutionNote,
          extraPayload: <String, dynamic>{
            'emergency_id': emergencyId,
            'resolution_note': resolutionNote,
          },
        );
        final pending = await _persistence.countPendingOutbox();
        final history = await _persistence.loadTripHistory(limit: 25);
        if (mounted) {
          state = state.copyWith(
            pendingOutboxCount: pending,
            tripHistory: history,
          );
        }
        return evt;
      });

      unawaited(_triggerUrgentSosSync());
      if (created.latitude != null && created.longitude != null) {
        unawaited(_resolveAndApplyEventLabel(created));
      }
    });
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

    if (tripId != null) {
      _startOrResetGpsWatchdog(tripId);
    }

    final bool wasGpsLost = _gpsOutageRecorded || state.isGpsSignalLost;
    if (wasGpsLost) {
      _gpsOutageRecorded = false;
      state = state.copyWith(isGpsSignalLost: false);
    }

    final effectiveFix = _resolveEffectiveStreamFix(rawFix);
    _applyFixToMemoryState(
      effectiveFix,
      accumulateDistance: true,
      recordEntry: true,
    );
    _evaluateRouteProgressAndDeviation(effectiveFix, tripId);
    unawaited(_maybeResolveLiveDisplayLabel(effectiveFix));

    if (tripId == null) return;
    final MovementDwellTransition? movementTransition =
        _movementDwellDetector.evaluate(effectiveFix);
    _enqueueDbWrite(() async {
      if (!mounted ||
          state.trackingStatus != TrackingSessionStatus.active ||
          state.activeTripId != tripId) {
        return;
      }
      await _persistence.appendTrackPoint(tripId: tripId, fix: effectiveFix);
      TripEventRecord? restoredEvent;
      if (wasGpsLost) {
        restoredEvent = await _persistence.appendTripEvent(
          tripId: tripId,
          ownerUserId: _activeOwnerUserId ?? 'local_anonymous',
          eventType: TripEventType.gpsRestored,
          fix: effectiveFix,
        );
      }
      TripEventRecord? movementEvent;
      if (movementTransition != null) {
        final isResumed =
            movementTransition.type == MovementTransitionType.resumed;
        final eventFix = LocationFix(
          latitude: movementTransition.latitude,
          longitude: movementTransition.longitude,
          accuracyMeters: effectiveFix.accuracyMeters,
          speedMetersPerSec: effectiveFix.speedMetersPerSec,
          headingDegrees: effectiveFix.headingDegrees,
          timestamp: movementTransition.occurredAtUtc,
          provider: effectiveFix.provider,
          isMock: effectiveFix.isMock,
        );
        movementEvent = await _persistence.appendTripEvent(
          tripId: tripId,
          ownerUserId: _activeOwnerUserId ?? 'local_anonymous',
          eventType: isResumed
              ? TripEventType.movementResumed
              : TripEventType.movementStopped,
          fix: eventFix,
          extraPayload: isResumed
              ? <String, dynamic>{
                  'stop_duration_sec': movementTransition.stopDurationSeconds,
                }
              : null,
        );
      }
      if (!mounted) return;
      final pending = await _persistence.countPendingOutbox();
      final history = await _persistence.loadTripHistory(limit: 25);
      if (!mounted) return;
      state = state.copyWith(
        pendingOutboxCount: pending,
        tripHistory: history,
      );
      if (restoredEvent != null) {
        unawaited(_resolveAndApplyEventLabel(restoredEvent));
      }
      if (movementEvent != null) {
        unawaited(_resolveAndApplyEventLabel(movementEvent));
      }
      _maybeSyncLiveTripUpdate();
    }).catchError((Object e) {
      if (mounted) {
        AppLogger.error('Failed persisting track point to SQLite', e);
      }
    });
  }

  void _maybeSyncLiveTripUpdate() {
    if (!mounted || _disposed) return;
    if (state.activeTripId == null ||
        state.networkStatus != NetworkStatus.online ||
        state.isSyncing) {
      return;
    }
    final nowUtc = DateTime.now().toUtc();
    if (_lastLiveSyncAtUtc != null &&
        nowUtc.difference(_lastLiveSyncAtUtc!) < const Duration(seconds: 8)) {
      return;
    }
    _lastLiveSyncAtUtc = nowUtc;
    unawaited(syncPendingRecords());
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

  void _evaluateRouteProgressAndDeviation(LocationFix fix, String? tripId) {
    final route = state.activeRoute;
    final destination = state.selectedDestination;
    if (destination == null) return;

    if (fix.accuracyMeters != null &&
        fix.accuracyMeters! <= kWeakAccuracyThresholdMeters) {
      final distToDest = RouteDeviationDetector.haversineMeters(
        fix.latitude,
        fix.longitude,
        destination.latitude,
        destination.longitude,
      );
      if (distToDest <= RouteDeviationDetector.arrivalRadiusMeters &&
          !state.isNearDestination) {
        state = state.copyWith(isNearDestination: true);
      } else if (distToDest > RouteDeviationDetector.arrivalRadiusMeters &&
          state.isNearDestination) {
        state = state.copyWith(isNearDestination: false);
      }

      if (route != null && route.distanceMeters > 0) {
        final ratio = (distToDest / route.distanceMeters).clamp(0.0, 1.0);
        state = state.copyWith(
          remainingRouteDistanceMeters: distToDest,
          remainingRouteDurationSeconds: route.durationSeconds * ratio,
        );
      }
    }

    if (route == null || route.coordinates.isEmpty) return;

    final evaluation = _deviationTracker.evaluateFix(
      fix: fix,
      routePolyline: route.coordinates,
      destination: LatLngPoint(
        latitude: destination.latitude,
        longitude: destination.longitude,
      ),
      nowUtc: DateTime.now().toUtc(),
    );
    if (!evaluation.evaluated) return;

    if (!evaluation.isOffRoute && state.isOffRoute && !_isHandlingReroute) {
      state = state.copyWith(
        isOffRoute: false,
        clearRouteNoticeKey: state.routeNoticeKey == 'off_route_local_tracking',
      );
    }

    if (evaluation.deviationConfirmed &&
        tripId != null &&
        !_isHandlingReroute) {
      unawaited(
        _handleRouteDeviationConfirmed(
          tripId: tripId,
          fix: fix,
          destination: destination,
        ),
      );
    }
  }

  Future<void> _handleRouteDeviationConfirmed({
    required String tripId,
    required LocationFix fix,
    required SelectedDestination destination,
  }) async {
    if (_isHandlingReroute || !mounted) return;
    _isHandlingReroute = true;

    final ownerId = _activeOwnerUserId ?? 'local_anonymous';
    final prevVersion = state.currentRouteVersion;

    try {
      state = state.copyWith(isOffRoute: true);

      await _enqueueDbWrite(() async {
        await _persistence.appendTripEvent(
          tripId: tripId,
          ownerUserId: ownerId,
          eventType: TripEventType.routeDeviation,
          fix: fix,
          routeVersionBefore: prevVersion > 0 ? prevVersion : null,
          routeVersionAfter: prevVersion > 0 ? prevVersion : null,
        );
      });
      await refreshPersistenceSummary();
      await _geocodeLatestEventForTrip(tripId, TripEventType.routeDeviation);
      if (!mounted || state.activeTripId != tripId) return;

      final packageId = _ref.read(activeOfflinePackageResolverProvider)(fix);
      final rerouted = await _routeCalculator.calculateRoute(
        originLat: fix.latitude,
        originLng: fix.longitude,
        destLat: destination.latitude,
        destLng: destination.longitude,
        offlinePackageId: packageId,
      );
      if (!mounted || state.activeTripId != tripId) return;

      if (rerouted != null) {
        final insertedRoute = await _enqueueDbWrite(() {
          return _persistence.appendRouteSnapshotAndEvent(
            tripId: tripId,
            ownerUserId: ownerId,
            eventType: TripEventType.routeRecalculated,
            originLat: fix.latitude,
            originLng: fix.longitude,
            destinationLat: destination.latitude,
            destinationLng: destination.longitude,
            destinationLabel: destination.displayLabel,
            geometryJson: rerouted.geometryJson,
            distanceMeters: rerouted.distanceMeters,
            durationSeconds: rerouted.durationSeconds,
            routerOrigin: rerouted.routerOrigin,
            fix: fix,
            oldValue: prevVersion > 0 ? 'v$prevVersion' : 'none',
            newValue: 'v${prevVersion + 1}',
          );
        });
        if (!mounted) return;
        state = state.copyWith(
          activeRoute: rerouted,
          currentRouteVersion: insertedRoute.versionNo,
          remainingRouteDistanceMeters: rerouted.distanceMeters,
          remainingRouteDurationSeconds: rerouted.durationSeconds,
          isOffRoute: false,
          clearRouteNoticeKey: true,
        );
        await refreshPersistenceSummary();
        await _geocodeLatestEventForTrip(
          tripId,
          TripEventType.routeRecalculated,
        );
        if (mounted && state.networkStatus != NetworkStatus.offline) {
          unawaited(syncPendingRecords());
        }
      } else {
        state = state.copyWith(
          isOffRoute: true,
          routeNoticeKey: 'off_route_local_tracking',
        );
        if (mounted && state.networkStatus != NetworkStatus.offline) {
          unawaited(syncPendingRecords());
        }
      }
    } catch (e) {
      AppLogger.error('Route deviation handling failed', e);
    } finally {
      _isHandlingReroute = false;
    }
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
      offlineDatasetOnly: state.networkStatus == NetworkStatus.offline,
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
              evt.labelSource == PlaceLabelSource.osmNominatim.dbValue ||
              isConnectivityOfflineEvent)) {
        continue;
      }
      if (!isConnectivityOfflineEvent &&
          evt.placeLabel != null &&
          evt.placeLabel!.isNotEmpty &&
          state.networkStatus == NetworkStatus.offline) {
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
    if (!mounted || state.networkStatus == NetworkStatus.offline) return;
    try {
      final candidates = await _enqueueDbWrite(
        () => _persistence.getUnresolvedKeyEvents(limit: 8),
      );
      for (final evt in candidates) {
        if (!mounted || state.networkStatus == NetworkStatus.offline) return;
        final isOfflineConnectivityEvent =
            evt.eventType == TripEventType.networkLost ||
            evt.eventType == TripEventType.networkRestored;
        if (isOfflineConnectivityEvent &&
            evt.placeLabel != null &&
            evt.placeLabel!.isNotEmpty) {
          continue;
        }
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
          state.networkStatus == NetworkStatus.offline ||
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
    await _resolveDeferredKeyEventsSweep();
    if (mounted && state.pendingOutboxCount > 0) {
      unawaited(syncPendingRecords());
    }
  }

  Future<SyncRunSummary> syncNow() {
    return syncPendingRecords(forceRetry: true);
  }

  Future<SyncRunSummary> syncPendingRecords({
    bool forceRetry = false,
    bool skipDeferredGeocode = false,
  }) async {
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

    // Upgrade offline/unresolved labels to exact OSM Nominatim street names before upload.
    if (!skipDeferredGeocode) {
      await _resolveDeferredKeyEventsSweep();
    }
    if (!mounted) {
      return SyncRunSummary(
        status: SyncRunStatus.deferredOffline,
        syncedCount: 0,
        retryCount: 0,
        pendingRemaining: 0,
        completedAtUtc: DateTime.now().toUtc(),
      );
    }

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

final StateNotifierProvider<TelemetryController, TelemetryState>
    telemetryControllerProvider =
    StateNotifierProvider<TelemetryController, TelemetryState>((ref) {
  return TelemetryController(ref);
});
