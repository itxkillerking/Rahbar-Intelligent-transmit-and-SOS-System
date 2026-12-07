import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/routing_models.dart';
import 'package:rahbar/domain/services/route_deviation_detector.dart';

LocationFix _fix({
  required double lat,
  required double lng,
  double? accuracy = 8.0,
  required DateTime timestamp,
}) {
  return LocationFix(
    latitude: lat,
    longitude: lng,
    accuracyMeters: accuracy,
    timestamp: timestamp,
    provider: 'gps',
  );
}

void main() {
  final route = <LatLngPoint>[
    const LatLngPoint(latitude: 31.5200, longitude: 74.3500),
    const LatLngPoint(latitude: 31.5300, longitude: 74.3500),
  ];
  const destination = LatLngPoint(latitude: 31.5300, longitude: 74.3500);

  test('ignores single jitter spike, requires 3 consecutive accurate off-route fixes, and honors 45s cooldown', () {
    final detector = RouteDeviationDetector();
    final t0 = DateTime.utc(2026, 12, 8, 12, 0, 0);

    // On-route point (~10m east of route)
    final onRoute = detector.evaluateFix(
      fix: _fix(lat: 31.5230, lng: 74.3501, timestamp: t0),
      routePolyline: route,
      destination: destination,
      nowUtc: t0,
    );
    expect(onRoute.isOffRoute, isFalse);
    expect(onRoute.deviationConfirmed, isFalse);

    // Single off-route spike (~200m east) -> does not confirm yet
    final spike1 = detector.evaluateFix(
      fix: _fix(lat: 31.5235, lng: 74.3522, timestamp: t0.add(const Duration(seconds: 5))),
      routePolyline: route,
      destination: destination,
      nowUtc: t0.add(const Duration(seconds: 5)),
    );
    expect(spike1.consecutiveOffRouteCount, 1);
    expect(spike1.deviationConfirmed, isFalse);

    // Back on route -> resets counter to 0
    final backOn = detector.evaluateFix(
      fix: _fix(lat: 31.5240, lng: 74.3500, timestamp: t0.add(const Duration(seconds: 10))),
      routePolyline: route,
      destination: destination,
      nowUtc: t0.add(const Duration(seconds: 10)),
    );
    expect(backOn.consecutiveOffRouteCount, 0);
    expect(backOn.deviationConfirmed, isFalse);

    // Weak signal off-route (>35m accuracy) -> ignored completely
    final weakSpike = detector.evaluateFix(
      fix: _fix(
        lat: 31.5245,
        lng: 74.3530,
        accuracy: 60.0,
        timestamp: t0.add(const Duration(seconds: 12)),
      ),
      routePolyline: route,
      destination: destination,
      nowUtc: t0.add(const Duration(seconds: 12)),
    );
    expect(weakSpike.evaluated, isFalse);
    expect(detector.consecutiveOffRouteCount, 0);

    // 3 consecutive accurate off-route fixes -> triggers on 3rd
    for (int i = 1; i <= 2; i++) {
      final step = detector.evaluateFix(
        fix: _fix(
          lat: 31.5250,
          lng: 74.3525,
          timestamp: t0.add(Duration(seconds: 15 + i * 2)),
        ),
        routePolyline: route,
        destination: destination,
        nowUtc: t0.add(Duration(seconds: 15 + i * 2)),
      );
      expect(step.deviationConfirmed, isFalse);
    }

    final tTrigger = t0.add(const Duration(seconds: 21));
    final confirmed = detector.evaluateFix(
      fix: _fix(lat: 31.5255, lng: 74.3525, timestamp: tTrigger),
      routePolyline: route,
      destination: destination,
      nowUtc: tTrigger,
    );
    expect(confirmed.deviationConfirmed, isTrue);

    // Next 3 fixes within 45s cooldown -> blocked by cooldown
    for (int i = 1; i <= 3; i++) {
      final withinCooldown = detector.evaluateFix(
        fix: _fix(
          lat: 31.5260,
          lng: 74.3525,
          timestamp: tTrigger.add(Duration(seconds: i * 5)),
        ),
        routePolyline: route,
        destination: destination,
        nowUtc: tTrigger.add(Duration(seconds: i * 5)),
      );
      expect(withinCooldown.deviationConfirmed, isFalse);
    }

    // After 45s cooldown -> next off-route check confirms immediately (since count already >=3)
    final afterCooldown = detector.evaluateFix(
      fix: _fix(
        lat: 31.5265,
        lng: 74.3525,
        timestamp: tTrigger.add(const Duration(seconds: 46)),
      ),
      routePolyline: route,
      destination: destination,
      nowUtc: tTrigger.add(const Duration(seconds: 46)),
    );
    expect(afterCooldown.deviationConfirmed, isTrue);
  });

  test('detects arrival within 50m of destination', () {
    final detector = RouteDeviationDetector();
    final eval = detector.evaluateFix(
      fix: _fix(
        lat: 31.5298,
        lng: 74.3500,
        timestamp: DateTime.utc(2026, 12, 8, 12, 5, 0),
      ),
      routePolyline: route,
      destination: destination,
    );
    expect(eval.isNearDestination, isTrue);
    expect(eval.distanceToDestinationMeters!, lessThanOrEqualTo(50.0));
  });
}
