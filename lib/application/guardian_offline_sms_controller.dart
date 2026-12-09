import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/services/offline_sms_gateway.dart';
import '../data/services/offline_sms_recipient_cache.dart';
import '../domain/models/offline_sms_packet.dart';
import '../domain/services/offline_sms_codec.dart';
import '../domain/services/sms_recipient_resolver.dart';
import 'providers.dart';

class GuardianOfflineSmsState {
  final String wardUserId;
  final List<SmsTrailPoint> trailPoints;
  final String? areaName;
  final String? destinationLabel;
  final CellularSignalStatus signalStatus;
  final String? lastPacketTimeHhMm;
  final DateTime? lastReceivedAtUtc;
  final List<String> historyStops;
  final List<String> smsEventNotes;

  const GuardianOfflineSmsState({
    required this.wardUserId,
    this.trailPoints = const [],
    this.areaName,
    this.destinationLabel,
    this.signalStatus = CellularSignalStatus.unknown,
    this.lastPacketTimeHhMm,
    this.lastReceivedAtUtc,
    this.historyStops = const [],
    this.smsEventNotes = const [],
  });

  SmsTrailPoint? get latestPoint =>
      trailPoints.isEmpty ? null : trailPoints.last;

  GuardianOfflineSmsState copyWith({
    List<SmsTrailPoint>? trailPoints,
    String? areaName,
    String? destinationLabel,
    bool clearDestination = false,
    CellularSignalStatus? signalStatus,
    String? lastPacketTimeHhMm,
    DateTime? lastReceivedAtUtc,
    List<String>? historyStops,
    List<String>? smsEventNotes,
  }) {
    return GuardianOfflineSmsState(
      wardUserId: wardUserId,
      trailPoints: trailPoints ?? this.trailPoints,
      areaName: areaName ?? this.areaName,
      destinationLabel: clearDestination
          ? null
          : (destinationLabel ?? this.destinationLabel),
      signalStatus: signalStatus ?? this.signalStatus,
      lastPacketTimeHhMm: lastPacketTimeHhMm ?? this.lastPacketTimeHhMm,
      lastReceivedAtUtc: lastReceivedAtUtc ?? this.lastReceivedAtUtc,
      historyStops: historyStops ?? this.historyStops,
      smsEventNotes: smsEventNotes ?? this.smsEventNotes,
    );
  }
}

/// Listens to incoming `RHB|` SOS SMS packets, drains cold-start buffered SMS,
/// enforces strict ward-only phone matching against [OfflineSmsRecipientCache],
/// and maintains per-ward offline trail/status state for Guardian viewers.
class GuardianOfflineSmsController
    extends StateNotifier<Map<String, GuardianOfflineSmsState>> {
  static const int _maxTrailPoints = 200;
  static const int _maxNotes = 50;

  final Ref _ref;
  StreamSubscription<RawIncomingRahbarSms>? _incomingSub;
  Future<void> _processingChain = Future<void>.value();

  GuardianOfflineSmsController(this._ref)
      : super(const <String, GuardianOfflineSmsState>{}) {
    _init();
  }

  OfflineSmsGateway get _gateway => _ref.read(offlineSmsGatewayProvider);
  OfflineSmsRecipientCache get _recipientCache =>
      _ref.read(offlineSmsRecipientCacheProvider);

  void _init() {
    _incomingSub = _gateway.incomingRahbarSmsStream.listen((raw) {
      _enqueueProcess(() => _processRawSms(raw));
    });
    unawaited(syncBufferedMessages());
  }

  Future<void> _enqueueProcess(Future<void> Function() task) {
    _processingChain = _processingChain.catchError((_) {}).then((_) async {
      if (!mounted) return;
      await task();
    });
    return _processingChain;
  }

  /// Recovers any `RHB|` SMS messages received while the app was closed/backgrounded.
  Future<void> syncBufferedMessages() {
    return _enqueueProcess(() async {
      final buffered = await _gateway.drainBufferedIncomingSms();
      if (!mounted || buffered.isEmpty) return;
      for (final raw in buffered) {
        await _processRawSms(raw);
      }
    });
  }

  Future<void> _processRawSms(RawIncomingRahbarSms raw) async {
    if (!mounted) return;
    final packet = OfflineSmsCodec.tryDecode(
      raw.body,
      senderPhone: raw.senderPhone,
      receivedAtUtc: raw.receivedAtUtc,
    );
    if (packet == null) return;

    final normalizedSender = SmsRecipientResolver.normalizePhone(raw.senderPhone);
    if (normalizedSender == null) return;

    final snapshot = await _recipientCache.loadSnapshot();
    if (!mounted || snapshot.watchedWardPhones.isEmpty) return;

    final matchedWardIds = <String>[];
    for (final entry in snapshot.watchedWardPhones.entries) {
      final wardPhone = SmsRecipientResolver.normalizePhone(entry.value);
      if (wardPhone != null && wardPhone == normalizedSender) {
        matchedWardIds.add(entry.key);
      }
    }
    if (matchedWardIds.isEmpty) return;

    final updated = Map<String, GuardianOfflineSmsState>.from(state);
    for (final wardId in matchedWardIds) {
      final current =
          updated[wardId] ?? GuardianOfflineSmsState(wardUserId: wardId);
      updated[wardId] = _applyPacket(current, packet, raw.receivedAtUtc);
    }
    state = Map<String, GuardianOfflineSmsState>.unmodifiable(updated);
  }

  GuardianOfflineSmsState _applyPacket(
    GuardianOfflineSmsState current,
    OfflineSmsPacket packet,
    DateTime fallbackReceivedAtUtc,
  ) {
    final receivedAt = packet.receivedAtUtc ?? fallbackReceivedAtUtc;
    final notes = List<String>.from(current.smsEventNotes);

    if (packet is OfflineSosLocationPacket) {
      final mergedPoints = List<SmsTrailPoint>.from(current.trailPoints);
      for (final pt in packet.trailPoints) {
        if (mergedPoints.isEmpty ||
            !_isSamePoint(mergedPoints.last, pt)) {
          mergedPoints.add(pt);
        }
      }
      if (mergedPoints.length > _maxTrailPoints) {
        mergedPoints.removeRange(0, mergedPoints.length - _maxTrailPoints);
      }

      final destText = packet.destinationLabel != null
          ? ' -> ${packet.destinationLabel}'
          : '';
      notes.add('[${packet.timeHhMm}] SOS: ${packet.areaName}$destText');
      _appendSignalNoteIfWarning(
        notes,
        packet.signalStatus,
        timePrefix: packet.timeHhMm,
      );
      _trimNotes(notes);

      return current.copyWith(
        trailPoints: List<SmsTrailPoint>.unmodifiable(mergedPoints),
        areaName: packet.areaName,
        destinationLabel: packet.destinationLabel,
        clearDestination: packet.destinationLabel == null,
        signalStatus: packet.signalStatus,
        lastPacketTimeHhMm: packet.timeHhMm,
        lastReceivedAtUtc: receivedAt,
        smsEventNotes: List<String>.unmodifiable(notes),
      );
    }

    if (packet is OfflineSosHistoryPacket) {
      final stops = List<String>.from(current.historyStops);
      for (final entry in packet.stopEntries) {
        if (!stops.contains(entry)) {
          stops.add(entry);
        }
      }
      notes.add(
        'Day stops summary received via SMS (${packet.stopEntries.length})',
      );
      _appendSignalNoteIfWarning(notes, packet.signalStatus);
      _trimNotes(notes);

      return current.copyWith(
        historyStops: List<String>.unmodifiable(stops),
        signalStatus: packet.signalStatus == CellularSignalStatus.unknown
            ? current.signalStatus
            : packet.signalStatus,
        lastReceivedAtUtc: receivedAt,
        smsEventNotes: List<String>.unmodifiable(notes),
      );
    }

    return current;
  }

  void _appendSignalNoteIfWarning(
    List<String> notes,
    CellularSignalStatus status, {
    String? timePrefix,
  }) {
    final prefix = timePrefix != null ? '[$timePrefix] ' : '';
    if (status == CellularSignalStatus.low) {
      notes.add('${prefix}Weak Cellular Signal (LOW)');
    } else if (status == CellularSignalStatus.dropping) {
      notes.add(
        '${prefix}Signal Dropping — Last Known Location (DROP)',
      );
    }
  }

  void _trimNotes(List<String> notes) {
    if (notes.length > _maxNotes) {
      notes.removeRange(0, notes.length - _maxNotes);
    }
  }

  bool _isSamePoint(SmsTrailPoint a, SmsTrailPoint b) {
    return (a.latitude - b.latitude).abs() < 1e-6 &&
        (a.longitude - b.longitude).abs() < 1e-6;
  }

  @override
  void dispose() {
    unawaited(_incomingSub?.cancel() ?? Future<void>.value());
    _incomingSub = null;
    super.dispose();
  }
}

final guardianOfflineSmsControllerProvider = StateNotifierProvider<
    GuardianOfflineSmsController, Map<String, GuardianOfflineSmsState>>((ref) {
  return GuardianOfflineSmsController(ref);
});
