import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rahbar/application/sync_worker.dart';
import 'package:rahbar/data/local/rahbar_tracking_database.dart';
import 'package:rahbar/data/repositories/sqlite_tracking_repository.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/sync_models.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/trip_sync_gateway.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeConnectivity implements ConnectivityService {
  List<ConnectivityResult> results = [ConnectivityResult.wifi];

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => results;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _FakeTripSyncGateway implements TripSyncGateway {
  bool authenticated = true;
  String? currentUserId = 'owner-uuid-1';
  List<String> callOrder = [];

  TripSyncAckResponse Function(Map<String, dynamic>)? onUpsertTrip;
  TripSyncAckResponse Function(String, List<Map<String, dynamic>>)? onUploadPoints;
  TripSyncAckResponse Function(String, List<Map<String, dynamic>>)? onUploadEvents;
  TripSyncAckResponse Function(String, List<Map<String, dynamic>>)? onUploadRoutes;

  @override
  Future<bool> hasActiveSession() async => authenticated;

  @override
  Future<String?> getCurrentAuthenticatedUserId() async => currentUserId;

  @override
  Future<TripSyncAckResponse> upsertTrip(Map<String, dynamic> tripPayload) async {
    callOrder.add('trip:${tripPayload['trip_id']}');
    if (onUpsertTrip != null) return onUpsertTrip!(tripPayload);
    final id = tripPayload['trip_id'].toString();
    return TripSyncAckResponse(tripId: id, acceptedIds: [id]);
  }

  @override
  Future<TripSyncAckResponse> uploadTrackPointsBatch(
    String tripId,
    List<Map<String, dynamic>> points,
  ) async {
    callOrder.add('points:$tripId:${points.length}');
    if (onUploadPoints != null) return onUploadPoints!(tripId, points);
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: points.map((p) => p['point_id'].toString()).toList(),
    );
  }

  @override
  Future<TripSyncAckResponse> uploadTripEventsBatch(
    String tripId,
    List<Map<String, dynamic>> events,
  ) async {
    callOrder.add('events:$tripId:${events.length}');
    if (onUploadEvents != null) return onUploadEvents!(tripId, events);
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: events.map((e) => e['event_id'].toString()).toList(),
    );
  }

  @override
  Future<TripSyncAckResponse> uploadTripRoutesBatch(
    String tripId,
    List<Map<String, dynamic>> routes,
  ) async {
    callOrder.add('routes:$tripId:${routes.length}');
    if (onUploadRoutes != null) return onUploadRoutes!(tripId, routes);
    return TripSyncAckResponse(
      tripId: tripId,
      acceptedIds: routes.map((r) => r['route_id'].toString()).toList(),
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Directory tempDir;
  late RahbarTrackingDatabase db;
  late SqliteTrackingRepository repo;
  late _FakeConnectivity connectivity;
  late _FakeTripSyncGateway gateway;
  late DateTime fakeNow;
  late SyncWorker worker;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('rahbar_sync_worker_test_');
    db = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: p.join(tempDir.path, 'sync_worker.db'),
    );
    repo = SqliteTrackingRepository(database: db);
    connectivity = _FakeConnectivity();
    gateway = _FakeTripSyncGateway();
    fakeNow = DateTime.utc(2026, 12, 8, 10, 0, 0);
    worker = SyncWorker(
      persistence: repo,
      gateway: gateway,
      connectivityService: connectivity,
      clock: () => fakeNow,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('defers cleanly when offline or unauthenticated without changing outbox state', () async {
    final trip = await repo.createTripAndStartEvent(ownerUserId: 'local_anonymous');
    await repo.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: fakeNow,
      ),
    );

    connectivity.results = [ConnectivityResult.none];
    final offlineSummary = await worker.runSync();
    expect(offlineSummary.status, SyncRunStatus.deferredOffline);
    expect(offlineSummary.pendingRemaining, 3);
    expect(gateway.callOrder, isEmpty);

    connectivity.results = [ConnectivityResult.wifi];
    gateway.authenticated = false;
    final unauthSummary = await worker.runSync();
    expect(unauthSummary.status, SyncRunStatus.deferredUnauthenticated);
    expect(unauthSummary.pendingRemaining, 3);
    expect(gateway.callOrder, isEmpty);

    final outbox = await repo.getOutboxItemsForTrip(trip.tripId);
    expect(outbox.every((row) => row.status == SyncOutboxStatus.pending), isTrue);
  });

  test('uploads trip -> routes -> events -> points in strict order and honors partial ACKs + backoff', () async {
    final trip = await repo.createTripAndStartEvent(ownerUserId: 'owner-uuid-1');
    await repo.appendRouteSnapshotAndEvent(
      tripId: trip.tripId,
      ownerUserId: 'owner-uuid-1',
      eventType: TripEventType.destinationChanged,
      originLat: 31.5204,
      originLng: 74.3587,
      destinationLat: 31.5497,
      destinationLng: 74.3436,
      geometryJson: '[[74.35,31.52],[74.34,31.54]]',
      distanceMeters: 3500,
      durationSeconds: 300,
      routerOrigin: 'mapbox_offline',
    );
    final p1 = await repo.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 6.0,
        timestamp: fakeNow,
      ),
    );
    final p2 = await repo.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5214,
        longitude: 74.3587,
        accuracyMeters: 6.0,
        timestamp: fakeNow.add(const Duration(seconds: 5)),
      ),
    );

    gateway.onUploadPoints = (tripId, points) {
      return TripSyncAckResponse(
        tripId: tripId,
        acceptedIds: const [],
        duplicateIds: [p1.pointId],
        rejected: [
          RejectedSyncRecord(id: p2.pointId, reason: 'temporary_conflict'),
        ],
      );
    };

    final summary = await worker.runSync();
    expect(summary.status, SyncRunStatus.retryScheduled);
    expect(summary.syncedCount, 6);
    expect(summary.retryCount, 1);
    expect(summary.pendingRemaining, 1);

    // Ordering check: trips ran first, then routes, events, points
    final firstTripIdx = gateway.callOrder.indexWhere((c) => c.startsWith('trip:'));
    final firstRouteIdx = gateway.callOrder.indexWhere((c) => c.startsWith('routes:'));
    final firstEventIdx = gateway.callOrder.indexWhere((c) => c.startsWith('events:'));
    final firstPointsIdx = gateway.callOrder.indexWhere((c) => c.startsWith('points:'));
    expect(firstTripIdx, 0);
    expect(firstRouteIdx, greaterThan(firstTripIdx));
    expect(firstEventIdx, greaterThan(firstRouteIdx));
    expect(firstPointsIdx, greaterThan(firstEventIdx));

    // Verify backoff scheduled on p2 while p1 synced
    final pointsAfter = await repo.getTrackPointsForTrip(trip.tripId);
    expect(pointsAfter.first.syncStatus, SyncOutboxStatus.synced);
    expect(pointsAfter.last.syncStatus, SyncOutboxStatus.retryRequired);
    expect(pointsAfter.last.retryCount, 1);

    // Before backoff window elapses, non-forced run skips deferred retry
    final skippedDue = await worker.runSync(forceRetry: false);
    expect(skippedDue.syncedCount, 0);
    expect(skippedDue.pendingRemaining, 1);

    // Manual Sync Now (forceRetry: true) retries immediately even before backoff window
    gateway.onUploadPoints = null;
    final forcedSummary = await worker.runSync(forceRetry: true);
    expect(forcedSummary.status, SyncRunStatus.synced);
    expect(forcedSummary.syncedCount, 1);
    expect(forcedSummary.pendingRemaining, 0);
  });

  test('resets stale uploading rows from crashed runs and skips trips owned by a different user UUID', () async {
    final myTrip = await repo.createTripAndStartEvent(ownerUserId: 'owner-uuid-1');
    final otherTrip = await repo.createTripAndStartEvent(ownerUserId: 'other-user-999');

    final myOutbox = await repo.getOutboxItemsForTrip(myTrip.tripId);
    await repo.markOutboxItemsUploading(myOutbox.map((e) => e.outboxId).toList());

    final summary = await worker.runSync();
    expect(summary.syncedCount, myOutbox.length);

    final myAfter = await repo.getOutboxItemsForTrip(myTrip.tripId);
    final otherAfter = await repo.getOutboxItemsForTrip(otherTrip.tripId);
    expect(myAfter.every((e) => e.status == SyncOutboxStatus.synced), isTrue);
    expect(otherAfter.every((e) => e.status == SyncOutboxStatus.pending), isTrue);
  });
}
