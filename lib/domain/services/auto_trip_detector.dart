import 'dart:math' as math;

import '../models/auto_trip_state.dart';
import '../models/location_fix.dart';
import '../models/routing_models.dart';
import 'route_deviation_detector.dart';

/// Pure deterministic state machine for RAHBAR Smart Auto-Trip Detection:
/// - Monitors passive movement (>= 10 km/h over > 150 m) while no manual trip runs
/// - Detects 5-minute stationary dwell (`awaitingStopConfirmation`)
/// - Handles "I'm Home" completion, "Still Out / Wait" timer + expiry, and
///   early-movement auto-resume
/// - Permanently suppresses popups/auto-end while SOS-locked.
class AutoTripDetector {
  final double triggerSpeedKmh;
  final double triggerDistanceMeters;
  final Duration stopDwellDuration;
  final double stationaryRadiusMeters;
  final double stationarySpeedKmh;
  final double resumeSpeedKmh;
  final double resumeDistanceMeters;
  final double maxAcceptableAccuracyMeters;

  AutoTripSnapshot _snapshot = const AutoTripSnapshot();
  LocationFix? _lastValidFix;
  LatLngPoint? _candidateAnchorPoint;
  LatLngPoint? _previousCandidatePoint;
  LatLngPoint? _stationaryAnchorPoint;
  LatLngPoint? _lastActivePoint;

  AutoTripDetector({
    this.triggerSpeedKmh = 10.0,
    this.triggerDistanceMeters = 150.0,
    this.stopDwellDuration = const Duration(minutes: 5),
    this.stationaryRadiusMeters = 25.0,
    this.stationarySpeedKmh = 2.0,
    this.resumeSpeedKmh = 8.0,
    this.resumeDistanceMeters = 60.0,
    this.maxAcceptableAccuracyMeters = 50.0,
  });

  AutoTripSnapshot get state => _snapshot;

  void reset() {
    _snapshot = const AutoTripSnapshot();
    _lastValidFix = null;
    _candidateAnchorPoint = null;
    _previousCandidatePoint = null;
    _stationaryAnchorPoint = null;
    _lastActivePoint = null;
  }

  AutoTripTransitionResult setManualTripActive(bool isActive) {
    if (isActive && _snapshot.phase != AutoTripPhase.idle) {
      _clearAnchors();
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.idle,
        clearOrigin: true,
        accumulatedDistanceMeters: 0.0,
        clearStationarySince: true,
        clearWaitUntil: true,
        isManualTripActive: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'manual_trip_took_precedence',
      );
    }

    if (isActive) {
      _clearCandidateAnchors();
      _snapshot = _snapshot.copyWith(
        clearOrigin: true,
        accumulatedDistanceMeters: 0.0,
        isManualTripActive: true,
      );
    } else {
      _snapshot = _snapshot.copyWith(isManualTripActive: false);
    }

    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
      reason: isActive ? 'manual_trip_active' : 'manual_trip_cleared',
    );
  }

  AutoTripTransitionResult markSosLocked([bool locked = true]) {
    if (locked &&
        (_snapshot.phase == AutoTripPhase.awaitingStopConfirmation ||
            _snapshot.phase == AutoTripPhase.waiting)) {
      _stationaryAnchorPoint = null;
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.active,
        clearStationarySince: true,
        clearWaitUntil: true,
        isSosLocked: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.dismissPopupAndResumeTrip,
        reason: 'sos_locked_active_trip',
      );
    }

    _snapshot = _snapshot.copyWith(
      isSosLocked: locked,
      clearStationarySince: locked,
      clearWaitUntil: locked,
    );
    if (locked) {
      _stationaryAnchorPoint = null;
    }

    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
      reason: locked ? 'sos_locked' : 'sos_unlocked',
    );
  }

  AutoTripTransitionResult onUserConfirmedArrived() {
    if (_snapshot.isSosLocked) {
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'sos_locked_cannot_auto_end',
      );
    }

    _clearAnchors();
    _snapshot = _snapshot.copyWith(
      phase: AutoTripPhase.idle,
      clearOrigin: true,
      accumulatedDistanceMeters: 0.0,
      clearStationarySince: true,
      clearWaitUntil: true,
    );
    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.endAutoTrip,
      reason: 'user_confirmed_arrived',
    );
  }

  AutoTripTransitionResult onUserSelectedWait(
    Duration waitDuration,
    DateTime nowUtc,
  ) {
    if (_snapshot.phase != AutoTripPhase.awaitingStopConfirmation &&
        _snapshot.phase != AutoTripPhase.waiting) {
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'not_awaiting_stop_confirmation',
      );
    }

    final deadline = nowUtc.toUtc().add(waitDuration);
    _snapshot = _snapshot.copyWith(
      phase: AutoTripPhase.waiting,
      waitUntilUtc: deadline,
    );
    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
      reason: 'wait_scheduled',
    );
  }

  AutoTripTransitionResult checkWaitExpiry(DateTime nowUtc) {
    if (_snapshot.phase != AutoTripPhase.waiting ||
        _snapshot.isSosLocked ||
        _snapshot.waitUntilUtc == null) {
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
      );
    }

    final utcNow = nowUtc.toUtc();
    if (!utcNow.isBefore(_snapshot.waitUntilUtc!)) {
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.awaitingStopConfirmation,
        clearWaitUntil: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.showStopConfirmationPopup,
        reason: 'wait_timer_expired',
      );
    }

    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
    );
  }

  AutoTripTransitionResult evaluateFix(LocationFix fix) {
    if (_snapshot.isManualTripActive) {
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'manual_trip_active',
      );
    }

    if (!fix.latitude.isFinite ||
        !fix.longitude.isFinite ||
        fix.accuracyMeters == null ||
        fix.accuracyMeters! > maxAcceptableAccuracyMeters) {
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'inaccurate_or_invalid_fix',
      );
    }

    final currentPoint = LatLngPoint(
      latitude: fix.latitude,
      longitude: fix.longitude,
    );
    final fixTimeUtc = fix.timestamp.toUtc();
    final speedKmh = _resolveSpeedKmh(fix, currentPoint, fixTimeUtc);
    _lastValidFix = fix;

    switch (_snapshot.phase) {
      case AutoTripPhase.idle:
        return _evaluateIdle(currentPoint, speedKmh);
      case AutoTripPhase.active:
        return _evaluateActive(currentPoint, fixTimeUtc, speedKmh);
      case AutoTripPhase.awaitingStopConfirmation:
      case AutoTripPhase.waiting:
        return _evaluateStopOrWaiting(currentPoint, fixTimeUtc, speedKmh);
    }
  }

  AutoTripTransitionResult _evaluateIdle(
    LatLngPoint currentPoint,
    double speedKmh,
  ) {
    if (speedKmh < triggerSpeedKmh) {
      _clearCandidateAnchors();
      _snapshot = _snapshot.copyWith(
        clearOrigin: true,
        accumulatedDistanceMeters: 0.0,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'speed_below_trigger_threshold',
      );
    }

    if (_candidateAnchorPoint == null) {
      _candidateAnchorPoint = currentPoint;
      _previousCandidatePoint = currentPoint;
      _snapshot = _snapshot.copyWith(
        originLat: currentPoint.latitude,
        originLng: currentPoint.longitude,
        accumulatedDistanceMeters: 0.0,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'candidate_anchor_set',
      );
    }

    final stepDist = _previousCandidatePoint == null
        ? 0.0
        : RouteDeviationDetector.haversineMeters(
            _previousCandidatePoint!.latitude,
            _previousCandidatePoint!.longitude,
            currentPoint.latitude,
            currentPoint.longitude,
          );
    _previousCandidatePoint = currentPoint;

    final accumulated = _snapshot.accumulatedDistanceMeters + stepDist;
    final straightDisplacement = RouteDeviationDetector.haversineMeters(
      _candidateAnchorPoint!.latitude,
      _candidateAnchorPoint!.longitude,
      currentPoint.latitude,
      currentPoint.longitude,
    );
    final effectiveDistance = math.max(accumulated, straightDisplacement);

    if (effectiveDistance > triggerDistanceMeters) {
      _lastActivePoint = currentPoint;
      _stationaryAnchorPoint = null;
      _clearCandidateAnchors();
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.active,
        accumulatedDistanceMeters: effectiveDistance,
        clearStationarySince: true,
        clearWaitUntil: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.startSilentAutoTrip,
        reason: 'speed_and_distance_triggered',
      );
    }

    _snapshot = _snapshot.copyWith(accumulatedDistanceMeters: effectiveDistance);
    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
      reason: 'accumulating_trigger_distance',
    );
  }

  AutoTripTransitionResult _evaluateActive(
    LatLngPoint currentPoint,
    DateTime fixTimeUtc,
    double speedKmh,
  ) {
    final stepDist = _lastActivePoint == null
        ? 0.0
        : RouteDeviationDetector.haversineMeters(
            _lastActivePoint!.latitude,
            _lastActivePoint!.longitude,
            currentPoint.latitude,
            currentPoint.longitude,
          );
    _lastActivePoint = currentPoint;
    var updatedDistance = _snapshot.accumulatedDistanceMeters + stepDist;

    if (_snapshot.isSosLocked) {
      _stationaryAnchorPoint = null;
      _snapshot = _snapshot.copyWith(
        accumulatedDistanceMeters: updatedDistance,
        clearStationarySince: true,
        clearWaitUntil: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
        reason: 'sos_locked',
      );
    }

    if (_stationaryAnchorPoint == null) {
      if (speedKmh <= stationarySpeedKmh) {
        _stationaryAnchorPoint = currentPoint;
        _snapshot = _snapshot.copyWith(
          accumulatedDistanceMeters: updatedDistance,
          stationarySinceUtc: fixTimeUtc,
        );
      } else {
        _snapshot = _snapshot.copyWith(
          accumulatedDistanceMeters: updatedDistance,
          clearStationarySince: true,
        );
      }
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
      );
    }

    final distFromAnchor = RouteDeviationDetector.haversineMeters(
      _stationaryAnchorPoint!.latitude,
      _stationaryAnchorPoint!.longitude,
      currentPoint.latitude,
      currentPoint.longitude,
    );
    final stillStationary = distFromAnchor <= stationaryRadiusMeters &&
        speedKmh <= stationarySpeedKmh;

    if (!stillStationary) {
      _stationaryAnchorPoint = null;
      _snapshot = _snapshot.copyWith(
        accumulatedDistanceMeters: updatedDistance,
        clearStationarySince: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.none,
      );
    }

    final since = _snapshot.stationarySinceUtc ?? fixTimeUtc;
    final dwell = fixTimeUtc.difference(since);
    if (dwell >= stopDwellDuration) {
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.awaitingStopConfirmation,
        accumulatedDistanceMeters: updatedDistance,
        stationarySinceUtc: since,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.showStopConfirmationPopup,
        reason: 'stopped_for_5_minutes',
      );
    }

    _snapshot = _snapshot.copyWith(
      accumulatedDistanceMeters: updatedDistance,
      stationarySinceUtc: since,
    );
    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
    );
  }

  AutoTripTransitionResult _evaluateStopOrWaiting(
    LatLngPoint currentPoint,
    DateTime fixTimeUtc,
    double speedKmh,
  ) {
    final distFromAnchor = _stationaryAnchorPoint == null
        ? 0.0
        : RouteDeviationDetector.haversineMeters(
            _stationaryAnchorPoint!.latitude,
            _stationaryAnchorPoint!.longitude,
            currentPoint.latitude,
            currentPoint.longitude,
          );

    if (speedKmh >= resumeSpeedKmh || distFromAnchor >= resumeDistanceMeters) {
      _stationaryAnchorPoint = null;
      _lastActivePoint = currentPoint;
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.active,
        accumulatedDistanceMeters:
            _snapshot.accumulatedDistanceMeters + distFromAnchor,
        clearStationarySince: true,
        clearWaitUntil: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.dismissPopupAndResumeTrip,
        reason: 'early_movement_detected',
      );
    }

    if (_snapshot.phase == AutoTripPhase.waiting &&
        !_snapshot.isSosLocked &&
        _snapshot.waitUntilUtc != null &&
        !fixTimeUtc.isBefore(_snapshot.waitUntilUtc!)) {
      _snapshot = _snapshot.copyWith(
        phase: AutoTripPhase.awaitingStopConfirmation,
        clearWaitUntil: true,
      );
      return AutoTripTransitionResult(
        state: _snapshot,
        action: AutoTripAction.showStopConfirmationPopup,
        reason: 'wait_timer_expired',
      );
    }

    return AutoTripTransitionResult(
      state: _snapshot,
      action: AutoTripAction.none,
    );
  }

  double _resolveSpeedKmh(
    LocationFix fix,
    LatLngPoint currentPoint,
    DateTime fixTimeUtc,
  ) {
    if (fix.speedMetersPerSec != null) {
      return fix.speedMetersPerSec! * 3.6;
    }
    final prev = _lastValidFix;
    if (prev == null) return 0.0;
    final dtMs = fixTimeUtc.difference(prev.timestamp.toUtc()).inMilliseconds;
    if (dtMs <= 0) return 0.0;
    final dist = RouteDeviationDetector.haversineMeters(
      prev.latitude,
      prev.longitude,
      currentPoint.latitude,
      currentPoint.longitude,
    );
    return (dist / (dtMs / 1000.0)) * 3.6;
  }

  void _clearCandidateAnchors() {
    _candidateAnchorPoint = null;
    _previousCandidatePoint = null;
  }

  void _clearAnchors() {
    _clearCandidateAnchors();
    _stationaryAnchorPoint = null;
    _lastActivePoint = null;
  }
}
