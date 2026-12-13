import 'dart:convert';

enum TripStatus {
  planned('planned'),
  active('active'),
  paused('paused'),
  completed('completed'),
  stopped('stopped'),
  cancelled('cancelled'),
  needsAttention('needs_attention');

  final String dbValue;
  const TripStatus(this.dbValue);

  static TripStatus fromDbValue(String value) {
    for (final status in TripStatus.values) {
      if (status.dbValue == value) return status;
    }
    return TripStatus.needsAttention;
  }
}

enum SyncOutboxStatus {
  pending('pending'),
  uploading('uploading'),
  synced('synced'),
  retryRequired('retry_required');

  final String dbValue;
  const SyncOutboxStatus(this.dbValue);

  static SyncOutboxStatus fromDbValue(String value) {
    for (final status in SyncOutboxStatus.values) {
      if (status.dbValue == value) return status;
    }
    return SyncOutboxStatus.pending;
  }
}

enum OutboxEntityType {
  trip('trip'),
  trackPoint('track_point'),
  tripEvent('trip_event'),
  tripRoute('trip_route');

  final String dbValue;
  const OutboxEntityType(this.dbValue);

  static OutboxEntityType fromDbValue(String value) {
    for (final type in OutboxEntityType.values) {
      if (type.dbValue == value) return type;
    }
    return OutboxEntityType.tripEvent;
  }
}

enum TripEventType {
  tripStarted('trip_started'),
  destinationChanged('destination_changed'),
  routeDeviation('route_deviation'),
  routeRecalculated('route_recalculated'),
  tripPaused('trip_paused'),
  tripResumed('trip_resumed'),
  tripStopped('trip_stopped'),
  tripCompleted('trip_completed'),
  networkLost('network_lost'),
  networkRestored('network_restored'),
  gpsLost('gps_lost'),
  gpsRestored('gps_restored'),
  movementStopped('movement_stopped'),
  movementResumed('movement_resumed'),
  sosActivated('sos_activated'),
  sosResolved('sos_resolved');

  final String dbValue;
  const TripEventType(this.dbValue);

  static TripEventType fromDbValue(String value) {
    for (final type in TripEventType.values) {
      if (type.dbValue == value) return type;
    }
    return TripEventType.tripStopped;
  }
}

enum TripSosStatus {
  none('none'),
  active('active'),
  resolved('resolved');

  final String dbValue;
  const TripSosStatus(this.dbValue);

  static TripSosStatus fromDbValue(String? value) {
    for (final status in TripSosStatus.values) {
      if (status.dbValue == value) return status;
    }
    return TripSosStatus.none;
  }
}

class TripRecord {
  final String tripId;
  final String ownerUserId;
  final TripStatus status;
  final DateTime startedAtUtc;
  final DateTime? endedAtUtc;
  final double? originLat;
  final double? originLng;
  final String? originLabel;
  final double? destinationLat;
  final double? destinationLng;
  final String? destinationLabel;
  final int currentRouteVersion;
  final String? offlinePackageId;
  final bool isAutoTrip;
  final bool isSosLocked;
  final TripSosStatus sosStatus;
  final DateTime? sosTriggeredAtUtc;
  final DateTime? sosResolvedAtUtc;
  final String? sosResolutionNote;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const TripRecord({
    required this.tripId,
    required this.ownerUserId,
    required this.status,
    required this.startedAtUtc,
    this.endedAtUtc,
    this.originLat,
    this.originLng,
    this.originLabel,
    this.destinationLat,
    this.destinationLng,
    this.destinationLabel,
    this.currentRouteVersion = 0,
    this.offlinePackageId,
    this.isAutoTrip = false,
    this.isSosLocked = false,
    this.sosStatus = TripSosStatus.none,
    this.sosTriggeredAtUtc,
    this.sosResolvedAtUtc,
    this.sosResolutionNote,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  bool get hasSos => sosStatus != TripSosStatus.none || isSosLocked;

  Map<String, Object?> toMap() {
    return {
      'trip_id': tripId,
      'owner_user_id': ownerUserId,
      'status': status.dbValue,
      'started_at_utc': startedAtUtc.toUtc().toIso8601String(),
      'ended_at_utc': endedAtUtc?.toUtc().toIso8601String(),
      'origin_lat': originLat,
      'origin_lng': originLng,
      'origin_label': originLabel,
      'destination_lat': destinationLat,
      'destination_lng': destinationLng,
      'destination_label': destinationLabel,
      'current_route_version': currentRouteVersion,
      'offline_package_id': offlinePackageId,
      'is_auto_trip': isAutoTrip ? 1 : 0,
      'is_sos_locked': isSosLocked ? 1 : 0,
      'sos_status': sosStatus.dbValue,
      'sos_triggered_at_utc': sosTriggeredAtUtc?.toUtc().toIso8601String(),
      'sos_resolved_at_utc': sosResolvedAtUtc?.toUtc().toIso8601String(),
      'sos_resolution_note': sosResolutionNote,
      'created_at_utc': createdAtUtc.toUtc().toIso8601String(),
      'updated_at_utc': updatedAtUtc.toUtc().toIso8601String(),
    };
  }

  Map<String, dynamic> toOutboxPayload({required String operation}) {
    return {
      'operation': operation,
      'trip_id': tripId,
      'owner_user_id': ownerUserId,
      'status': status.dbValue,
      'started_at_utc': startedAtUtc.toUtc().toIso8601String(),
      'ended_at_utc': endedAtUtc?.toUtc().toIso8601String(),
      'origin_lat': originLat,
      'origin_lng': originLng,
      'origin_label': originLabel,
      'destination_lat': destinationLat,
      'destination_lng': destinationLng,
      'destination_label': destinationLabel,
      'current_route_version': currentRouteVersion,
      'offline_package_id': offlinePackageId,
      'sos_status': sosStatus.dbValue,
      if (sosTriggeredAtUtc != null)
        'sos_triggered_at_utc': sosTriggeredAtUtc!.toUtc().toIso8601String(),
      if (sosResolvedAtUtc != null)
        'sos_resolved_at_utc': sosResolvedAtUtc!.toUtc().toIso8601String(),
      if (sosResolutionNote != null) 'sos_resolution_note': sosResolutionNote,
      'created_at_utc': createdAtUtc.toUtc().toIso8601String(),
      'updated_at_utc': updatedAtUtc.toUtc().toIso8601String(),
    };
  }

  factory TripRecord.fromMap(Map<String, Object?> map) {
    final endedStr = map['ended_at_utc'] as String?;
    final sosTriggeredStr = map['sos_triggered_at_utc'] as String?;
    final sosResolvedStr = map['sos_resolved_at_utc'] as String?;
    final sosLocked = ((map['is_sos_locked'] as num?)?.toInt() ?? 0) == 1;
    final parsedSosStatus =
        TripSosStatus.fromDbValue(map['sos_status'] as String?);
    return TripRecord(
      tripId: map['trip_id'] as String,
      ownerUserId: map['owner_user_id'] as String,
      status: TripStatus.fromDbValue(map['status'] as String),
      startedAtUtc: DateTime.parse(map['started_at_utc'] as String).toUtc(),
      endedAtUtc: endedStr != null ? DateTime.parse(endedStr).toUtc() : null,
      originLat: (map['origin_lat'] as num?)?.toDouble(),
      originLng: (map['origin_lng'] as num?)?.toDouble(),
      originLabel: map['origin_label'] as String?,
      destinationLat: (map['destination_lat'] as num?)?.toDouble(),
      destinationLng: (map['destination_lng'] as num?)?.toDouble(),
      destinationLabel: map['destination_label'] as String?,
      currentRouteVersion: (map['current_route_version'] as num?)?.toInt() ?? 0,
      offlinePackageId: map['offline_package_id'] as String?,
      isAutoTrip: ((map['is_auto_trip'] as num?)?.toInt() ?? 0) == 1,
      isSosLocked: sosLocked,
      sosStatus: (parsedSosStatus == TripSosStatus.none && sosLocked)
          ? TripSosStatus.active
          : parsedSosStatus,
      sosTriggeredAtUtc:
          sosTriggeredStr != null ? DateTime.parse(sosTriggeredStr).toUtc() : null,
      sosResolvedAtUtc:
          sosResolvedStr != null ? DateTime.parse(sosResolvedStr).toUtc() : null,
      sosResolutionNote: map['sos_resolution_note'] as String?,
      createdAtUtc: DateTime.parse(map['created_at_utc'] as String).toUtc(),
      updatedAtUtc: DateTime.parse(map['updated_at_utc'] as String).toUtc(),
    );
  }
}

class TrackPointRecord {
  final String pointId;
  final String tripId;
  final int sequenceNo;
  final DateTime capturedAtUtc;
  final double latitude;
  final double longitude;
  final double? accuracyMeters;
  final double? speedMps;
  final double? bearingDeg;
  final double? altitudeMeters;
  final String provider;
  final bool isMocked;
  final SyncOutboxStatus syncStatus;
  final int retryCount;

  const TrackPointRecord({
    required this.pointId,
    required this.tripId,
    required this.sequenceNo,
    required this.capturedAtUtc,
    required this.latitude,
    required this.longitude,
    this.accuracyMeters,
    this.speedMps,
    this.bearingDeg,
    this.altitudeMeters,
    this.provider = 'unknown',
    this.isMocked = false,
    this.syncStatus = SyncOutboxStatus.pending,
    this.retryCount = 0,
  });

  Map<String, Object?> toMap() {
    return {
      'point_id': pointId,
      'trip_id': tripId,
      'sequence_no': sequenceNo,
      'captured_at_utc': capturedAtUtc.toUtc().toIso8601String(),
      'latitude': latitude,
      'longitude': longitude,
      'accuracy_m': accuracyMeters,
      'speed_mps': speedMps,
      'bearing_deg': bearingDeg,
      'altitude_m': altitudeMeters,
      'provider': provider,
      'is_mocked': isMocked ? 1 : 0,
      'sync_status': syncStatus.dbValue,
      'retry_count': retryCount,
    };
  }

  Map<String, dynamic> toOutboxPayload() {
    return {
      'point_id': pointId,
      'trip_id': tripId,
      'sequence_no': sequenceNo,
      'captured_at_utc': capturedAtUtc.toUtc().toIso8601String(),
      'latitude': latitude,
      'longitude': longitude,
      'accuracy_m': accuracyMeters,
      'speed_mps': speedMps,
      'bearing_deg': bearingDeg,
      'altitude_m': altitudeMeters,
      'provider': provider,
      'is_mocked': isMocked,
    };
  }

  factory TrackPointRecord.fromMap(Map<String, Object?> map) {
    return TrackPointRecord(
      pointId: map['point_id'] as String,
      tripId: map['trip_id'] as String,
      sequenceNo: (map['sequence_no'] as num).toInt(),
      capturedAtUtc: DateTime.parse(map['captured_at_utc'] as String).toUtc(),
      latitude: (map['latitude'] as num).toDouble(),
      longitude: (map['longitude'] as num).toDouble(),
      accuracyMeters: (map['accuracy_m'] as num?)?.toDouble(),
      speedMps: (map['speed_mps'] as num?)?.toDouble(),
      bearingDeg: (map['bearing_deg'] as num?)?.toDouble(),
      altitudeMeters: (map['altitude_m'] as num?)?.toDouble(),
      provider: (map['provider'] as String?) ?? 'unknown',
      isMocked: ((map['is_mocked'] as num?)?.toInt() ?? 0) == 1,
      syncStatus: SyncOutboxStatus.fromDbValue(
        (map['sync_status'] as String?) ?? 'pending',
      ),
      retryCount: (map['retry_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class TripRouteRecord {
  final String routeId;
  final String tripId;
  final int versionNo;
  final double originLat;
  final double originLng;
  final double destinationLat;
  final double destinationLng;
  final String geometryJson;
  final double distanceMeters;
  final double durationSeconds;
  final String routerOrigin;
  final DateTime createdAtUtc;

  const TripRouteRecord({
    required this.routeId,
    required this.tripId,
    required this.versionNo,
    required this.originLat,
    required this.originLng,
    required this.destinationLat,
    required this.destinationLng,
    required this.geometryJson,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.routerOrigin,
    required this.createdAtUtc,
  });

  Map<String, Object?> toMap() {
    return {
      'route_id': routeId,
      'trip_id': tripId,
      'version_no': versionNo,
      'origin_lat': originLat,
      'origin_lng': originLng,
      'destination_lat': destinationLat,
      'destination_lng': destinationLng,
      'geometry_json': geometryJson,
      'distance_m': distanceMeters,
      'duration_s': durationSeconds,
      'router_origin': routerOrigin,
      'created_at_utc': createdAtUtc.toUtc().toIso8601String(),
    };
  }

  Map<String, dynamic> toOutboxPayload() {
    return {
      'route_id': routeId,
      'trip_id': tripId,
      'version_no': versionNo,
      'origin_lat': originLat,
      'origin_lng': originLng,
      'destination_lat': destinationLat,
      'destination_lng': destinationLng,
      'geometry_json': geometryJson,
      'distance_m': distanceMeters,
      'duration_s': durationSeconds,
      'router_origin': routerOrigin,
      'created_at_utc': createdAtUtc.toUtc().toIso8601String(),
    };
  }

  factory TripRouteRecord.fromMap(Map<String, Object?> map) {
    return TripRouteRecord(
      routeId: map['route_id'] as String,
      tripId: map['trip_id'] as String,
      versionNo: (map['version_no'] as num).toInt(),
      originLat: (map['origin_lat'] as num).toDouble(),
      originLng: (map['origin_lng'] as num).toDouble(),
      destinationLat: (map['destination_lat'] as num).toDouble(),
      destinationLng: (map['destination_lng'] as num).toDouble(),
      geometryJson: map['geometry_json'] as String,
      distanceMeters: (map['distance_m'] as num).toDouble(),
      durationSeconds: (map['duration_s'] as num).toDouble(),
      routerOrigin: map['router_origin'] as String,
      createdAtUtc: DateTime.parse(map['created_at_utc'] as String).toUtc(),
    );
  }
}

class TripEventRecord {
  final String eventId;
  final String tripId;
  final String ownerUserId;
  final TripEventType eventType;
  final DateTime occurredAtUtc;
  final double? latitude;
  final double? longitude;
  final String? placeLabel;
  final String labelSource;
  final DateTime? resolvedAtUtc;
  final String? oldValue;
  final String? newValue;
  final int? routeVersionBefore;
  final int? routeVersionAfter;
  final String? payloadJson;
  final SyncOutboxStatus syncStatus;

  const TripEventRecord({
    required this.eventId,
    required this.tripId,
    required this.ownerUserId,
    required this.eventType,
    required this.occurredAtUtc,
    this.latitude,
    this.longitude,
    this.placeLabel,
    this.labelSource = 'unresolved',
    this.resolvedAtUtc,
    this.oldValue,
    this.newValue,
    this.routeVersionBefore,
    this.routeVersionAfter,
    this.payloadJson,
    this.syncStatus = SyncOutboxStatus.pending,
  });

  Map<String, Object?> toMap() {
    return {
      'event_id': eventId,
      'trip_id': tripId,
      'owner_user_id': ownerUserId,
      'event_type': eventType.dbValue,
      'occurred_at_utc': occurredAtUtc.toUtc().toIso8601String(),
      'latitude': latitude,
      'longitude': longitude,
      'place_label': placeLabel,
      'label_source': labelSource,
      'resolved_at_utc': resolvedAtUtc?.toUtc().toIso8601String(),
      'old_value': oldValue,
      'new_value': newValue,
      'route_version_before': routeVersionBefore,
      'route_version_after': routeVersionAfter,
      'payload_json': payloadJson,
      'sync_status': syncStatus.dbValue,
    };
  }

  Map<String, dynamic> toOutboxPayload() {
    return {
      'event_id': eventId,
      'trip_id': tripId,
      'owner_user_id': ownerUserId,
      'event_type': eventType.dbValue,
      'occurred_at_utc': occurredAtUtc.toUtc().toIso8601String(),
      'latitude': latitude,
      'longitude': longitude,
      'place_label': placeLabel,
      'label_source': labelSource,
      'resolved_at_utc': resolvedAtUtc?.toUtc().toIso8601String(),
      'old_value': oldValue,
      'new_value': newValue,
      'route_version_before': routeVersionBefore,
      'route_version_after': routeVersionAfter,
      'payload_json': payloadJson != null ? jsonDecode(payloadJson!) : null,
    };
  }

  factory TripEventRecord.fromMap(Map<String, Object?> map) {
    final resolvedStr = map['resolved_at_utc'] as String?;
    return TripEventRecord(
      eventId: map['event_id'] as String,
      tripId: map['trip_id'] as String,
      ownerUserId: map['owner_user_id'] as String,
      eventType: TripEventType.fromDbValue(map['event_type'] as String),
      occurredAtUtc: DateTime.parse(map['occurred_at_utc'] as String).toUtc(),
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      placeLabel: map['place_label'] as String?,
      labelSource: (map['label_source'] as String?) ?? 'unresolved',
      resolvedAtUtc:
          resolvedStr != null ? DateTime.parse(resolvedStr).toUtc() : null,
      oldValue: map['old_value'] as String?,
      newValue: map['new_value'] as String?,
      routeVersionBefore: (map['route_version_before'] as num?)?.toInt(),
      routeVersionAfter: (map['route_version_after'] as num?)?.toInt(),
      payloadJson: map['payload_json'] as String?,
      syncStatus: SyncOutboxStatus.fromDbValue(
        (map['sync_status'] as String?) ?? 'pending',
      ),
    );
  }
}

class SyncOutboxRecord {
  final String outboxId;
  final OutboxEntityType entityType;
  final String entityId;
  final String tripId;
  final String payloadJson;
  final SyncOutboxStatus status;
  final int retryCount;
  final DateTime? nextRetryAtUtc;
  final String? lastError;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;

  const SyncOutboxRecord({
    required this.outboxId,
    required this.entityType,
    required this.entityId,
    required this.tripId,
    required this.payloadJson,
    this.status = SyncOutboxStatus.pending,
    this.retryCount = 0,
    this.nextRetryAtUtc,
    this.lastError,
    required this.createdAtUtc,
    required this.updatedAtUtc,
  });

  Map<String, Object?> toMap() {
    return {
      'outbox_id': outboxId,
      'entity_type': entityType.dbValue,
      'entity_id': entityId,
      'trip_id': tripId,
      'payload_json': payloadJson,
      'status': status.dbValue,
      'retry_count': retryCount,
      'next_retry_at_utc': nextRetryAtUtc?.toUtc().toIso8601String(),
      'last_error': lastError,
      'created_at_utc': createdAtUtc.toUtc().toIso8601String(),
      'updated_at_utc': updatedAtUtc.toUtc().toIso8601String(),
    };
  }

  factory SyncOutboxRecord.fromMap(Map<String, Object?> map) {
    final nextRetryStr = map['next_retry_at_utc'] as String?;
    return SyncOutboxRecord(
      outboxId: map['outbox_id'] as String,
      entityType: OutboxEntityType.fromDbValue(map['entity_type'] as String),
      entityId: map['entity_id'] as String,
      tripId: map['trip_id'] as String,
      payloadJson: map['payload_json'] as String,
      status: SyncOutboxStatus.fromDbValue(
        (map['status'] as String?) ?? 'pending',
      ),
      retryCount: (map['retry_count'] as num?)?.toInt() ?? 0,
      nextRetryAtUtc:
          nextRetryStr != null ? DateTime.parse(nextRetryStr).toUtc() : null,
      lastError: map['last_error'] as String?,
      createdAtUtc: DateTime.parse(map['created_at_utc'] as String).toUtc(),
      updatedAtUtc: DateTime.parse(map['updated_at_utc'] as String).toUtc(),
    );
  }
}

class TripHistorySummary {
  final TripRecord trip;
  final int pointCount;
  final int eventCount;
  final int pendingOutboxCount;
  final List<TripEventRecord> events;
  final List<TripRouteRecord> routes;

  const TripHistorySummary({
    required this.trip,
    required this.pointCount,
    required this.eventCount,
    required this.pendingOutboxCount,
    this.events = const [],
    this.routes = const [],
  });

  DateTime? get effectiveSosTriggeredAtUtc {
    if (trip.sosTriggeredAtUtc != null) return trip.sosTriggeredAtUtc;
    for (final evt in events) {
      if (evt.eventType == TripEventType.sosActivated) {
        return evt.occurredAtUtc;
      }
    }
    return null;
  }

  DateTime? get effectiveSosResolvedAtUtc {
    if (trip.sosResolvedAtUtc != null) return trip.sosResolvedAtUtc;
    DateTime? latestResolved;
    for (final evt in events) {
      if (evt.eventType == TripEventType.sosResolved) {
        latestResolved = evt.occurredAtUtc;
      }
    }
    return latestResolved;
  }

  TripSosStatus get effectiveSosStatus {
    final resolvedAt = effectiveSosResolvedAtUtc;
    DateTime? latestActivated;
    for (final evt in events) {
      if (evt.eventType == TripEventType.sosActivated) {
        latestActivated = evt.occurredAtUtc;
      }
    }
    latestActivated ??= trip.sosTriggeredAtUtc;

    if (resolvedAt != null &&
        (latestActivated == null || !latestActivated.isAfter(resolvedAt))) {
      return TripSosStatus.resolved;
    }
    if (trip.sosStatus == TripSosStatus.resolved) {
      return TripSosStatus.resolved;
    }
    if (trip.sosStatus == TripSosStatus.active ||
        latestActivated != null ||
        trip.isSosLocked) {
      return TripSosStatus.active;
    }
    return TripSosStatus.none;
  }

  bool get hasSos => effectiveSosStatus != TripSosStatus.none;
}
