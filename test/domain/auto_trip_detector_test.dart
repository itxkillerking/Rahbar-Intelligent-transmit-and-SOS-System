import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/domain/models/auto_trip_state.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/services/auto_trip_detector.dart';
import 'package:rahbar/domain/services/auto_trip_retention_policy.dart';

LocationFix _fix({
  required double lat,
  required double lng,
  required DateTime timeUtc,
  double speedKmh = 0.0,
  double? accuracyMeters = 10.0,
}) {
  return LocationFix(
    latitude: lat,
    longitude: lng,
    accuracyMeters: accuracyMeters,
    speedMetersPerSec: speedKmh / 3.6,
    timestamp: timeUtc,
  );
}

void main() {
  group('AutoTripDetector', () {
    test('ignores noisy GPS fixes (> 50 m) and slow walking (< 10 km/h)', () {
      final detector = AutoTripDetector();
      final t0 = DateTime.utc(2026, 12, 10, 8, 0);

      // Noisy jump with high speed and > 200 m -> ignored
      final noisy1 = detector.evaluateFix(
        _fix(
          lat: 31.4697,
          lng: 74.2728,
          timeUtc: t0,
          speedKmh: 25.0,
          accuracyMeters: 80.0,
        ),
      );
      final noisy2 = detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 30)),
          speedKmh: 25.0,
          accuracyMeters: 85.0,
        ),
      );
      expect(noisy1.action, AutoTripAction.none);
      expect(noisy2.action, AutoTripAction.none);
      expect(detector.state.phase, AutoTripPhase.idle);

      // Slow walking (4 km/h) over ~250 m -> never reaches 10 km/h
      final walk1 = detector.evaluateFix(
        _fix(lat: 31.4697, lng: 74.2728, timeUtc: t0, speedKmh: 4.0),
      );
      final walk2 = detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 4)),
          speedKmh: 4.5,
        ),
      );
      expect(walk1.action, AutoTripAction.none);
      expect(walk2.action, AutoTripAction.none);
      expect(detector.state.phase, AutoTripPhase.idle);

      // Brief >= 10 km/h burst (< 150 m) then slow down -> resets anchor
      detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 5)),
          speedKmh: 12.0,
        ),
      );
      detector.evaluateFix(
        _fix(
          lat: 31.4726, // ~67 m north
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 5, seconds: 15)),
          speedKmh: 12.0,
        ),
      );
      expect(detector.state.originLat, isNotNull);

      detector.evaluateFix(
        _fix(
          lat: 31.4727,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 5, seconds: 30)),
          speedKmh: 3.0,
        ),
      );
      expect(detector.state.phase, AutoTripPhase.idle);
      expect(detector.state.originLat, isNull);
    });

    test(
        'triggers startSilentAutoTrip once at >= 10 km/h over > 150 m and respects manual trip guard',
        () {
      final detector = AutoTripDetector();
      final t0 = DateTime.utc(2026, 12, 10, 9, 0);

      // Anchors when moving at 15 km/h
      final r1 = detector.evaluateFix(
        _fix(lat: 31.4697, lng: 74.2728, timeUtc: t0, speedKmh: 15.0),
      );
      expect(r1.action, AutoTripAction.none);
      expect(r1.state.phase, AutoTripPhase.idle);

      // ~90 m north (< 150 m) -> still accumulating
      final r2 = detector.evaluateFix(
        _fix(
          lat: 31.4705,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 20)),
          speedKmh: 16.0,
        ),
      );
      expect(r2.action, AutoTripAction.none);
      expect(r2.state.phase, AutoTripPhase.idle);

      // ~200 m total north (> 150 m) -> triggers once
      final r3 = detector.evaluateFix(
        _fix(
          lat: 31.4715,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 40)),
          speedKmh: 18.0,
        ),
      );
      expect(r3.action, AutoTripAction.startSilentAutoTrip);
      expect(r3.state.phase, AutoTripPhase.active);
      expect(r3.state.originLat, closeTo(31.4697, 0.0001));

      // Continued movement stays active without re-emitting start action
      final r4 = detector.evaluateFix(
        _fix(
          lat: 31.4730,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 70)),
          speedKmh: 20.0,
        ),
      );
      expect(r4.action, AutoTripAction.none);
      expect(r4.state.phase, AutoTripPhase.active);

      // Manual trip takes precedence cleanly
      final manualDetector = AutoTripDetector();
      manualDetector.setManualTripActive(true);
      manualDetector.evaluateFix(
        _fix(lat: 31.4697, lng: 74.2728, timeUtc: t0, speedKmh: 20.0),
      );
      final blocked = manualDetector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 30)),
          speedKmh: 22.0,
        ),
      );
      expect(blocked.action, AutoTripAction.none);
      expect(blocked.state.phase, AutoTripPhase.idle);
    });

    test(
        '5-minute stop triggers popup, handles "I am Home", "Wait 15m" expiry, and early-movement auto-resume',
        () {
      final detector = AutoTripDetector();
      final t0 = DateTime.utc(2026, 12, 10, 10, 0);

      // Start silent auto-trip
      detector.evaluateFix(
        _fix(lat: 31.4697, lng: 74.2728, timeUtc: t0, speedKmh: 18.0),
      );
      detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 40)),
          speedKmh: 20.0,
        ),
      );
      expect(detector.state.phase, AutoTripPhase.active);

      // Stop at stationary anchor
      final tStopStart = t0.add(const Duration(minutes: 2));
      detector.evaluateFix(
        _fix(lat: 31.4720, lng: 74.2728, timeUtc: tStopStart, speedKmh: 0.5),
      );
      final before5m = detector.evaluateFix(
        _fix(
          lat: 31.47205,
          lng: 74.2728,
          timeUtc: tStopStart.add(const Duration(minutes: 4, seconds: 50)),
          speedKmh: 0.0,
        ),
      );
      expect(before5m.action, AutoTripAction.none);
      expect(before5m.state.phase, AutoTripPhase.active);

      // At 5 minutes -> awaitingStopConfirmation + showStopConfirmationPopup
      final at5m = detector.evaluateFix(
        _fix(
          lat: 31.47205,
          lng: 74.2728,
          timeUtc: tStopStart.add(const Duration(minutes: 5)),
          speedKmh: 0.0,
        ),
      );
      expect(at5m.action, AutoTripAction.showStopConfirmationPopup);
      expect(at5m.state.phase, AutoTripPhase.awaitingStopConfirmation);

      // User selects "Still Out / Wait 15m" -> suppresses popup until deadline
      final tWaitChosen = tStopStart.add(const Duration(minutes: 5, seconds: 5));
      final waitScheduled = detector.onUserSelectedWait(
        const Duration(minutes: 15),
        tWaitChosen,
      );
      expect(waitScheduled.state.phase, AutoTripPhase.waiting);
      expect(waitScheduled.action, AutoTripAction.none);

      final duringWait = detector.evaluateFix(
        _fix(
          lat: 31.47205,
          lng: 74.2728,
          timeUtc: tWaitChosen.add(const Duration(minutes: 10)),
          speedKmh: 0.5,
        ),
      );
      expect(duringWait.action, AutoTripAction.none);
      expect(duringWait.state.phase, AutoTripPhase.waiting);

      // Wait timer expires -> re-prompts popup cleanly
      final expired = detector.checkWaitExpiry(
        tWaitChosen.add(const Duration(minutes: 15)),
      );
      expect(expired.action, AutoTripAction.showStopConfirmationPopup);
      expect(expired.state.phase, AutoTripPhase.awaitingStopConfirmation);

      // User starts moving early while popup or waiting is active -> auto-resumes
      detector.onUserSelectedWait(
        const Duration(minutes: 15),
        tWaitChosen.add(const Duration(minutes: 15, seconds: 5)),
      );
      final resumed = detector.evaluateFix(
        _fix(
          lat: 31.4730, // > 60 m away & 14 km/h
          lng: 74.2728,
          timeUtc: tWaitChosen.add(const Duration(minutes: 17)),
          speedKmh: 14.0,
        ),
      );
      expect(resumed.action, AutoTripAction.dismissPopupAndResumeTrip);
      expect(resumed.state.phase, AutoTripPhase.active);
      expect(resumed.state.waitUntilUtc, isNull);
      expect(resumed.state.stationarySinceUtc, isNull);

      // Stop again for 5 minutes and tap "I'm Home / End Trip"
      final tStop2 = tWaitChosen.add(const Duration(minutes: 20));
      detector.evaluateFix(
        _fix(lat: 31.4730, lng: 74.2728, timeUtc: tStop2, speedKmh: 0.0),
      );
      final popup2 = detector.evaluateFix(
        _fix(
          lat: 31.4730,
          lng: 74.2728,
          timeUtc: tStop2.add(const Duration(minutes: 5)),
          speedKmh: 0.0,
        ),
      );
      expect(popup2.action, AutoTripAction.showStopConfirmationPopup);

      final arrived = detector.onUserConfirmedArrived();
      expect(arrived.action, AutoTripAction.endAutoTrip);
      expect(arrived.state.phase, AutoTripPhase.idle);
    });

    test('SOS lock suppresses stop popups and blocks auto-end', () {
      final detector = AutoTripDetector();
      final t0 = DateTime.utc(2026, 12, 10, 11, 0);

      detector.evaluateFix(
        _fix(lat: 31.4697, lng: 74.2728, timeUtc: t0, speedKmh: 18.0),
      );
      detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(seconds: 40)),
          speedKmh: 18.0,
        ),
      );
      detector.markSosLocked(true);

      // Stationary for 10 minutes while SOS-locked -> zero popups
      detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 1)),
          speedKmh: 0.0,
        ),
      );
      final after10m = detector.evaluateFix(
        _fix(
          lat: 31.4720,
          lng: 74.2728,
          timeUtc: t0.add(const Duration(minutes: 11)),
          speedKmh: 0.0,
        ),
      );
      expect(after10m.action, AutoTripAction.none);
      expect(after10m.state.phase, AutoTripPhase.active);
      expect(detector.onUserConfirmedArrived().action, AutoTripAction.none);
    });
  });

  group('AutoTripRetentionPolicy', () {
    test('deletes expired/past-midnight normal auto-trips but preserves SOS, manual, and active trips',
        () {
      const policy = AutoTripRetentionPolicy();
      final nowLocal = DateTime(2026, 12, 10, 1, 0); // 01:00 AM local

      final expiredYesterday = AutoTripRetentionRecord(
        tripId: 'auto-yesterday',
        isAutoTrip: true,
        hasSosEvent: false,
        isActive: false,
        startedAtUtc: DateTime(2026, 12, 9, 22, 0).toUtc(),
        endedAtUtc: DateTime(2026, 12, 9, 23, 30).toUtc(),
      );
      final sameDayRecent = AutoTripRetentionRecord(
        tripId: 'auto-today',
        isAutoTrip: true,
        hasSosEvent: false,
        isActive: false,
        startedAtUtc: DateTime(2026, 12, 10, 0, 10).toUtc(),
        endedAtUtc: DateTime(2026, 12, 10, 0, 30).toUtc(),
      );
      final sosLockedAuto = AutoTripRetentionRecord(
        tripId: 'auto-sos',
        isAutoTrip: true,
        hasSosEvent: true,
        isActive: false,
        startedAtUtc: DateTime(2026, 12, 1, 10, 0).toUtc(),
        endedAtUtc: DateTime(2026, 12, 1, 11, 0).toUtc(),
      );
      final manualOldTrip = AutoTripRetentionRecord(
        tripId: 'manual-old',
        isAutoTrip: false,
        hasSosEvent: false,
        isActive: false,
        startedAtUtc: DateTime(2026, 12, 1, 10, 0).toUtc(),
        endedAtUtc: DateTime(2026, 12, 1, 11, 0).toUtc(),
      );
      final activeAutoOld = AutoTripRetentionRecord(
        tripId: 'auto-active',
        isAutoTrip: true,
        hasSosEvent: false,
        isActive: true,
        startedAtUtc: DateTime(2026, 12, 8, 10, 0).toUtc(),
      );

      final ids = policy.selectExpiredTripIds(
        [
          expiredYesterday,
          sameDayRecent,
          sosLockedAuto,
          manualOldTrip,
          activeAutoOld,
        ],
        nowLocal,
      );

      expect(ids, equals(<String>['auto-yesterday']));
      expect(policy.shouldDelete(sosLockedAuto, nowLocal), isFalse);
      expect(policy.shouldDelete(manualOldTrip, nowLocal), isFalse);
      expect(policy.shouldDelete(activeAutoOld, nowLocal), isFalse);
    });
  });
}
