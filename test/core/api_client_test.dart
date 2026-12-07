import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/core/network/api_client.dart';
import 'package:rahbar/data/storage/token_storage.dart';

class _MockApiTokenStorage extends Mock implements TokenStorage {}

void main() {
  late _MockApiTokenStorage mockStorage;

  setUp(() {
    mockStorage = _MockApiTokenStorage();
  });

  test('coalesces concurrent 401 refreshes into a single /auth/refresh request', () async {
    var accessToken = 'expired-access';
    var refreshCalls = 0;

    when(() => mockStorage.getAccessToken()).thenAnswer((_) async => accessToken);
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => 'valid-refresh');
    when(() => mockStorage.saveTokens(
          accessToken: any(named: 'accessToken'),
          refreshToken: any(named: 'refreshToken'),
        )).thenAnswer((invocation) async {
      accessToken = invocation.namedArguments[#accessToken] as String;
    });
    when(() => mockStorage.clearTokens()).thenAnswer((_) async {});

    final mockHttp = MockClient((req) async {
      if (req.url.path.endsWith('/auth/refresh')) {
        refreshCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return http.Response(
          jsonEncode({
            'access_token': 'fresh-access',
            'refresh_token': 'fresh-refresh',
            'token_type': 'bearer',
          }),
          200,
        );
      }
      if (req.headers['Authorization'] == 'Bearer expired-access') {
        return http.Response('Unauthorized', 401);
      }
      return http.Response('{"ok": true}', 200);
    });

    final client = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockHttp,
    );

    final responses = await Future.wait([
      client.get('/profile'),
      client.get('/trips'),
    ]);

    expect(refreshCalls, 1);
    expect(responses[0].statusCode, 200);
    expect(responses[1].statusCode, 200);
    verifyNever(() => mockStorage.clearTokens());
  });

  test('does NOT clear tokens when /auth/refresh returns 503 Service Unavailable', () async {
    when(() => mockStorage.getAccessToken()).thenAnswer((_) async => 'expired-access');
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => 'valid-refresh');
    when(() => mockStorage.clearTokens()).thenAnswer((_) async {});

    final mockHttp = MockClient((req) async {
      if (req.url.path.endsWith('/auth/refresh')) {
        return http.Response('{"detail": "DB waking up"}', 503);
      }
      return http.Response('Unauthorized', 401);
    });

    final client = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockHttp,
    );

    await expectLater(
      () => client.get('/profile'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 503)),
    );
    verifyNever(() => mockStorage.clearTokens());
  });

  test('clears tokens ONLY when /auth/refresh explicitly rejects with 401', () async {
    when(() => mockStorage.getAccessToken()).thenAnswer((_) async => 'expired-access');
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => 'revoked-refresh');
    when(() => mockStorage.clearTokens()).thenAnswer((_) async {});

    final mockHttp = MockClient((req) async {
      if (req.url.path.endsWith('/auth/refresh')) {
        return http.Response('{"detail": "Invalid or expired session"}', 401);
      }
      return http.Response('Unauthorized', 401);
    });

    final client = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockHttp,
    );

    final res = await client.get('/profile');
    expect(res.statusCode, 401);
    verify(() => mockStorage.clearTokens()).called(1);
  });
}
