import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/local/rahbar_tracking_database.dart';
import '../data/repositories/auth_repository.dart';
import '../data/repositories/offline_map_repository_impl.dart';
import '../data/repositories/sqlite_tracking_repository.dart';
import '../data/services/android_location_service_impl.dart';
import '../data/services/connectivity_service_impl.dart';
import '../data/services/offline_pakistan_gazetteer.dart';
import '../data/storage/token_storage.dart';
import '../domain/models/auth/auth_models.dart';
import '../domain/models/location_fix.dart';
import '../domain/models/offline_map_package.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/repositories/offline_map_repository.dart';
import '../domain/services/connectivity_service.dart';
import '../domain/services/location_service.dart';
import 'auth/auth_controller.dart';
import 'locale_controller.dart';
import 'offline_map_controller.dart';
import 'providers.dart';
import 'telemetry_controller.dart';

/// Pre-loaded local state hydrated in parallel before [runApp] so Frame 1 renders
/// without splash/incomplete-profile/unprotected/empty-state flashes.
class StartupHydrationData {
  static const String protectionActivePrefsKey = 'rahbar_protection_active';
  static const String localePrefsKey = 'rahbar_is_urdu';

  final SharedPreferences? prefs;
  final bool isUrdu;
  final bool isProtectionActive;
  final AuthStateData? initialAuthState;
  final OfflineMapState? initialOfflineMapState;
  final TelemetryState initialTelemetryState;
  final RahbarTrackingDatabase? database;
  final OfflinePakistanGazetteer? gazetteer;
  final OfflineMapRepository? offlineMapRepository;
  final ConnectivityService? connectivityService;
  final TokenStorage? tokenStorage;

  const StartupHydrationData({
    this.prefs,
    this.isUrdu = false,
    this.isProtectionActive = true,
    this.initialAuthState,
    this.initialOfflineMapState,
    required this.initialTelemetryState,
    this.database,
    this.gazetteer,
    this.offlineMapRepository,
    this.connectivityService,
    this.tokenStorage,
  });

  List<Override> buildProviderOverrides() {
    final overrides = <Override>[
      localeProvider.overrideWith(
        (ref) => LocaleNotifier(initialIsUrdu: isUrdu, preloadedPrefs: prefs),
      ),
      protectionActiveProvider.overrideWith((ref) => isProtectionActive),
      telemetryControllerProvider.overrideWith(
        (ref) => TelemetryController(ref, initialState: initialTelemetryState),
      ),
    ];

    if (tokenStorage != null) {
      overrides.add(tokenStorageProvider.overrideWithValue(tokenStorage!));
    }
    if (connectivityService != null) {
      overrides.add(
        connectivityServiceProvider.overrideWithValue(connectivityService!),
      );
    }
    if (gazetteer != null) {
      overrides.add(
        offlinePakistanGazetteerProvider.overrideWithValue(gazetteer!),
      );
    }
    if (database != null) {
      overrides.add(
        trackingDatabaseProvider.overrideWith((ref) {
          ref.onDispose(database!.close);
          return database!;
        }),
      );
    }
    if (offlineMapRepository != null) {
      overrides.add(
        offlineMapRepositoryProvider.overrideWithValue(offlineMapRepository!),
      );
    }
    if (initialAuthState != null) {
      overrides.add(
        authControllerProvider.overrideWith(
          (ref) => AuthController(
            repository: ref.watch(authRepositoryProvider),
            storage: ref.watch(tokenStorageProvider),
            initialState: initialAuthState,
          )..checkSession(),
        ),
      );
    }
    if (initialOfflineMapState != null) {
      overrides.add(
        offlineMapControllerProvider.overrideWith(
          (ref) => OfflineMapController(
            ref.read(offlineMapRepositoryProvider),
            initialState: initialOfflineMapState,
          ),
        ),
      );
    }
    return overrides;
  }
}

class StartupHydrator {
  StartupHydrator._();

  static Future<StartupHydrationData> preload({
    Future<SharedPreferences> Function()? prefsLoader,
    TokenStorage? tokenStorage,
    ConnectivityService? connectivityService,
    OfflineMapRepository? offlineMapRepository,
    OfflinePakistanGazetteer? offlineGazetteer,
    RahbarTrackingDatabase? database,
    LocationService? locationService,
  }) async {
    final storage = tokenStorage ??
        TokenStorage(
          const FlutterSecureStorage(
            aOptions: AndroidOptions(
              resetOnError: false,
              migrateOnAlgorithmChange: true,
              migrateWithBackup: true,
            ),
          ),
        );
    final conn = connectivityService ?? ConnectivityServiceImpl();
    final offlineRepo =
        offlineMapRepository ?? OfflineMapRepositoryImpl(connectivityService: conn);
    final gazetteer = offlineGazetteer ?? OfflinePakistanGazetteer();
    final db = database ?? RahbarTrackingDatabase();
    final sqliteRepo = SqliteTrackingRepository(database: db);
    final ownLocationService = locationService == null;
    final locService = locationService ?? AndroidLocationServiceImpl();

    try {
      final prefsFuture = _safeTimeout<SharedPreferences>(
        () => (prefsLoader ?? SharedPreferences.getInstance)(),
        const Duration(milliseconds: 500),
      );
      final refreshFuture = _safeTimeout<String?>(
        () => storage.getRefreshToken(),
        const Duration(milliseconds: 650),
      );
      final profileFuture = _safeTimeout<UserProfile?>(
        () => storage.getCachedProfile(),
        const Duration(milliseconds: 650),
      );
      final connectivityFuture = _safeTimeout<List<ConnectivityResult>>(
        () => conn.checkConnectivity(),
        const Duration(milliseconds: 400),
      );
      final sqliteFuture = _safeTimeout<_SqliteStartupSnapshot>(
        () => _preloadSqliteSnapshot(sqliteRepo),
        const Duration(milliseconds: 800),
      );
      final readinessFuture = _safeTimeout<LocationReadinessStatus>(
        () => locService.checkReadiness(),
        const Duration(milliseconds: 450),
      );
      final packagesFuture = _safeTimeout<List<OfflineMapPackage>>(
        () => offlineRepo.loadAllPackageStates(),
        const Duration(milliseconds: 500),
      );
      final gazetteerFuture = _safeTimeout<void>(
        () => gazetteer.ensureLoaded(),
        const Duration(milliseconds: 550),
      );

      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        prefsFuture,
        refreshFuture,
        profileFuture,
        connectivityFuture,
        sqliteFuture,
        readinessFuture,
        packagesFuture,
        gazetteerFuture,
      ]);

      final prefs = results[0] as SharedPreferences?;
      final refreshToken = results[1] as String?;
      final cachedProfile = results[2] as UserProfile?;
      final connectivityResults = results[3] as List<ConnectivityResult>?;
      final sqliteSnapshot = results[4] as _SqliteStartupSnapshot?;
      final readiness =
          (results[5] as LocationReadinessStatus?) ??
          const LocationReadinessStatus();
      final livePackages = results[6] as List<OfflineMapPackage>?;

      final isUrdu =
          prefs?.getBool(StartupHydrationData.localePrefsKey) ?? false;
      final isProtectionActive =
          prefs?.getBool(StartupHydrationData.protectionActivePrefsKey) ?? true;
      if (prefs != null &&
          !prefs.containsKey(StartupHydrationData.protectionActivePrefsKey)) {
        unawaited(
          prefs.setBool(StartupHydrationData.protectionActivePrefsKey, true),
        );
      }

      final AuthStateData? initialAuthState = _resolveInitialAuthState(
        refreshToken: refreshToken,
        cachedProfile: cachedProfile,
      );

      final OfflineMapState? initialOfflineMapState =
          _resolveInitialOfflineMapState(
            repository: offlineRepo,
            livePackages: livePackages,
            prefs: prefs,
          );

      final initialNetworkStatus = _resolveNetworkStatus(connectivityResults);
      final trackingStatus = TelemetryController.deriveStatusFromReadiness(
        readiness,
      );
      final openTrip = sqliteSnapshot?.openTrip;
      final activeTripId =
          (readiness.isServiceRunning && openTrip != null)
              ? openTrip.tripId
              : null;

      final initialTelemetryState = TelemetryState(
        networkStatus: initialNetworkStatus,
        readiness: readiness,
        trackingStatus: trackingStatus,
        activeTripId: activeTripId,
        pendingOutboxCount: sqliteSnapshot?.pendingCount ?? 0,
        tripHistory: sqliteSnapshot?.history ?? const <TripHistorySummary>[],
      );

      return StartupHydrationData(
        prefs: prefs,
        isUrdu: isUrdu,
        isProtectionActive: isProtectionActive,
        initialAuthState: initialAuthState,
        initialOfflineMapState: initialOfflineMapState,
        initialTelemetryState: initialTelemetryState,
        database: db,
        gazetteer: gazetteer,
        offlineMapRepository: offlineRepo,
        connectivityService: conn,
        tokenStorage: storage,
      );
    } finally {
      if (ownLocationService && locService is AndroidLocationServiceImpl) {
        locService.dispose();
      }
    }
  }

  static AuthStateData? _resolveInitialAuthState({
    required String? refreshToken,
    required UserProfile? cachedProfile,
  }) {
    if (refreshToken == null ||
        refreshToken.trim().isEmpty ||
        TokenStorage.isJwtExpired(refreshToken)) {
      return AuthStateData(status: AuthState.unauthenticated);
    }
    if (cachedProfile != null) {
      return AuthStateData(
        status: cachedProfile.profileCompleted
            ? AuthState.authenticated
            : AuthState.profileRequired,
        profile: cachedProfile,
      );
    }
    // Session token exists, wait for backend /me to determine profile completion.
    return null;
  }

  static OfflineMapState? _resolveInitialOfflineMapState({
    required OfflineMapRepository repository,
    required List<OfflineMapPackage>? livePackages,
    required SharedPreferences? prefs,
  }) {
    final List<OfflineMapPackage>? packages =
        livePackages ??
        (prefs != null
            ? OfflineMapRepositoryImpl.decodeCachedPackagesFromPrefs(prefs)
            : null);
    if (packages == null || packages.isEmpty) return null;

    final first = repository.getCatalogue().first;
    return OfflineMapState(
      packages: packages,
      selectedProvince: first.province,
      selectedRegionId: first.id,
    );
  }

  static NetworkStatus _resolveNetworkStatus(
    List<ConnectivityResult>? results,
  ) {
    if (results == null) return NetworkStatus.online;
    final isOffline =
        results.isEmpty || results.contains(ConnectivityResult.none);
    return isOffline ? NetworkStatus.offline : NetworkStatus.online;
  }

  static Future<_SqliteStartupSnapshot> _preloadSqliteSnapshot(
    SqliteTrackingRepository repo,
  ) async {
    final history = await repo.loadTripHistory(limit: 25);
    final pendingCount = await repo.countPendingOutbox();
    final openTrip = await repo.getOpenTrip();
    return _SqliteStartupSnapshot(
      history: history,
      pendingCount: pendingCount,
      openTrip: openTrip,
    );
  }

  static Future<T?> _safeTimeout<T>(
    Future<T> Function() action,
    Duration timeout,
  ) async {
    try {
      return await action().timeout(timeout);
    } catch (_) {
      return null;
    }
  }
}

class _SqliteStartupSnapshot {
  final List<TripHistorySummary> history;
  final int pendingCount;
  final TripRecord? openTrip;

  const _SqliteStartupSnapshot({
    required this.history,
    required this.pendingCount,
    required this.openTrip,
  });
}
