import '../models/location_fix.dart';
import '../models/place_label.dart';
import '../models/tracking_persistence_models.dart';
import '../services/auto_trip_retention_policy.dart';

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
    String? destinationLabel,
    bool isAutoTrip = false,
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
    String? destinationLabel,
  });

  Future<TripRecord?> clearTripDestination({
    required String tripId,
    required String ownerUserId,
    LocationFix? fix,
    String? oldValue,
    DateTime? occurredAtUtc,
  });

  // Batch 7: Persistent reverse-geocoded place labels (permanent/approved only)
  Future<List<TripEventRecord>> getUnresolvedKeyEvents({int limit = 10});

  Future<TripEventRecord?> updateEventPlaceLabel({
    required String eventId,
    required ResolvedPlaceLabel resolvedLabel,
  });

  // Batch 8: Transactional outbox sync lifecycle
  Future<int> resetStaleUploadingOutbox();

  Future<List<SyncOutboxRecord>> getDueOutboxItems({
    DateTime? nowUtc,
    bool includeDeferredRetries = false,
    int limit = 250,
  });

  Future<void> markOutboxItemsUploading(
    List<String> outboxIds, {
    DateTime? nowUtc,
  });

  Future<void> applyOutboxSyncResult({
    required List<String> syncedOutboxIds,
    required Map<String, String> failedOutboxErrors,
    DateTime? nowUtc,
  });

  // Batch 2C: Smart auto-trip SOS lock & 24h retention cleanup
  Future<void> markTripSosLocked(String tripId);

  Future<List<String>> pruneExpiredAutoTrips(
    AutoTripRetentionPolicy policy,
    DateTime nowLocal,
  );
}
