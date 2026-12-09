import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/data/services/offline_sms_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(MethodChannelOfflineSmsGateway.methodChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('MethodChannelOfflineSmsGateway handles permissions, sendSmsBatch, signal, and buffered SMS drain', () async {
    bool granted = false;
    Map<dynamic, dynamic>? lastSendArgs;

    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      switch (call.method) {
        case 'hasSmsPermissions':
          return granted;
        case 'requestSmsPermissions':
          granted = true;
          return true;
        case 'sendSmsBatch':
          lastSendArgs = call.arguments as Map<dynamic, dynamic>;
          return <String, dynamic>{
            'sentCount': 2,
            'failedRecipients': <String>['+923009999999'],
            'error': null,
          };
        case 'getCurrentSignalLevel':
          return 3;
        case 'drainBufferedIncomingSms':
          return <Map<String, dynamic>>[
            <String, dynamic>{
              'senderPhone': '+923001112222',
              'body': 'RHB|SOS|31.52040,74.35870|Gulberg|D:NONE|S:LOW|14:20',
              'receivedAtUtcMs': 1765366800000,
            },
          ];
        default:
          return null;
      }
    });

    final gateway = MethodChannelOfflineSmsGateway();

    expect(await gateway.hasSmsPermissions(), isFalse);
    expect(await gateway.requestSmsPermissions(), isTrue);
    expect(await gateway.hasSmsPermissions(), isTrue);

    final sendResult = await gateway.sendSmsBatch(
      recipients: const ['+923001234567', '+923337654321', '+923009999999'],
      message: 'RHB|SOS|31.52040,74.35870|Gulberg|D:NONE|S:OK|14:22',
    );
    expect(lastSendArgs?['recipients'], hasLength(3));
    expect(sendResult.sentCount, 2);
    expect(sendResult.failedRecipients, ['+923009999999']);
    expect(sendResult.error, isNull);
    expect(sendResult.hasAnySuccess, isTrue);

    expect(await gateway.getCurrentSignalLevel(), 3);

    final drained = await gateway.drainBufferedIncomingSms();
    expect(drained.length, 1);
    expect(drained.single.senderPhone, '+923001112222');
    expect(
      drained.single.body,
      'RHB|SOS|31.52040,74.35870|Gulberg|D:NONE|S:LOW|14:20',
    );
    expect(
      drained.single.receivedAtUtc,
      DateTime.fromMillisecondsSinceEpoch(1765366800000, isUtc: true),
    );
  });

  test('MethodChannelOfflineSmsGateway falls back safely on MissingPluginException', () async {
    messenger.setMockMethodCallHandler(channel, (MethodCall _) async {
      throw MissingPluginException('No native channel registered');
    });

    final gateway = MethodChannelOfflineSmsGateway();

    expect(await gateway.hasSmsPermissions(), isFalse);
    expect(await gateway.requestSmsPermissions(), isFalse);
    expect(await gateway.getCurrentSignalLevel(), -1);
    expect(await gateway.drainBufferedIncomingSms(), isEmpty);

    final batch = await gateway.sendSmsBatch(
      recipients: const ['+923001234567'],
      message: 'RHB|SOS|31.52040,74.35870|Gulberg|D:NONE|S:OK|14:22',
    );
    expect(batch.sentCount, 0);
    expect(batch.failedRecipients, ['+923001234567']);
    expect(batch.error, 'missing_plugin');
  });
}
