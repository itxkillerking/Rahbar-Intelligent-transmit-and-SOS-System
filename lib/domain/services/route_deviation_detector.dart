import 'dart:math';

import '../models/location_fix.dart';
import '../models/routing_models.dart';

class RouteSnapTrimResult {
  final LatLngPoint snappedPoint;
  final double distanceToRouteMeters;
  final List<LatLngPoint> remainingPolyline;
  final int closestSegmentIndex;

  const RouteSnapTrimResult({
    required this.snappedPoint,
    required this.distanceToRouteMeters,
    required this.remainingPolyline,
    required this.closestSegmentIndex,
  });

  bool get isOnRouteForTrim =>
      distanceToRouteMeters <=
      RouteDeviationDetector.routeTrimOnRouteThresholdMeters;

  bool get shouldSnapMarker =>
      distanceToRouteMeters <=
      RouteDeviationDetector.visualSnapThresholdMeters;
}

class RouteDeviationEvaluation {
  final bool evaluated;
  final double? distanceFromRouteMeters;
  final double? distanceToDestinationMeters;
  final int consecutiveOffRouteCount;
  final bool isOffRoute;
  final bool deviationConfirmed;
  final bool isNearDestination;

  const RouteDeviationEvaluation({
    required this.evaluated,
    this.distanceFromRouteMeters,
    this.distanceToDestinationMeters,
    required this.consecutiveOffRouteCount,
    required this.isOffRoute,
    required this.deviationConfirmed,
    required this.isNearDestination,
  });

  const RouteDeviationEvaluation.ignored()
      : evaluated = false,
        distanceFromRouteMeters = null,
        distanceToDestinationMeters = null,
        consecutiveOffRouteCount = 0,
        isOffRoute = false,
        deviationConfirmed = false,
        isNearDestination = false;
}

class RouteDeviationDetector {
  static const double offRouteThresholdMeters = 75.0;
  static const double routeTrimOnRouteThresholdMeters = 35.0;
  static const double visualSnapThresholdMeters = 30.0;
  static const int consecutiveFixesRequired = 3;
  static const Duration recalculationCooldown = Duration(seconds: 45);
  static const double arrivalRadiusMeters = 50.0;
  static const double _earthRadiusMeters = 6371000.0;

  int _consecutiveOffRouteCount = 0;
  DateTime? _lastDeviationTriggeredAtUtc;

  int get consecutiveOffRouteCount => _consecutiveOffRouteCount;

  void reset() {
    _consecutiveOffRouteCount = 0;
    _lastDeviationTriggeredAtUtc = null;
  }

  RouteDeviationEvaluation evaluateFix({
    required LocationFix fix,
    required List<LatLngPoint> routePolyline,
    LatLngPoint? destination,
    DateTime? nowUtc,
  }) {
    // Only evaluate accurate GPS fixes (accuracy <= 35 m) when a route exists.
    final accuracy = fix.accuracyMeters;
    if (routePolyline.isEmpty ||
        accuracy == null ||
        accuracy > kWeakAccuracyThresholdMeters) {
      return const RouteDeviationEvaluation.ignored();
    }

    final currentUtc = (nowUtc ?? fix.timestamp).toUtc();
    final routeDistance = distanceToPolylineMeters(
      latitude: fix.latitude,
      longitude: fix.longitude,
      polyline: routePolyline,
    );
    final destDistance = destination != null
        ? haversineMeters(
            fix.latitude,
            fix.longitude,
            destination.latitude,
            destination.longitude,
          )
        : null;

    if (routeDistance > offRouteThresholdMeters) {
      _consecutiveOffRouteCount++;
    } else {
      _consecutiveOffRouteCount = 0;
    }

    final bool offRouteNow = _consecutiveOffRouteCount > 0;
    bool confirmed = false;
    if (_consecutiveOffRouteCount >= consecutiveFixesRequired) {
      final inCooldown = _lastDeviationTriggeredAtUtc != null &&
          currentUtc.difference(_lastDeviationTriggeredAtUtc!) <
              recalculationCooldown;
      if (!inCooldown) {
        confirmed = true;
        _consecutiveOffRouteCount = 0;
        _lastDeviationTriggeredAtUtc = currentUtc;
      }
    }

    final nearDestination =
        destDistance != null && destDistance <= arrivalRadiusMeters;

    return RouteDeviationEvaluation(
      evaluated: true,
      distanceFromRouteMeters: routeDistance,
      distanceToDestinationMeters: destDistance,
      consecutiveOffRouteCount: _consecutiveOffRouteCount,
      isOffRoute: offRouteNow || confirmed,
      deviationConfirmed: confirmed,
      isNearDestination: nearDestination,
    );
  }

  /// Projects `(latitude, longitude)` onto [polyline], returning the snapped
  /// point, distance to the route in meters, and the visually trimmed remaining
  /// polyline starting from the snapped point to the final route vertex.
  static RouteSnapTrimResult projectAndTrimRoute({
    required double latitude,
    required double longitude,
    required List<LatLngPoint> polyline,
  }) {
    if (polyline.isEmpty) {
      return RouteSnapTrimResult(
        snappedPoint: LatLngPoint(latitude: latitude, longitude: longitude),
        distanceToRouteMeters: double.infinity,
        remainingPolyline: const <LatLngPoint>[],
        closestSegmentIndex: -1,
      );
    }
    if (polyline.length == 1) {
      final d = haversineMeters(
        latitude,
        longitude,
        polyline.first.latitude,
        polyline.first.longitude,
      );
      return RouteSnapTrimResult(
        snappedPoint: polyline.first,
        distanceToRouteMeters: d,
        remainingPolyline: List<LatLngPoint>.unmodifiable(polyline),
        closestSegmentIndex: 0,
      );
    }

    int bestSegmentIndex = 0;
    LatLngPoint bestPoint = polyline.first;
    double bestDistance = double.infinity;

    for (int i = 0; i < polyline.length - 1; i++) {
      final projected = _closestPointOnSegment(
        latitude: latitude,
        longitude: longitude,
        start: polyline[i],
        end: polyline[i + 1],
      );
      if (projected.distanceMeters < bestDistance) {
        bestDistance = projected.distanceMeters;
        bestPoint = projected.point;
        bestSegmentIndex = i;
      }
    }

    final remaining = <LatLngPoint>[bestPoint];
    for (int i = bestSegmentIndex + 1; i < polyline.length; i++) {
      final vertex = polyline[i];
      if (haversineMeters(
            remaining.last.latitude,
            remaining.last.longitude,
            vertex.latitude,
            vertex.longitude,
          ) >=
          0.1) {
        remaining.add(vertex);
      }
    }

    return RouteSnapTrimResult(
      snappedPoint: bestPoint,
      distanceToRouteMeters: bestDistance,
      remainingPolyline: List<LatLngPoint>.unmodifiable(remaining),
      closestSegmentIndex: bestSegmentIndex,
    );
  }

  /// Computes minimum distance in meters from `(latitude, longitude)` to the
  /// polyline using tangent-plane projection per segment and Haversine metric.
  static double distanceToPolylineMeters({
    required double latitude,
    required double longitude,
    required List<LatLngPoint> polyline,
  }) {
    if (polyline.isEmpty) return double.infinity;
    return projectAndTrimRoute(
      latitude: latitude,
      longitude: longitude,
      polyline: polyline,
    ).distanceToRouteMeters;
  }

  static double distanceToSegmentMeters({
    required double latitude,
    required double longitude,
    required LatLngPoint start,
    required LatLngPoint end,
  }) {
    return _closestPointOnSegment(
      latitude: latitude,
      longitude: longitude,
      start: start,
      end: end,
    ).distanceMeters;
  }

  static ({LatLngPoint point, double distanceMeters}) _closestPointOnSegment({
    required double latitude,
    required double longitude,
    required LatLngPoint start,
    required LatLngPoint end,
  }) {
    final refLatRad = latitude * (pi / 180.0);
    final cosLat = cos(refLatRad).abs().clamp(0.01, 1.0);
    const metersPerDegLat = _earthRadiusMeters * (pi / 180.0);
    final metersPerDegLng = metersPerDegLat * cosLat;

    final ax = (start.longitude - longitude) * metersPerDegLng;
    final ay = (start.latitude - latitude) * metersPerDegLat;
    final bx = (end.longitude - longitude) * metersPerDegLng;
    final by = (end.latitude - latitude) * metersPerDegLat;

    final abx = bx - ax;
    final aby = by - ay;
    final lenSq = abx * abx + aby * aby;
    if (lenSq <= 1e-9) {
      return (
        point: start,
        distanceMeters: haversineMeters(
          latitude,
          longitude,
          start.latitude,
          start.longitude,
        ),
      );
    }

    final t = (-(ax * abx + ay * aby) / lenSq).clamp(0.0, 1.0);
    final projLng = start.longitude + t * (end.longitude - start.longitude);
    final projLat = start.latitude + t * (end.latitude - start.latitude);
    final projPoint = LatLngPoint(latitude: projLat, longitude: projLng);
    return (
      point: projPoint,
      distanceMeters: haversineMeters(latitude, longitude, projLat, projLng),
    );
  }

  static double haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    final dLat = (lat2 - lat1) * (pi / 180.0);
    final dLng = (lng2 - lng1) * (pi / 180.0);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * (pi / 180.0)) *
            cos(lat2 * (pi / 180.0)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    return _earthRadiusMeters * (2 * atan2(sqrt(a), sqrt(1 - a)));
  }
}
