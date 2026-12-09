import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/guardian_offline_sms_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/data/services/offline_sms_gateway.dart';
import 'package:rahbar/data/services/offline_sms_recipient_cache.dart';
import 'package:rahbar/domain/models/offline_sms_packet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeIncomingSmsGateway implements OfflineSmsGateway {
  final List<RawIncomingRahbarSms> buffered = <RawIncomingRahbarSms>[];
  final StreamController<RawIncomingRahbarSms> _incomingController =
      StreamController<RawIncomingRahbarSms>.broadcast();

  void emitIncoming(RawIncomingRahbarSms sms) {
    _incomingController.add(sms);
  }

  @override
  Future<bool> hasSmsPermissions() async => true;

  @override
  Future<bool> requestSmsPermissions() async => true;

  @override
  Future<SmsBatchSendResult> sendSmsBatch({
    required List<String> recipients,
    required String message,
  }) async {
    return SmsBatchSendResult(sentCount: recipients.length);
  }

  @override
  Future<int> getCurrentSignalLevel() async => 3;

  @override
  Future<List<RawIncomingRahbarSms>> drainBufferedIncomingSms() async {
    final copy = List<RawIncomingRahbarSms>.from(buffered);
    buffered.clear();
    return copy;
  }

  @override
  Stream<RawIncomingRahbarSms> get incomingRahbarSmsStream =>
      _incomingController.stream;

  @override
  Stream<int> get cellularSignalLevelStream => const Stream<int>.empty();

  Future<void> dispose() async {
    await _incomingController.close();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test(
      'drains buffered HIST and streams live SOS packets matching normalized ward phone',
      () async {
    final t1 = DateTime.utc(2026, 12, 10, 9, 15);
    final t2 = DateTime.utc(2026, 12, 10, 9, 18);

    final gateway = _FakeIncomingSmsGateway()
      ..buffered.add(
        RawIncomingRahbarSms(
          senderPhone: '0300-1112233',
          body: 'RHB|HIST|09:00 Thokar Chowk;09:10 Ali Town|S:OK',
          receivedAtUtc: t1,
        ),
      );
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        watchedWardPhones: {'ward-1': '+923001112233'},
      ),
    );

    final container = ProviderContainer(
      overrides: [
        offlineSmsGatewayProvider.overrideWithValue(gateway),
        offlineSmsRecipientCacheProvider.overrideWithValue(cache),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final notifier =
        container.read(guardianOfflineSmsControllerProvider.notifier);
    await notifier.syncBufferedMessages();

    var stateMap = container.read(guardianOfflineSmsControllerProvider);
    expect(stateMap['ward-1'], isNotNull);
    expect(
      stateMap['ward-1']!.historyStops,
      equals(<String>['09:00 Thokar Chowk', '09:10 Ali Town']),
    );

    // First live SOS update (local 0300 format -> +923001112233 match)
    gateway.emitIncoming(
      RawIncomingRahbarSms(
        senderPhone: '03001112233',
        body:
            'RHB|SOS|31.46970,74.27280|Near Ali Town, Lahore|D:LUMS|S:LOW|14:15',
        receivedAtUtc: t1,
      ),
    );
    // Second live SOS update carrying overlapping anchor + new hop and DROP signal
    gateway.emitIncoming(
      RawIncomingRahbarSms(
        senderPhone: '+92 300 1112233',
        body:
            'RHB|SOS|31.46970,74.27280;31.47500,74.29100|Near Johar Town|D:LUMS|S:DROP|14:18',
        receivedAtUtc: t2,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    stateMap = container.read(guardianOfflineSmsControllerProvider);
    final wardState = stateMap['ward-1']!;
    expect(wardState.trailPoints.length, 2);
    expect(wardState.trailPoints[0].latitude, closeTo(31.4697, 0.0001));
    expect(wardState.trailPoints[1].latitude, closeTo(31.4750, 0.0001));
    expect(wardState.areaName, 'Near Johar Town');
    expect(wardState.destinationLabel, 'LUMS');
    expect(wardState.signalStatus, CellularSignalStatus.dropping);
    expect(wardState.lastPacketTimeHhMm, '14:18');
    expect(
      wardState.smsEventNotes.any((n) => n.contains('DROP')),
      isTrue,
    );
  });

  test('ignores RHB packets from unknown/stranger numbers and normal SMS',
      () async {
    final t = DateTime.utc(2026, 12, 10, 10, 0);
    final gateway = _FakeIncomingSmsGateway()
      ..buffered.add(
        RawIncomingRahbarSms(
          senderPhone: '+923219998888',
          body:
              'RHB|SOS|31.50000,74.30000|Stranger Area|D:NONE|S:OK|15:00',
          receivedAtUtc: t,
        ),
      );
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        watchedWardPhones: {'ward-1': '+923001112233'},
      ),
    );

    final container = ProviderContainer(
      overrides: [
        offlineSmsGatewayProvider.overrideWithValue(gateway),
        offlineSmsRecipientCacheProvider.overrideWithValue(cache),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final notifier =
        container.read(guardianOfflineSmsControllerProvider.notifier);
    await notifier.syncBufferedMessages();

    // Also emit live stranger packet + normal non-RAHBAR text
    gateway.emitIncoming(
      RawIncomingRahbarSms(
        senderPhone: '+923219998888',
        body: 'RHB|HIST|10:00 Fake Stop|S:DROP',
        receivedAtUtc: t,
      ),
    );
    gateway.emitIncoming(
      RawIncomingRahbarSms(
        senderPhone: '03001112233',
        body: 'Your bank OTP is 458912',
        receivedAtUtc: t,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    final stateMap = container.read(guardianOfflineSmsControllerProvider);
    expect(stateMap, isEmpty);
  });
}
