import 'dart:convert';
import 'package:flutter/services.dart';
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
    try {
      await _storage.write(key: _accessKey, value: accessToken);
      await _storage.write(key: _refreshKey, value: refreshToken);
    } on PlatformException {
      // Self-heal if an OS backup/reinstall left an unreadable Keystore alias.
      await _storage.deleteAll();
      await _storage.write(key: _accessKey, value: accessToken);
      await _storage.write(key: _refreshKey, value: refreshToken);
    }
  }

  Future<String?> getAccessToken() async {
    try {
      return await _storage.read(key: _accessKey);
    } catch (_) {
      return null;
    }
  }

  Future<String?> getRefreshToken() async {
    try {
      return await _storage.read(key: _refreshKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearTokens() async {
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
        return UserProfile.fromJson(data);
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}
