enum SyncRunStatus {
  idle,
  syncing,
  synced,
  deferredOffline,
  deferredUnauthenticated,
  retryScheduled,
}

class RejectedSyncRecord {
  final String id;
  final String reason;

  const RejectedSyncRecord({
    required this.id,
    required this.reason,
  });

  factory RejectedSyncRecord.fromJson(Map<String, dynamic> json) {
    return RejectedSyncRecord(
      id: (json['id'] ?? '').toString(),
      reason: (json['reason'] ?? 'rejected').toString(),
    );
  }
}

class TripSyncAckResponse {
  final String? tripId;
  final List<String> acceptedIds;
  final List<String> duplicateIds;
  final List<RejectedSyncRecord> rejected;
  final String? status;

  const TripSyncAckResponse({
    this.tripId,
    this.acceptedIds = const [],
    this.duplicateIds = const [],
    this.rejected = const [],
    this.status,
  });

  Set<String> get acknowledgedIdSet => <String>{
        ...acceptedIds,
        ...duplicateIds,
      };

  factory TripSyncAckResponse.fromJson(Map<String, dynamic> json) {
    List<String> readIdList(dynamic rawA, dynamic rawB) {
      final list = rawA ?? rawB;
      if (list is! List) return const [];
      return list.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
    }

    final rawRejected = json['rejected'];
    final rejectedList = <RejectedSyncRecord>[];
    if (rawRejected is List) {
      for (final item in rawRejected) {
        if (item is Map<String, dynamic>) {
          rejectedList.add(RejectedSyncRecord.fromJson(item));
        } else if (item is Map) {
          rejectedList.add(
            RejectedSyncRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    return TripSyncAckResponse(
      tripId: (json['trip_id'] ?? json['tripId'])?.toString(),
      acceptedIds: readIdList(json['accepted_ids'], json['acceptedIds']),
      duplicateIds: readIdList(json['duplicate_ids'], json['duplicateIds']),
      rejected: rejectedList,
      status: json['status']?.toString(),
    );
  }
}

class SyncRunSummary {
  final SyncRunStatus status;
  final int syncedCount;
  final int retryCount;
  final int pendingRemaining;
  final String? lastError;
  final DateTime completedAtUtc;

  const SyncRunSummary({
    required this.status,
    required this.syncedCount,
    required this.retryCount,
    required this.pendingRemaining,
    this.lastError,
    required this.completedAtUtc,
  });
}
