import 'dart:math' as math;

import '../models/location_fix.dart';
import '../models/routing_models.dart';
import 'route_deviation_detector.dart';

enum MovementTransitionType {
  stopped,
  resumed,
}

class MovementDwellTransition {
  final MovementTransitionType type;
  final double latitude;
  final double longitude;
  final DateTime occurredAtUtc;
  final int stopDurationSeconds;

  const MovementDwellTransition({
    required this.type,
    required this.latitude,
    required this.longitude,
    required this.occurredAtUtc,
    this.stopDurationSeconds = 0,
  });
}

/// Pure stateful detector for stationary stop and movement-resumed transitions
/// during an active trip.
class MovementDwellDetector {
  static const double maxAccurateMeters = 35.0;
  static const double stopAnchorRadiusMeters = 25.0;
  static const double lowSpeedMps = 0.8;
  static const Duration stopDurationThreshold = Duration(seconds: 45);
  static const double resumeDistanceMeters = 35.0;
  static const double resumeSpeedMps = 1.8;
  static const int resumeConsecutiveSpeedFixes = 2;

  LatLngPoint? _anchorPoint;
  DateTime? _anchorStartedAtUtc;
  bool _isStopped = false;
  DateTime? _stoppedSinceUtc;
  int _consecutiveFastFixes = 0;

  bool get isStopped => _isStopped;

  void reset() {
    _anchorPoint = null;
    _anchorStartedAtUtc = null;
    _isStopped = false;
    _stoppedSinceUtc = null;
    _consecutiveFastFixes = 0;
  }

  MovementDwellTransition? evaluate(LocationFix fix) {
    final accuracy = fix.accuracyMeters;
    if (accuracy == null || accuracy > maxAccurateMeters) {
      return null;
    }

    final point = LatLngPoint(
      latitude: fix.latitude,
      longitude: fix.longitude,
    );
    final fixTimeUtc = fix.timestamp.toUtc();

    if (!_isStopped) {
      final anchor = _anchorPoint;
      final anchorTime = _anchorStartedAtUtc;
      if (anchor == null || anchorTime == null) {
        _anchorPoint = point;
        _anchorStartedAtUtc = fixTimeUtc;
        return null;
      }

      final distFromAnchor = RouteDeviationDetector.haversineMeters(
        anchor.latitude,
        anchor.longitude,
        point.latitude,
        point.longitude,
      );
      final speed = fix.speedMetersPerSec;
      final isDwelling = distFromAnchor <= stopAnchorRadiusMeters ||
          (speed != null && speed < lowSpeedMps);

      if (!isDwelling) {
        _anchorPoint = point;
        _anchorStartedAtUtc = fixTimeUtc;
        return null;
      }

      if (fixTimeUtc.difference(anchorTime) >= stopDurationThreshold) {
        _isStopped = true;
        _stoppedSinceUtc = anchorTime;
        _consecutiveFastFixes = 0;
        return MovementDwellTransition(
          type: MovementTransitionType.stopped,
          latitude: anchor.latitude,
          longitude: anchor.longitude,
          occurredAtUtc: fixTimeUtc,
        );
      }
      return null;
    }

    // Currently stopped -> watch for clear movement resumption.
    final stopAnchor = _anchorPoint ?? point;
    final distFromStop = RouteDeviationDetector.haversineMeters(
      stopAnchor.latitude,
      stopAnchor.longitude,
      point.latitude,
      point.longitude,
    );
    final hasMovedFar = distFromStop > resumeDistanceMeters;
    final speed = fix.speedMetersPerSec;
    final isFastFix = speed != null && speed >= resumeSpeedMps;
    _consecutiveFastFixes = isFastFix ? _consecutiveFastFixes + 1 : 0;

    if (hasMovedFar || _consecutiveFastFixes >= resumeConsecutiveSpeedFixes) {
      final startedAt = _stoppedSinceUtc ?? _anchorStartedAtUtc ?? fixTimeUtc;
      final stopSeconds = math.max(
        0,
        fixTimeUtc.difference(startedAt).inSeconds,
      );
      _isStopped = false;
      _stoppedSinceUtc = null;
      _consecutiveFastFixes = 0;
      _anchorPoint = point;
      _anchorStartedAtUtc = fixTimeUtc;
      return MovementDwellTransition(
        type: MovementTransitionType.resumed,
        latitude: point.latitude,
        longitude: point.longitude,
        occurredAtUtc: fixTimeUtc,
        stopDurationSeconds: stopSeconds,
      );
    }

    return null;
  }
}
