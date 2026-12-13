import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/network/api_client.dart';
import '../../domain/models/guardian.dart';
import '../../domain/repositories/guardian_repository.dart';

class GuardianApiException implements Exception {
  final int statusCode;
  final String message;

  const GuardianApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class HttpGuardianRepository implements GuardianRepository {
  final ApiClient _apiClient;

  HttpGuardianRepository({required ApiClient apiClient})
      : _apiClient = apiClient;

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    final response = await _apiClient.get('/guardians/overview');
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return GuardianNetworkOverview.fromJson(map);
  }

  @override
  Future<GuardianLookupPreview> lookupUser({
    required String queryType,
    required String queryValue,
  }) async {
    final cleanedValue = queryType == 'account_number'
        ? queryValue.trim().toUpperCase()
        : queryValue.trim();
    final response = await _apiClient.post(
      '/guardians/lookup',
      body: <String, dynamic>{
        'query_type': queryType,
        'query_value': cleanedValue,
      },
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return GuardianLookupPreview.fromJson(map);
  }

  @override
  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) async {
    final response = await _apiClient.post(
      '/guardians/requests',
      body: <String, dynamic>{
        'guardian_user_id': targetUserId,
        'relationship': relationship,
        'is_primary': isPrimary,
      },
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200, 201});
    return GuardianLinkItem.fromJson(map);
  }

  @override
  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) async {
    final trimmedLabel = wardRelationshipLabel?.trim();
    final response = await _apiClient.post(
      '/guardians/requests/$linkId/respond',
      body: <String, dynamic>{
        'action': action,
        if (trimmedLabel != null && trimmedLabel.isNotEmpty)
          'ward_relationship_label': trimmedLabel,
      },
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return GuardianLinkItem.fromJson(map);
  }

  @override
  Future<GuardianLinkItem> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  }) async {
    final response = await _apiClient.patch(
      '/guardians/links/$linkId',
      body: <String, dynamic>{
        'ward_relationship_label': wardRelationshipLabel.trim(),
      },
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return GuardianLinkItem.fromJson(map);
  }

  @override
  Future<void> revokeLink(String linkId) async {
    final response = await _apiClient.delete('/guardians/links/$linkId');
    _ensureSuccess(response, expectedCodes: const {200, 204});
  }

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    final response = await _apiClient.post(
      '/guardians/contacts',
      body: <String, dynamic>{
        'name': name,
        'phone_number': phoneNumber,
        'relationship': relationship,
      },
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200, 201});
    return NonRahbarEmergencyContact.fromJson(map);
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {
    final response = await _apiClient.delete('/guardians/contacts/$contactId');
    _ensureSuccess(response, expectedCodes: const {200, 204});
  }

  @override
  Future<bool> updateLiveShare(bool enabled) async {
    final response = await _apiClient.patch(
      '/guardians/live-share',
      body: <String, dynamic>{'live_share_enabled': enabled},
    );
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return map['live_share_enabled'] == true;
  }

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) async {
    final response =
        await _apiClient.get('/guardians/wards/$wardId/live-summary');
    final map = _decodeJsonMap(response, expectedCodes: const {200});
    return WardLiveSummary.fromJson(map);
  }

  Map<String, dynamic> _decodeJsonMap(
    http.Response response, {
    required Set<int> expectedCodes,
  }) {
    _ensureSuccess(response, expectedCodes: expectedCodes);
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {}
    throw GuardianApiException(
      response.statusCode,
      'Invalid response format from server.',
    );
  }

  void _ensureSuccess(
    http.Response response, {
    required Set<int> expectedCodes,
  }) {
    if (expectedCodes.contains(response.statusCode)) return;
    throw GuardianApiException(
      response.statusCode,
      _extractErrorMessage(response),
    );
  }

  String _extractErrorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        }
        if (detail is List && detail.isNotEmpty) {
          final messages = detail
              .whereType<Map<String, dynamic>>()
              .map((item) => item['msg']?.toString() ?? '')
              .map((msg) => msg.replaceFirst(RegExp(r'^Value error,\s*'), '').trim())
              .where((msg) => msg.isNotEmpty)
              .toList(growable: false);
          if (messages.isNotEmpty) {
            return messages.join('; ');
          }
        }
        final message = decoded['message'];
        if (message is String && message.trim().isNotEmpty) {
          return message.trim();
        }
      }
    } catch (_) {}

    switch (response.statusCode) {
      case 401:
        return 'Session expired. Please sign in again.';
      case 403:
        return 'You do not have permission for this action.';
      case 404:
        return 'Requested user or connection was not found.';
      case 409:
        return 'A pending or active guardian connection already exists.';
      default:
        return 'Request failed (${response.statusCode}). Please try again.';
    }
  }
}
