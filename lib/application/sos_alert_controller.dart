import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rahbar/application/auth/auth_controller.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/services/sos_alert_bridge.dart';

class SosAlertSetupState {
  final SosAlertPermissionStatus permissions;
  final String? fcmToken;
  final bool isFirebaseReady;
  final bool isRefreshing;
  final bool isTriggeringTest;
  final String? lastSyncError;

  const SosAlertSetupState({
    this.permissions = const SosAlertPermissionStatus(),
    this.fcmToken,
    this.isFirebaseReady = false,
    this.isRefreshing = false,
    this.isTriggeringTest = false,
    this.lastSyncError,
  });

  SosAlertSetupState copyWith({
    SosAlertPermissionStatus? permissions,
    String? fcmToken,
    bool? isFirebaseReady,
    bool? isRefreshing,
    bool? isTriggeringTest,
    String? lastSyncError,
  }) {
    return SosAlertSetupState(
      permissions: permissions ?? this.permissions,
      fcmToken: fcmToken ?? this.fcmToken,
      isFirebaseReady: isFirebaseReady ?? this.isFirebaseReady,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      isTriggeringTest: isTriggeringTest ?? this.isTriggeringTest,
      lastSyncError: lastSyncError,
    );
  }
}

final StateNotifierProvider<SosAlertController, SosAlertSetupState>
    sosAlertControllerProvider =
    StateNotifierProvider<SosAlertController, SosAlertSetupState>((ref) {
      final controller = SosAlertController(
        bridge: ref.watch(sosAlertBridgeProvider),
        authRepository: ref.watch(authRepositoryProvider),
      );

      ref.listen<AuthStateData>(authControllerProvider, (prev, next) {
        final wasLoggedIn =
            prev != null &&
            (prev.status == AuthState.authenticated ||
                prev.status == AuthState.profileRequired);
        final isLoggedIn =
            next.status == AuthState.authenticated ||
            next.status == AuthState.profileRequired;
        if (isLoggedIn && !wasLoggedIn) {
          unawaited(controller.syncFcmTokenIfAuthenticated());
        }
      });

      final currentAuth = ref.read(authControllerProvider).status;
      if (currentAuth == AuthState.authenticated ||
          currentAuth == AuthState.profileRequired) {
        unawaited(controller.syncFcmTokenIfAuthenticated());
      }

      return controller;
    });

class SosAlertController extends StateNotifier<SosAlertSetupState> {
  final SosAlertBridge bridge;
  final AuthRepository authRepository;

  StreamSubscription<String>? _nativeTokenSub;
  StreamSubscription<String>? _firebaseTokenSub;
  StreamSubscription<RemoteMessage>? _foregroundMessageSub;
  bool _syncingToken = false;

  SosAlertController({required this.bridge, required this.authRepository})
    : super(SosAlertSetupState(isFirebaseReady: _checkFirebaseApps())) {
    _initListeners();
    unawaited(refreshPermissions());
  }

  static bool _checkFirebaseApps() {
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _initListeners() {
    _nativeTokenSub = bridge.onTokenRefreshed.listen((token) {
      unawaited(_syncTokenValue(token));
    });

    if (_checkFirebaseApps()) {
      try {
        _firebaseTokenSub = FirebaseMessaging.instance.onTokenRefresh.listen((
          token,
        ) {
          unawaited(_syncTokenValue(token));
        });
        _foregroundMessageSub = FirebaseMessaging.onMessage.listen((message) {
          final data = message.data;
          if (data['type'] == 'sos_resolved') {
            unawaited(bridge.stopSosAlarm());
            bridge.emitResolvedFromFcmData(data);
          }
        });
      } catch (e) {
        if (kDebugMode) {
          debugPrint('FCM listeners unavailable: $e');
        }
      }
    }
  }

  Future<void> refreshPermissions() async {
    state = state.copyWith(isRefreshing: true);
    final perms = await bridge.checkAlertPermissions();
    if (!mounted) return;
    state = state.copyWith(
      permissions: perms,
      isFirebaseReady: _checkFirebaseApps(),
      isRefreshing: false,
    );
  }

  Future<void> openSettings(String target) async {
    await bridge.openPermissionSettings(target);
  }

  Future<bool> triggerTestPopup({
    String? wardId,
    String? wardName,
    String? wardLabel,
  }) async {
    state = state.copyWith(isTriggeringTest: true);
    try {
      return await bridge.triggerTestSosPopup(
        wardId: wardId,
        wardName: wardName,
        wardLabel: wardLabel,
      );
    } finally {
      if (mounted) {
        state = state.copyWith(isTriggeringTest: false);
      }
    }
  }

  Future<void> syncFcmTokenIfAuthenticated() async {
    if (_syncingToken) return;
    _syncingToken = true;
    try {
      String? token;
      if (_checkFirebaseApps()) {
        try {
          token = await FirebaseMessaging.instance.getToken();
        } catch (e) {
          if (kDebugMode) {
            debugPrint('FirebaseMessaging.getToken skipped: $e');
          }
        }
      }
      token ??= await bridge.getCachedFcmToken();
      if (token != null && token.trim().isNotEmpty) {
        await _syncTokenValue(token.trim());
      }
    } finally {
      _syncingToken = false;
    }
  }

  Future<void> _syncTokenValue(String token) async {
    final clean = token.trim();
    if (clean.isEmpty) return;
    if (mounted) {
      state = state.copyWith(fcmToken: clean, lastSyncError: null);
    }
    try {
      await authRepository.registerDeviceToken(
        fcmToken: clean,
        platform: Platform.isAndroid ? 'android' : 'flutter',
        deviceLabel: '${state.permissions.manufacturer} android'.trim(),
      );
    } catch (e) {
      if (mounted) {
        state = state.copyWith(lastSyncError: e.toString());
      }
    }
  }

  Future<void> unregisterTokenBeforeLogout() async {
    String? token = state.fcmToken;
    token ??= await bridge.getCachedFcmToken();
    try {
      await authRepository
          .unregisterDeviceToken(fcmToken: token)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Logout must never block on offline network errors.
    }
  }

  @override
  void dispose() {
    unawaited(_nativeTokenSub?.cancel());
    unawaited(_firebaseTokenSub?.cancel());
    unawaited(_foregroundMessageSub?.cancel());
    super.dispose();
  }
}
