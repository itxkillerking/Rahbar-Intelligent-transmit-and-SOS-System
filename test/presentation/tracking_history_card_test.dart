import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/application/locale_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/data/static/pakistan_offline_regions.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/offline_map_package.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/models/sync_models.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/repositories/offline_map_repository.dart';
import 'package:rahbar/domain/repositories/tracking_persistence_repository.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/domain/services/reverse_geocoding_service.dart';
import 'package:rahbar/domain/services/trip_sync_gateway.dart';
import 'package:rahbar/presentation/tracking/tracking_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockPersistenceRepo extends Mock implements TrackingPersistenceRepository {}

class _WidgetFakeLocationService implements LocationService {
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
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() =>
      checkReadiness();

  @override
  Stream<LocationFix> get locationStream => const Stream.empty();

  @override
  Stream<LocationReadinessStatus> get readinessStream => const Stream.empty();
}

class _WidgetFakeConnectivity implements ConnectivityService {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _WidgetFakeOfflineRepo implements OfflineMapRepository {
  @override
  List<OfflineRegionSpec> getCatalogue() => PakistanOfflineRegions.catalogue;

  @override
  bool hasValidAccessToken() => false;

  @override
  Future<List<OfflineMapPackage>> loadAllPackageStates() async =>
      getCatalogue().map((s) => OfflineMapPackage(spec: s)).toList();

  @override
  Future<DeviceStorageInfo> getDeviceStorageInfo() async =>
      const DeviceStorageInfo(availableBytes: 1024, totalBytes: 2048);

  @override
  Future<bool> isUnmeteredWifiAvailable() async => true;

  @override
  Stream<OfflineDownloadProgress> downloadOrUpdatePackage(
    OfflineRegionSpec spec, {
    required bool wifiOnly,
    required bool isUpdate,
  }) =>
      const Stream.empty();

  @override
  Future<void> cancelActiveDownload(OfflineRegionSpec spec) async {}

  @override
  Future<void> deletePackage(OfflineRegionSpec spec) async {}
}

class _WidgetFakeReverseGeocoding implements ReverseGeocodingService {
  @override
  bool isPermanentStorageEnabled = false;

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
  }) async =>
      ResolvedPlaceLabel(
        displayLabel: 'Near Gulberg III, Lahore',
        source: offlineDatasetOnly
            ? PlaceLabelSource.approvedDataset
            : PlaceLabelSource.temporaryDisplay,
        resolvedAtUtc: DateTime.utc(2026, 12, 8, 9, 0, 0),
      );

  @override
  void clearCache() {}
}

class _WidgetFakeGateway implements TripSyncGateway {
  @override
  Future<bool> hasActiveSession() async => false;

  @override
  Future<String?> getCurrentAuthenticatedUserId() async => null;

  @override
  Future<TripSyncAckResponse> upsertTrip(Map<String, dynamic> tripPayload) async =>
      const TripSyncAckResponse();

  @override
  Future<TripSyncAckResponse> uploadTrackPointsBatch(
    String tripId,
    List<Map<String, dynamic>> points,
  ) async =>
      TripSyncAckResponse(tripId: tripId);

  @override
  Future<TripSyncAckResponse> uploadTripEventsBatch(
    String tripId,
    List<Map<String, dynamic>> events,
  ) async =>
      TripSyncAckResponse(tripId: tripId);

  @override
  Future<TripSyncAckResponse> uploadTripRoutesBatch(
    String tripId,
    List<Map<String, dynamic>> routes,
  ) async =>
      TripSyncAckResponse(tripId: tripId);
}

void main() {
  testWidgets(
    'TrackingScreen View History & Sync Now fit cleanly at 360dp and timeline hides temporary badge noise',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      final trip = TripRecord(
        tripId: 'trip-ui-1',
        ownerUserId: 'user-uuid-123',
        status: TripStatus.stopped,
        startedAtUtc: t0,
        endedAtUtc: t0.add(const Duration(minutes: 5)),
        originLat: 31.5105,
        originLng: 74.3440,
        currentRouteVersion: 0,
        createdAtUtc: t0,
        updatedAtUtc: t0,
      );
      final startEvent = TripEventRecord(
        eventId: 'evt-ui-1',
        tripId: 'trip-ui-1',
        ownerUserId: 'user-uuid-123',
        eventType: TripEventType.tripStarted,
        occurredAtUtc: t0,
        latitude: 31.5105,
        longitude: 74.3440,
        placeLabel: null,
        labelSource: 'unresolved',
        syncStatus: SyncOutboxStatus.pending,
      );
      final summary = TripHistorySummary(
        trip: trip,
        pointCount: 1,
        eventCount: 1,
        pendingOutboxCount: 2,
        events: [startEvent],
      );

      final mockRepo = _MockPersistenceRepo();
      when(() => mockRepo.reconcileInterruptedTrips(isLocationServiceRunning: any(named: 'isLocationServiceRunning')))
          .thenAnswer((_) async => const []);
      when(() => mockRepo.resetStaleUploadingOutbox()).thenAnswer((_) async => 0);
      when(() => mockRepo.getOpenTrip()).thenAnswer((_) async => null);
      when(() => mockRepo.countPendingOutbox()).thenAnswer((_) async => 2);
      when(() => mockRepo.loadTripHistory(limit: any(named: 'limit')))
          .thenAnswer((_) async => [summary]);
      when(() => mockRepo.getTripDetails('trip-ui-1'))
          .thenAnswer((_) async => summary);
      when(() => mockRepo.getDueOutboxItems(
            nowUtc: any(named: 'nowUtc'),
            includeDeferredRetries: any(named: 'includeDeferredRetries'),
            limit: any(named: 'limit'),
          )).thenAnswer((_) async => const []);

      final initialTelemetry = TelemetryState(
        tripHistory: [summary],
        pendingOutboxCount: 2,
        ephemeralEventLabels: {
          'evt-ui-1': ResolvedPlaceLabel(
            displayLabel: 'Near Gulberg III, Lahore',
            source: PlaceLabelSource.temporaryDisplay,
            resolvedAtUtc: t0,
          ),
        },
      );

      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localeProvider.overrideWith((ref) => LocaleNotifier(initialIsUrdu: false)),
            locationServiceProvider.overrideWithValue(_WidgetFakeLocationService()),
            connectivityServiceProvider.overrideWithValue(_WidgetFakeConnectivity()),
            offlineMapRepositoryProvider.overrideWithValue(_WidgetFakeOfflineRepo()),
            reverseGeocodingServiceProvider.overrideWithValue(_WidgetFakeReverseGeocoding()),
            tripSyncGatewayProvider.overrideWithValue(_WidgetFakeGateway()),
            trackingPersistenceRepositoryProvider.overrideWithValue(mockRepo),
            telemetryControllerProvider.overrideWith(
              (ref) => TelemetryController(ref, initialState: initialTelemetry),
            ),
          ],
          child: const MaterialApp(
            home: TrackingScreen(),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      final viewHistoryFinder = find.text('View History (1)');
      final syncNowFinder = find.text('Sync Now');
      expect(viewHistoryFinder, findsOneWidget);
      expect(syncNowFinder, findsOneWidget);

      // Pending outbox > 0 shows waiting-to-sync text, NOT All available records are synced
      expect(find.textContaining('waiting to sync'), findsOneWidget);
      expect(find.text('All available records are synced.'), findsNothing);

      await tester.ensureVisible(viewHistoryFinder);
      await tester.tap(viewHistoryFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Card & modal show identical pending status wording
      expect(find.textContaining('waiting to sync'), findsNWidgets(2));

      await tester.tap(find.byType(ExpansionTile).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Readable place name shown prominently without Temporary lookup badge noise
      expect(find.text('Near Gulberg III, Lahore'), findsOneWidget);
      expect(find.textContaining('Temporary lookup'), findsNothing);
    },
  );
}
