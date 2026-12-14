import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class WardNavigationTarget {
  final String wardId;
  final String wardName;
  final String wardLabel;

  const WardNavigationTarget({
    required this.wardId,
    required this.wardName,
    this.wardLabel = '',
  });

  factory WardNavigationTarget.fromMap(Map<Object?, Object?> raw) {
    return WardNavigationTarget(
      wardId: (raw['wardId'] ?? '').toString().trim(),
      wardName: (raw['wardName'] ?? 'Protected Member').toString().trim(),
      wardLabel: (raw['wardLabel'] ?? '').toString().trim(),
    );
  }
}

class SosAlertPermissionStatus {
  final bool notificationsGranted;
  final bool overlayGranted;
  final bool fullScreenIntentGranted;
  final bool batteryOptimizationIgnored;
  final String manufacturer;
  final int sdkInt;

  const SosAlertPermissionStatus({
    this.notificationsGranted = false,
    this.overlayGranted = false,
    this.fullScreenIntentGranted = false,
    this.batteryOptimizationIgnored = false,
    this.manufacturer = '',
    this.sdkInt = 0,
  });

  bool get allCriticalGranted =>
      notificationsGranted && overlayGranted && fullScreenIntentGranted;

  bool get isTranssionOem =>
      manufacturer.contains('infinix') ||
      manufacturer.contains('tecno') ||
      manufacturer.contains('itel');

  factory SosAlertPermissionStatus.fromMap(Map<Object?, Object?> raw) {
    return SosAlertPermissionStatus(
      notificationsGranted: raw['notifications'] == true,
      overlayGranted: raw['overlay'] == true,
      fullScreenIntentGranted: raw['fullScreenIntent'] == true,
      batteryOptimizationIgnored: raw['batteryOptimization'] == true,
      manufacturer: (raw['manufacturer'] ?? '').toString().toLowerCase().trim(),
      sdkInt: (raw['sdkInt'] is num) ? (raw['sdkInt'] as num).toInt() : 0,
    );
  }
}

final sosAlertBridgeProvider = Provider<SosAlertBridge>((ref) {
  final bridge = SosAlertBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

class SosAlertBridge {
  static const MethodChannel _channel = MethodChannel('com.rahbar/sos_alert');

  final StreamController<WardNavigationTarget> _navigationController =
      StreamController<WardNavigationTarget>.broadcast();
  final StreamController<WardNavigationTarget> _sosResolvedController =
      StreamController<WardNavigationTarget>.broadcast();
  final StreamController<String> _tokenRefreshController =
      StreamController<String>.broadcast();
  final Map<String, DateTime> _recentResolvedEmissions = <String, DateTime>{};

  SosAlertBridge() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Stream<WardNavigationTarget> get onOpenWardLiveViewer =>
      _navigationController.stream;

  Stream<WardNavigationTarget> get onSosResolved =>
      _sosResolvedController.stream;

  Stream<String> get onTokenRefreshed => _tokenRefreshController.stream;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'openWardLiveViewer' && call.arguments is Map) {
      final target = WardNavigationTarget.fromMap(
        call.arguments as Map<Object?, Object?>,
      );
      if (target.wardId.isNotEmpty) {
        _navigationController.add(target);
      }
    } else if (call.method == 'onSosResolved' && call.arguments is Map) {
      final target = WardNavigationTarget.fromMap(
        call.arguments as Map<Object?, Object?>,
      );
      _emitSosResolvedDeduped(target);
    } else if (call.method == 'onFcmTokenRefreshed' &&
        call.arguments is String) {
      final token = (call.arguments as String).trim();
      if (token.isNotEmpty) {
        _tokenRefreshController.add(token);
      }
    }
    return null;
  }

  void emitResolvedFromFcmData(Map<String, dynamic> data) {
    final target = WardNavigationTarget(
      wardId: (data['ward_id'] ?? '').toString().trim(),
      wardName: (data['ward_name'] ?? 'Protected Member').toString().trim(),
      wardLabel: (data['ward_label'] ?? '').toString().trim(),
    );
    _emitSosResolvedDeduped(target);
  }

  void _emitSosResolvedDeduped(WardNavigationTarget target) {
    final key = target.wardId.isNotEmpty ? target.wardId : target.wardName;
    final now = DateTime.now();
    final last = _recentResolvedEmissions[key];
    if (last != null && now.difference(last) < const Duration(seconds: 3)) {
      return;
    }
    _recentResolvedEmissions[key] = now;
    _sosResolvedController.add(target);
  }

  Future<WardNavigationTarget?> getPendingAlertNavigation() async {
    try {
      final result = await _channel.invokeMethod<dynamic>(
        'getPendingAlertNavigation',
      );
      if (result is Map) {
        final target = WardNavigationTarget.fromMap(result);
        if (target.wardId.isNotEmpty) {
          return target;
        }
      }
    } on PlatformException {
      // Non-fatal in background/test environments.
    } on MissingPluginException {
      // Non-fatal in headless tests.
    }
    return null;
  }

  Future<String?> getCachedFcmToken() async {
    try {
      final token = await _channel.invokeMethod<String>('getCachedFcmToken');
      final clean = token?.trim();
      return (clean != null && clean.isNotEmpty) ? clean : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<SosAlertPermissionStatus> checkAlertPermissions() async {
    try {
      final result = await _channel.invokeMethod<dynamic>(
        'checkAlertPermissions',
      );
      if (result is Map) {
        return SosAlertPermissionStatus.fromMap(result);
      }
    } on PlatformException {
      // Fall through to safe defaults.
    } on MissingPluginException {
      // Headless widget/unit tests should not show spurious warning crashes.
      return const SosAlertPermissionStatus(
        notificationsGranted: true,
        overlayGranted: true,
        fullScreenIntentGranted: true,
        batteryOptimizationIgnored: true,
      );
    }
    return const SosAlertPermissionStatus();
  }

  Future<bool> openPermissionSettings(String target) async {
    try {
      final opened = await _channel.invokeMethod<bool>(
        'openPermissionSettings',
        {'target': target},
      );
      return opened ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> triggerTestSosPopup({
    String? wardId,
    String? wardName,
    String? wardLabel,
  }) async {
    try {
      final triggered = await _channel.invokeMethod<bool>(
        'triggerTestSosPopup',
        {
          if (wardId != null && wardId.trim().isNotEmpty) 'wardId': wardId,
          if (wardName != null && wardName.trim().isNotEmpty)
            'wardName': wardName,
          if (wardLabel != null && wardLabel.trim().isNotEmpty)
            'wardLabel': wardLabel,
        },
      );
      return triggered ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> stopSosAlarm() async {
    try {
      await _channel.invokeMethod<void>('stopSosAlarm');
    } on PlatformException {
      // Ignore.
    } on MissingPluginException {
      // Ignore.
    }
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_navigationController.close());
    unawaited(_sosResolvedController.close());
    unawaited(_tokenRefreshController.close());
  }
}
