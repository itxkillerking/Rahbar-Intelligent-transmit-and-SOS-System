import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';

final tokenStorageProvider = Provider<TokenStorage>((ref) {
  return TokenStorage(
    const FlutterSecureStorage(
      aOptions: AndroidOptions(
        resetOnError: false,
        migrateOnAlgorithmChange: true,
        migrateWithBackup: true,
      ),
    ),
  );
});

class TokenStorage {
  final FlutterSecureStorage _storage;
  String? _memAccessToken;
  String? _memRefreshToken;
  UserProfile? _memProfile;

  TokenStorage(this._storage);

  static const _accessKey = 'access_token';
  static const _refreshKey = 'refresh_token';
  static const _profileKey = 'cached_profile';

  static Map<String, dynamic>? decodeJwtPayload(String? token) {
    if (token == null) return null;
    final parts = token.split('.');
    if (parts.length != 3 || parts[1].isEmpty) return null;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final decoded = utf8.decode(base64Url.decode(normalized));
      final map = jsonDecode(decoded);
      return map is Map<String, dynamic> ? map : null;
    } catch (_) {
      return null;
    }
  }

  static String? extractSubjectFromJwt(String? token) {
    final payload = decodeJwtPayload(token);
    final sub = payload?['sub']?.toString().trim();
    return (sub != null && sub.isNotEmpty) ? sub : null;
  }

  static DateTime? extractExpiryUtcFromJwt(String? token) {
    final payload = decodeJwtPayload(token);
    final rawExp = payload?['exp'];
    if (rawExp is num) {
      return DateTime.fromMillisecondsSinceEpoch(
        rawExp.toInt() * 1000,
        isUtc: true,
      );
    }
    return null;
  }

  static bool isJwtExpired(String? token, {DateTime? nowUtc}) {
    final expiry = extractExpiryUtcFromJwt(token);
    if (expiry == null) return false;
    final current = (nowUtc ?? DateTime.now().toUtc()).toUtc();
    return !current.isBefore(expiry);
  }

  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    _memAccessToken = accessToken;
    _memRefreshToken = refreshToken;
    try {
      await _storage.write(key: _accessKey, value: accessToken);
      await _storage.write(key: _refreshKey, value: refreshToken);
    } catch (_) {
      try {
        await _storage.deleteAll();
        await _storage.write(key: _accessKey, value: accessToken);
        await _storage.write(key: _refreshKey, value: refreshToken);
      } catch (_) {
        // Keep in-memory session tokens active if Android Keystore fails after reinstall.
      }
    }
  }

  Future<String?> getAccessToken() async {
    try {
      final val = await _storage.read(key: _accessKey);
      if (val != null && val.isNotEmpty) {
        _memAccessToken = val;
        return val;
      }
    } catch (_) {}
    return _memAccessToken;
  }

  Future<String?> getRefreshToken() async {
    try {
      final val = await _storage.read(key: _refreshKey);
      if (val != null && val.isNotEmpty) {
        _memRefreshToken = val;
        return val;
      }
    } catch (_) {}
    return _memRefreshToken;
  }

  Future<void> clearTokens() async {
    _memAccessToken = null;
    _memRefreshToken = null;
    _memProfile = null;
    try {
      await _storage.delete(key: _accessKey);
      await _storage.delete(key: _refreshKey);
      await _storage.delete(key: _profileKey);
    } catch (_) {
      try {
        await _storage.deleteAll();
      } catch (_) {}
    }
  }

  Future<void> saveCachedProfile(UserProfile profile) async {
    _memProfile = profile;
    final Map<String, dynamic> data = profile.toJson();
    data.remove('medical_conditions');
    data.remove('disability');

    try {
      await _storage.write(key: _profileKey, value: jsonEncode(data));
    } catch (_) {
      // Non-fatal; session tokens remain intact.
    }
  }

  Future<UserProfile?> getCachedProfile() async {
    try {
      final str = await _storage.read(key: _profileKey);
      if (str != null) {
        final Map<String, dynamic> data = jsonDecode(str);
        final prof = UserProfile.fromJson(data);
        _memProfile = prof;
        return prof;
      }
    } catch (_) {}
    return _memProfile;
  }
}
