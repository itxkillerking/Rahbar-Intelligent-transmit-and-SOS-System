import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rahbar/core/network/api_client.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';
import 'package:rahbar/data/storage/token_storage.dart';

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    apiClient: ref.watch(apiClientProvider),
    tokenStorage: ref.watch(tokenStorageProvider),
  );
});

class AuthRepository {
  final ApiClient apiClient;
  final TokenStorage tokenStorage;

  AuthRepository({required this.apiClient, required this.tokenStorage});

  /// Normalizes Pakistani mobile variants (`03XX...`, `923XX...`, `3XX...`,
  /// `0092...`, or punctuation-formatted input) to canonical E.164 `+923XXXXXXXXX`.
  static String normalizePhone(String raw) {
    var cleaned = raw.trim().replaceAll(RegExp(r'[\s\-().]+'), '');
    if (cleaned.startsWith('00') && cleaned.length > 4) {
      cleaned = '+${cleaned.substring(2)}';
    }
    if (cleaned.startsWith('03') &&
        cleaned.length == 11 &&
        RegExp(r'^\d+$').hasMatch(cleaned)) {
      return '+92${cleaned.substring(1)}';
    }
    if (cleaned.startsWith('923') &&
        cleaned.length == 12 &&
        RegExp(r'^\d+$').hasMatch(cleaned)) {
      return '+$cleaned';
    }
    if (cleaned.startsWith('3') &&
        cleaned.length == 10 &&
        RegExp(r'^\d+$').hasMatch(cleaned)) {
      return '+92$cleaned';
    }
    return cleaned;
  }

  Future<OtpRequestResponse> requestOtp(String phoneNumber) async {
    final normalized = normalizePhone(phoneNumber);
    final response = await apiClient.post(
      '/auth/request-otp',
      body: {'phone_number': normalized},
      requiresAuth: false,
    );
    if (response.statusCode == 200) {
      return OtpRequestResponse.fromJson(jsonDecode(response.body));
    } else {
      throw ApiException(response.statusCode, response.body);
    }
  }

  Future<TokenResponse> verifyOtp(String phoneNumber, String otp) async {
    final normalized = normalizePhone(phoneNumber);
    final response = await apiClient.post(
      '/auth/verify-otp',
      body: {'phone_number': normalized, 'otp': otp.trim()},
      requiresAuth: false,
    );
    if (response.statusCode == 200) {
      return TokenResponse.fromJson(jsonDecode(response.body));
    } else {
      throw ApiException(response.statusCode, response.body);
    }
  }

  Future<String?> getDevOtp(String phoneNumber) async {
    try {
      final normalized = normalizePhone(phoneNumber.trim());
      final encodedPhone = Uri.encodeComponent(normalized);
      final response = await apiClient.get(
        '/auth/dev/otp/$encodedPhone',
        requiresAuth: false,
      );
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          final rawOtp = decoded['otp']?.toString().trim();
          if (rawOtp != null && rawOtp.isNotEmpty) {
            return rawOtp;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<UserProfile> getProfile() async {
    final response = await apiClient.get('/profile');
    if (response.statusCode == 200) {
      return UserProfile.fromJson(jsonDecode(response.body));
    } else {
      throw ApiException(response.statusCode, response.body);
    }
  }

  Future<Map<String, dynamic>> updateProfile(Map<String, dynamic> payload) async {
    final response = await apiClient.patch('/profile', body: payload);
    if (response.statusCode == 200) {
      return jsonDecode(response.body);
    } else {
      throw ApiException(response.statusCode, response.body);
    }
  }

  Future<void> registerDeviceToken({
    required String fcmToken,
    String platform = 'android',
    String? deviceLabel,
  }) async {
    final cleanToken = fcmToken.trim();
    if (cleanToken.isEmpty) return;
    final response = await apiClient.post(
      '/auth/device-token',
      body: <String, dynamic>{
        'fcm_token': cleanToken,
        'platform': platform,
        if (deviceLabel != null && deviceLabel.trim().isNotEmpty)
          'device_label': deviceLabel.trim(),
      },
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, response.body);
    }
  }

  Future<void> unregisterDeviceToken({String? fcmToken}) async {
    final cleanToken = fcmToken?.trim();
    final path = (cleanToken != null && cleanToken.isNotEmpty)
        ? '/auth/device-token?fcm_token=${Uri.encodeQueryComponent(cleanToken)}'
        : '/auth/device-token';
    await apiClient.delete(path);
  }

  Future<void> logout() async {
    final refresh = await tokenStorage.getRefreshToken();
    if (refresh != null) {
      try {
        await apiClient.post('/auth/logout', body: {'refresh_token': refresh}, requiresAuth: false);
      } catch (_) {}
    }
    await tokenStorage.clearTokens();
  }
}
