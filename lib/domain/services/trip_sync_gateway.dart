import '../models/sync_models.dart';

abstract class TripSyncGateway {
  Future<bool> hasActiveSession();

  Future<String?> getCurrentAuthenticatedUserId();

  Future<TripSyncAckResponse> upsertTrip(Map<String, dynamic> tripPayload);

  Future<TripSyncAckResponse> uploadTrackPointsBatch(
    String tripId,
    List<Map<String, dynamic>> points,
  );

  Future<TripSyncAckResponse> uploadTripEventsBatch(
    String tripId,
    List<Map<String, dynamic>> events,
  );

  Future<TripSyncAckResponse> uploadTripRoutesBatch(
    String tripId,
    List<Map<String, dynamic>> routes,
  );
}
