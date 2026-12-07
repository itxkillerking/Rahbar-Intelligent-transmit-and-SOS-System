import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

final authControllerProvider =
    StateNotifierProvider<AuthController, AuthStateData>((ref) {
  return AuthController(
    repository: ref.watch(authRepositoryProvider),
    storage: ref.watch(tokenStorageProvider),
  )..checkSession();
});

class AuthController extends StateNotifier<AuthStateData> {
  final AuthRepository repository;
  final TokenStorage storage;

  bool _isVerifyingOtp = false;
  bool _isProfileUpdating = false;
  int _sessionEpoch = 0;

  AuthController({
    required this.repository,
    required this.storage,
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
    state = state.copyWith(
      status: AuthState.requestingOtp,
      phoneNumber: phoneNumber,
      errorMessage: null,
    );
    try {
      await repository.requestOtp(phoneNumber);
      state = state.copyWith(
        status: AuthState.otpRequested,
        phoneNumber: phoneNumber,
      );
    } catch (e) {
      String msg =
          'Unable to connect. Check your internet connection and try again.';
      if (e.toString().contains('429')) {
        msg = 'Too many requests. Please try again shortly.';
      } else if (e.toString().contains('422')) {
        msg = 'Please enter a valid phone number.';
      } else if (e.toString().contains('503')) {
        msg = 'OTP service is temporarily unavailable.';
      }
      state = state.copyWith(
        status: AuthState.unauthenticated,
        errorMessage: msg,
      );
    }
  }

  Future<void> verifyOtp(String otp) async {
    final phone = state.phoneNumber;
    if (phone == null) return;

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
      final response = await repository.verifyOtp(phone, otp);
      if (epoch != _sessionEpoch) return;

      await storage.saveTokens(
        accessToken: response.accessToken,
        refreshToken: response.refreshToken,
      );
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

      String msg = 'Invalid or expired OTP.';
      final errorStr = e.toString();

      if (errorStr.contains('403')) {
        msg = 'Account is currently unavailable.';
      } else if (errorStr.contains('500') ||
          errorStr.contains('TimeoutException') ||
          errorStr.contains('SocketException') ||
          errorStr.contains('503') ||
          errorStr.contains('504')) {
        msg = 'Unable to verify OTP right now. Please try again.';
      }

      state = state.copyWith(
        status: AuthState.otpRequested,
        errorMessage: msg,
      );
    } finally {
      _isVerifyingOtp = false;
    }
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
    await repository.logout();
    state = AuthStateData(status: AuthState.unauthenticated);
  }

  void cancelOtpProcess() {
    _sessionEpoch++;
    _isVerifyingOtp = false;
    state = AuthStateData(status: AuthState.unauthenticated);
  }
}
