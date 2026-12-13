import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Instance-scoped SQLite database manager for RAHBAR trip history and outbox.
class RahbarTrackingDatabase {
  static const String databaseFileName = 'rahbar_tracking_v1.db';
  static const int databaseVersion = 6;

  final DatabaseFactory? _databaseFactoryOverride;
  final String? _databasePathOverride;

  Database? _db;
  Future<Database>? _opening;
  bool _isClosed = false;

  RahbarTrackingDatabase({
    DatabaseFactory? databaseFactoryOverride,
    String? databasePathOverride,
  })  : _databaseFactoryOverride = databaseFactoryOverride,
        _databasePathOverride = databasePathOverride;

  Future<Database> get database async {
    if (_isClosed) {
      throw StateError('RahbarTrackingDatabase has been closed.');
    }
    if (_db != null && _db!.isOpen) {
      return _db!;
    }
    _opening ??= _openDatabase();
    _db = await _opening!;
    return _db!;
  }

  Future<Database> _openDatabase() async {
    final factory = _databaseFactoryOverride ?? databaseFactory;
    final String path;
    final overridePath = _databasePathOverride;
    if (overridePath != null) {
      path = overridePath;
    } else {
      final dbDir = await factory.getDatabasesPath();
      path = p.join(dbDir, databaseFileName);
    }

    return factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: databaseVersion,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      ),
    );
  }

  Future<void> _onConfigure(Database db) async {
    await db.execute('PRAGMA foreign_keys = ON');
    // Must use rawQuery because PRAGMA journal_mode returns a row on Android SQLite.
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.rawQuery('PRAGMA synchronous = FULL');
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE trips (
        trip_id TEXT PRIMARY KEY,
        owner_user_id TEXT NOT NULL,
        status TEXT NOT NULL CHECK (
          status IN ('planned', 'active', 'paused', 'completed', 'stopped', 'cancelled', 'needs_attention')
        ),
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
        is_auto_trip INTEGER NOT NULL DEFAULT 0,
        is_sos_locked INTEGER NOT NULL DEFAULT 0,
        sos_status TEXT NOT NULL DEFAULT 'none' CHECK (
          sos_status IN ('none', 'active', 'resolved')
        ),
        sos_triggered_at_utc TEXT,
        sos_resolved_at_utc TEXT,
        sos_resolution_note TEXT,
        created_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE track_points (
        point_id TEXT PRIMARY KEY,
        trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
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
        sync_status TEXT NOT NULL DEFAULT 'pending' CHECK (
          sync_status IN ('pending', 'uploading', 'synced', 'retry_required')
        ),
        retry_count INTEGER NOT NULL DEFAULT 0,
        UNIQUE(trip_id, sequence_no)
      )
    ''');

    await db.execute('''
      CREATE TABLE trip_routes (
        route_id TEXT PRIMARY KEY,
        trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
        version_no INTEGER NOT NULL,
        origin_lat REAL NOT NULL,
        origin_lng REAL NOT NULL,
        destination_lat REAL NOT NULL,
        destination_lng REAL NOT NULL,
        geometry_json TEXT NOT NULL,
        distance_m REAL NOT NULL,
        duration_s REAL NOT NULL,
        router_origin TEXT NOT NULL,
        created_at_utc TEXT NOT NULL,
        UNIQUE(trip_id, version_no)
      )
    ''');

    await db.execute(_createTripEventsTableSql('trip_events'));

    await db.execute('''
      CREATE TABLE sync_outbox (
        outbox_id TEXT PRIMARY KEY,
        entity_type TEXT NOT NULL CHECK (
          entity_type IN ('trip', 'track_point', 'trip_event', 'trip_route')
        ),
        entity_id TEXT NOT NULL,
        trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
        payload_json TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending' CHECK (
          status IN ('pending', 'uploading', 'synced', 'retry_required')
        ),
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at_utc TEXT,
        last_error TEXT,
        created_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_trips_owner_started ON trips(owner_user_id, started_at_utc DESC)',
    );
    await db.execute(
      'CREATE INDEX idx_track_points_trip_seq ON track_points(trip_id, sequence_no ASC)',
    );
    await db.execute(
      'CREATE INDEX idx_trip_routes_trip_ver ON trip_routes(trip_id, version_no ASC)',
    );
    await db.execute(
      'CREATE INDEX idx_trip_events_trip_time ON trip_events(trip_id, occurred_at_utc ASC)',
    );
    await db.execute(
      'CREATE INDEX idx_sync_outbox_status_created ON sync_outbox(status, created_at_utc ASC)',
    );
    await db.execute(
      'CREATE INDEX idx_sync_outbox_trip_status ON sync_outbox(trip_id, status)',
    );
  }

  String _createTripEventsTableSql(String tableName) {
    return '''
      CREATE TABLE $tableName (
        event_id TEXT PRIMARY KEY,
        trip_id TEXT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
        owner_user_id TEXT NOT NULL,
        event_type TEXT NOT NULL CHECK (
          event_type IN (
            'trip_started', 'destination_changed', 'route_deviation',
            'route_recalculated', 'trip_paused', 'trip_resumed',
            'trip_stopped', 'trip_completed', 'network_lost',
            'network_restored', 'gps_lost', 'gps_restored',
            'movement_stopped', 'movement_resumed', 'sos_activated', 'sos_resolved'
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
    ''';
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute(
        'ALTER TABLE trip_events ADD COLUMN resolved_at_utc TEXT',
      );
    }
    if (oldVersion < 4 || oldVersion < 6) {
      await _recreateTripEventsTable(db);
    }
    if (oldVersion < 5) {
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'is_auto_trip',
        definition: 'INTEGER NOT NULL DEFAULT 0',
      );
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'is_sos_locked',
        definition: 'INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 6) {
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'sos_status',
        definition: "TEXT NOT NULL DEFAULT 'none'",
      );
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'sos_triggered_at_utc',
        definition: 'TEXT',
      );
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'sos_resolved_at_utc',
        definition: 'TEXT',
      );
      await _addColumnIfMissing(
        db,
        table: 'trips',
        column: 'sos_resolution_note',
        definition: 'TEXT',
      );
    }
  }

  Future<void> _addColumnIfMissing(
    Database db, {
    required String table,
    required String column,
    required String definition,
  }) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    final hasColumn = columns.any(
      (row) => row['name']?.toString() == column,
    );
    if (!hasColumn) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    }
  }

  Future<void> _recreateTripEventsTable(Database db) async {
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      await db.execute('DROP TABLE IF EXISTS trip_events_v4');
      await db.execute(_createTripEventsTableSql('trip_events_v4'));
      await db.execute('''
        INSERT INTO trip_events_v4 (
          event_id, trip_id, owner_user_id, event_type, occurred_at_utc,
          latitude, longitude, place_label, label_source, resolved_at_utc,
          old_value, new_value, route_version_before, route_version_after,
          payload_json, sync_status
        )
        SELECT
          event_id,
          trip_id,
          owner_user_id,
          event_type,
          occurred_at_utc,
          latitude,
          longitude,
          place_label,
          CASE
            WHEN label_source IN (
              'approved_dataset', 'offline_geonames', 'offline_search',
              'permanent_mapbox', 'permanent_geocoding', 'osm_nominatim',
              'unresolved'
            ) THEN label_source
            ELSE 'unresolved'
          END,
          resolved_at_utc,
          old_value,
          new_value,
          route_version_before,
          route_version_after,
          payload_json,
          sync_status
        FROM trip_events
      ''');
      await db.execute('DROP TABLE trip_events');
      await db.execute('ALTER TABLE trip_events_v4 RENAME TO trip_events');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_trip_events_trip_time ON trip_events(trip_id, occurred_at_utc ASC)',
      );
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }
  }

  Future<void> close() async {
    _isClosed = true;
    final pendingOpen = _opening;
    _opening = null;
    if (pendingOpen != null) {
      try {
        _db = await pendingOpen;
      } catch (_) {
        // Ignore open failure during teardown.
      }
    }
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}
