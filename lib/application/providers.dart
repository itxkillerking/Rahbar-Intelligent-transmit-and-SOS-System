import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../core/network/api_client.dart';
import '../data/local/rahbar_tracking_database.dart';
import '../data/mocks/mock_emergency_repository.dart';
import '../data/mocks/mock_evidence_service.dart';
import '../data/mocks/mock_fake_call_repository.dart';
import '../data/mocks/mock_notification_service.dart';
import '../data/mocks/mock_platform_trigger_service.dart';
import '../data/mocks/mock_storage_service.dart';
import '../data/mocks/mock_synchronization_service.dart';
import '../data/repositories/http_guardian_repository.dart';
import '../data/repositories/http_trip_sync_gateway.dart';
import '../data/repositories/offline_map_repository_impl.dart';
import '../data/repositories/sqlite_tracking_repository.dart';
import '../data/services/android_location_service_impl.dart';
import '../data/services/connectivity_service_impl.dart';
import '../data/services/mapbox_destination_search_service.dart';
import '../data/services/mapbox_directions_service.dart';
import '../data/services/mapbox_reverse_geocoding_service.dart';
import '../data/services/offline_pakistan_gazetteer.dart';
import '../data/services/offline_sms_gateway.dart';
import '../data/services/guardian_local_cache.dart';
import '../data/services/offline_sms_recipient_cache.dart';
import '../data/storage/token_storage.dart';
import '../domain/models/location_fix.dart';
import '../domain/repositories/emergency_repository.dart';
import '../domain/repositories/fake_call_repository.dart';
import '../domain/repositories/guardian_repository.dart';
import '../domain/repositories/offline_map_repository.dart';
import '../domain/repositories/tracking_persistence_repository.dart';
import '../domain/services/connectivity_service.dart';
import '../domain/services/destination_search_service.dart';
import '../domain/services/evidence_service.dart';
import '../domain/services/location_service.dart';
import '../domain/services/notification_service.dart';
import '../domain/services/platform_trigger_service.dart';
import '../domain/services/reverse_geocoding_service.dart';
import '../domain/services/route_calculation_service.dart';
import '../domain/services/storage_service.dart';
import '../domain/services/synchronization_service.dart';
import '../domain/services/trip_sync_gateway.dart';
import 'auth/auth_controller.dart';
import 'offline_map_controller.dart';
import 'sync_worker.dart';

typedef TrackingOwnerIdResolver = Future<String> Function();
typedef ActiveOfflinePackageResolver = String? Function(LocationFix? fix);
typedef OfflineAreaContextResolver = String? Function(LocationFix? fix);

// Protection status persisted/hydrated across cold starts (service launched by MainActivity).
final protectionActiveProvider = StateProvider<bool>((ref) => true);

// Repositories
final emergencyRepositoryProvider = Provider<EmergencyRepository>((ref) {
  return MockEmergencyRepository();
});

final guardianRepositoryProvider = Provider<GuardianRepository>((ref) {
  return HttpGuardianRepository(
    apiClient: ref.watch(apiClientProvider),
  );
});

final fakeCallRepositoryProvider = Provider<FakeCallRepository>((ref) {
  return MockFakeCallRepository();
});

// Services
final locationServiceProvider = Provider<LocationService>((ref) {
  final service = AndroidLocationServiceImpl();
  ref.onDispose(service.dispose);
  return service;
});

final evidenceServiceProvider = Provider<EvidenceService>((ref) {
  return MockEvidenceService();
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return MockNotificationService();
});

final synchronizationServiceProvider = Provider<SynchronizationService>((ref) {
  return MockSynchronizationService();
});

final storageServiceProvider = Provider<StorageService>((ref) {
  return MockStorageService();
});

final platformTriggerServiceProvider = Provider<PlatformTriggerService>((ref) {
  return MockPlatformTriggerService();
});

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityServiceImpl();
});

final offlineMapRepositoryProvider = Provider<OfflineMapRepository>((ref) {
  return OfflineMapRepositoryImpl(
    connectivityService: ref.read(connectivityServiceProvider),
  );
});

final offlinePakistanGazetteerProvider =
    Provider<OfflinePakistanGazetteer>((ref) {
  return OfflinePakistanGazetteer();
});

const String _providersMapboxToken = String.fromEnvironment('ACCESS_TOKEN');

final reverseGeocodingServiceProvider =
    Provider<ReverseGeocodingService>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return MapboxReverseGeocodingService(
    httpClient: client,
    connectivityService: ref.read(connectivityServiceProvider),
    offlineGazetteer: ref.read(offlinePakistanGazetteerProvider),
    accessToken: _providersMapboxToken,
  );
});

final destinationSearchServiceProvider =
    Provider<DestinationSearchService>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return MapboxDestinationSearchService(
    httpClient: client,
    connectivityService: ref.read(connectivityServiceProvider),
    offlineGazetteer: ref.read(offlinePakistanGazetteerProvider),
    accessToken: _providersMapboxToken,
  );
});

final routeCalculationServiceProvider =
    Provider<RouteCalculationService>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return MapboxDirectionsService(
    httpClient: client,
    connectivityService: ref.read(connectivityServiceProvider),
    accessToken: _providersMapboxToken,
  );
});

final trackingDatabaseProvider = Provider<RahbarTrackingDatabase>((ref) {
  final db = RahbarTrackingDatabase();
  ref.onDispose(db.close);
  return db;
});

final trackingPersistenceRepositoryProvider =
    Provider<TrackingPersistenceRepository>((ref) {
  return SqliteTrackingRepository(
    database: ref.read(trackingDatabaseProvider),
  );
});

final tripSyncGatewayProvider = Provider<TripSyncGateway>((ref) {
  return HttpTripSyncGateway(
    apiClient: ref.watch(apiClientProvider),
    tokenStorage: ref.watch(tokenStorageProvider),
  );
});

final offlineSmsGatewayProvider = Provider<OfflineSmsGateway>((ref) {
  return MethodChannelOfflineSmsGateway();
});

final offlineSmsRecipientCacheProvider =
    Provider<OfflineSmsRecipientCache>((ref) {
  return PrefsOfflineSmsRecipientCache();
});

final guardianLocalCacheProvider = Provider<GuardianLocalCache>((ref) {
  return PrefsGuardianLocalCache(
    scopeResolver: () async {
      if (ref.exists(authControllerProvider)) {
        try {
          final authState = ref.read(authControllerProvider);
          final profileId = authState.profile?.id?.trim();
          if (profileId != null && profileId.isNotEmpty) {
            return profileId;
          }
          final phone = authState.profile?.phoneNumber ?? authState.phoneNumber;
          if (phone != null && phone.trim().isNotEmpty) {
            return phone.trim();
          }
        } catch (_) {}
      }
      try {
        return await ref.read(trackingOwnerIdResolverProvider)().timeout(
          const Duration(milliseconds: 50),
          onTimeout: () => 'local_anonymous',
        );
      } catch (_) {
        return 'local_anonymous';
      }
    },
  );
});

final syncWorkerProvider = Provider<SyncWorker>((ref) {
  return SyncWorker(
    persistence: ref.read(trackingPersistenceRepositoryProvider),
    gateway: ref.read(tripSyncGatewayProvider),
    connectivityService: ref.read(connectivityServiceProvider),
  );
});

final trackingOwnerIdResolverProvider =
    Provider<TrackingOwnerIdResolver>((ref) {
  return () async {
    if (ref.exists(authControllerProvider)) {
      try {
        final profileId = ref.read(authControllerProvider).profile?.id?.trim();
        if (profileId != null && profileId.isNotEmpty) {
          return profileId;
        }
      } catch (_) {
        // Ignore in isolated/test scopes.
      }
    }
    try {
      final tokenStorage = ref.read(tokenStorageProvider);
      final cached = await tokenStorage.getCachedProfile();
      final cachedId = cached?.id?.trim();
      if (cachedId != null && cachedId.isNotEmpty) {
        return cachedId;
      }

      final access = await tokenStorage.getAccessToken();
      final subFromAccess = TokenStorage.extractSubjectFromJwt(access);
      if (subFromAccess != null) return subFromAccess;

      final refresh = await tokenStorage.getRefreshToken();
      final subFromRefresh = TokenStorage.extractSubjectFromJwt(refresh);
      if (subFromRefresh != null) return subFromRefresh;
    } catch (_) {
      // Safe fallback when secure storage is unavailable in unit tests.
    }
    return 'local_anonymous';
  };
});

final activeOfflinePackageResolverProvider =
    Provider<ActiveOfflinePackageResolver>((ref) {
  return (LocationFix? fix) {
    if (!ref.exists(offlineMapControllerProvider)) return null;
    try {
      final saved = ref.read(offlineMapControllerProvider).savedPackages;
      if (saved.isEmpty) return null;
      final routingReady = saved.where((pkg) => pkg.hasRoutingData).toList();
      if (fix != null) {
        for (final pkg in routingReady) {
          final spec = pkg.spec;
          if (fix.latitude >= spec.minLat &&
              fix.latitude <= spec.maxLat &&
              fix.longitude >= spec.minLng &&
              fix.longitude <= spec.maxLng) {
            return spec.id;
          }
        }
        for (final pkg in saved) {
          final spec = pkg.spec;
          if (fix.latitude >= spec.minLat &&
              fix.latitude <= spec.maxLat &&
              fix.longitude >= spec.minLng &&
              fix.longitude <= spec.maxLng) {
            return spec.id;
          }
        }
      }
      return routingReady.isNotEmpty
          ? routingReady.first.spec.id
          : saved.first.spec.id;
    } catch (_) {
      return null;
    }
  };
});

final offlineAreaContextResolverProvider =
    Provider<OfflineAreaContextResolver>((ref) {
  return (LocationFix? fix) {
    if (fix == null || !ref.exists(offlineMapControllerProvider)) return null;
    try {
      final saved = ref.read(offlineMapControllerProvider).savedPackages;
      for (final pkg in saved) {
        final spec = pkg.spec;
        if (fix.latitude >= spec.minLat &&
            fix.latitude <= spec.maxLat &&
            fix.longitude >= spec.minLng &&
            fix.longitude <= spec.maxLng) {
          return '${spec.areaName}, ${spec.city}';
        }
      }
    } catch (_) {}
    return null;
  };
});
