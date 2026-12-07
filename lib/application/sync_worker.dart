import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';

import '../core/logging/app_logger.dart';
import '../domain/models/sync_models.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/repositories/tracking_persistence_repository.dart';
import '../domain/services/connectivity_service.dart';
import '../domain/services/trip_sync_gateway.dart';

/// Ordered, idempotent offline-first sync worker consuming SQLite `sync_outbox`.
/// Strictly preserves `'pending'` / `'retry_required'` until the backend
/// returns per-record UUID acknowledgements (`acceptedIds` / `duplicateIds`).
class SyncWorker {
  static const int maxRoutesPerBatch = 25;
  static const int maxEventsPerBatch = 50;
  static const int maxPointsPerBatch = 100;

  final TrackingPersistenceRepository _persistence;
  final TripSyncGateway _gateway;
  final ConnectivityService _connectivityService;
  final DateTime Function() _clock;

  Future<SyncRunSummary>? _inFlightRun;
  bool _hasResetStaleUploading = false;

  SyncWorker({
    required TrackingPersistenceRepository persistence,
    required TripSyncGateway gateway,
    required ConnectivityService connectivityService,
    DateTime Function()? clock,
  })  : _persistence = persistence,
        _gateway = gateway,
        _connectivityService = connectivityService,
        _clock = clock ?? (() => DateTime.now().toUtc());

  bool get isRunning => _inFlightRun != null;

  Future<SyncRunSummary> runSync({bool forceRetry = false}) {
    final active = _inFlightRun;
    if (active != null) {
      return active;
    }

    final future = _executeSyncPass(forceRetry: forceRetry);
    _inFlightRun = future;
    future.whenComplete(() {
      if (identical(_inFlightRun, future)) {
        _inFlightRun = null;
      }
    });
    return future;
  }

  Future<SyncRunSummary> _executeSyncPass({required bool forceRetry}) async {
    final nowUtc = _clock().toUtc();

    if (!_hasResetStaleUploading) {
      await _persistence.resetStaleUploadingOutbox();
      _hasResetStaleUploading = true;
    }

    final connResults = await _connectivityService.checkConnectivity();
    final isOnline =
        connResults.isNotEmpty && !connResults.contains(ConnectivityResult.none);
    if (!isOnline) {
      final remaining = await _persistence.countPendingOutbox();
      return SyncRunSummary(
        status: SyncRunStatus.deferredOffline,
        syncedCount: 0,
        retryCount: 0,
        pendingRemaining: remaining,
        completedAtUtc: nowUtc,
      );
    }

    final hasAuth = await _gateway.hasActiveSession();
    if (!hasAuth) {
      final remaining = await _persistence.countPendingOutbox();
      return SyncRunSummary(
        status: SyncRunStatus.deferredUnauthenticated,
        syncedCount: 0,
        retryCount: 0,
        pendingRemaining: remaining,
        completedAtUtc: nowUtc,
      );
    }

    final currentUserId = await _gateway.getCurrentAuthenticatedUserId();
    final dueItems = await _persistence.getDueOutboxItems(
      nowUtc: nowUtc,
      includeDeferredRetries: forceRetry,
      limit: 300,
    );

    if (dueItems.isEmpty) {
      final remaining = await _persistence.countPendingOutbox();
      return SyncRunSummary(
        status: remaining > 0
            ? SyncRunStatus.retryScheduled
            : SyncRunStatus.synced,
        syncedCount: 0,
        retryCount: 0,
        pendingRemaining: remaining,
        completedAtUtc: nowUtc,
      );
    }

    // Group ordered due items by trip_id so each trip's parent record ALWAYS
    // lands cleanly before its routes, events, and GPS breadcrumbs.
    final groupedByTrip = <String, List<SyncOutboxRecord>>{};
    for (final item in dueItems) {
      groupedByTrip.putIfAbsent(item.tripId, () => []).add(item);
    }

    int totalSynced = 0;
    int totalRetries = 0;
    String? lastError;

    for (final entry in groupedByTrip.entries) {
      final tripId = entry.key;
      final items = entry.value;

      // Cross-account protection: never upload trips recorded under a
      // different real user UUID on a shared phone. Legacy 'local_anonymous'
      // trips adopt the active signed-in user on the backend cleanly.
      final tripDetail = await _persistence.getTripDetails(tripId);
      final tripOwner = tripDetail?.trip.ownerUserId;
      if (currentUserId != null &&
          tripOwner != null &&
          tripOwner != 'local_anonymous' &&
          tripOwner != currentUserId) {
        continue;
      }

      final tripItems = <SyncOutboxRecord>[];
      final routeItems = <SyncOutboxRecord>[];
      final eventItems = <SyncOutboxRecord>[];
      final pointItems = <SyncOutboxRecord>[];

      for (final item in items) {
        switch (item.entityType) {
          case OutboxEntityType.trip:
            tripItems.add(item);
            break;
          case OutboxEntityType.tripRoute:
            routeItems.add(item);
            break;
          case OutboxEntityType.tripEvent:
            eventItems.add(item);
            break;
          case OutboxEntityType.trackPoint:
            pointItems.add(item);
            break;
        }
      }

      // 1. Sync trip upsert(s) sequentially first so parent row exists on server.
      bool tripUpsertFailed = false;
      for (final tripItem in tripItems) {
        final ok = await _syncSingleTripItem(
          tripItem,
          onError: (err) => lastError = err,
        );
        if (ok) {
          totalSynced++;
        } else {
          totalRetries++;
          tripUpsertFailed = true;
          break;
        }
      }

      // Defer child batches for this trip if its parent trip upsert failed.
      if (tripUpsertFailed) {
        continue;
      }

      // 2. Sync route snapshots in chunks.
      for (var i = 0; i < routeItems.length; i += maxRoutesPerBatch) {
        final chunk = routeItems.sublist(
          i,
          (i + maxRoutesPerBatch).clamp(0, routeItems.length),
        );
        final res = await _syncBatchChunk(
          chunk: chunk,
          sender: (payloads) =>
              _gateway.uploadTripRoutesBatch(tripId, payloads),
          onError: (err) => lastError = err,
        );
        totalSynced += res.synced;
        totalRetries += res.failed;
      }

      // 3. Sync journey events in chunks.
      for (var i = 0; i < eventItems.length; i += maxEventsPerBatch) {
        final chunk = eventItems.sublist(
          i,
          (i + maxEventsPerBatch).clamp(0, eventItems.length),
        );
        final res = await _syncBatchChunk(
          chunk: chunk,
          sender: (payloads) =>
              _gateway.uploadTripEventsBatch(tripId, payloads),
          onError: (err) => lastError = err,
        );
        totalSynced += res.synced;
        totalRetries += res.failed;
      }

      // 4. Sync raw GPS breadcrumbs in chunks.
      for (var i = 0; i < pointItems.length; i += maxPointsPerBatch) {
        final chunk = pointItems.sublist(
          i,
          (i + maxPointsPerBatch).clamp(0, pointItems.length),
        );
        final res = await _syncBatchChunk(
          chunk: chunk,
          sender: (payloads) =>
              _gateway.uploadTrackPointsBatch(tripId, payloads),
          onError: (err) => lastError = err,
        );
        totalSynced += res.synced;
        totalRetries += res.failed;
      }
    }

    final remaining = await _persistence.countPendingOutbox();
    final SyncRunStatus finalStatus;
    if (totalRetries > 0) {
      finalStatus = SyncRunStatus.retryScheduled;
    } else if (remaining == 0) {
      finalStatus = SyncRunStatus.synced;
    } else {
      finalStatus = SyncRunStatus.retryScheduled;
    }

    AppLogger.info(
      'SyncWorker pass completed: synced=$totalSynced, retries=$totalRetries, remaining=$remaining',
    );

    return SyncRunSummary(
      status: finalStatus,
      syncedCount: totalSynced,
      retryCount: totalRetries,
      pendingRemaining: remaining,
      lastError: lastError,
      completedAtUtc: _clock().toUtc(),
    );
  }

  Future<bool> _syncSingleTripItem(
    SyncOutboxRecord item, {
    required void Function(String err) onError,
  }) async {
    final nowUtc = _clock().toUtc();
    await _persistence.markOutboxItemsUploading(
      [item.outboxId],
      nowUtc: nowUtc,
    );

    try {
      final payload = jsonDecode(item.payloadJson) as Map<String, dynamic>;
      final ack = await _gateway.upsertTrip(payload);
      if (ack.acknowledgedIdSet.contains(item.entityId)) {
        await _persistence.applyOutboxSyncResult(
          syncedOutboxIds: [item.outboxId],
          failedOutboxErrors: const {},
          nowUtc: _clock().toUtc(),
        );
        return true;
      }

      final reason = ack.rejected.isNotEmpty
          ? ack.rejected.first.reason
          : 'Trip not acknowledged by server';
      onError(reason);
      await _persistence.applyOutboxSyncResult(
        syncedOutboxIds: const [],
        failedOutboxErrors: {item.outboxId: reason},
        nowUtc: _clock().toUtc(),
      );
      return false;
    } catch (e) {
      final safeMsg = _sanitizeError(e);
      onError(safeMsg);
      await _persistence.applyOutboxSyncResult(
        syncedOutboxIds: const [],
        failedOutboxErrors: {item.outboxId: safeMsg},
        nowUtc: _clock().toUtc(),
      );
      return false;
    }
  }

  Future<({int synced, int failed})> _syncBatchChunk({
    required List<SyncOutboxRecord> chunk,
    required Future<TripSyncAckResponse> Function(
      List<Map<String, dynamic>> payloads,
    ) sender,
    required void Function(String err) onError,
  }) async {
    if (chunk.isEmpty) return (synced: 0, failed: 0);

    final outboxIds = chunk.map((e) => e.outboxId).toList();
    await _persistence.markOutboxItemsUploading(
      outboxIds,
      nowUtc: _clock().toUtc(),
    );

    final payloads = <Map<String, dynamic>>[];
    for (final item in chunk) {
      payloads.add(jsonDecode(item.payloadJson) as Map<String, dynamic>);
    }

    try {
      final ack = await sender(payloads);
      final ackedIds = ack.acknowledgedIdSet;
      final rejectedMap = <String, String>{
        for (final r in ack.rejected) r.id: r.reason,
      };

      final syncedOutboxIds = <String>[];
      final failedErrors = <String, String>{};

      for (final item in chunk) {
        if (ackedIds.contains(item.entityId)) {
          syncedOutboxIds.add(item.outboxId);
        } else {
          final reason =
              rejectedMap[item.entityId] ?? 'Record omitted from server ACK';
          failedErrors[item.outboxId] = reason;
          onError(reason);
        }
      }

      await _persistence.applyOutboxSyncResult(
        syncedOutboxIds: syncedOutboxIds,
        failedOutboxErrors: failedErrors,
        nowUtc: _clock().toUtc(),
      );
      return (synced: syncedOutboxIds.length, failed: failedErrors.length);
    } catch (e) {
      final safeMsg = _sanitizeError(e);
      onError(safeMsg);
      await _persistence.applyOutboxSyncResult(
        syncedOutboxIds: const [],
        failedOutboxErrors: {for (final item in chunk) item.outboxId: safeMsg},
        nowUtc: _clock().toUtc(),
      );
      return (synced: 0, failed: chunk.length);
    }
  }

  static String _sanitizeError(Object error) {
    final raw = error.toString().replaceAll(RegExp(r'Bearer\s+\S+'), 'Bearer ***');
    if (raw.length <= 180) return raw;
    return raw.substring(0, 180);
  }
}
