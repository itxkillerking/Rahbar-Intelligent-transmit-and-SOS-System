import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:logger/logger.dart';
import 'package:rahbar/core/network/api_config.dart';
import 'package:rahbar/data/storage/token_storage.dart';

final apiClientProvider = Provider<ApiClient>((ref) {
  return ApiClient(
    tokenStorage: ref.watch(tokenStorageProvider),
    logger: Logger(),
  );
});

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final Map<String, dynamic>? data;

  ApiException(this.statusCode, this.message, [this.data]);

  @override
  String toString() => 'ApiException: $statusCode $message';
}

class ApiClient {
  static const Duration _requestTimeout = Duration(seconds: 15);

  final TokenStorage tokenStorage;
  final Logger logger;
  final http.Client _client;

  ApiClient({
    required this.tokenStorage,
    required this.logger,
    http.Client? client,
  }) : _client = client ?? http.Client();

  Future<bool>? _refreshFuture;

  Future<http.Response> get(String path, {bool requiresAuth = true}) async {
    return _request('GET', path, requiresAuth: requiresAuth);
  }

  Future<http.Response> post(
    String path, {
    Map<String, dynamic>? body,
    bool requiresAuth = true,
  }) async {
    return _request('POST', path, body: body, requiresAuth: requiresAuth);
  }

  Future<http.Response> patch(
    String path, {
    Map<String, dynamic>? body,
    bool requiresAuth = true,
  }) async {
    return _request('PATCH', path, body: body, requiresAuth: requiresAuth);
  }

  Future<http.Response> delete(String path, {bool requiresAuth = true}) async {
    return _request('DELETE', path, requiresAuth: requiresAuth);
  }

  Future<http.Response> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool requiresAuth = true,
  }) async {
    final uri = Uri.parse('${ApiConfig.baseUrl}$path');
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };

    if (requiresAuth) {
      final token = await tokenStorage.getAccessToken();
      if (token != null) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    http.Response response = await _sendWithMethod(method, uri, headers, body);

    if (requiresAuth && response.statusCode == 401) {
      // Share a single in-flight refresh across concurrent requests so refresh
      // token rotation never races against itself.
      final refreshInFlight = _refreshFuture ??= _performRefreshAndClearOnRevoke();
      bool refreshed;
      try {
        refreshed = await refreshInFlight;
      } finally {
        if (identical(_refreshFuture, refreshInFlight)) {
          _refreshFuture = null;
        }
      }

      if (refreshed) {
        final newToken = await tokenStorage.getAccessToken();
        if (newToken != null) {
          headers['Authorization'] = 'Bearer $newToken';
        }
        response = await _sendWithMethod(method, uri, headers, body);
      }
    }

    return response;
  }

  Future<bool> _performRefreshAndClearOnRevoke() async {
    final refreshed = await _refreshToken();
    if (!refreshed) {
      await tokenStorage.clearTokens();
    }
    return refreshed;
  }

  Future<http.Response> _sendWithMethod(
    String method,
    Uri uri,
    Map<String, String> headers,
    Map<String, dynamic>? body,
  ) async {
    final encodedBody = body != null ? jsonEncode(body) : null;
    switch (method) {
      case 'GET':
        return _client.get(uri, headers: headers).timeout(_requestTimeout);
      case 'POST':
        return _client
            .post(uri, headers: headers, body: encodedBody)
            .timeout(_requestTimeout);
      case 'PATCH':
        return _client
            .patch(uri, headers: headers, body: encodedBody)
            .timeout(_requestTimeout);
      case 'PUT':
        return _client
            .put(uri, headers: headers, body: encodedBody)
            .timeout(_requestTimeout);
      case 'DELETE':
        return _client
            .delete(uri, headers: headers, body: encodedBody)
            .timeout(_requestTimeout);
      default:
        throw Exception('Unsupported method $method');
    }
  }

  Future<bool> _refreshToken() async {
    final refresh = await tokenStorage.getRefreshToken();
    if (refresh == null) return false;

    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/auth/refresh');
      final response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        await tokenStorage.saveTokens(
          accessToken: data['access_token'],
          refreshToken: data['refresh_token'],
        );
        return true;
      }
      // Only explicit auth rejection clears the 30-day session.
      if (response.statusCode == 401 || response.statusCode == 403) {
        return false;
      }
      throw ApiException(
        response.statusCode,
        'Server error during refresh: ${response.statusCode}',
      );
    } catch (e) {
      logger.e('Refresh token request failed', error: e);
      rethrow;
    }
  }
}
