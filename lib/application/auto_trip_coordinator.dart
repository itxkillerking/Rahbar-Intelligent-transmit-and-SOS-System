import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/auto_trip_state.dart';
import '../domain/models/emergency_status.dart';
import '../domain/models/location_fix.dart';
import '../domain/services/auto_trip_detector.dart';
import '../domain/services/auto_trip_retention_policy.dart';
import 'emergency_controller.dart';
import 'providers.dart';
import 'telemetry_controller.dart';

class AutoTripCoordinatorState {
  final AutoTripSnapshot snapshot;
  final bool isStopPromptVisible;
  final bool isAutoTripRecording;
  final DateTime? waitUntilUtc;
  final int lastPrunedTripCount;

  const AutoTripCoordinatorState({
    this.snapshot = const AutoTripSnapshot(),
    this.isStopPromptVisible = false,
    this.isAutoTripRecording = false,
    this.waitUntilUtc,
    this.lastPrunedTripCount = 0,
  });

  AutoTripCoordinatorState copyWith({
    AutoTripSnapshot? snapshot,
    bool? isStopPromptVisible,
    bool? isAutoTripRecording,
    DateTime? waitUntilUtc,
    bool clearWaitUntil = false,
    int? lastPrunedTripCount,
  }) {
    return AutoTripCoordinatorState(
      snapshot: snapshot ?? this.snapshot,
      isStopPromptVisible: isStopPromptVisible ?? this.isStopPromptVisible,
      isAutoTripRecording: isAutoTripRecording ?? this.isAutoTripRecording,
      waitUntilUtc:
          clearWaitUntil ? null : (waitUntilUtc ?? this.waitUntilUtc),
      lastPrunedTripCount: lastPrunedTripCount ?? this.lastPrunedTripCount,
    );
  }
}

/// Orchestrates passive Smart Auto-Trip detection, 5-minute stop prompts,
/// wait-timer scheduling, SOS locking, and 24h retention cleanup around
/// [TelemetryController] without cluttering manual trip code.
class AutoTripCoordinator extends StateNotifier<AutoTripCoordinatorState> {
  final Ref _ref;
  final AutoTripDetector _detector;
  final AutoTripRetentionPolicy _retentionPolicy;
  final DateTime Function() _clock;
  final Timer Function(Duration duration, void Function() onExpire)
      _waitTimerBuilder;

  StreamSubscription<LocationFix>? _locationSub;
  Timer? _waitTimer;

  AutoTripCoordinator(
    this._ref, {
    AutoTripDetector? detector,
    AutoTripRetentionPolicy retentionPolicy = const AutoTripRetentionPolicy(),
    DateTime Function()? clock,
    Timer Function(Duration duration, void Function() onExpire)? waitTimerBuilder,
    bool subscribeToStreams = true,
  })  : _detector = detector ?? AutoTripDetector(),
        _retentionPolicy = retentionPolicy,
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _waitTimerBuilder =
            waitTimerBuilder ?? ((duration, onExpire) => Timer(duration, onExpire)),
        super(const AutoTripCoordinatorState()) {
    _initListeners(subscribeToStreams: subscribeToStreams);
  }

  TelemetryController get _telemetry =>
      _ref.read(telemetryControllerProvider.notifier);

  void _initListeners({required bool subscribeToStreams}) {
    if (subscribeToStreams) {
      _locationSub =
          _ref.read(locationServiceProvider).locationStream.listen(onLocationFix);
    }

    _ref.listen<TelemetryState>(telemetryControllerProvider, (prev, next) {
      final manualActive = _isManualTripRunning(next);
      if (manualActive != _detector.state.isManualTripActive) {
        final res = _detector.setManualTripActive(manualActive);
        if (manualActive) {
          _cancelWaitTimer();
        }
        _syncFromSnapshot(res.state);
      } else if (prev != null &&
          prev.isActiveTripAuto &&
          prev.activeTripId != null &&
          next.activeTripId == null &&
          !next.isTrackingActive &&
          !next.isTrackingPaused &&
          _detector.state.phase != AutoTripPhase.idle) {
        // User ended the auto-trip directly from tracking controls.
        _cancelWaitTimer();
        _detector.reset();
        _syncFromSnapshot(_detector.state);
      }
    });

    _ref.listen<EmergencyState>(emergencyControllerProvider, (prev, next) {
      _evaluateEmergencyState(next);
    });

    final initialTelemetry = _ref.read(telemetryControllerProvider);
    if (_isManualTripRunning(initialTelemetry)) {
      _detector.setManualTripActive(true);
    }
    _evaluateEmergencyState(_ref.read(emergencyControllerProvider));
    _syncFromSnapshot(_detector.state);
  }

  bool _isManualTripRunning(TelemetryState telemetry) {
    return (telemetry.isTrackingActive || telemetry.isTrackingPaused) &&
        !telemetry.isActiveTripAuto;
  }

  void _evaluateEmergencyState(EmergencyState emergency) {
    final active = emergency.activeEmergency;
    final isSosActive =
        active != null && active.status != EmergencyStatus.resolved;
    if (isSosActive && !_detector.state.isSosLocked) {
      _cancelWaitTimer();
      final res = _detector.markSosLocked(true);
      _syncFromSnapshot(res.state);
      unawaited(_telemetry.markActiveTripSosLocked());
    }
  }

  Future<void> onLocationFix(LocationFix fix) async {
    if (!mounted) return;
    final res = _detector.evaluateFix(fix);
    await _applyTransition(res);
  }

  Future<bool> confirmArrivedHome() async {
    if (!mounted) return false;
    final res = _detector.onUserConfirmedArrived();
    await _applyTransition(res);
    return res.action == AutoTripAction.endAutoTrip;
  }

  void selectStillOutWait(Duration duration) {
    if (!mounted) return;
    final res = _detector.onUserSelectedWait(duration, _clock());
    _cancelWaitTimer();
    if (res.state.phase == AutoTripPhase.waiting) {
      _waitTimer = _waitTimerBuilder(duration, _handleWaitTimerFired);
    }
    _syncFromSnapshot(res.state);
  }

  void _handleWaitTimerFired() {
    if (!mounted) return;
    final res = _detector.checkWaitExpiry(_clock());
    unawaited(_applyTransition(res));
  }

  Future<List<String>> runRetentionCleanupNow() async {
    final deleted = await _telemetry.pruneExpiredAutoTrips(
      _retentionPolicy,
      _clock().toLocal(),
    );
    if (mounted) {
      state = state.copyWith(lastPrunedTripCount: deleted.length);
    }
    return deleted;
  }

  Future<void> _applyTransition(AutoTripTransitionResult res) async {
    if (!mounted) return;
    switch (res.action) {
      case AutoTripAction.none:
        _syncFromSnapshot(res.state);
        break;
      case AutoTripAction.startSilentAutoTrip:
        _syncFromSnapshot(res.state);
        await _telemetry.startSilentAutoTrip();
        break;
      case AutoTripAction.showStopConfirmationPopup:
        _syncFromSnapshot(res.state);
        break;
      case AutoTripAction.dismissPopupAndResumeTrip:
        _cancelWaitTimer();
        _syncFromSnapshot(res.state);
        break;
      case AutoTripAction.endAutoTrip:
        _cancelWaitTimer();
        _syncFromSnapshot(res.state);
        await _telemetry.endActiveAutoTrip();
        break;
    }
  }

  void _syncFromSnapshot(AutoTripSnapshot snapshot) {
    if (!mounted) return;
    final isRecording = snapshot.phase == AutoTripPhase.active ||
        snapshot.phase == AutoTripPhase.awaitingStopConfirmation ||
        snapshot.phase == AutoTripPhase.waiting;
    final isPromptVisible =
        snapshot.phase == AutoTripPhase.awaitingStopConfirmation &&
            !snapshot.isSosLocked;
    state = state.copyWith(
      snapshot: snapshot,
      isAutoTripRecording: isRecording,
      isStopPromptVisible: isPromptVisible,
      waitUntilUtc: snapshot.waitUntilUtc,
      clearWaitUntil: snapshot.waitUntilUtc == null,
    );
  }

  void _cancelWaitTimer() {
    _waitTimer?.cancel();
    _waitTimer = null;
  }

  @override
  void dispose() {
    _cancelWaitTimer();
    unawaited(_locationSub?.cancel() ?? Future<void>.value());
    _locationSub = null;
    super.dispose();
  }
}

final autoTripCoordinatorProvider =
    StateNotifierProvider<AutoTripCoordinator, AutoTripCoordinatorState>((ref) {
  return AutoTripCoordinator(ref);
});
