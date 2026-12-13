import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:rahbar/application/sos_alert_controller.dart';
import 'package:rahbar/core/network/api_client.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/storage/token_storage.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';

enum AuthState {
  checkingSession,
  unauthenticated,
  requestingOtp,
  otpRequested,
  verifyingOtp,
  authenticated,
  profileRequired,
  error,
}

class AuthStateData {
  final AuthState status;
  final String? phoneNumber;
  final String? errorMessage;
  final UserProfile? profile;
  final bool isProfileLoading;
  final String? profileError;

  AuthStateData({
    this.status = AuthState.checkingSession,
    this.phoneNumber,
    this.errorMessage,
    this.profile,
    this.isProfileLoading = false,
    this.profileError,
  });

  AuthStateData copyWith({
    AuthState? status,
    String? phoneNumber,
    String? errorMessage,
    UserProfile? profile,
    bool? isProfileLoading,
    String? profileError,
  }) {
    return AuthStateData(
      status: status ?? this.status,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      errorMessage: errorMessage,
      profile: profile ?? this.profile,
      isProfileLoading: isProfileLoading ?? this.isProfileLoading,
      profileError: profileError,
    );
  }
}

final StateNotifierProvider<AuthController, AuthStateData> authControllerProvider =
    StateNotifierProvider<AuthController, AuthStateData>((ref) {
  return AuthController(
    repository: ref.watch(authRepositoryProvider),
    storage: ref.watch(tokenStorageProvider),
    onBeforeLogout: () async {
      if (ref.exists(sosAlertControllerProvider)) {
        await ref
            .read(sosAlertControllerProvider.notifier)
            .unregisterTokenBeforeLogout();
      }
    },
  )..checkSession();
});

class AuthController extends StateNotifier<AuthStateData> {
  final AuthRepository repository;
  final TokenStorage storage;
  final Future<void> Function()? onBeforeLogout;

  bool _isVerifyingOtp = false;
  bool _isProfileUpdating = false;
  int _sessionEpoch = 0;

  AuthController({
    required this.repository,
    required this.storage,
    this.onBeforeLogout,
    AuthStateData? initialState,
  }) : super(initialState ?? AuthStateData());

  Future<void> checkSession() async {
    final epoch = _sessionEpoch;
    if (state.status == AuthState.checkingSession) {
      state = state.copyWith(status: AuthState.checkingSession);
    }

    String? refresh;
    try {
      refresh = await storage.getRefreshToken();
    } catch (_) {
      refresh = null;
    }

    if (epoch != _sessionEpoch) return;

    if (refresh == null || refresh.trim().isEmpty) {
      state = state.copyWith(status: AuthState.unauthenticated);
      return;
    }

    // Only expire locally when an explicit JWT exp confirms 30-day session ended.
    if (TokenStorage.isJwtExpired(refresh)) {
      await storage.clearTokens();
      if (epoch != _sessionEpoch) return;
      state = state.copyWith(status: AuthState.unauthenticated);
      return;
    }

    final cachedProfile = state.profile ?? await storage.getCachedProfile();
    if (epoch != _sessionEpoch) return;

    if (cachedProfile != null) {
      final hydratedStatus = cachedProfile.profileCompleted
          ? AuthState.authenticated
          : AuthState.profileRequired;
      if (state.status != hydratedStatus || state.profile == null) {
        state = state.copyWith(
          status: hydratedStatus,
          profile: cachedProfile,
        );
      }
    }

    try {
      final profile = await repository.getProfile();
      if (epoch != _sessionEpoch) return;
      await storage.saveCachedProfile(profile);
      if (epoch != _sessionEpoch) return;
      state = state.copyWith(
        status: profile.profileCompleted
            ? AuthState.authenticated
            : AuthState.profileRequired,
        profile: profile,
      );
    } catch (_) {
      if (epoch != _sessionEpoch) return;
      // Preserve offline/30-day session unless ApiClient cleared tokens on confirmed 401.
      final currentRefresh = await storage.getRefreshToken();
      if (epoch != _sessionEpoch) return;
      if (currentRefresh == null || currentRefresh.trim().isEmpty) {
        state = state.copyWith(status: AuthState.unauthenticated);
      } else if (cachedProfile == null) {
        state = state.copyWith(status: AuthState.authenticated);
      }
    }
  }

  Future<void> requestOtp(String phoneNumber) async {
    final trimmedPhone = phoneNumber.trim();
    state = state.copyWith(
      status: AuthState.requestingOtp,
      phoneNumber: trimmedPhone,
      errorMessage: null,
    );
    try {
      await repository.requestOtp(trimmedPhone);
      state = state.copyWith(
        status: AuthState.otpRequested,
        phoneNumber: trimmedPhone,
      );
    } catch (e) {
      final msg = _extractErrorMessage(
        e,
        defaultNetworkMessage:
            'Unable to connect. Check your internet connection and try again.',
      );
      state = state.copyWith(
        status: AuthState.unauthenticated,
        errorMessage: msg,
      );
    }
  }

  Future<void> verifyOtp(String otp) async {
    final rawPhone = state.phoneNumber?.trim();
    final cleanOtp = otp.trim();
    if (rawPhone == null || rawPhone.isEmpty) return;

    if (_isVerifyingOtp ||
        state.status == AuthState.verifyingOtp ||
        state.status == AuthState.authenticated ||
        state.status == AuthState.profileRequired) {
      return;
    }

    final epoch = _sessionEpoch;
    _isVerifyingOtp = true;
    state = state.copyWith(status: AuthState.verifyingOtp, errorMessage: null);

    try {
      final response = await repository.verifyOtp(rawPhone, cleanOtp);
      if (epoch != _sessionEpoch) return;

      try {
        await storage.saveTokens(
          accessToken: response.accessToken,
          refreshToken: response.refreshToken,
        );
      } catch (_) {}
      if (epoch != _sessionEpoch) return;

      if (response.nextStep == 'complete_profile') {
        state = state.copyWith(status: AuthState.profileRequired);
      } else {
        state = state.copyWith(status: AuthState.authenticated);
        loadProfile();
      }
    } catch (e) {
      if (epoch != _sessionEpoch) return;
      if (state.status == AuthState.authenticated ||
          state.status == AuthState.profileRequired) {
        return;
      }

      final msg = _extractVerifyOtpErrorMessage(e);

      state = state.copyWith(
        status: AuthState.otpRequested,
        errorMessage: msg,
      );
    } finally {
      _isVerifyingOtp = false;
    }
  }

  String _extractVerifyOtpErrorMessage(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 400) {
        final detail = _tryParseApiDetail(error.message);
        if (detail != null &&
            detail.isNotEmpty &&
            !detail.toLowerCase().contains('invalid or expired')) {
          return detail;
        }
        return 'Invalid or expired OTP.';
      }
      if (error.statusCode == 403) {
        return 'Account is currently unavailable.';
      }
      if (error.statusCode == 422) {
        final detail = _tryParseApiDetail(error.message);
        return (detail != null && detail.isNotEmpty)
            ? detail
            : 'Invalid phone or OTP format.';
      }
      if (error.statusCode == 429) {
        return 'Too many attempts. Please wait and try again.';
      }
      if (error.statusCode >= 500) {
        return 'Network or server error while verifying OTP. Please try again.';
      }
      final detail = _tryParseApiDetail(error.message);
      if (detail != null && detail.isNotEmpty) {
        return detail;
      }
      return 'Verification failed (HTTP ${error.statusCode}).';
    }
    if (error is SocketException ||
        error is http.ClientException ||
        error is HandshakeException ||
        error is TimeoutException) {
      return 'Network or server error while verifying OTP. Please try again.';
    }
    return 'Verification failed: $error';
  }

  String _extractErrorMessage(
    Object error, {
    required String defaultNetworkMessage,
  }) {
    if (error is ApiException) {
      final parsedDetail = _tryParseApiDetail(error.message);
      if (parsedDetail != null && parsedDetail.isNotEmpty) {
        return parsedDetail;
      }
      if (error.statusCode == 400) {
        return 'Invalid or expired OTP.';
      }
      if (error.statusCode == 401) {
        return 'Authentication failed (HTTP 401). Please retry.';
      }
      if (error.statusCode == 403) {
        return 'Account is currently unavailable.';
      }
      if (error.statusCode == 422) {
        return 'Invalid phone or OTP format (HTTP 422).';
      }
      if (error.statusCode == 429) {
        return 'Too many requests. Please try again shortly.';
      }
      if (error.statusCode == 503) {
        return 'OTP service is temporarily unavailable.';
      }
      if (error.statusCode >= 500) {
        return 'Server error (${error.statusCode}). Please try again.';
      }
      return 'Request failed (HTTP ${error.statusCode}).';
    }
    if (error is TimeoutException) {
      return 'Request timed out. Check your internet connection and try again.';
    }
    final errStr = error.toString();
    if (error is http.ClientException || errStr.contains('SocketException')) {
      return defaultNetworkMessage;
    }
    return 'Unable to complete request: $errStr';
  }

  String? _tryParseApiDetail(String rawBody) {
    final trimmed = rawBody.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        }
        if (detail is List && detail.isNotEmpty) {
          final msgs = detail
              .whereType<Map<String, dynamic>>()
              .map((item) => item['msg']?.toString())
              .whereType<String>()
              .where((m) => m.trim().isNotEmpty)
              .toList();
          if (msgs.isNotEmpty) {
            return msgs.join('; ');
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> submitProfile(Map<String, dynamic> payload) async {
    if (_isProfileUpdating) return;
    _isProfileUpdating = true;
    try {
      final res = await repository.updateProfile(payload);
      if (res['profile_completed'] == true) {
        state = state.copyWith(status: AuthState.authenticated);
        loadProfile();
      } else {
        state = state.copyWith(
          status: AuthState.profileRequired,
          errorMessage: 'Please fill all required fields',
        );
      }
    } catch (e) {
      String msg = 'Failed to update profile';
      if (e.toString().contains('409')) {
        msg = 'Username or CNIC already in use.';
      }
      state = state.copyWith(
        status: AuthState.profileRequired,
        errorMessage: msg,
      );
    } finally {
      _isProfileUpdating = false;
    }
  }

  Future<void> loadProfile() async {
    final epoch = _sessionEpoch;
    state = state.copyWith(isProfileLoading: true, profileError: null);
    try {
      final profile = await repository.getProfile();
      if (epoch != _sessionEpoch) return;
      await storage.saveCachedProfile(profile);
      if (epoch != _sessionEpoch) return;
      state = state.copyWith(
        isProfileLoading: false,
        profile: profile,
        status: profile.profileCompleted
            ? AuthState.authenticated
            : AuthState.profileRequired,
      );
    } catch (_) {
      if (epoch != _sessionEpoch) return;
      state = state.copyWith(
        isProfileLoading: false,
        profileError: 'Unable to load your profile.',
      );
      final currentRefresh = await storage.getRefreshToken();
      if (epoch != _sessionEpoch) return;
      if (currentRefresh == null || currentRefresh.trim().isEmpty) {
        state = state.copyWith(status: AuthState.unauthenticated);
      }
    }
  }

  Future<void> logout() async {
    if (kDebugMode) debugPrint('AUTH: explicit logout from Settings/Drawer');
    _sessionEpoch++;
    _isVerifyingOtp = false;
    if (onBeforeLogout != null) {
      try {
        await onBeforeLogout!();
      } catch (_) {}
    }
    await repository.logout();
    state = AuthStateData(status: AuthState.unauthenticated);
  }

  void cancelOtpProcess() {
    _sessionEpoch++;
    _isVerifyingOtp = false;
    state = AuthStateData(status: AuthState.unauthenticated);
  }
}
