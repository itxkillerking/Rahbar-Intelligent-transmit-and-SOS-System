import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/location_fix.dart';
import '../../domain/models/tracking_persistence_models.dart';
import '../../domain/repositories/tracking_persistence_repository.dart';
import '../local/rahbar_tracking_database.dart';

class SqliteTrackingRepository implements TrackingPersistenceRepository {
  final RahbarTrackingDatabase _database;
  final Uuid _uuid;

  SqliteTrackingRepository({
    required RahbarTrackingDatabase database,
    Uuid uuid = const Uuid(),
  })  : _database = database,
        _uuid = uuid;

  @override
  Future<int> countPendingOutbox() async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM sync_outbox WHERE status IN ('pending', 'retry_required')",
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  @override
  Future<TripRecord?> getOpenTrip() async {
    final db = await _database.database;
    final rows = await db.query(
      'trips',
      where: "status IN ('active', 'paused')",
      orderBy: 'started_at_utc DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return TripRecord.fromMap(rows.first);
  }

  @override
  Future<List<TripRecord>> reconcileInterruptedTrips({
    required bool isLocationServiceRunning,
  }) async {
    if (isLocationServiceRunning) {
      return const [];
    }

    final db = await _database.database;
    final reconciled = <TripRecord>[];
    final nowUtc = DateTime.now().toUtc();

    await db.transaction((txn) async {
      final openRows = await txn.query(
        'trips',
        where: "status IN ('active', 'paused')",
        orderBy: 'started_at_utc ASC',
      );
      if (openRows.isEmpty) return;

      for (final row in openRows) {
        final trip = TripRecord.fromMap(row);
        final lastActivityUtc = await _findLatestTripTimestamp(txn, trip);

        await txn.update(
          'trips',
          {
            'status': TripStatus.needsAttention.dbValue,
            'ended_at_utc': lastActivityUtc.toUtc().toIso8601String(),
            'updated_at_utc': nowUtc.toIso8601String(),
          },
          where: 'trip_id = ?',
          whereArgs: [trip.tripId],
        );

        final updatedTrip = TripRecord(
          tripId: trip.tripId,
          ownerUserId: trip.ownerUserId,
          status: TripStatus.needsAttention,
          startedAtUtc: trip.startedAtUtc,
          endedAtUtc: lastActivityUtc,
          originLat: trip.originLat,
          originLng: trip.originLng,
          originLabel: trip.originLabel,
          destinationLat: trip.destinationLat,
          destinationLng: trip.destinationLng,
          destinationLabel: trip.destinationLabel,
          currentRouteVersion: trip.currentRouteVersion,
          offlinePackageId: trip.offlinePackageId,
          createdAtUtc: trip.createdAtUtc,
          updatedAtUtc: nowUtc,
        );

        await _insertOutboxRecord(
          txn,
          entityType: OutboxEntityType.trip,
          entityId: updatedTrip.tripId,
          tripId: updatedTrip.tripId,
          payload: updatedTrip.toOutboxPayload(operation: 'update'),
          timestampUtc: nowUtc,
        );

        reconciled.add(updatedTrip);
      }
    });

    return reconciled;
  }

  @override
  Future<TripRecord> createTripAndStartEvent({
    required String ownerUserId,
    DateTime? startedAtUtc,
    LocationFix? initialFix,
    String? offlinePackageId,
    double? originLat,
    double? originLng,
    double? destinationLat,
    double? destinationLng,
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final startTimeUtc = (startedAtUtc ?? nowUtc).toUtc();
    final tripId = _uuid.v4();
    final startLat = originLat ?? initialFix?.latitude;
    final startLng = originLng ?? initialFix?.longitude;

    final trip = TripRecord(
      tripId: tripId,
      ownerUserId: ownerUserId,
      status: TripStatus.active,
      startedAtUtc: startTimeUtc,
      originLat: startLat,
      originLng: startLng,
      destinationLat: destinationLat,
      destinationLng: destinationLng,
      currentRouteVersion: 0,
      offlinePackageId: offlinePackageId,
      createdAtUtc: nowUtc,
      updatedAtUtc: nowUtc,
    );

    final startEvent = TripEventRecord(
      eventId: _uuid.v4(),
      tripId: tripId,
      ownerUserId: ownerUserId,
      eventType: TripEventType.tripStarted,
      occurredAtUtc: startTimeUtc,
      latitude: startLat,
      longitude: startLng,
      placeLabel: null,
      labelSource: 'unresolved',
      syncStatus: SyncOutboxStatus.pending,
    );

    await db.transaction((txn) async {
      await txn.insert('trips', trip.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.trip,
        entityId: trip.tripId,
        tripId: trip.tripId,
        payload: trip.toOutboxPayload(operation: 'create'),
        timestampUtc: nowUtc,
      );

      await txn.insert('trip_events', startEvent.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripEvent,
        entityId: startEvent.eventId,
        tripId: trip.tripId,
        payload: startEvent.toOutboxPayload(),
        timestampUtc: nowUtc,
      );
    });

    return trip;
  }

  @override
  Future<TrackPointRecord> appendTrackPoint({
    required String tripId,
    required LocationFix fix,
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final pointId = _uuid.v4();

    late TrackPointRecord insertedPoint;

    await db.transaction((txn) async {
      final seqRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(sequence_no), 0) AS max_seq FROM track_points WHERE trip_id = ?',
        [tripId],
      );
      final maxSeq = Sqflite.firstIntValue(seqRows) ?? 0;

      insertedPoint = TrackPointRecord(
        pointId: pointId,
        tripId: tripId,
        sequenceNo: maxSeq + 1,
        capturedAtUtc: fix.timestamp.toUtc(),
        latitude: fix.latitude,
        longitude: fix.longitude,
        accuracyMeters: fix.accuracyMeters,
        speedMps: fix.speedMetersPerSec,
        bearingDeg: fix.headingDegrees,
        altitudeMeters: fix.altitudeMeters,
        provider: fix.provider,
        isMocked: fix.isMock,
        syncStatus: SyncOutboxStatus.pending,
        retryCount: 0,
      );

      await txn.insert('track_points', insertedPoint.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.trackPoint,
        entityId: insertedPoint.pointId,
        tripId: tripId,
        payload: insertedPoint.toOutboxPayload(),
        timestampUtc: nowUtc,
      );
    });

    return insertedPoint;
  }

  @override
  Future<TripRecord> transitionTripStatusAndEvent({
    required String tripId,
    required String ownerUserId,
    required TripStatus nextStatus,
    required TripEventType eventType,
    LocationFix? fix,
    DateTime? occurredAtUtc,
    Map<String, dynamic>? extraPayload,
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final eventTimeUtc = (occurredAtUtc ?? nowUtc).toUtc();

    final isTerminal = nextStatus == TripStatus.stopped ||
        nextStatus == TripStatus.completed ||
        nextStatus == TripStatus.cancelled ||
        nextStatus == TripStatus.needsAttention;

    late TripRecord updatedTrip;

    await db.transaction((txn) async {
      final existingRows = await txn.query(
        'trips',
        where: 'trip_id = ?',
        whereArgs: [tripId],
        limit: 1,
      );
      if (existingRows.isEmpty) {
        throw StateError('Cannot transition missing trip: $tripId');
      }

      final existing = TripRecord.fromMap(existingRows.first);
      final nextEndedAt = isTerminal ? eventTimeUtc : null;

      await txn.update(
        'trips',
        {
          'status': nextStatus.dbValue,
          'ended_at_utc': nextEndedAt?.toIso8601String(),
          'updated_at_utc': nowUtc.toIso8601String(),
        },
        where: 'trip_id = ?',
        whereArgs: [tripId],
      );

      updatedTrip = TripRecord(
        tripId: existing.tripId,
        ownerUserId: existing.ownerUserId,
        status: nextStatus,
        startedAtUtc: existing.startedAtUtc,
        endedAtUtc: nextEndedAt,
        originLat: existing.originLat,
        originLng: existing.originLng,
        originLabel: existing.originLabel,
        destinationLat: existing.destinationLat,
        destinationLng: existing.destinationLng,
        destinationLabel: existing.destinationLabel,
        currentRouteVersion: existing.currentRouteVersion,
        offlinePackageId: existing.offlinePackageId,
        createdAtUtc: existing.createdAtUtc,
        updatedAtUtc: nowUtc,
      );

      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.trip,
        entityId: updatedTrip.tripId,
        tripId: updatedTrip.tripId,
        payload: updatedTrip.toOutboxPayload(operation: 'update'),
        timestampUtc: nowUtc,
      );

      final event = TripEventRecord(
        eventId: _uuid.v4(),
        tripId: tripId,
        ownerUserId: ownerUserId,
        eventType: eventType,
        occurredAtUtc: eventTimeUtc,
        latitude: fix?.latitude,
        longitude: fix?.longitude,
        placeLabel: null,
        labelSource: 'unresolved',
        payloadJson: extraPayload != null ? jsonEncode(extraPayload) : null,
        syncStatus: SyncOutboxStatus.pending,
      );

      await txn.insert('trip_events', event.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripEvent,
        entityId: event.eventId,
        tripId: tripId,
        payload: event.toOutboxPayload(),
        timestampUtc: nowUtc,
      );
    });

    return updatedTrip;
  }

  @override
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
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final eventTimeUtc = (occurredAtUtc ?? nowUtc).toUtc();

    final event = TripEventRecord(
      eventId: _uuid.v4(),
      tripId: tripId,
      ownerUserId: ownerUserId,
      eventType: eventType,
      occurredAtUtc: eventTimeUtc,
      latitude: fix?.latitude,
      longitude: fix?.longitude,
      placeLabel: null,
      labelSource: 'unresolved',
      oldValue: oldValue,
      newValue: newValue,
      routeVersionBefore: routeVersionBefore,
      routeVersionAfter: routeVersionAfter,
      payloadJson: extraPayload != null ? jsonEncode(extraPayload) : null,
      syncStatus: SyncOutboxStatus.pending,
    );

    await db.transaction((txn) async {
      await txn.insert('trip_events', event.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripEvent,
        entityId: event.eventId,
        tripId: tripId,
        payload: event.toOutboxPayload(),
        timestampUtc: nowUtc,
      );
    });

    return event;
  }

  @override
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
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final eventTimeUtc = (occurredAtUtc ?? nowUtc).toUtc();

    late TripRouteRecord insertedRoute;

    await db.transaction((txn) async {
      final existingRows = await txn.query(
        'trips',
        where: 'trip_id = ?',
        whereArgs: [tripId],
        limit: 1,
      );
      if (existingRows.isEmpty) {
        throw StateError('Cannot add route snapshot for missing trip: $tripId');
      }

      final existingTrip = TripRecord.fromMap(existingRows.first);
      final prevVersion = existingTrip.currentRouteVersion;
      final nextVersion = prevVersion + 1;

      insertedRoute = TripRouteRecord(
        routeId: _uuid.v4(),
        tripId: tripId,
        versionNo: nextVersion,
        originLat: originLat,
        originLng: originLng,
        destinationLat: destinationLat,
        destinationLng: destinationLng,
        geometryJson: geometryJson,
        distanceMeters: distanceMeters,
        durationSeconds: durationSeconds,
        routerOrigin: routerOrigin,
        createdAtUtc: nowUtc,
      );

      await txn.insert('trip_routes', insertedRoute.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripRoute,
        entityId: insertedRoute.routeId,
        tripId: tripId,
        payload: insertedRoute.toOutboxPayload(),
        timestampUtc: nowUtc,
      );

      await txn.update(
        'trips',
        {
          'current_route_version': nextVersion,
          'destination_lat': destinationLat,
          'destination_lng': destinationLng,
          'updated_at_utc': nowUtc.toIso8601String(),
        },
        where: 'trip_id = ?',
        whereArgs: [tripId],
      );

      final updatedTrip = TripRecord(
        tripId: existingTrip.tripId,
        ownerUserId: existingTrip.ownerUserId,
        status: existingTrip.status,
        startedAtUtc: existingTrip.startedAtUtc,
        endedAtUtc: existingTrip.endedAtUtc,
        originLat: existingTrip.originLat,
        originLng: existingTrip.originLng,
        originLabel: existingTrip.originLabel,
        destinationLat: destinationLat,
        destinationLng: destinationLng,
        destinationLabel: existingTrip.destinationLabel,
        currentRouteVersion: nextVersion,
        offlinePackageId: existingTrip.offlinePackageId,
        createdAtUtc: existingTrip.createdAtUtc,
        updatedAtUtc: nowUtc,
      );

      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.trip,
        entityId: updatedTrip.tripId,
        tripId: updatedTrip.tripId,
        payload: updatedTrip.toOutboxPayload(operation: 'update'),
        timestampUtc: nowUtc,
      );

      final event = TripEventRecord(
        eventId: _uuid.v4(),
        tripId: tripId,
        ownerUserId: ownerUserId,
        eventType: eventType,
        occurredAtUtc: eventTimeUtc,
        latitude: fix?.latitude,
        longitude: fix?.longitude,
        placeLabel: null,
        labelSource: 'unresolved',
        oldValue: oldValue,
        newValue: newValue,
        routeVersionBefore: prevVersion > 0 ? prevVersion : null,
        routeVersionAfter: nextVersion,
        syncStatus: SyncOutboxStatus.pending,
      );

      await txn.insert('trip_events', event.toMap());
      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripEvent,
        entityId: event.eventId,
        tripId: tripId,
        payload: event.toOutboxPayload(),
        timestampUtc: nowUtc,
      );
    });

    return insertedRoute;
  }

  @override
  Future<List<TripHistorySummary>> loadTripHistory({
    String? ownerUserId,
    int limit = 25,
  }) async {
    final db = await _database.database;
    final tripRows = await db.query(
      'trips',
      where: ownerUserId != null ? 'owner_user_id = ?' : null,
      whereArgs: ownerUserId != null ? [ownerUserId] : null,
      orderBy: 'started_at_utc DESC',
      limit: limit,
    );

    final summaries = <TripHistorySummary>[];
    for (final row in tripRows) {
      final trip = TripRecord.fromMap(row);
      final details = await _loadSummaryForTrip(db, trip);
      summaries.add(details);
    }
    return summaries;
  }

  @override
  Future<TripHistorySummary?> getTripDetails(String tripId) async {
    final db = await _database.database;
    final rows = await db.query(
      'trips',
      where: 'trip_id = ?',
      whereArgs: [tripId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _loadSummaryForTrip(db, TripRecord.fromMap(rows.first));
  }

  @override
  Future<List<TrackPointRecord>> getTrackPointsForTrip(String tripId) async {
    final db = await _database.database;
    final rows = await db.query(
      'track_points',
      where: 'trip_id = ?',
      whereArgs: [tripId],
      orderBy: 'sequence_no ASC',
    );
    return rows.map(TrackPointRecord.fromMap).toList();
  }

  @override
  Future<List<SyncOutboxRecord>> getOutboxItemsForTrip(String tripId) async {
    final db = await _database.database;
    final rows = await db.query(
      'sync_outbox',
      where: 'trip_id = ?',
      whereArgs: [tripId],
      orderBy: 'created_at_utc ASC',
    );
    return rows.map(SyncOutboxRecord.fromMap).toList();
  }

  Future<TripHistorySummary> _loadSummaryForTrip(
    DatabaseExecutor db,
    TripRecord trip,
  ) async {
    final pointCountRows = await db.rawQuery(
      'SELECT COUNT(*) FROM track_points WHERE trip_id = ?',
      [trip.tripId],
    );
    final pendingOutboxRows = await db.rawQuery(
      "SELECT COUNT(*) FROM sync_outbox WHERE trip_id = ? AND status IN ('pending', 'retry_required')",
      [trip.tripId],
    );
    final eventRows = await db.query(
      'trip_events',
      where: 'trip_id = ?',
      whereArgs: [trip.tripId],
      orderBy: 'occurred_at_utc ASC, rowid ASC',
    );
    final routeRows = await db.query(
      'trip_routes',
      where: 'trip_id = ?',
      whereArgs: [trip.tripId],
      orderBy: 'version_no ASC',
    );

    final events = eventRows.map(TripEventRecord.fromMap).toList();
    final routes = routeRows.map(TripRouteRecord.fromMap).toList();

    return TripHistorySummary(
      trip: trip,
      pointCount: Sqflite.firstIntValue(pointCountRows) ?? 0,
      eventCount: events.length,
      pendingOutboxCount: Sqflite.firstIntValue(pendingOutboxRows) ?? 0,
      events: events,
      routes: routes,
    );
  }

  Future<void> _insertOutboxRecord(
    Transaction txn, {
    required OutboxEntityType entityType,
    required String entityId,
    required String tripId,
    required Map<String, dynamic> payload,
    required DateTime timestampUtc,
  }) async {
    final outbox = SyncOutboxRecord(
      outboxId: _uuid.v4(),
      entityType: entityType,
      entityId: entityId,
      tripId: tripId,
      payloadJson: jsonEncode(payload),
      status: SyncOutboxStatus.pending,
      retryCount: 0,
      createdAtUtc: timestampUtc,
      updatedAtUtc: timestampUtc,
    );
    await txn.insert('sync_outbox', outbox.toMap());
  }

  Future<DateTime> _findLatestTripTimestamp(
    Transaction txn,
    TripRecord trip,
  ) async {
    final pointRows = await txn.rawQuery(
      'SELECT MAX(captured_at_utc) AS last_ts FROM track_points WHERE trip_id = ?',
      [trip.tripId],
    );
    final eventRows = await txn.rawQuery(
      'SELECT MAX(occurred_at_utc) AS last_ts FROM trip_events WHERE trip_id = ?',
      [trip.tripId],
    );

    DateTime latest = trip.updatedAtUtc;
    for (final rows in [pointRows, eventRows]) {
      final raw = rows.isNotEmpty ? rows.first['last_ts'] as String? : null;
      if (raw != null) {
        final parsed = DateTime.tryParse(raw)?.toUtc();
        if (parsed != null && parsed.isAfter(latest)) {
          latest = parsed;
        }
      }
    }
    return latest;
  }
}
