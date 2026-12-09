import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:rahbar/application/auth/auth_controller.dart';
import 'package:rahbar/application/locale_controller.dart';
import 'package:rahbar/application/offline_map_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/startup_hydration.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/data/local/rahbar_tracking_database.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/repositories/offline_map_repository_impl.dart';
import 'package:rahbar/data/repositories/sqlite_tracking_repository.dart';
import 'package:rahbar/data/services/offline_pakistan_gazetteer.dart';
import 'package:rahbar/data/static/pakistan_offline_regions.dart';
import 'package:rahbar/data/storage/token_storage.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/offline_map_package.dart';
import 'package:rahbar/domain/repositories/offline_map_repository.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MockAuthRepository extends Mock implements AuthRepository {}

class _MockTokenStorage extends Mock implements TokenStorage {}

class _StubConnectivity implements ConnectivityService {
  List<ConnectivityResult> results = [ConnectivityResult.none];

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => results;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _StubLocationService implements LocationService {
  LocationReadinessStatus readiness = const LocationReadinessStatus(
    permissionState: LocationPermissionState.grantedFine,
    isLocationEnabled: true,
    hasNotificationPermission: true,
    isServiceRunning: true,
  );

  @override
  Future<LocationReadinessStatus> checkReadiness() async => readiness;

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() async =>
      readiness;

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() async =>
      readiness;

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

class _SlowOfflineMapRepository implements OfflineMapRepository {
  final List<OfflineRegionSpec> catalogue = PakistanOfflineRegions.catalogue;
  int loadAllCalls = 0;

  @override
  List<OfflineRegionSpec> getCatalogue() => catalogue;

  @override
  bool hasValidAccessToken() => true;

  @override
  Future<List<OfflineMapPackage>> loadAllPackageStates() async {
    loadAllCalls++;
    return catalogue.map((spec) => OfflineMapPackage(spec: spec)).toList();
  }

  @override
  Future<DeviceStorageInfo> getDeviceStorageInfo() async =>
      const DeviceStorageInfo(
        availableBytes: 1024 * 1024 * 1024,
        totalBytes: 8 * 1024 * 1024 * 1024,
      );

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

String _validJwt({required DateTime expUtc}) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256"}'));
  final payload = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'sub': 'user-uuid-123',
        'exp': expUtc.millisecondsSinceEpoch ~/ 1000,
      }),
    ),
  );
  return '$header.$payload.sig';
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  test('hydrates auth, locale, protection, offline cache, connectivity & SQLite before frame 1', () async {
    final tempDir = await Directory.systemTemp.createTemp('rahbar_startup_test_');
    final dbPath = p.join(tempDir.path, 'startup_hydration.db');

    final seedDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final seedRepo = SqliteTrackingRepository(database: seedDb);
    final createdTrip = await seedRepo.createTripAndStartEvent(
      ownerUserId: 'user-uuid-123',
      initialFix: LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 7.0,
        timestamp: DateTime.utc(2026, 12, 8, 8, 0, 0),
        provider: 'gps',
      ),
    );
    await seedDb.close();

    final firstPkg = PakistanOfflineRegions.catalogue.first;
    SharedPreferences.setMockInitialValues({
      StartupHydrationData.localePrefsKey: true,
      StartupHydrationData.protectionActivePrefsKey: true,
      'rahbar_offline_packages_summary_v1': jsonEncode({
        firstPkg.id: {
          'hasStylePack': true,
          'hasMapTiles': true,
          'hasRoutingData': true,
          'actualMapBytes': 123456,
          'actualRoutingBytes': 65432,
          'lastUpdatedUtc': '2026-12-08T08:00:00Z',
        },
      }),
    });
    final prefs = await SharedPreferences.getInstance();

    final mockAuthRepo = _MockAuthRepository();
    final mockStorage = _MockTokenStorage();
    final cachedProfile = UserProfile(
      id: 'user-uuid-123',
      phoneNumber: '+923001234567',
      phoneVerified: true,
      fullName: 'Ayesha Khan',
      profileCompleted: true,
    );
    final refreshToken = _validJwt(
      expUtc: DateTime.now().toUtc().add(const Duration(days: 10)),
    );
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => refreshToken);
    when(() => mockStorage.getCachedProfile()).thenAnswer((_) async => cachedProfile);
    // Simulate background /me fetch taking time or failing offline
    when(() => mockAuthRepo.getProfile()).thenThrow(Exception('offline'));

    final db = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final offlineRepo = _SlowOfflineMapRepository();
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => jsonEncode({
        'admin1': {'04': 'Punjab'},
        'places': [
          ['Lahore', 31.558, 74.3507, '04', 'PPLA', 11126285],
        ],
      }),
    );

    final hydration = await StartupHydrator.preload(
      prefsLoader: () async => prefs,
      tokenStorage: mockStorage,
      connectivityService: _StubConnectivity(),
      offlineMapRepository: offlineRepo,
      offlineGazetteer: gazetteer,
      database: db,
      locationService: _StubLocationService(),
    );

    // Offline cache decoded even if mock/native returned blank, or verify with prefs fallback
    final decodedFromPrefs =
        OfflineMapRepositoryImpl.decodeCachedPackagesFromPrefs(prefs);
    expect(decodedFromPrefs.where((p) => p.isInstalled).length, 1);

    final container = ProviderContainer(
      overrides: [
        ...hydration.buildProviderOverrides(),
        authRepositoryProvider.overrideWithValue(mockAuthRepo),
        locationServiceProvider.overrideWithValue(_StubLocationService()),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    // Frame 1 checks (immediately synchronous, zero waiting for Future callbacks)
    expect(container.read(localeProvider), isTrue);
    expect(container.read(protectionActiveProvider), isTrue);

    final authState = container.read(authControllerProvider);
    expect(authState.status, AuthState.authenticated);
    expect(authState.profile?.fullName, 'Ayesha Khan');

    final telemetryState = container.read(telemetryControllerProvider);
    expect(telemetryState.networkStatus, NetworkStatus.offline);
    expect(telemetryState.activeTripId, createdTrip.tripId);
    expect(telemetryState.trackingStatus, TrackingSessionStatus.active);
    expect(telemetryState.tripHistory.length, 1);
    expect(telemetryState.pendingOutboxCount, greaterThan(0));

    expect(gazetteer.isLoaded, isTrue);

    // Silent background AuthController.checkSession() must NOT revert back to checkingSession
    await container.read(authControllerProvider.notifier).checkSession();
    expect(container.read(authControllerProvider).status, AuthState.authenticated);

    // Ensure TelemetryController startup SQLite reconciliation finishes cleanly before closing DB
    await container.read(telemetryControllerProvider.notifier).refreshPersistenceSummary();
    container.dispose();
    await db.close();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // OfflineMapController initialized with initialState stays silent on ensureInitialized()
    final offlineCtrl = OfflineMapController(
      offlineRepo,
      initialState: OfflineMapState(
        packages: decodedFromPrefs,
        selectedProvince: firstPkg.province,
        selectedRegionId: firstPkg.id,
      ),
    );
    expect(offlineCtrl.state.savedPackages.length, 1);
    expect(offlineCtrl.state.isLoading, isFalse);
    final initFuture = offlineCtrl.ensureInitialized();
    expect(offlineCtrl.state.isLoading, isFalse);
    await initFuture;
  });

  test('expired refresh token hydrates directly as unauthenticated on frame 1', () async {
    SharedPreferences.setMockInitialValues({});
    final mockStorage = _MockTokenStorage();
    final expiredToken = _validJwt(
      expUtc: DateTime.now().toUtc().subtract(const Duration(days: 1)),
    );
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => expiredToken);
    when(() => mockStorage.getCachedProfile()).thenAnswer((_) async => null);

    final db = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: ':memory:',
    );
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => jsonEncode({'admin1': {}, 'places': []}),
    );

    final hydration = await StartupHydrator.preload(
      tokenStorage: mockStorage,
      connectivityService: _StubConnectivity(),
      offlineMapRepository: _SlowOfflineMapRepository(),
      offlineGazetteer: gazetteer,
      database: db,
      locationService: _StubLocationService(),
    );

    expect(hydration.initialAuthState?.status, AuthState.unauthenticated);
    await db.close();
  });

  test('slow KeyStore timeout stays in checkingSession splash without flashing OTP/login', () async {
    SharedPreferences.setMockInitialValues({});
    final mockStorage = _MockTokenStorage();
    when(() => mockStorage.getRefreshToken()).thenAnswer(
      (_) => Future<String?>.delayed(
        const Duration(milliseconds: 1200),
        () => _validJwt(expUtc: DateTime.now().toUtc().add(const Duration(days: 5))),
      ),
    );
    when(() => mockStorage.getCachedProfile()).thenAnswer((_) async => null);

    final db = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: ':memory:',
    );
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => jsonEncode({'admin1': {}, 'places': []}),
    );

    final hydration = await StartupHydrator.preload(
      tokenStorage: mockStorage,
      connectivityService: _StubConnectivity(),
      offlineMapRepository: _SlowOfflineMapRepository(),
      offlineGazetteer: gazetteer,
      database: db,
      locationService: _StubLocationService(),
      deferNonCriticalWork: true,
    );

    expect(hydration.initialAuthState?.status, AuthState.checkingSession);
    expect(gazetteer.isLoaded, isFalse);
    await db.close();
  });
}
