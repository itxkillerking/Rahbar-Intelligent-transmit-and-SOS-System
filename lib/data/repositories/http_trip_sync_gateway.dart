import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/network/api_client.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/services/trip_sync_gateway.dart';
import '../storage/token_storage.dart';

class TripSyncApiException implements Exception {
  final int statusCode;
  final String message;

  TripSyncApiException(this.statusCode, this.message);

  @override
  String toString() => 'TripSyncApiException($statusCode): $message';
}

class HttpTripSyncGateway implements TripSyncGateway {
  final ApiClient _apiClient;
  final TokenStorage _tokenStorage;

  HttpTripSyncGateway({
    required ApiClient apiClient,
    required TokenStorage tokenStorage,
  })  : _apiClient = apiClient,
        _tokenStorage = tokenStorage;

  @override
  Future<bool> hasActiveSession() async {
    try {
      final refresh = await _tokenStorage.getRefreshToken();
      if (refresh != null &&
          refresh.trim().isNotEmpty &&
          !TokenStorage.isJwtExpired(refresh)) {
        return true;
      }
      final access = await _tokenStorage.getAccessToken();
      return access != null &&
          access.trim().isNotEmpty &&
          !TokenStorage.isJwtExpired(access);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> getCurrentAuthenticatedUserId() async {
    try {
      final access = await _tokenStorage.getAccessToken();
      final subFromAccess = TokenStorage.extractSubjectFromJwt(access);
      if (subFromAccess != null) return subFromAccess;

      final refresh = await _tokenStorage.getRefreshToken();
      final subFromRefresh = TokenStorage.extractSubjectFromJwt(refresh);
      if (subFromRefresh != null) return subFromRefresh;

      final cached = await _tokenStorage.getCachedProfile();
      final profileId = cached?.id?.trim();
      if (profileId != null && profileId.isNotEmpty) return profileId;
    } catch (_) {
      return null;
    }
    return null;
  }

  @override
  Future<TripSyncAckResponse> upsertTrip(Map<String, dynamic> tripPayload) async {
    final sanitized = Map<String, dynamic>.from(tripPayload)
      ..remove('operation')
      ..remove('owner_user_id');
    final response = await _apiClient.post('/trips', body: sanitized);
    return _parseAckResponse(response);
  }

  @override
  Future<TripSyncAckResponse> uploadTrackPointsBatch(
    String tripId,
    List<Map<String, dynamic>> points,
  ) async {
    final response = await _apiClient.post(
      '/trips/$tripId/points/batch',
      body: {'points': points},
    );
    return _parseAckResponse(response);
  }

  @override
  Future<TripSyncAckResponse> uploadTripEventsBatch(
    String tripId,
    List<Map<String, dynamic>> events,
  ) async {
    final sanitized = events.map((raw) {
      final copy = Map<String, dynamic>.from(raw)..remove('owner_user_id');
      return copy;
    }).toList();
    final response = await _apiClient.post(
      '/trips/$tripId/events/batch',
      body: {'events': sanitized},
    );
    return _parseAckResponse(response);
  }

  @override
  Future<TripSyncAckResponse> uploadTripRoutesBatch(
    String tripId,
    List<Map<String, dynamic>> routes,
  ) async {
    final response = await _apiClient.post(
      '/trips/$tripId/routes/batch',
      body: {'routes': routes},
    );
    return _parseAckResponse(response);
  }

  TripSyncAckResponse _parseAckResponse(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        return TripSyncAckResponse.fromJson(decoded);
      }
      if (decoded is Map) {
        return TripSyncAckResponse.fromJson(Map<String, dynamic>.from(decoded));
      }
      throw TripSyncApiException(
        response.statusCode,
        'Unexpected JSON shape from sync endpoint',
      );
    }

    String detail = 'HTTP ${response.statusCode}';
    try {
      final errBody = jsonDecode(response.body);
      if (errBody is Map && errBody['detail'] != null) {
        detail = 'HTTP ${response.statusCode}: ${errBody['detail']}';
      }
    } catch (_) {}
    throw TripSyncApiException(response.statusCode, detail);
  }
}
