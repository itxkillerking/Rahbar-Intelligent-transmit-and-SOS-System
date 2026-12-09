class AutoTripRetentionRecord {
  final String tripId;
  final bool isAutoTrip;
  final bool hasSosEvent;
  final bool isActive;
  final DateTime startedAtUtc;
  final DateTime? endedAtUtc;

  const AutoTripRetentionRecord({
    required this.tripId,
    required this.isAutoTrip,
    required this.hasSosEvent,
    required this.isActive,
    required this.startedAtUtc,
    this.endedAtUtc,
  });
}

/// Evaluates whether recorded trips should be pruned under the 24-hour /
/// midnight cleanup policy while permanently locking SOS and manual trips.
class AutoTripRetentionPolicy {
  final Duration maxAge;
  final bool deleteAtMidnight;

  const AutoTripRetentionPolicy({
    this.maxAge = const Duration(hours: 24),
    this.deleteAtMidnight = true,
  });

  bool shouldDelete(AutoTripRetentionRecord record, DateTime nowLocal) {
    if (record.hasSosEvent) return false;
    if (!record.isAutoTrip) return false;
    if (record.isActive) return false;

    final currentLocal = nowLocal.isUtc ? nowLocal.toLocal() : nowLocal;
    final referenceLocal = (record.endedAtUtc ?? record.startedAtUtc).toLocal();

    if (currentLocal.difference(referenceLocal) >= maxAge) {
      return true;
    }

    if (deleteAtMidnight) {
      final todayMidnight = DateTime(
        currentLocal.year,
        currentLocal.month,
        currentLocal.day,
      );
      if (referenceLocal.isBefore(todayMidnight)) {
        return true;
      }
    }

    return false;
  }

  List<String> selectExpiredTripIds(
    Iterable<AutoTripRetentionRecord> records,
    DateTime nowLocal,
  ) {
    return List<String>.unmodifiable(
      records
          .where((r) => shouldDelete(r, nowLocal))
          .map((r) => r.tripId),
    );
  }
}
