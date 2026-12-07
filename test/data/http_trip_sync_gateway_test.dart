import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/core/network/api_client.dart';
import 'package:rahbar/data/repositories/http_trip_sync_gateway.dart';
import 'package:rahbar/data/storage/token_storage.dart';

class _MockTokenStorage extends Mock implements TokenStorage {}

void main() {
  late _MockTokenStorage mockStorage;

  String buildJwt({required String sub, required DateTime expUtc}) {
    final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
    final payload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'sub': sub,
          'exp': expUtc.millisecondsSinceEpoch ~/ 1000,
          'type': 'access',
        }),
      ),
    );
    return '$header.$payload.sig';
  }

  setUp(() {
    mockStorage = _MockTokenStorage();
    when(() => mockStorage.getAccessToken()).thenAnswer(
      (_) async => buildJwt(
        sub: '11111111-1111-4111-8111-111111111111',
        expUtc: DateTime.now().toUtc().add(const Duration(minutes: 25)),
      ),
    );
    when(() => mockStorage.getRefreshToken()).thenAnswer(
      (_) async => buildJwt(
        sub: '11111111-1111-4111-8111-111111111111',
        expUtc: DateTime.now().toUtc().add(const Duration(days: 30)),
      ),
    );
  });

  test('uploads trip upsert and points batch with auth header and parses ACK IDs', () async {
    final capturedRequests = <http.Request>[];
    final mockClient = MockClient((request) async {
      capturedRequests.add(request);
      if (request.url.path.endsWith('/trips')) {
        return http.Response(
          jsonEncode({
            'trip_id': 'trip-uuid-1',
            'accepted_ids': ['trip-uuid-1'],
            'duplicate_ids': [],
            'rejected': [],
            'status': 'active',
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/points/batch')) {
        return http.Response(
          jsonEncode({
            'trip_id': 'trip-uuid-1',
            'accepted_ids': ['p-1'],
            'duplicate_ids': ['p-2'],
            'rejected': [
              {'id': 'p-3', 'reason': 'sequence_conflict'},
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });

    final apiClient = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockClient,
    );
    final gateway = HttpTripSyncGateway(
      apiClient: apiClient,
      tokenStorage: mockStorage,
    );

    expect(await gateway.hasActiveSession(), isTrue);
    expect(
      await gateway.getCurrentAuthenticatedUserId(),
      '11111111-1111-4111-8111-111111111111',
    );

    final tripAck = await gateway.upsertTrip({
      'operation': 'create',
      'owner_user_id': 'local_anonymous',
      'trip_id': 'trip-uuid-1',
      'status': 'active',
    });
    expect(tripAck.acceptedIds, ['trip-uuid-1']);
    final sentTripJson = jsonDecode(capturedRequests.first.body) as Map<String, dynamic>;
    expect(sentTripJson.containsKey('operation'), isFalse);
    expect(sentTripJson.containsKey('owner_user_id'), isFalse);
    expect(
      capturedRequests.first.headers['Authorization'],
      startsWith('Bearer '),
    );

    final pointsAck = await gateway.uploadTrackPointsBatch('trip-uuid-1', [
      {'point_id': 'p-1', 'trip_id': 'trip-uuid-1', 'sequence_no': 1},
      {'point_id': 'p-2', 'trip_id': 'trip-uuid-1', 'sequence_no': 2},
      {'point_id': 'p-3', 'trip_id': 'trip-uuid-1', 'sequence_no': 2},
    ]);
    expect(pointsAck.acceptedIds, ['p-1']);
    expect(pointsAck.duplicateIds, ['p-2']);
    expect(pointsAck.rejected.single.id, 'p-3');
    expect(pointsAck.rejected.single.reason, 'sequence_conflict');
  });

  test('throws TripSyncApiException on HTTP error without marking success', () async {
    final mockClient = MockClient((_) async {
      return http.Response(jsonEncode({'detail': 'Trip not found'}), 404);
    });

    final apiClient = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockClient,
    );
    final gateway = HttpTripSyncGateway(
      apiClient: apiClient,
      tokenStorage: mockStorage,
    );

    await expectLater(
      () => gateway.uploadTripEventsBatch('missing-trip', [
        {'event_id': 'e-1', 'owner_user_id': 'local_anonymous'},
      ]),
      throwsA(
        isA<TripSyncApiException>().having((e) => e.statusCode, 'statusCode', 404),
      ),
    );
  });
}
