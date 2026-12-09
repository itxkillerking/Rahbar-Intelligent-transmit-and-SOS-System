import 'dart:async';

import 'package:flutter/services.dart';

class SmsBatchSendResult {
  final int sentCount;
  final List<String> failedRecipients;
  final String? error;

  const SmsBatchSendResult({
    required this.sentCount,
    this.failedRecipients = const [],
    this.error,
  });

  bool get hasAnySuccess => sentCount > 0;

  factory SmsBatchSendResult.fromMap(Map<dynamic, dynamic> map) {
    final rawFailed = map['failedRecipients'];
    final failed = rawFailed is List
        ? rawFailed.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    return SmsBatchSendResult(
      sentCount: (map['sentCount'] as num?)?.toInt() ?? 0,
      failedRecipients: failed,
      error: map['error']?.toString(),
    );
  }
}

class RawIncomingRahbarSms {
  final String senderPhone;
  final String body;
  final DateTime receivedAtUtc;

  const RawIncomingRahbarSms({
    required this.senderPhone,
    required this.body,
    required this.receivedAtUtc,
  });

  static RawIncomingRahbarSms? fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return null;
    final body = map['body']?.toString() ?? '';
    if (body.isEmpty) return null;
    final sender = map['senderPhone']?.toString() ?? '';
    final tsMs = (map['receivedAtUtcMs'] as num?)?.toInt() ?? 0;
    final receivedAt = tsMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(tsMs, isUtc: true)
        : DateTime.now().toUtc();
    return RawIncomingRahbarSms(
      senderPhone: sender,
      body: body,
      receivedAtUtc: receivedAt,
    );
  }
}

abstract class OfflineSmsGateway {
  Future<bool> hasSmsPermissions();

  Future<bool> requestSmsPermissions();

  Future<SmsBatchSendResult> sendSmsBatch({
    required List<String> recipients,
    required String message,
  });

  Future<int> getCurrentSignalLevel();

  Future<List<RawIncomingRahbarSms>> drainBufferedIncomingSms();

  Stream<RawIncomingRahbarSms> get incomingRahbarSmsStream;

  Stream<int> get cellularSignalLevelStream;
}

class MethodChannelOfflineSmsGateway implements OfflineSmsGateway {
  static const String methodChannelName = 'rahbar/offline_sms';
  static const String incomingEventChannelName = 'rahbar/offline_sms/incoming';
  static const String signalEventChannelName = 'rahbar/offline_sms/signal';

  final MethodChannel _methodChannel;
  final EventChannel _incomingChannel;
  final EventChannel _signalChannel;

  MethodChannelOfflineSmsGateway({
    MethodChannel? methodChannel,
    EventChannel? incomingChannel,
    EventChannel? signalChannel,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(methodChannelName),
        _incomingChannel =
            incomingChannel ?? const EventChannel(incomingEventChannelName),
        _signalChannel =
            signalChannel ?? const EventChannel(signalEventChannelName);

  @override
  Future<bool> hasSmsPermissions() async {
    try {
      final res = await _methodChannel.invokeMethod<bool>('hasSmsPermissions');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> requestSmsPermissions() async {
    try {
      final res =
          await _methodChannel.invokeMethod<bool>('requestSmsPermissions');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<SmsBatchSendResult> sendSmsBatch({
    required List<String> recipients,
    required String message,
  }) async {
    if (recipients.isEmpty || message.trim().isEmpty) {
      return const SmsBatchSendResult(
        sentCount: 0,
        error: 'empty_recipients_or_message',
      );
    }
    try {
      final raw = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'sendSmsBatch',
        <String, dynamic>{
          'recipients': recipients,
          'message': message,
        },
      );
      if (raw == null) {
        return SmsBatchSendResult(
          sentCount: 0,
          failedRecipients: recipients,
          error: 'null_platform_response',
        );
      }
      return SmsBatchSendResult.fromMap(raw);
    } on MissingPluginException {
      return SmsBatchSendResult(
        sentCount: 0,
        failedRecipients: recipients,
        error: 'missing_plugin',
      );
    } on PlatformException catch (e) {
      return SmsBatchSendResult(
        sentCount: 0,
        failedRecipients: recipients,
        error: e.code,
      );
    }
  }

  @override
  Future<int> getCurrentSignalLevel() async {
    try {
      final level =
          await _methodChannel.invokeMethod<int>('getCurrentSignalLevel');
      return level ?? -1;
    } on MissingPluginException {
      return -1;
    } on PlatformException {
      return -1;
    }
  }

  @override
  Future<List<RawIncomingRahbarSms>> drainBufferedIncomingSms() async {
    try {
      final rawList =
          await _methodChannel.invokeMethod<List<dynamic>>('drainBufferedIncomingSms');
      if (rawList == null || rawList.isEmpty) {
        return const <RawIncomingRahbarSms>[];
      }
      final parsed = <RawIncomingRahbarSms>[];
      for (final item in rawList) {
        if (item is Map<dynamic, dynamic>) {
          final sms = RawIncomingRahbarSms.fromMap(item);
          if (sms != null) parsed.add(sms);
        }
      }
      return parsed;
    } on MissingPluginException {
      return const <RawIncomingRahbarSms>[];
    } on PlatformException {
      return const <RawIncomingRahbarSms>[];
    }
  }

  @override
  Stream<RawIncomingRahbarSms> get incomingRahbarSmsStream {
    return _incomingChannel
        .receiveBroadcastStream()
        .map((event) => event is Map<dynamic, dynamic>
            ? RawIncomingRahbarSms.fromMap(event)
            : null)
        .where((item) => item != null)
        .cast<RawIncomingRahbarSms>()
        .handleError((Object _) {});
  }

  @override
  Stream<int> get cellularSignalLevelStream {
    return _signalChannel
        .receiveBroadcastStream()
        .map((event) => event is num ? event.toInt() : -1)
        .handleError((Object _) {});
  }
}
