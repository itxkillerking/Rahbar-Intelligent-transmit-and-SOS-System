import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/logging/app_logger.dart';
import '../data/services/offline_sms_gateway.dart';
import '../data/services/offline_sms_recipient_cache.dart';
import '../domain/models/emergency_status.dart';
import '../domain/models/offline_sms_packet.dart';
import '../domain/models/tracking_persistence_models.dart';
import '../domain/services/cellular_signal_evaluator.dart';
import '../domain/services/offline_sms_codec.dart';
import 'emergency_controller.dart';
import 'providers.dart';
import 'telemetry_controller.dart';

class OfflineSosSmsState {
  final bool isActive;
  final int sentBroadcastCount;
  final DateTime? lastSentAtUtc;
  final CellularSignalStatus lastSignalStatus;
  final int recipientCount;
  final String? lastError;

  const OfflineSosSmsState({
    this.isActive = false,
    this.sentBroadcastCount = 0,
    this.lastSentAtUtc,
    this.lastSignalStatus = CellularSignalStatus.unknown,
    this.recipientCount = 0,
    this.lastError,
  });

  OfflineSosSmsState copyWith({
    bool? isActive,
    int? sentBroadcastCount,
    DateTime? lastSentAtUtc,
    CellularSignalStatus? lastSignalStatus,
    int? recipientCount,
    String? lastError,
    bool clearError = false,
  }) {
    return OfflineSosSmsState(
      isActive: isActive ?? this.isActive,
      sentBroadcastCount: sentBroadcastCount ?? this.sentBroadcastCount,
      lastSentAtUtc: lastSentAtUtc ?? this.lastSentAtUtc,
      lastSignalStatus: lastSignalStatus ?? this.lastSignalStatus,
      recipientCount: recipientCount ?? this.recipientCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Orchestrates batched offline SOS SMS broadcasts (`RHB|HIST|...` initial stops
/// + immediate & 2.5-min `RHB|SOS|...` trails + fading cellular signal alerts)
/// when an emergency is active AND the device has no internet connectivity.
class OfflineSosSmsCoordinator extends StateNotifier<OfflineSosSmsState> {
  final Ref _ref;
  final Duration _updateInterval;
  final DateTime Function() _clock;
  final CellularSignalEvaluator _signalEvaluator;
  final Timer Function(Duration interval, void Function() onTick)
      _periodicTimerBuilder;

  Timer? _periodicTimer;
  StreamSubscription<int>? _signalSubscription;
  final List<SmsTrailPoint> _pendingTrailPoints = <SmsTrailPoint>[];

  bool _isRunning = false;
  bool _isSending = false;
  int _sessionEpoch = 0;
  int _sendToken = 0;
  String? _sentHistoryEmergencyId;

  OfflineSosSmsCoordinator(
    this._ref, {
    Duration updateInterval = const Duration(seconds: 150),
    DateTime Function()? clock,
    CellularSignalEvaluator? signalEvaluator,
    Timer Function(Duration interval, void Function() onTick)?
        periodicTimerBuilder,
  })  : _updateInterval = updateInterval,
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _signalEvaluator = signalEvaluator ??
            CellularSignalEvaluator(
              cooldown: const Duration(minutes: 5),
              clock: clock,
            ),
        _periodicTimerBuilder = periodicTimerBuilder ??
            ((interval, onTick) => Timer.periodic(interval, (_) => onTick())),
        super(const OfflineSosSmsState()) {
    _initListeners();
  }

  OfflineSmsGateway get _gateway => _ref.read(offlineSmsGatewayProvider);
  OfflineSmsRecipientCache get _recipientCache =>
      _ref.read(offlineSmsRecipientCacheProvider);

  void _initListeners() {
    _ref.listen<EmergencyState>(emergencyControllerProvider, (prev, next) {
      unawaited(_evaluateActivation());
    });
    _ref.listen<TelemetryState>(telemetryControllerProvider, (prev, next) {
      final fix = next.displayFix;
      if (fix != null) {
        _recordTrailPoint(SmsTrailPoint(
          latitude: fix.latitude,
          longitude: fix.longitude,
        ));
      }
      unawaited(_evaluateActivation());
    });

    final initialTelemetry = _ref.read(telemetryControllerProvider);
    final initialFix = initialTelemetry.displayFix;
    if (initialFix != null) {
      _recordTrailPoint(SmsTrailPoint(
        latitude: initialFix.latitude,
        longitude: initialFix.longitude,
      ));
    }
    unawaited(_evaluateActivation());
  }

  void _recordTrailPoint(SmsTrailPoint point) {
    if (_pendingTrailPoints.isNotEmpty) {
      final last = _pendingTrailPoints.last;
      if ((last.latitude - point.latitude).abs() < 0.00001 &&
          (last.longitude - point.longitude).abs() < 0.00001) {
        return;
      }
    }
    _pendingTrailPoints.add(point);
    if (_pendingTrailPoints.length > 12) {
      _pendingTrailPoints.removeAt(0);
    }
  }

  bool _isSosActive(EmergencyState emergency) {
    final active = emergency.activeEmergency;
    return active != null && active.status != EmergencyStatus.resolved;
  }

  Future<void> _evaluateActivation() async {
    if (!mounted) return;
    final emergency = _ref.read(emergencyControllerProvider);
    final telemetry = _ref.read(telemetryControllerProvider);

    final bool sosActive = _isSosActive(emergency);
    final bool isOffline = telemetry.networkStatus == NetworkStatus.offline;
    final bool shouldRun = sosActive && isOffline;

    if (shouldRun && !_isRunning) {
      await _startSession(emergency.activeEmergency!.emergencyId);
    } else if (!shouldRun && _isRunning) {
      _stopSession();
    }
  }

  Future<void> _startSession(String emergencyId) async {
    if (_isRunning || !mounted) return;
    _isRunning = true;
    final epoch = ++_sessionEpoch;
    _signalEvaluator.reset();

    state = state.copyWith(isActive: true, clearError: true);

    final snapshot = await _recipientCache.loadSnapshot();
    if (!mounted || !_isRunning || epoch != _sessionEpoch) return;

    final recipients = snapshot.resolveAllSosRecipients();
    state = state.copyWith(recipientCount: recipients.length);

    // Seed CellularSignalEvaluator with the initial signal level BEFORE
    // subscribing to live signal changes so subsequent drops (e.g. 3 -> 1)
    // are accurately classified as CellularSignalStatus.dropping.
    final initialLevel = await _gateway.getCurrentSignalLevel();
    if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
    final initialEval = _signalEvaluator.evaluate(
      signalLevel: initialLevel,
      nowUtc: _clock(),
    );
    final initialSignalStatus = initialEval.status;
    state = state.copyWith(lastSignalStatus: initialSignalStatus);

    if (recipients.isEmpty) {
      state = state.copyWith(lastError: 'no_offline_sms_recipients');
      return;
    }

    final hasPerms = await _gateway.hasSmsPermissions();
    if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
    if (!hasPerms) {
      state = state.copyWith(lastError: 'missing_sms_permissions');
      return;
    }

    if (_sentHistoryEmergencyId != emergencyId) {
      _sentHistoryEmergencyId = emergencyId;
      await _sendInitialHistoryIfAny(
        recipients: recipients,
        signalStatus: initialSignalStatus,
        epoch: epoch,
      );
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
    }

    await _sendLocationPacket(
      signalStatusOverride: initialSignalStatus,
      expectedEpoch: epoch,
    );
    if (!mounted || !_isRunning || epoch != _sessionEpoch) return;

    await _signalSubscription?.cancel();
    _signalSubscription = _gateway.cellularSignalLevelStream.listen((level) {
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
      final eval = _signalEvaluator.evaluate(
        signalLevel: level,
        nowUtc: _clock(),
      );
      state = state.copyWith(lastSignalStatus: eval.status);
      if (eval.shouldTriggerAlert) {
        unawaited(_sendLocationPacket(
          signalStatusOverride: eval.status,
          expectedEpoch: epoch,
        ));
      }
    });

    _periodicTimer?.cancel();
    _periodicTimer = _periodicTimerBuilder(_updateInterval, () {
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
      unawaited(_sendLocationPacket(expectedEpoch: epoch));
    });
  }

  void _stopSession() {
    _sessionEpoch++;
    _isRunning = false;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    unawaited(_signalSubscription?.cancel() ?? Future<void>.value());
    _signalSubscription = null;
    if (mounted) {
      state = state.copyWith(isActive: false);
    }
  }

  Future<void> _sendInitialHistoryIfAny({
    required List<String> recipients,
    required CellularSignalStatus signalStatus,
    required int epoch,
  }) async {
    final telemetry = _ref.read(telemetryControllerProvider);
    final stops = _extractStopEntries(telemetry);
    if (stops.isEmpty) return;

    final encoded = OfflineSmsCodec.encodeSosHistory(
      OfflineSosHistoryPacket(
        stopEntries: stops,
        signalStatus: signalStatus,
      ),
    );
    final res = await _gateway.sendSmsBatch(
      recipients: recipients,
      message: encoded,
    );
    if (!mounted || !_isRunning || epoch != _sessionEpoch) return;

    if (res.hasAnySuccess) {
      state = state.copyWith(
        sentBroadcastCount: state.sentBroadcastCount + 1,
        lastSentAtUtc: _clock(),
        clearError: true,
      );
    } else if (res.error != null) {
      state = state.copyWith(lastError: res.error);
    }
  }

  Future<void> _sendLocationPacket({
    CellularSignalStatus? signalStatusOverride,
    int? expectedEpoch,
  }) async {
    final epoch = expectedEpoch ?? _sessionEpoch;
    if (_isSending || !mounted || !_isRunning || epoch != _sessionEpoch) return;

    final sendToken = ++_sendToken;
    _isSending = true;
    try {
      final snapshot = await _recipientCache.loadSnapshot();
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
      final recipients = snapshot.resolveAllSosRecipients();
      if (recipients.isEmpty) {
        state = state.copyWith(
          recipientCount: 0,
          lastError: 'no_offline_sms_recipients',
        );
        return;
      }

      final hasPerms = await _gateway.hasSmsPermissions();
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;
      if (!hasPerms) {
        state = state.copyWith(lastError: 'missing_sms_permissions');
        return;
      }

      final telemetry = _ref.read(telemetryControllerProvider);
      final List<SmsTrailPoint> hops;
      if (_pendingTrailPoints.isNotEmpty) {
        final start = _pendingTrailPoints.length > 4
            ? _pendingTrailPoints.length - 4
            : 0;
        hops = _pendingTrailPoints.sublist(start);
      } else if (telemetry.displayFix != null) {
        hops = <SmsTrailPoint>[
          SmsTrailPoint(
            latitude: telemetry.displayFix!.latitude,
            longitude: telemetry.displayFix!.longitude,
          ),
        ];
      } else {
        state = state.copyWith(lastError: 'no_gps_fix_for_sms');
        return;
      }

      final nowLocal = _clock().toLocal();
      final timeHhMm =
          '${nowLocal.hour.toString().padLeft(2, '0')}:${nowLocal.minute.toString().padLeft(2, '0')}';

      final areaName = _resolveAreaLabel(telemetry);
      final destLabel = telemetry.selectedDestination?.displayLabel;
      final signalStatus = signalStatusOverride ?? state.lastSignalStatus;

      final encoded = OfflineSmsCodec.encodeSosLocation(
        OfflineSosLocationPacket(
          trailPoints: hops,
          areaName: areaName,
          destinationLabel: destLabel,
          signalStatus: signalStatus,
          timeHhMm: timeHhMm,
        ),
      );

      final result = await _gateway.sendSmsBatch(
        recipients: recipients,
        message: encoded,
      );
      if (!mounted || !_isRunning || epoch != _sessionEpoch) return;

      if (result.hasAnySuccess) {
        // Keep only the latest hop as anchor for the next delta trail batch.
        final latest = hops.last;
        _pendingTrailPoints
          ..clear()
          ..add(latest);
        state = state.copyWith(
          sentBroadcastCount: state.sentBroadcastCount + 1,
          lastSentAtUtc: _clock(),
          lastSignalStatus: signalStatus,
          recipientCount: recipients.length,
          clearError: true,
        );
      } else if (result.error != null) {
        state = state.copyWith(lastError: result.error);
      }
    } catch (e) {
      AppLogger.error('Offline SOS SMS broadcast failed', e);
      if (mounted) {
        state = state.copyWith(lastError: e.toString());
      }
    } finally {
      if (_sendToken == sendToken) {
        _isSending = false;
      }
    }
  }

  String _resolveAreaLabel(TelemetryState telemetry) {
    final live = telemetry.currentPlaceLabel?.displayLabel?.trim();
    if (live != null && live.isNotEmpty) return live;
    final offlineCtx = telemetry.offlineAreaContext?.trim();
    if (offlineCtx != null && offlineCtx.isNotEmpty) return offlineCtx;
    return 'Unknown area';
  }

  List<String> _extractStopEntries(TelemetryState telemetry) {
    final entries = <String>[];
    final todayLocal = _clock().toLocal();

    for (final trip in telemetry.tripHistory) {
      for (final evt in trip.events) {
        final local = evt.occurredAtUtc.toLocal();
        final sameDay = local.year == todayLocal.year &&
            local.month == todayLocal.month &&
            local.day == todayLocal.day;
        if (!sameDay) continue;
        final isStopEvent = evt.eventType == TripEventType.movementStopped ||
            evt.eventType == TripEventType.tripStarted ||
            evt.eventType == TripEventType.tripPaused;
        if (!isStopEvent) continue;
        final area = evt.placeLabel?.trim();
        if (area == null || area.isEmpty) continue;
        final hhMm =
            '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
        entries.add('$hhMm $area');
      }
    }
    if (entries.length > 6) {
      return entries.sublist(entries.length - 6);
    }
    return entries;
  }

  @override
  void dispose() {
    _stopSession();
    super.dispose();
  }
}

final offlineSosSmsCoordinatorProvider =
    StateNotifierProvider<OfflineSosSmsCoordinator, OfflineSosSmsState>((ref) {
  return OfflineSosSmsCoordinator(ref);
});
