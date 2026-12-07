import '../models/location_fix.dart';
import '../models/tracking_persistence_models.dart';

abstract class TrackingPersistenceRepository {
  Future<int> countPendingOutbox();

  Future<TripRecord?> getOpenTrip();

  Future<List<TripHistorySummary>> loadTripHistory({
    String? ownerUserId,
    int limit = 25,
  });

  Future<TripHistorySummary?> getTripDetails(String tripId);

  Future<List<TrackPointRecord>> getTrackPointsForTrip(String tripId);

  Future<List<SyncOutboxRecord>> getOutboxItemsForTrip(String tripId);

  Future<List<TripRecord>> reconcileInterruptedTrips({
    required bool isLocationServiceRunning,
  });

  Future<TripRecord> createTripAndStartEvent({
    required String ownerUserId,
    DateTime? startedAtUtc,
    LocationFix? initialFix,
    String? offlinePackageId,
    double? originLat,
    double? originLng,
    double? destinationLat,
    double? destinationLng,
  });

  Future<TrackPointRecord> appendTrackPoint({
    required String tripId,
    required LocationFix fix,
  });

  Future<TripRecord> transitionTripStatusAndEvent({
    required String tripId,
    required String ownerUserId,
    required TripStatus nextStatus,
    required TripEventType eventType,
    LocationFix? fix,
    DateTime? occurredAtUtc,
    Map<String, dynamic>? extraPayload,
  });

  Future<TripEventRecord> appendTripEvent({
    required String tripId,
    required String ownerUserId,
    required TripEventType eventType,
    DateTime? occurredAtUtc,
    LocationFix? fix,
    String? oldValue,
    String? newValue,
    int? routeVersionBefore,
    int? routeVersionAfter,
    Map<String, dynamic>? extraPayload,
  });

  Future<TripRouteRecord> appendRouteSnapshotAndEvent({
    required String tripId,
    required String ownerUserId,
    required TripEventType eventType,
    DateTime? occurredAtUtc,
    required double originLat,
    required double originLng,
    required double destinationLat,
    required double destinationLng,
    required String geometryJson,
    required double distanceMeters,
    required double durationSeconds,
    required String routerOrigin,
    LocationFix? fix,
    String? oldValue,
    String? newValue,
  });
}
