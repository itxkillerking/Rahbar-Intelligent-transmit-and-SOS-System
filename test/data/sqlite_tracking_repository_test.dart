import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rahbar/data/local/rahbar_tracking_database.dart';
import 'package:rahbar/data/repositories/sqlite_tracking_repository.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late Directory tempDir;
  late String dbPath;
  late RahbarTrackingDatabase trackingDb;
  late SqliteTrackingRepository repository;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('rahbar_sqlite_repo_test_');
    dbPath = p.join(tempDir.path, 'tracking_test.db');
    trackingDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    repository = SqliteTrackingRepository(database: trackingDb);
  });

  tearDown(() async {
    await trackingDb.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('initializes schema, PRAGMAs, foreign keys, and indexes', () async {
    final db = await trackingDb.database;

    final fkRows = await db.rawQuery('PRAGMA foreign_keys');
    expect(Sqflite.firstIntValue(fkRows), 1);

    final journalRows = await db.rawQuery('PRAGMA journal_mode');
    final mode = journalRows.first.values.first.toString().toLowerCase();
    expect(mode, anyOf('wal', 'delete', 'memory'));

    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final tableNames = tables.map((r) => r['name'] as String).toSet();
    expect(
      tableNames,
      containsAll([
        'trips',
        'track_points',
        'trip_routes',
        'trip_events',
        'sync_outbox',
      ]),
    );

    final indexes = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    final indexNames = indexes.map((r) => r['name'] as String).toSet();
    expect(
      indexNames,
      containsAll([
        'idx_trips_owner_started',
        'idx_track_points_trip_seq',
        'idx_trip_routes_trip_ver',
        'idx_trip_events_trip_time',
        'idx_sync_outbox_status_created',
        'idx_sync_outbox_trip_status',
      ]),
    );
  });

  test(
      'commits trips, monotonic track points, and outbox rows atomically with operation create/update tags',
      () async {
    final initialFix = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 8.0,
      timestamp: DateTime.utc(2026, 12, 7, 10, 0, 0),
      provider: 'fused',
    );

    final trip = await repository.createTripAndStartEvent(
      ownerUserId: 'user-uuid-001',
      initialFix: initialFix,
      offlinePackageId: 'pk-punjab-lahore',
    );
    expect(trip.status, TripStatus.active);
    expect(trip.ownerUserId, 'user-uuid-001');
    expect(trip.offlinePackageId, 'pk-punjab-lahore');

    final p1 = await repository.appendTrackPoint(
      tripId: trip.tripId,
      fix: initialFix,
    );
    final p2 = await repository.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5250,
        longitude: 74.3620,
        accuracyMeters: 68.0, // weak GPS raw fix must still persist cleanly
        timestamp: DateTime.utc(2026, 12, 7, 10, 0, 10),
        provider: 'network',
      ),
    );
    final p3 = await repository.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5220,
        longitude: 74.3595,
        accuracyMeters: 11.0,
        timestamp: DateTime.utc(2026, 12, 7, 10, 0, 20),
        provider: 'fused',
      ),
    );

    expect(p1.sequenceNo, 1);
    expect(p2.sequenceNo, 2);
    expect(p2.accuracyMeters, 68.0);
    expect(p3.sequenceNo, 3);
    expect(await repository.countPendingOutbox(), 5);

    await repository.transitionTripStatusAndEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-001',
      nextStatus: TripStatus.paused,
      eventType: TripEventType.tripPaused,
      fix: initialFix,
    );
    await repository.transitionTripStatusAndEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-001',
      nextStatus: TripStatus.stopped,
      eventType: TripEventType.tripStopped,
      fix: initialFix,
    );

    final outbox = await repository.getOutboxItemsForTrip(trip.tripId);
    expect(outbox.length, 9);
    expect(outbox.every((item) => item.status == SyncOutboxStatus.pending), isTrue);

    final tripOutboxPayloads = outbox
        .where((item) => item.entityType == OutboxEntityType.trip)
        .map((item) => jsonDecode(item.payloadJson) as Map<String, dynamic>)
        .toList();
    expect(tripOutboxPayloads.length, 3);
    expect(tripOutboxPayloads[0]['operation'], 'create');
    expect(tripOutboxPayloads[1]['operation'], 'update');
    expect(tripOutboxPayloads[1]['status'], 'paused');
    expect(tripOutboxPayloads[2]['operation'], 'update');
    expect(tripOutboxPayloads[2]['status'], 'stopped');

    final details = await repository.getTripDetails(trip.tripId);
    expect(details, isNotNull);
    expect(details!.pointCount, 3);
    expect(details.eventCount, 3);
    expect(details.events.first.placeLabel, isNull);
    expect(details.events.first.labelSource, 'unresolved');
  });

  test(
      'preserves append-only route versions and keeps destination_changed distinct from route_deviation and route_recalculated',
      () async {
    final t0 = DateTime.utc(2026, 12, 7, 11, 0, 0);
    final startFix = LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 9.0,
      timestamp: t0,
    );
    final trip = await repository.createTripAndStartEvent(
      ownerUserId: 'user-uuid-002',
      startedAtUtc: t0,
      initialFix: startFix,
    );

    final r1 = await repository.appendRouteSnapshotAndEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-002',
      eventType: TripEventType.routeRecalculated,
      occurredAtUtc: t0.add(const Duration(seconds: 10)),
      originLat: 31.5204,
      originLng: 74.3587,
      destinationLat: 31.5100,
      destinationLng: 74.3400,
      geometryJson: '{"type":"LineString","coordinates":[[74.3587,31.5204]]}',
      distanceMeters: 2500.0,
      durationSeconds: 360.0,
      routerOrigin: 'OFFLINE',
      fix: startFix,
      newValue: 'Liberty Market, Lahore',
    );
    expect(r1.versionNo, 1);

    await repository.appendTripEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-002',
      eventType: TripEventType.destinationChanged,
      occurredAtUtc: t0.add(const Duration(seconds: 20)),
      fix: startFix,
      oldValue: 'Liberty Market, Lahore',
      newValue: 'Packages Mall, Lahore',
      routeVersionBefore: 1,
      routeVersionAfter: 2,
    );

    await repository.appendTripEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-002',
      eventType: TripEventType.routeDeviation,
      occurredAtUtc: t0.add(const Duration(seconds: 30)),
      fix: startFix,
      routeVersionBefore: 1,
    );

    final r2 = await repository.appendRouteSnapshotAndEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-002',
      eventType: TripEventType.routeRecalculated,
      occurredAtUtc: t0.add(const Duration(seconds: 40)),
      originLat: 31.5204,
      originLng: 74.3587,
      destinationLat: 31.4697,
      destinationLng: 74.2728,
      geometryJson: '{"type":"LineString","coordinates":[[74.2728,31.4697]]}',
      distanceMeters: 7130.0,
      durationSeconds: 792.0,
      routerOrigin: 'OFFLINE',
      fix: startFix,
      oldValue: 'Liberty Market, Lahore',
      newValue: 'Packages Mall, Lahore',
    );
    expect(r2.versionNo, 2);

    final details = await repository.getTripDetails(trip.tripId);
    expect(details!.trip.currentRouteVersion, 2);
    expect(details.routes.length, 2);
    expect(details.routes[0].versionNo, 1);
    expect(details.routes[1].versionNo, 2);

    final eventTypes = details.events.map((e) => e.eventType).toList();
    expect(
      eventTypes,
      containsAllInOrder([
        TripEventType.tripStarted,
        TripEventType.routeRecalculated,
        TripEventType.destinationChanged,
        TripEventType.routeDeviation,
        TripEventType.routeRecalculated,
      ]),
    );
    final destEvent = details.events
        .firstWhere((e) => e.eventType == TripEventType.destinationChanged);
    expect(destEvent.oldValue, 'Liberty Market, Lahore');
    expect(destEvent.newValue, 'Packages Mall, Lahore');
    expect(destEvent.routeVersionBefore, 1);
    expect(destEvent.routeVersionAfter, 2);
  });

  test(
      'survives DB close and reopen (simulated force-stop/reboot) and reconciles interrupted open trip',
      () async {
    final t0 = DateTime.utc(2026, 12, 7, 12, 0, 0);
    final tLast = DateTime.utc(2026, 12, 7, 12, 5, 30);

    final trip = await repository.createTripAndStartEvent(
      ownerUserId: 'user-uuid-003',
      startedAtUtc: t0,
      initialFix: LocationFix(
        latitude: 31.5851,
        longitude: 74.3488,
        accuracyMeters: 10.0,
        timestamp: t0,
      ),
    );
    await repository.appendTrackPoint(
      tripId: trip.tripId,
      fix: LocationFix(
        latitude: 31.5860,
        longitude: 74.3490,
        accuracyMeters: 12.0,
        timestamp: tLast,
      ),
    );
    await repository.appendTripEvent(
      tripId: trip.tripId,
      ownerUserId: 'user-uuid-003',
      eventType: TripEventType.networkLost,
      occurredAtUtc: t0.add(const Duration(minutes: 2)),
    );

    final pendingBeforeRestart = await repository.countPendingOutbox();
    expect(pendingBeforeRestart, 4);

    // Simulate process death or phone reboot by closing and reopening DB handle.
    await trackingDb.close();

    final reopenedDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: dbPath,
    );
    final reopenedRepo = SqliteTrackingRepository(database: reopenedDb);
    try {
      expect(await reopenedRepo.countPendingOutbox(), pendingBeforeRestart);

      // Should do nothing while service is still alive
      final runningCheck = await reopenedRepo.reconcileInterruptedTrips(
        isLocationServiceRunning: true,
      );
      expect(runningCheck, isEmpty);

      // When service is dead on restart/reboot, mark open trip needs_attention cleanly
      final reconciled = await reopenedRepo.reconcileInterruptedTrips(
        isLocationServiceRunning: false,
      );
      expect(reconciled.length, 1);
      expect(reconciled.first.tripId, trip.tripId);
      expect(reconciled.first.status, TripStatus.needsAttention);
      expect(reconciled.first.endedAtUtc, tLast);

      final details = await reopenedRepo.getTripDetails(trip.tripId);
      expect(details!.pointCount, 1);
      expect(details.eventCount, 2);
      expect(await reopenedRepo.countPendingOutbox(), pendingBeforeRestart + 1);
    } finally {
      await reopenedDb.close();
    }
  });

  test('migrates v1 DB to v2 adding resolved_at_utc without losing Batch 6 rows', () async {
    final legacyDbPath = p.join(tempDir.path, 'legacy_v1.db');
    final rawV1Db = await databaseFactoryFfi.openDatabase(
      legacyDbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE trips (
              trip_id TEXT PRIMARY KEY,
              owner_user_id TEXT NOT NULL,
              status TEXT NOT NULL,
              started_at_utc TEXT NOT NULL,
              ended_at_utc TEXT,
              origin_lat REAL,
              origin_lng REAL,
              origin_label TEXT,
              destination_lat REAL,
              destination_lng REAL,
              destination_label TEXT,
              current_route_version INTEGER NOT NULL DEFAULT 0,
              offline_package_id TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE track_points (
              point_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              sequence_no INTEGER NOT NULL,
              captured_at_utc TEXT NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              accuracy_m REAL,
              speed_mps REAL,
              bearing_deg REAL,
              altitude_m REAL,
              provider TEXT NOT NULL,
              is_mocked INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_routes (
              route_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              version_no INTEGER NOT NULL,
              origin_lat REAL NOT NULL,
              origin_lng REAL NOT NULL,
              destination_lat REAL NOT NULL,
              destination_lng REAL NOT NULL,
              geometry_json TEXT NOT NULL,
              distance_m REAL NOT NULL,
              duration_s REAL NOT NULL,
              router_origin TEXT NOT NULL,
              created_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_events (
              event_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              owner_user_id TEXT NOT NULL,
              event_type TEXT NOT NULL,
              occurred_at_utc TEXT NOT NULL,
              latitude REAL,
              longitude REAL,
              place_label TEXT,
              label_source TEXT NOT NULL DEFAULT 'unresolved',
              old_value TEXT,
              new_value TEXT,
              route_version_before INTEGER,
              route_version_after INTEGER,
              payload_json TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending'
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_outbox (
              outbox_id TEXT PRIMARY KEY,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              trip_id TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0,
              next_retry_at_utc TEXT,
              last_error TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.insert('trips', {
            'trip_id': 'legacy-trip-1',
            'owner_user_id': 'local_anonymous',
            'status': 'stopped',
            'started_at_utc': '2026-12-07T08:00:00Z',
            'ended_at_utc': '2026-12-07T08:15:00Z',
            'created_at_utc': '2026-12-07T08:00:00Z',
            'updated_at_utc': '2026-12-07T08:15:00Z',
          });
          await db.insert('trip_events', {
            'event_id': 'legacy-event-1',
            'trip_id': 'legacy-trip-1',
            'owner_user_id': 'local_anonymous',
            'event_type': 'trip_started',
            'occurred_at_utc': '2026-12-07T08:00:00Z',
            'latitude': 31.5204,
            'longitude': 74.3587,
          });
        },
      ),
    );
    await rawV1Db.close();

    final migratedDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: legacyDbPath,
    );
    final migratedRepo = SqliteTrackingRepository(database: migratedDb);
    try {
      final details = await migratedRepo.getTripDetails('legacy-trip-1');
      expect(details, isNotNull);
      expect(details!.events.single.eventId, 'legacy-event-1');
      expect(details.events.single.resolvedAtUtc, isNull);

      final db = await migratedDb.database;
      final cols = await db.rawQuery('PRAGMA table_info(trip_events)');
      expect(cols.any((c) => c['name'] == 'resolved_at_utc'), isTrue);
    } finally {
      await migratedDb.close();
    }
  });

  test('rejects temporary_display storage and persists permanent/approved place labels + outbox lifecycle', () async {
    final trip = await repository.createTripAndStartEvent(
      ownerUserId: 'user-uuid-label',
      initialFix: LocationFix(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracyMeters: 8.0,
        timestamp: DateTime.utc(2026, 12, 8, 9, 0, 0),
      ),
    );
    final startEvent = (await repository.getTripDetails(trip.tripId))!.events.first;

    expect(
      () => repository.updateEventPlaceLabel(
        eventId: startEvent.eventId,
        resolvedLabel: ResolvedPlaceLabel(
          displayLabel: 'Near Temporary Cafe',
          source: PlaceLabelSource.temporaryDisplay,
          resolvedAtUtc: DateTime.utc(2026, 12, 8, 9, 0, 2),
        ),
      ),
      throwsArgumentError,
    );

    final updatedApproved = await repository.updateEventPlaceLabel(
      eventId: startEvent.eventId,
      resolvedLabel: ResolvedPlaceLabel(
        displayLabel: 'Near Gulberg, Lahore',
        source: PlaceLabelSource.approvedDataset,
        resolvedAtUtc: DateTime.utc(2026, 12, 8, 9, 0, 3),
      ),
    );
    expect(updatedApproved?.labelSource, 'approved_dataset');
    expect(
      (await repository.getTripDetails(trip.tripId))!.trip.originLabel,
      'Near Gulberg, Lahore',
    );

    // Higher-authority permanent_mapbox upgrades approved_dataset and persists
    final updatedPerm = await repository.updateEventPlaceLabel(
      eventId: startEvent.eventId,
      resolvedLabel: ResolvedPlaceLabel(
        displayLabel: 'Near Liberty Roundabout, Lahore',
        source: PlaceLabelSource.permanentMapbox,
        resolvedAtUtc: DateTime.utc(2026, 12, 8, 9, 0, 4),
      ),
    );
    expect(updatedPerm?.labelSource, 'permanent_mapbox');

    // Approved dataset cannot overwrite permanent_mapbox later
    final keepPerm = await repository.updateEventPlaceLabel(
      eventId: startEvent.tripId == trip.tripId ? startEvent.eventId : '',
      resolvedLabel: ResolvedPlaceLabel(
        displayLabel: 'Near Lower Priority',
        source: PlaceLabelSource.approvedDataset,
        resolvedAtUtc: DateTime.utc(2026, 12, 8, 9, 0, 5),
      ),
    );
    expect(keepPerm?.labelSource, 'permanent_mapbox');
    expect(keepPerm?.placeLabel, 'Near Liberty Roundabout, Lahore');
  });

  test('upgrades v2 SQLite schema cleanly to v3 preserving rows and enabling gps_lost/gps_restored and osm_nominatim', () async {
    final v2DbPath = p.join(tempDir.path, 'legacy_v2.db');
    final rawV2Db = await databaseFactoryFfi.openDatabase(
      v2DbPath,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE trips (
              trip_id TEXT PRIMARY KEY,
              owner_user_id TEXT NOT NULL,
              status TEXT NOT NULL,
              started_at_utc TEXT NOT NULL,
              ended_at_utc TEXT,
              origin_lat REAL,
              origin_lng REAL,
              origin_label TEXT,
              destination_lat REAL,
              destination_lng REAL,
              destination_label TEXT,
              current_route_version INTEGER NOT NULL DEFAULT 0,
              offline_package_id TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE track_points (
              point_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              sequence_no INTEGER NOT NULL,
              captured_at_utc TEXT NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              accuracy_m REAL,
              speed_mps REAL,
              bearing_deg REAL,
              altitude_m REAL,
              provider TEXT NOT NULL,
              is_mocked INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_routes (
              route_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              version_no INTEGER NOT NULL,
              origin_lat REAL NOT NULL,
              origin_lng REAL NOT NULL,
              destination_lat REAL NOT NULL,
              destination_lng REAL NOT NULL,
              geometry_json TEXT NOT NULL,
              distance_m REAL NOT NULL,
              duration_s REAL NOT NULL,
              router_origin TEXT NOT NULL,
              created_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_events (
              event_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              owner_user_id TEXT NOT NULL,
              event_type TEXT NOT NULL CHECK (
                event_type IN (
                  'trip_started', 'destination_changed', 'route_deviation',
                  'route_recalculated', 'trip_paused', 'trip_resumed',
                  'trip_stopped', 'trip_completed', 'network_lost',
                  'network_restored', 'sos_activated'
                )
              ),
              occurred_at_utc TEXT NOT NULL,
              latitude REAL,
              longitude REAL,
              place_label TEXT,
              label_source TEXT NOT NULL DEFAULT 'unresolved',
              resolved_at_utc TEXT,
              old_value TEXT,
              new_value TEXT,
              route_version_before INTEGER,
              route_version_after INTEGER,
              payload_json TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending' CHECK (
                sync_status IN ('pending', 'uploading', 'synced', 'retry_required')
              )
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_outbox (
              outbox_id TEXT PRIMARY KEY,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              trip_id TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0,
              next_retry_at_utc TEXT,
              last_error TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.insert('trips', {
            'trip_id': 'v2-trip-1',
            'owner_user_id': 'owner-v2',
            'status': 'active',
            'started_at_utc': '2026-12-08T08:00:00Z',
            'created_at_utc': '2026-12-08T08:00:00Z',
            'updated_at_utc': '2026-12-08T08:00:00Z',
          });
          await db.insert('trip_events', {
            'event_id': 'v2-event-1',
            'trip_id': 'v2-trip-1',
            'owner_user_id': 'owner-v2',
            'event_type': 'trip_started',
            'occurred_at_utc': '2026-12-08T08:00:00Z',
            'latitude': 31.5204,
            'longitude': 74.3587,
            'place_label': 'Lahore, Punjab',
            'label_source': 'approved_dataset',
          });
        },
      ),
    );
    await rawV2Db.close();

    final upgradedDb = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: v2DbPath,
    );
    final upgradedRepo = SqliteTrackingRepository(database: upgradedDb);
    try {
      final beforeInsert = await upgradedRepo.getTripDetails('v2-trip-1');
      expect(beforeInsert, isNotNull);
      expect(beforeInsert!.events.single.eventId, 'v2-event-1');
      expect(beforeInsert.events.single.placeLabel, 'Lahore, Punjab');

      final lost = await upgradedRepo.appendTripEvent(
        tripId: 'v2-trip-1',
        ownerUserId: 'owner-v2',
        eventType: TripEventType.gpsLost,
        fix: LocationFix(
          latitude: 31.5818,
          longitude: 74.3510,
          accuracyMeters: 8.0,
          timestamp: DateTime.utc(2026, 12, 8, 8, 2, 0),
        ),
      );
      final restored = await upgradedRepo.appendTripEvent(
        tripId: 'v2-trip-1',
        ownerUserId: 'owner-v2',
        eventType: TripEventType.gpsRestored,
        fix: LocationFix(
          latitude: 31.5820,
          longitude: 74.3515,
          accuracyMeters: 7.0,
          timestamp: DateTime.utc(2026, 12, 8, 8, 3, 0),
        ),
      );
      await upgradedRepo.updateEventPlaceLabel(
        eventId: restored.eventId,
        resolvedLabel: ResolvedPlaceLabel(
          displayLabel: 'Near Sultanpura Station, Lahore',
          city: 'Lahore',
          source: PlaceLabelSource.osmNominatim,
          resolvedAtUtc: DateTime.utc(2026, 12, 8, 8, 3, 5),
        ),
      );

      final afterInsert = await upgradedRepo.getTripDetails('v2-trip-1');
      expect(afterInsert!.events.map((e) => e.eventType), [
        TripEventType.tripStarted,
        TripEventType.gpsLost,
        TripEventType.gpsRestored,
      ]);
      expect(lost.eventId, isNotEmpty);
      expect(
        afterInsert.events.last.labelSource,
        'osm_nominatim',
      );

      // SQLite CHECK constraint still rejects temporary_display directly
      final rawDb = await upgradedDb.database;
      await expectLater(
        rawDb.insert('trip_events', {
          'event_id': 'bad-temp-label',
          'trip_id': 'v2-trip-1',
          'owner_user_id': 'owner-v2',
          'event_type': 'trip_started',
          'occurred_at_utc': '2026-12-08T08:04:00Z',
          'label_source': 'temporary_display',
        }),
        throwsA(isA<DatabaseException>()),
      );
    } finally {
      await upgradedDb.close();
    }
  });

  test('upgrades v3 SQLite schema cleanly to v4 preserving rows and enabling movement_stopped/movement_resumed', () async {
    final v3DbPath = p.join(tempDir.path, 'legacy_v3.db');
    final rawV3Db = await databaseFactoryFfi.openDatabase(
      v3DbPath,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE trips (
              trip_id TEXT PRIMARY KEY,
              owner_user_id TEXT NOT NULL,
              status TEXT NOT NULL,
              started_at_utc TEXT NOT NULL,
              ended_at_utc TEXT,
              origin_lat REAL,
              origin_lng REAL,
              origin_label TEXT,
              destination_lat REAL,
              destination_lng REAL,
              destination_label TEXT,
              current_route_version INTEGER NOT NULL DEFAULT 0,
              offline_package_id TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE track_points (
              point_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              sequence_no INTEGER NOT NULL,
              captured_at_utc TEXT NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              accuracy_m REAL,
              speed_mps REAL,
              bearing_deg REAL,
              altitude_m REAL,
              provider TEXT NOT NULL,
              is_mocked INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_routes (
              route_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL,
              version_no INTEGER NOT NULL,
              origin_lat REAL NOT NULL,
              origin_lng REAL NOT NULL,
              destination_lat REAL NOT NULL,
              destination_lng REAL NOT NULL,
              geometry_json TEXT NOT NULL,
              distance_m REAL NOT NULL,
              duration_s REAL NOT NULL,
              router_origin TEXT NOT NULL,
              created_at_utc TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE trip_events (
              event_id TEXT PRIMARY KEY,
              trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
              owner_user_id TEXT NOT NULL,
              event_type TEXT NOT NULL CHECK (
                event_type IN (
                  'trip_started', 'destination_changed', 'route_deviation',
                  'route_recalculated', 'trip_paused', 'trip_resumed',
                  'trip_stopped', 'trip_completed', 'network_lost',
                  'network_restored', 'gps_lost', 'gps_restored', 'sos_activated'
                )
              ),
              occurred_at_utc TEXT NOT NULL,
              latitude REAL,
              longitude REAL,
              place_label TEXT,
              label_source TEXT NOT NULL DEFAULT 'unresolved' CHECK (
                label_source IN (
                  'approved_dataset', 'offline_geonames', 'offline_search',
                  'permanent_mapbox', 'permanent_geocoding', 'osm_nominatim',
                  'unresolved'
                )
              ),
              resolved_at_utc TEXT,
              old_value TEXT,
              new_value TEXT,
              route_version_before INTEGER,
              route_version_after INTEGER,
              payload_json TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending' CHECK (
                sync_status IN ('pending', 'uploading', 'synced', 'retry_required')
              )
            )
          ''');
          await db.execute('''
            CREATE TABLE sync_outbox (
              outbox_id TEXT PRIMARY KEY,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              trip_id TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0,
              next_retry_at_utc TEXT,
              last_error TEXT,
              created_at_utc TEXT NOT NULL,
              updated_at_utc TEXT NOT NULL
            )
          ''');
          await db.insert('trips', {
            'trip_id': 'v3-trip-1',
            'owner_user_id': 'owner-v3',
            'status': 'active',
            'started_at_utc': '2026-12-09T08:00:00Z',
            'created_at_utc': '2026-12-09T08:00:00Z',
            'updated_at_utc': '2026-12-09T08:00:00Z',
          });
          await db.insert('trip_events', {
            'event_id': 'v3-event-1',
            'trip_id': 'v3-trip-1',
            'owner_user_id': 'owner-v3',
            'event_type': 'gps_lost',
            'occurred_at_utc': '2026-12-09T08:01:00Z',
            'latitude': 31.5204,
            'longitude': 74.3587,
            'place_label': 'Near Sultanpura Station, Lahore',
            'label_source': 'osm_nominatim',
          });
        },
      ),
    );
    await rawV3Db.close();

    final upgradedV4Db = RahbarTrackingDatabase(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: v3DbPath,
    );
    final upgradedV4Repo = SqliteTrackingRepository(database: upgradedV4Db);
    try {
      final before = await upgradedV4Repo.getTripDetails('v3-trip-1');
      expect(before, isNotNull);
      expect(before!.events.single.eventType, TripEventType.gpsLost);
      expect(before.events.single.placeLabel, 'Near Sultanpura Station, Lahore');

      await upgradedV4Repo.appendTripEvent(
        tripId: 'v3-trip-1',
        ownerUserId: 'owner-v3',
        eventType: TripEventType.movementStopped,
        fix: LocationFix(
          latitude: 31.5204,
          longitude: 74.3587,
          accuracyMeters: 7.0,
          timestamp: DateTime.utc(2026, 12, 9, 8, 2, 0),
        ),
      );
      await upgradedV4Repo.appendTripEvent(
        tripId: 'v3-trip-1',
        ownerUserId: 'owner-v3',
        eventType: TripEventType.movementResumed,
        fix: LocationFix(
          latitude: 31.5210,
          longitude: 74.3590,
          accuracyMeters: 7.0,
          timestamp: DateTime.utc(2026, 12, 9, 8, 3, 15),
        ),
        extraPayload: const <String, dynamic>{'stop_duration_sec': 75},
      );

      final after = await upgradedV4Repo.getTripDetails('v3-trip-1');
      expect(after!.events.map((e) => e.eventType), [
        TripEventType.gpsLost,
        TripEventType.movementStopped,
        TripEventType.movementResumed,
      ]);
      expect(after.events.last.payloadJson, contains('75'));
    } finally {
      await upgradedV4Db.close();
    }
  });
}
