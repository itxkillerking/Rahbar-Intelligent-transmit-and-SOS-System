import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/domain/models/offline_sms_packet.dart';
import 'package:rahbar/domain/services/cellular_signal_evaluator.dart';
import 'package:rahbar/domain/services/offline_sms_codec.dart';
import 'package:rahbar/domain/services/sms_recipient_resolver.dart';

bool _isPrintableAscii(String s) {
  for (final code in s.codeUnits) {
    if (code < 0x20 || code > 0x7E) return false;
  }
  return true;
}

void main() {
  test('encodes and decodes OfflineSosLocationPacket with destination, trail, and signal statuses', () {
    const packet = OfflineSosLocationPacket(
      trailPoints: [
        SmsTrailPoint(latitude: 31.48821, longitude: 74.23891),
        SmsTrailPoint(latitude: 31.52042, longitude: 74.35873),
      ],
      areaName: 'Garhi Shahu, Lahore',
      destinationLabel: 'Sultanpura Station',
      signalStatus: CellularSignalStatus.low,
      timeHhMm: '14:25',
    );

    final encoded = OfflineSmsCodec.encodeSosLocation(packet);
    expect(encoded.length, lessThanOrEqualTo(160));
    expect(_isPrintableAscii(encoded), isTrue);
    expect(
      encoded,
      'RHB|SOS|31.48821,74.23891;31.52042,74.35873|Garhi Shahu, Lahore|D:Sultanpura Station|S:LOW|14:25',
    );

    final decoded = OfflineSmsCodec.tryDecode(
      encoded,
      senderPhone: '+923001234567',
      receivedAtUtc: DateTime.utc(2026, 12, 10, 9, 25),
    );
    expect(decoded, isA<OfflineSosLocationPacket>());
    final loc = decoded! as OfflineSosLocationPacket;
    expect(loc.trailPoints, packet.trailPoints);
    expect(loc.areaName, 'Garhi Shahu, Lahore');
    expect(loc.destinationLabel, 'Sultanpura Station');
    expect(loc.signalStatus, CellularSignalStatus.low);
    expect(loc.timeHhMm, '14:25');
    expect(loc.senderPhone, '+923001234567');

    // Without destination -> D:NONE -> decodes destinationLabel as null
    const noDestPacket = OfflineSosLocationPacket(
      trailPoints: [SmsTrailPoint(latitude: 31.39150, longitude: 74.24220)],
      areaName: 'Bhobtian Chowk',
      destinationLabel: null,
      signalStatus: CellularSignalStatus.dropping,
      timeHhMm: '08:05',
    );
    final noDestEncoded = OfflineSmsCodec.encodeSosLocation(noDestPacket);
    expect(noDestEncoded, contains('|D:NONE|S:DROP|08:05'));
    final noDestDecoded =
        OfflineSmsCodec.tryDecode(noDestEncoded)! as OfflineSosLocationPacket;
    expect(noDestDecoded.destinationLabel, isNull);
    expect(noDestDecoded.signalStatus, CellularSignalStatus.dropping);
  });

  test('enforces <=160 printable ASCII chars for long strings, Unicode/emoji, and 10 trail hops while preserving latest point', () {
    final points = List<SmsTrailPoint>.generate(
      10,
      (i) => SmsTrailPoint(
        latitude: 31.50000 + i * 0.005,
        longitude: 74.30000 + i * 0.005,
      ),
    );

    final packet = OfflineSosLocationPacket(
      trailPoints: points,
      areaName: 'گلبرگ III — Liberty Market 🚨 Very Long Lahore Neighborhood Name Here',
      destinationLabel: 'University of Lahore (Main Raiwind Road Campus Gate #1) 📍',
      signalStatus: CellularSignalStatus.ok,
      timeHhMm: '21:40',
    );

    final encoded = OfflineSmsCodec.encodeSosLocation(packet);
    expect(encoded.length, lessThanOrEqualTo(160));
    expect(_isPrintableAscii(encoded), isTrue);

    final decoded =
        OfflineSmsCodec.tryDecode(encoded)! as OfflineSosLocationPacket;
    expect(decoded.trailPoints.last.latitude, closeTo(points.last.latitude, 0.00001));
    expect(decoded.trailPoints.last.longitude, closeTo(points.last.longitude, 0.00001));
    expect(decoded.trailPoints.length, lessThan(10));
  });

  test('encodes and decodes OfflineSosHistoryPacket within <=160 chars keeping newest stops', () {
    final stops = [
      '08:00 Thokar Niaz Baig Interchange Stop',
      '09:10 Ali Town Orange Line Station',
      '10:15 Samanabad Main Boulevard Stop',
      '11:30 Chauburji Chowk Crossing',
      '12:45 Lakshmi Chowk Food Street Area',
      '13:50 Sultanpura Railway Station Lahore',
    ];
    final packet = OfflineSosHistoryPacket(
      stopEntries: stops,
      signalStatus: CellularSignalStatus.ok,
    );

    final encoded = OfflineSmsCodec.encodeSosHistory(packet);
    expect(encoded.length, lessThanOrEqualTo(160));
    expect(_isPrintableAscii(encoded), isTrue);

    final decoded =
        OfflineSmsCodec.tryDecode(encoded)! as OfflineSosHistoryPacket;
    expect(decoded.signalStatus, CellularSignalStatus.ok);
    expect(decoded.stopEntries, isNotEmpty);
    expect(decoded.stopEntries.last, '13:50 Sultanpura Railway Station Lahore');
  });

  test('tryDecode safely returns null for unrelated SMS or corrupted coordinates', () {
    expect(OfflineSmsCodec.tryDecode('Assalam o Alaikum, call me back'), isNull);
    expect(OfflineSmsCodec.tryDecode('RHB|UNKNOWN|foo|bar'), isNull);
    expect(
      OfflineSmsCodec.tryDecode(
        'RHB|SOS|95.00000,74.35000|Lahore|D:NONE|S:OK|12:00',
      ),
      isNull,
    );
    expect(
      OfflineSmsCodec.tryDecode(
        'RHB|SOS|31.50000,190.00000|Lahore|D:NONE|S:OK|12:00',
      ),
      isNull,
    );
    expect(
      OfflineSmsCodec.tryDecode(
        'RHB|SOS|bad,coords|Lahore|D:NONE|S:OK|12:00',
      ),
      isNull,
    );
  });

  test('CellularSignalEvaluator triggers once on downward transition into low/dropping with cooldown', () {
    var fakeNow = DateTime.utc(2026, 12, 10, 10, 0, 0);
    final evaluator = CellularSignalEvaluator(
      cooldown: const Duration(minutes: 5),
      clock: () => fakeNow,
    );

    // Normal 4 bars -> OK, no alert
    var res = evaluator.evaluate(signalLevel: 4);
    expect(res.status, CellularSignalStatus.ok);
    expect(res.shouldTriggerAlert, isFalse);

    // Steep drop 4 -> 1 triggers alert once (DROP)
    fakeNow = fakeNow.add(const Duration(seconds: 20));
    res = evaluator.evaluate(signalLevel: 1);
    expect(res.status, CellularSignalStatus.dropping);
    expect(res.shouldTriggerAlert, isTrue);

    // Further drop 1 -> 0 within 5-min cooldown is suppressed (no SMS spam)
    fakeNow = fakeNow.add(const Duration(seconds: 30));
    res = evaluator.evaluate(signalLevel: 0);
    expect(res.status, CellularSignalStatus.dropping);
    expect(res.shouldTriggerAlert, isFalse);

    // Signal recovers -> OK
    fakeNow = fakeNow.add(const Duration(minutes: 3));
    res = evaluator.evaluate(signalLevel: 3);
    expect(res.status, CellularSignalStatus.ok);
    expect(res.shouldTriggerAlert, isFalse);

    // Another drop AFTER cooldown expires triggers alert again
    fakeNow = fakeNow.add(const Duration(minutes: 3));
    res = evaluator.evaluate(signalLevel: 1);
    expect(res.shouldTriggerAlert, isTrue);
  });

  test('SmsRecipientResolver normalizes formats, skips masked/invalid phones, and deduplicates recipients', () {
    final recipients = SmsRecipientResolver.resolveUniqueRecipients(
      guardianPhones: [
        '0300-1234567',
        '+92***8888', // masked display phone must be ignored
        '+92 333 9998888',
      ],
      emergencyContactPhones: [
        '+923001234567', // duplicate of 0300-1234567
        '923214445555',
        '   ',
      ],
      commandCenterPhone: '0300 1234567', // duplicate again
    );

    expect(recipients, [
      '+923001234567',
      '+923339998888',
      '+923214445555',
    ]);
  });
}
