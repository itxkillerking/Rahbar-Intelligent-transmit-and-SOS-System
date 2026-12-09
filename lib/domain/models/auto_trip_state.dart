enum AutoTripPhase {
  idle,
  active,
  awaitingStopConfirmation,
  waiting,
}

enum AutoTripAction {
  none,
  startSilentAutoTrip,
  showStopConfirmationPopup,
  dismissPopupAndResumeTrip,
  endAutoTrip,
}

class AutoTripSnapshot {
  final AutoTripPhase phase;
  final double? originLat;
  final double? originLng;
  final double accumulatedDistanceMeters;
  final DateTime? stationarySinceUtc;
  final DateTime? waitUntilUtc;
  final bool isManualTripActive;
  final bool isSosLocked;

  const AutoTripSnapshot({
    this.phase = AutoTripPhase.idle,
    this.originLat,
    this.originLng,
    this.accumulatedDistanceMeters = 0.0,
    this.stationarySinceUtc,
    this.waitUntilUtc,
    this.isManualTripActive = false,
    this.isSosLocked = false,
  });

  AutoTripSnapshot copyWith({
    AutoTripPhase? phase,
    double? originLat,
    double? originLng,
    bool clearOrigin = false,
    double? accumulatedDistanceMeters,
    DateTime? stationarySinceUtc,
    bool clearStationarySince = false,
    DateTime? waitUntilUtc,
    bool clearWaitUntil = false,
    bool? isManualTripActive,
    bool? isSosLocked,
  }) {
    return AutoTripSnapshot(
      phase: phase ?? this.phase,
      originLat: clearOrigin ? null : (originLat ?? this.originLat),
      originLng: clearOrigin ? null : (originLng ?? this.originLng),
      accumulatedDistanceMeters:
          accumulatedDistanceMeters ?? this.accumulatedDistanceMeters,
      stationarySinceUtc: clearStationarySince
          ? null
          : (stationarySinceUtc ?? this.stationarySinceUtc),
      waitUntilUtc:
          clearWaitUntil ? null : (waitUntilUtc ?? this.waitUntilUtc),
      isManualTripActive: isManualTripActive ?? this.isManualTripActive,
      isSosLocked: isSosLocked ?? this.isSosLocked,
    );
  }
}

class AutoTripTransitionResult {
  final AutoTripSnapshot state;
  final AutoTripAction action;
  final String? reason;

  const AutoTripTransitionResult({
    required this.state,
    required this.action,
    this.reason,
  });
}
