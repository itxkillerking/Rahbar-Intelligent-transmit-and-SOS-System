import '../models/offline_sms_packet.dart';

class CellularSignalEvaluation {
  final CellularSignalStatus status;
  final bool shouldTriggerAlert;

  const CellularSignalEvaluation({
    required this.status,
    required this.shouldTriggerAlert,
  });
}

/// Evaluates Android cellular signal bars (`0..4`) and gates fading-signal
/// alerts with downward-transition checks plus cooldown to prevent SMS spam.
class CellularSignalEvaluator {
  final Duration cooldown;
  final DateTime Function() _clock;

  int? _previousLevel;
  CellularSignalStatus _currentStatus = CellularSignalStatus.unknown;
  DateTime? _lastAlertAtUtc;

  CellularSignalEvaluator({
    this.cooldown = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  CellularSignalStatus get currentStatus => _currentStatus;
  int? get previousLevel => _previousLevel;

  void reset() {
    _previousLevel = null;
    _currentStatus = CellularSignalStatus.unknown;
    _lastAlertAtUtc = null;
  }

  CellularSignalStatus classifyLevel(int? level) {
    if (level == null || level < 0) {
      return CellularSignalStatus.unknown;
    }
    if (level == 0) {
      return CellularSignalStatus.dropping;
    }
    if (level == 1) {
      if (_previousLevel != null && _previousLevel! >= 2) {
        return CellularSignalStatus.dropping;
      }
      return CellularSignalStatus.low;
    }
    return CellularSignalStatus.ok;
  }

  CellularSignalEvaluation evaluate({
    required int? signalLevel,
    DateTime? nowUtc,
  }) {
    final now = (nowUtc ?? _clock()).toUtc();
    final nextStatus = classifyLevel(signalLevel);

    final bool isWeakOrDropping =
        nextStatus == CellularSignalStatus.low ||
        nextStatus == CellularSignalStatus.dropping;

    final bool isDownwardTransition;
    if (!isWeakOrDropping || signalLevel == null) {
      isDownwardTransition = false;
    } else if (_previousLevel == null) {
      // First reading already at critical/low signal.
      isDownwardTransition = _currentStatus == CellularSignalStatus.unknown;
    } else {
      isDownwardTransition = signalLevel < _previousLevel!;
    }

    final bool cooldownExpired =
        _lastAlertAtUtc == null || now.difference(_lastAlertAtUtc!) >= cooldown;

    final bool trigger = isWeakOrDropping &&
        isDownwardTransition &&
        cooldownExpired;

    if (trigger) {
      _lastAlertAtUtc = now;
    }
    if (signalLevel != null && signalLevel >= 0) {
      _previousLevel = signalLevel;
    }
    _currentStatus = nextStatus;

    return CellularSignalEvaluation(
      status: nextStatus,
      shouldTriggerAlert: trigger,
    );
  }

  bool shouldTriggerFadingSignalAlert({
    required int? signalLevel,
    DateTime? nowUtc,
  }) {
    return evaluate(signalLevel: signalLevel, nowUtc: nowUtc).shouldTriggerAlert;
  }
}
