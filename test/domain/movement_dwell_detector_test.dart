import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/services/movement_dwell_detector.dart';

void main() {
  LocationFix makeFix({
    required double lat,
    required double lng,
    required DateTime timestamp,
    double? accuracy = 8.0,
    double? speed = 0.0,
  }) {
    return LocationFix(
      latitude: lat,
      longitude: lng,
      accuracyMeters: accuracy,
      speedMetersPerSec: speed,
      timestamp: timestamp,
      provider: 'gps',
    );
  }

  test('ignores brief stops under 45s and emits a single movement_stopped at >= 45s', () {
    final detector = MovementDwellDetector();
    final t0 = DateTime.utc(2026, 12, 9, 10, 0, 0);

    // Anchor at t0
    expect(detector.evaluate(makeFix(lat: 31.5200, lng: 74.3500, timestamp: t0)), isNull);
    // Still within 25m at t=30s -> under 45s threshold -> null
    expect(
      detector.evaluate(makeFix(lat: 31.52005, lng: 74.35005, timestamp: t0.add(const Duration(seconds: 30)))),
      isNull,
    );
    expect(detector.isStopped, isFalse);

    // Weak GPS fix is ignored cleanly
    expect(
      detector.evaluate(makeFix(lat: 31.5200, lng: 74.3500, accuracy: 80.0, timestamp: t0.add(const Duration(seconds: 50)))),
      isNull,
    );

    // At t=45s accurate fix within anchor -> emits single movement_stopped at anchor
    final stopped = detector.evaluate(
      makeFix(lat: 31.52004, lng: 74.35004, timestamp: t0.add(const Duration(seconds: 45))),
    );
    expect(stopped, isNotNull);
    expect(stopped!.type, MovementTransitionType.stopped);
    expect(stopped.latitude, 31.5200);
    expect(stopped.longitude, 74.3500);
    expect(detector.isStopped, isTrue);

    // Remaining stationary does not emit duplicate movement_stopped
    expect(
      detector.evaluate(makeFix(lat: 31.52005, lng: 74.35005, timestamp: t0.add(const Duration(seconds: 60)))),
      isNull,
    );
  });

  test('emits single movement_resumed with stop_duration_sec on >35m move or 2 fast fixes and resets on reset()', () {
    final detector = MovementDwellDetector();
    final t0 = DateTime.utc(2026, 12, 9, 10, 5, 0);

    expect(detector.evaluate(makeFix(lat: 31.5200, lng: 74.3500, timestamp: t0)), isNull);
    final stopped = detector.evaluate(
      makeFix(lat: 31.5200, lng: 74.3500, timestamp: t0.add(const Duration(seconds: 50))),
    );
    expect(stopped?.type, MovementTransitionType.stopped);

    // Single fast speed spike (<35m) does not immediately resume
    expect(
      detector.evaluate(makeFix(lat: 31.52005, lng: 74.3500, speed: 2.2, timestamp: t0.add(const Duration(seconds: 70)))),
      isNull,
    );

    // Second consecutive accurate fix with speed >= 1.8 m/s resumes with 75s stop duration
    final resumed = detector.evaluate(
      makeFix(lat: 31.52010, lng: 74.3500, speed: 2.4, timestamp: t0.add(const Duration(seconds: 75))),
    );
    expect(resumed, isNotNull);
    expect(resumed!.type, MovementTransitionType.resumed);
    expect(resumed.stopDurationSeconds, 75);
    expect(detector.isStopped, isFalse);

    // Moving >35m also triggers resumed cleanly after stop
    detector.reset();
    expect(detector.evaluate(makeFix(lat: 31.5200, lng: 74.3500, timestamp: t0)), isNull);
    expect(
      detector.evaluate(makeFix(lat: 31.5200, lng: 74.3500, timestamp: t0.add(const Duration(seconds: 45))))?.type,
      MovementTransitionType.stopped,
    );
    final movedFarResumed = detector.evaluate(
      // ~55m north
      makeFix(lat: 31.5205, lng: 74.3500, speed: 0.9, timestamp: t0.add(const Duration(seconds: 65))),
    );
    expect(movedFarResumed?.type, MovementTransitionType.resumed);
    expect(movedFarResumed?.stopDurationSeconds, 65);

    // Reset clears stopped state cleanly (e.g. on pause/stop)
    detector.reset();
    expect(detector.isStopped, isFalse);
  });
}
