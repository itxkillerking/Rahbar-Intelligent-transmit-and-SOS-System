import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/location_fix.dart';
import '../../domain/models/place_label.dart';
import '../../domain/models/tracking_persistence_models.dart';
import '../../domain/repositories/tracking_persistence_repository.dart';
import '../../domain/services/auto_trip_retention_policy.dart';
import '../local/rahbar_tracking_database.dart';

class SqliteTrackingRepository implements TrackingPersistenceRepository {
  static const List<String> _keyEventDbValues = <String>[
    'trip_started',
    'destination_changed',
    'route_deviation',
    'route_recalculated',
    'trip_paused',
    'trip_resumed',
    'trip_stopped',
    'trip_completed',
    'sos_activated',
    'network_lost',
    'network_restored',
    'gps_lost',
    'gps_restored',
    'movement_stopped',
    'movement_resumed',
    'sos_resolved',
  ];

  static const Duration _baseRetryDelay = Duration(seconds: 30);
  static const Duration _maxRetryDelay = Duration(minutes: 15);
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
      "SELECT COUNT(*) AS cnt FROM sync_outbox WHERE status IN ('pending', 'uploading', 'retry_required')",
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
          isAutoTrip: trip.isAutoTrip,
          isSosLocked: trip.isSosLocked,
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
    String? destinationLabel,
    bool isAutoTrip = false,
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
      destinationLabel: destinationLabel,
      currentRouteVersion: 0,
      offlinePackageId: offlinePackageId,
      isAutoTrip: isAutoTrip,
      isSosLocked: false,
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
        isAutoTrip: existing.isAutoTrip,
        isSosLocked: existing.isSosLocked,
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

      if (eventType == TripEventType.sosActivated ||
          eventType == TripEventType.sosResolved) {
        final existingRows = await txn.query(
          'trips',
          where: 'trip_id = ?',
          whereArgs: [tripId],
          limit: 1,
        );
        if (existingRows.isNotEmpty) {
          final existing = TripRecord.fromMap(existingRows.first);
          final nextTriggeredAt = existing.sosTriggeredAtUtc ?? eventTimeUtc;
          final nextResolvedAt = eventType == TripEventType.sosResolved
              ? eventTimeUtc
              : existing.sosResolvedAtUtc;
          final nextStatus = eventType == TripEventType.sosResolved
              ? TripSosStatus.resolved
              : TripSosStatus.active;
          final nextNote = eventType == TripEventType.sosResolved
              ? (newValue ?? existing.sosResolutionNote)
              : existing.sosResolutionNote;

          await txn.update(
            'trips',
            {
              'is_sos_locked': 1,
              'sos_status': nextStatus.dbValue,
              'sos_triggered_at_utc': nextTriggeredAt.toUtc().toIso8601String(),
              'sos_resolved_at_utc':
                  nextResolvedAt?.toUtc().toIso8601String(),
              'sos_resolution_note': nextNote,
              'updated_at_utc': nowUtc.toIso8601String(),
            },
            where: 'trip_id = ?',
            whereArgs: [tripId],
          );

          final updatedTrip = TripRecord(
            tripId: existing.tripId,
            ownerUserId: existing.ownerUserId,
            status: existing.status,
            startedAtUtc: existing.startedAtUtc,
            endedAtUtc: existing.endedAtUtc,
            originLat: existing.originLat,
            originLng: existing.originLng,
            originLabel: existing.originLabel,
            destinationLat: existing.destinationLat,
            destinationLng: existing.destinationLng,
            destinationLabel: existing.destinationLabel,
            currentRouteVersion: existing.currentRouteVersion,
            offlinePackageId: existing.offlinePackageId,
            isAutoTrip: existing.isAutoTrip,
            isSosLocked: true,
            sosStatus: nextStatus,
            sosTriggeredAtUtc: nextTriggeredAt,
            sosResolvedAtUtc: nextResolvedAt,
            sosResolutionNote: nextNote,
            createdAtUtc: existing.createdAtUtc,
            updatedAtUtc: nowUtc,
          );
          await _insertOutboxRecord(
            txn,
            entityType: OutboxEntityType.trip,
            entityId: updatedTrip.tripId,
            tripId: tripId,
            payload: updatedTrip.toOutboxPayload(operation: 'update'),
            timestampUtc: nowUtc,
          );
        }
      }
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
    String? destinationLabel,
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
      final nextDestLabel = destinationLabel ?? existingTrip.destinationLabel;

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
          'destination_label': nextDestLabel,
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
        destinationLabel: nextDestLabel,
        currentRouteVersion: nextVersion,
        offlinePackageId: existingTrip.offlinePackageId,
        isAutoTrip: existingTrip.isAutoTrip,
        isSosLocked: existingTrip.isSosLocked,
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
  Future<TripRecord?> clearTripDestination({
    required String tripId,
    required String ownerUserId,
    LocationFix? fix,
    String? oldValue,
    DateTime? occurredAtUtc,
  }) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final eventTimeUtc = (occurredAtUtc ?? nowUtc).toUtc();

    TripRecord? updatedTrip;
    await db.transaction((txn) async {
      final existingRows = await txn.query(
        'trips',
        where: 'trip_id = ?',
        whereArgs: [tripId],
        limit: 1,
      );
      if (existingRows.isEmpty) return;

      final existingTrip = TripRecord.fromMap(existingRows.first);
      await txn.update(
        'trips',
        {
          'destination_lat': null,
          'destination_lng': null,
          'destination_label': null,
          'updated_at_utc': nowUtc.toIso8601String(),
        },
        where: 'trip_id = ?',
        whereArgs: [tripId],
      );

      updatedTrip = TripRecord(
        tripId: existingTrip.tripId,
        ownerUserId: existingTrip.ownerUserId,
        status: existingTrip.status,
        startedAtUtc: existingTrip.startedAtUtc,
        endedAtUtc: existingTrip.endedAtUtc,
        originLat: existingTrip.originLat,
        originLng: existingTrip.originLng,
        originLabel: existingTrip.originLabel,
        destinationLat: null,
        destinationLng: null,
        destinationLabel: null,
        currentRouteVersion: existingTrip.currentRouteVersion,
        offlinePackageId: existingTrip.offlinePackageId,
        isAutoTrip: existingTrip.isAutoTrip,
        isSosLocked: existingTrip.isSosLocked,
        createdAtUtc: existingTrip.createdAtUtc,
        updatedAtUtc: nowUtc,
      );

      await _insertOutboxRecord(
        txn,
        entityType: OutboxEntityType.trip,
        entityId: updatedTrip!.tripId,
        tripId: tripId,
        payload: updatedTrip!.toOutboxPayload(operation: 'update'),
        timestampUtc: nowUtc,
      );

      final event = TripEventRecord(
        eventId: _uuid.v4(),
        tripId: tripId,
        ownerUserId: ownerUserId,
        eventType: TripEventType.destinationChanged,
        occurredAtUtc: eventTimeUtc,
        latitude: fix?.latitude,
        longitude: fix?.longitude,
        placeLabel: null,
        labelSource: 'unresolved',
        oldValue: oldValue ?? existingTrip.destinationLabel ?? 'destination',
        newValue: 'cleared',
        routeVersionBefore: existingTrip.currentRouteVersion > 0
            ? existingTrip.currentRouteVersion
            : null,
        routeVersionAfter: existingTrip.currentRouteVersion > 0
            ? existingTrip.currentRouteVersion
            : null,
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
      "SELECT COUNT(*) FROM sync_outbox WHERE trip_id = ? AND status IN ('pending', 'uploading', 'retry_required')",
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

    DateTime latest = trip.startedAtUtc;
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

  @override
  Future<List<TripEventRecord>> getUnresolvedKeyEvents({int limit = 10}) async {
    final db = await _database.database;
    final placeholders = List.filled(_keyEventDbValues.length, '?').join(', ');
    final rows = await db.query(
      'trip_events',
      where:
          "(place_label IS NULL OR label_source IN ('unresolved', 'offline_geonames', 'approved_dataset')) AND latitude IS NOT NULL AND longitude IS NOT NULL AND event_type IN ($placeholders)",
      whereArgs: _keyEventDbValues,
      orderBy: 'occurred_at_utc DESC',
      limit: limit,
    );
    return rows.map(TripEventRecord.fromMap).toList();
  }

  @override
  Future<TripEventRecord?> updateEventPlaceLabel({
    required String eventId,
    required ResolvedPlaceLabel resolvedLabel,
  }) async {
    if (!resolvedLabel.canPersistToDatabase) {
      throw ArgumentError(
        'Refusing to persist non-permanent or unresolved label source: ${resolvedLabel.source.dbValue}',
      );
    }

    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc();
    final resolvedAt = (resolvedLabel.resolvedAtUtc ?? nowUtc).toUtc();
    final cleanLabel = resolvedLabel.displayLabel!.trim();

    TripEventRecord? updatedEvent;

    await db.transaction((txn) async {
      final rows = await txn.query(
        'trip_events',
        where: 'event_id = ?',
        whereArgs: [eventId],
        limit: 1,
      );
      if (rows.isEmpty) return;

      final existing = TripEventRecord.fromMap(rows.first);
      // Never downgrade a higher-authority permanent_mapbox label to approved_dataset.
      if (existing.labelSource == PlaceLabelSource.permanentMapbox.dbValue &&
          resolvedLabel.source == PlaceLabelSource.approvedDataset) {
        updatedEvent = existing;
        return;
      }
      if (existing.placeLabel == cleanLabel &&
          existing.labelSource == resolvedLabel.source.dbValue) {
        updatedEvent = existing;
        return;
      }

      updatedEvent = TripEventRecord(
        eventId: existing.eventId,
        tripId: existing.tripId,
        ownerUserId: existing.ownerUserId,
        eventType: existing.eventType,
        occurredAtUtc: existing.occurredAtUtc,
        latitude: existing.latitude,
        longitude: existing.longitude,
        placeLabel: cleanLabel,
        labelSource: resolvedLabel.source.dbValue,
        resolvedAtUtc: resolvedAt,
        oldValue: existing.oldValue,
        newValue: existing.newValue,
        routeVersionBefore: existing.routeVersionBefore,
        routeVersionAfter: existing.routeVersionAfter,
        payloadJson: existing.payloadJson,
        syncStatus: SyncOutboxStatus.pending,
      );

      await txn.update(
        'trip_events',
        {
          'place_label': cleanLabel,
          'label_source': resolvedLabel.source.dbValue,
          'resolved_at_utc': resolvedAt.toIso8601String(),
          'sync_status': SyncOutboxStatus.pending.dbValue,
        },
        where: 'event_id = ?',
        whereArgs: [eventId],
      );

      await _upsertOrEnqueueOutboxRecord(
        txn,
        entityType: OutboxEntityType.tripEvent,
        entityId: updatedEvent!.eventId,
        tripId: updatedEvent!.tripId,
        payload: updatedEvent!.toOutboxPayload(),
        timestampUtc: nowUtc,
      );

      if (existing.eventType == TripEventType.tripStarted ||
          existing.eventType == TripEventType.tripCompleted) {
        final tripRows = await txn.query(
          'trips',
          where: 'trip_id = ?',
          whereArgs: [existing.tripId],
          limit: 1,
        );
        if (tripRows.isNotEmpty) {
          final existingTrip = TripRecord.fromMap(tripRows.first);
          final shouldUpdateOrigin =
              existing.eventType == TripEventType.tripStarted &&
                  (existingTrip.originLabel == null ||
                      existingTrip.originLabel!.trim().isEmpty ||
                      resolvedLabel.source == PlaceLabelSource.permanentMapbox);
          final shouldUpdateDest =
              existing.eventType == TripEventType.tripCompleted &&
                  (existingTrip.destinationLabel == null ||
                      existingTrip.destinationLabel!.trim().isEmpty ||
                      resolvedLabel.source == PlaceLabelSource.permanentMapbox);

          if (shouldUpdateOrigin || shouldUpdateDest) {
            final nextTrip = TripRecord(
              tripId: existingTrip.tripId,
              ownerUserId: existingTrip.ownerUserId,
              status: existingTrip.status,
              startedAtUtc: existingTrip.startedAtUtc,
              endedAtUtc: existingTrip.endedAtUtc,
              originLat: existingTrip.originLat,
              originLng: existingTrip.originLng,
              originLabel:
                  shouldUpdateOrigin ? cleanLabel : existingTrip.originLabel,
              destinationLat: existingTrip.destinationLat,
              destinationLng: existingTrip.destinationLng,
              destinationLabel: shouldUpdateDest
                  ? cleanLabel
                  : existingTrip.destinationLabel,
              currentRouteVersion: existingTrip.currentRouteVersion,
              offlinePackageId: existingTrip.offlinePackageId,
              createdAtUtc: existingTrip.createdAtUtc,
              updatedAtUtc: nowUtc,
            );

            await txn.update(
              'trips',
              {
                'origin_label': nextTrip.originLabel,
                'destination_label': nextTrip.destinationLabel,
                'updated_at_utc': nowUtc.toIso8601String(),
              },
              where: 'trip_id = ?',
              whereArgs: [existingTrip.tripId],
            );

            await _upsertOrEnqueueOutboxRecord(
              txn,
              entityType: OutboxEntityType.trip,
              entityId: nextTrip.tripId,
              tripId: nextTrip.tripId,
              payload: nextTrip.toOutboxPayload(operation: 'update'),
              timestampUtc: nowUtc,
            );
          }
        }
      }
    });

    return updatedEvent;
  }

  @override
  Future<int> resetStaleUploadingOutbox() async {
    final db = await _database.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    int resetCount = 0;

    await db.transaction((txn) async {
      resetCount = await txn.update(
        'sync_outbox',
        {
          'status': SyncOutboxStatus.pending.dbValue,
          'updated_at_utc': nowIso,
        },
        where: "status = 'uploading'",
      );

      await txn.update(
        'track_points',
        {'sync_status': SyncOutboxStatus.pending.dbValue},
        where: "sync_status = 'uploading'",
      );
      await txn.update(
        'trip_events',
        {'sync_status': SyncOutboxStatus.pending.dbValue},
        where: "sync_status = 'uploading'",
      );
    });

    return resetCount;
  }

  @override
  Future<List<SyncOutboxRecord>> getDueOutboxItems({
    DateTime? nowUtc,
    bool includeDeferredRetries = false,
    int limit = 250,
  }) async {
    final db = await _database.database;
    final effectiveNow = (nowUtc ?? DateTime.now().toUtc()).toUtc().toIso8601String();

    final String whereClause;
    final List<Object?> whereArgs;
    if (includeDeferredRetries) {
      whereClause = "status IN ('pending', 'retry_required')";
      whereArgs = const [];
    } else {
      whereClause =
          "status = 'pending' OR (status = 'retry_required' AND (next_retry_at_utc IS NULL OR next_retry_at_utc <= ?))";
      whereArgs = [effectiveNow];
    }

    final rows = await db.query(
      'sync_outbox',
      where: whereClause,
      whereArgs: whereArgs,
      orderBy:
          "CASE entity_type WHEN 'trip' THEN 0 WHEN 'trip_route' THEN 1 WHEN 'trip_event' THEN 2 ELSE 3 END ASC, created_at_utc ASC",
      limit: limit,
    );
    return rows.map(SyncOutboxRecord.fromMap).toList();
  }

  @override
  Future<void> markOutboxItemsUploading(
    List<String> outboxIds, {
    DateTime? nowUtc,
  }) async {
    if (outboxIds.isEmpty) return;
    final db = await _database.database;
    final nowIso = (nowUtc ?? DateTime.now().toUtc()).toUtc().toIso8601String();

    await db.transaction((txn) async {
      final placeholders = List.filled(outboxIds.length, '?').join(', ');
      final rows = await txn.query(
        'sync_outbox',
        columns: ['outbox_id', 'entity_type', 'entity_id'],
        where: 'outbox_id IN ($placeholders)',
        whereArgs: outboxIds,
      );
      if (rows.isEmpty) return;

      await txn.update(
        'sync_outbox',
        {
          'status': SyncOutboxStatus.uploading.dbValue,
          'updated_at_utc': nowIso,
        },
        where: 'outbox_id IN ($placeholders)',
        whereArgs: outboxIds,
      );

      final pointIds = <String>[];
      final eventIds = <String>[];
      for (final row in rows) {
        final type = row['entity_type'] as String?;
        final entityId = row['entity_id'] as String?;
        if (entityId == null) continue;
        if (type == OutboxEntityType.trackPoint.dbValue) {
          pointIds.add(entityId);
        } else if (type == OutboxEntityType.tripEvent.dbValue) {
          eventIds.add(entityId);
        }
      }

      if (pointIds.isNotEmpty) {
        final pPlace = List.filled(pointIds.length, '?').join(', ');
        await txn.update(
          'track_points',
          {'sync_status': SyncOutboxStatus.uploading.dbValue},
          where: 'point_id IN ($pPlace)',
          whereArgs: pointIds,
        );
      }

      if (eventIds.isNotEmpty) {
        final ePlace = List.filled(eventIds.length, '?').join(', ');
        await txn.update(
          'trip_events',
          {'sync_status': SyncOutboxStatus.uploading.dbValue},
          where: 'event_id IN ($ePlace)',
          whereArgs: eventIds,
        );
      }
    });
  }

  @override
  Future<void> applyOutboxSyncResult({
    required List<String> syncedOutboxIds,
    required Map<String, String> failedOutboxErrors,
    DateTime? nowUtc,
  }) async {
    if (syncedOutboxIds.isEmpty && failedOutboxErrors.isEmpty) return;

    final db = await _database.database;
    final effectiveNow = (nowUtc ?? DateTime.now().toUtc()).toUtc();
    final nowIso = effectiveNow.toIso8601String();

    await db.transaction((txn) async {
      final touchedEntities = <({String type, String entityId})>{};

      if (syncedOutboxIds.isNotEmpty) {
        final placeholders = List.filled(syncedOutboxIds.length, '?').join(', ');
        final rows = await txn.query(
          'sync_outbox',
          columns: ['outbox_id', 'entity_type', 'entity_id'],
          where: 'outbox_id IN ($placeholders)',
          whereArgs: syncedOutboxIds,
        );
        for (final row in rows) {
          final type = row['entity_type'] as String?;
          final entityId = row['entity_id'] as String?;
          if (type != null && entityId != null) {
            touchedEntities.add((type: type, entityId: entityId));
          }
        }

        await txn.update(
          'sync_outbox',
          {
            'status': SyncOutboxStatus.synced.dbValue,
            'next_retry_at_utc': null,
            'last_error': null,
            'updated_at_utc': nowIso,
          },
          where: 'outbox_id IN ($placeholders)',
          whereArgs: syncedOutboxIds,
        );
      }

      for (final entry in failedOutboxErrors.entries) {
        final outboxId = entry.key;
        final cleanError = entry.value.length > 240
            ? entry.value.substring(0, 240)
            : entry.value;

        final existingRows = await txn.query(
          'sync_outbox',
          columns: ['entity_type', 'entity_id', 'retry_count'],
          where: 'outbox_id = ?',
          whereArgs: [outboxId],
          limit: 1,
        );
        if (existingRows.isEmpty) continue;

        final row = existingRows.first;
        final type = row['entity_type'] as String?;
        final entityId = row['entity_id'] as String?;
        final nextRetryCount = ((row['retry_count'] as num?)?.toInt() ?? 0) + 1;
        final backoff = computeOutboxBackoff(nextRetryCount);
        final nextRetryIso = effectiveNow.add(backoff).toIso8601String();

        await txn.update(
          'sync_outbox',
          {
            'status': SyncOutboxStatus.retryRequired.dbValue,
            'retry_count': nextRetryCount,
            'next_retry_at_utc': nextRetryIso,
            'last_error': cleanError,
            'updated_at_utc': nowIso,
          },
          where: 'outbox_id = ?',
          whereArgs: [outboxId],
        );

        if (type != null && entityId != null) {
          touchedEntities.add((type: type, entityId: entityId));
        }
      }

      for (final touched in touchedEntities) {
        if (touched.type != OutboxEntityType.trackPoint.dbValue &&
            touched.type != OutboxEntityType.tripEvent.dbValue) {
          continue;
        }

        final related = await txn.query(
          'sync_outbox',
          columns: ['status', 'retry_count'],
          where: 'entity_type = ? AND entity_id = ?',
          whereArgs: [touched.type, touched.entityId],
        );

        var derivedStatus = SyncOutboxStatus.synced;
        var maxRetries = 0;
        for (final r in related) {
          final st = SyncOutboxStatus.fromDbValue(
            (r['status'] as String?) ?? 'pending',
          );
          final retries = (r['retry_count'] as num?)?.toInt() ?? 0;
          if (retries > maxRetries) maxRetries = retries;
          if (st == SyncOutboxStatus.retryRequired) {
            derivedStatus = SyncOutboxStatus.retryRequired;
          } else if (derivedStatus != SyncOutboxStatus.retryRequired &&
              (st == SyncOutboxStatus.pending ||
                  st == SyncOutboxStatus.uploading)) {
            derivedStatus = st;
          }
        }

        if (touched.type == OutboxEntityType.trackPoint.dbValue) {
          await txn.update(
            'track_points',
            {
              'sync_status': derivedStatus.dbValue,
              'retry_count': maxRetries,
            },
            where: 'point_id = ?',
            whereArgs: [touched.entityId],
          );
        } else if (touched.type == OutboxEntityType.tripEvent.dbValue) {
          await txn.update(
            'trip_events',
            {'sync_status': derivedStatus.dbValue},
            where: 'event_id = ?',
            whereArgs: [touched.entityId],
          );
        }
      }
    });
  }

  static Duration computeOutboxBackoff(int retryCount) {
    if (retryCount <= 1) return _baseRetryDelay;
    final shift = (retryCount - 1).clamp(0, 6);
    final rawSeconds = _baseRetryDelay.inSeconds * (1 << shift);
    final clamped = rawSeconds.clamp(
      _baseRetryDelay.inSeconds,
      _maxRetryDelay.inSeconds,
    );
    return Duration(seconds: clamped);
  }

  Future<void> _upsertOrEnqueueOutboxRecord(
    Transaction txn, {
    required OutboxEntityType entityType,
    required String entityId,
    required String tripId,
    required Map<String, dynamic> payload,
    required DateTime timestampUtc,
  }) async {
    final existing = await txn.query(
      'sync_outbox',
      columns: ['outbox_id'],
      where:
          "entity_type = ? AND entity_id = ? AND status IN ('pending', 'retry_required')",
      whereArgs: [entityType.dbValue, entityId],
      orderBy: 'created_at_utc DESC',
      limit: 1,
    );

    if (existing.isNotEmpty) {
      await txn.update(
        'sync_outbox',
        {
          'payload_json': jsonEncode(payload),
          'updated_at_utc': timestampUtc.toUtc().toIso8601String(),
        },
        where: 'outbox_id = ?',
        whereArgs: [existing.first['outbox_id']],
      );
      return;
    }

    await _insertOutboxRecord(
      txn,
      entityType: entityType,
      entityId: entityId,
      tripId: tripId,
      payload: payload,
      timestampUtc: timestampUtc,
    );
  }

  @override
  Future<void> markTripSosLocked(String tripId) async {
    final db = await _database.database;
    final nowUtc = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'trips',
      <String, Object?>{
        'is_sos_locked': 1,
        'updated_at_utc': nowUtc,
      },
      where: 'trip_id = ?',
      whereArgs: [tripId],
    );
  }

  @override
  Future<List<String>> pruneExpiredAutoTrips(
    AutoTripRetentionPolicy policy,
    DateTime nowLocal,
  ) async {
    final db = await _database.database;
    final deletedIds = <String>[];

    await db.transaction((txn) async {
      final tripRows = await txn.query(
        'trips',
        columns: <String>[
          'trip_id',
          'status',
          'started_at_utc',
          'ended_at_utc',
          'is_auto_trip',
          'is_sos_locked',
        ],
      );
      if (tripRows.isEmpty) return;

      final sosEventRows = await txn.query(
        'trip_events',
        distinct: true,
        columns: <String>['trip_id'],
        where: 'event_type = ?',
        whereArgs: const <Object?>['sos_activated'],
      );
      final sosEventTripIds = sosEventRows
          .map((r) => r['trip_id']?.toString())
          .whereType<String>()
          .toSet();

      final candidates = <AutoTripRetentionRecord>[];
      for (final row in tripRows) {
        final tripId = row['trip_id'] as String;
        final status = row['status'] as String;
        final startedStr = row['started_at_utc'] as String;
        final endedStr = row['ended_at_utc'] as String?;
        final isAutoTrip = ((row['is_auto_trip'] as num?)?.toInt() ?? 0) == 1;
        final isSosLockedFlag =
            ((row['is_sos_locked'] as num?)?.toInt() ?? 0) == 1;

        candidates.add(
          AutoTripRetentionRecord(
            tripId: tripId,
            isAutoTrip: isAutoTrip,
            hasSosEvent: isSosLockedFlag || sosEventTripIds.contains(tripId),
            isActive: status == 'active' || status == 'paused',
            startedAtUtc: DateTime.parse(startedStr).toUtc(),
            endedAtUtc:
                endedStr != null ? DateTime.parse(endedStr).toUtc() : null,
          ),
        );
      }

      final expired = policy.selectExpiredTripIds(candidates, nowLocal);
      for (final tripId in expired) {
        await txn.delete(
          'sync_outbox',
          where: 'trip_id = ?',
          whereArgs: [tripId],
        );
        await txn.delete(
          'track_points',
          where: 'trip_id = ?',
          whereArgs: [tripId],
        );
        await txn.delete(
          'trip_routes',
          where: 'trip_id = ?',
          whereArgs: [tripId],
        );
        await txn.delete(
          'trip_events',
          where: 'trip_id = ?',
          whereArgs: [tripId],
        );
        await txn.delete(
          'trips',
          where: 'trip_id = ?',
          whereArgs: [tripId],
        );
        deletedIds.add(tripId);
      }
    });

    return List<String>.unmodifiable(deletedIds);
  }
}
