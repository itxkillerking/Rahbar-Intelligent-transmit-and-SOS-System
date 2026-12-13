import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logger/logger.dart';
import 'package:rahbar/application/auth/auth_controller.dart';
import 'package:rahbar/core/network/api_client.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/storage/token_storage.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';
import 'package:mocktail/mocktail.dart';

String _buildTestJwt({required String sub, required DateTime expUtc}) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payload = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'sub': sub,
        'exp': expUtc.millisecondsSinceEpoch ~/ 1000,
        'type': 'refresh',
      }),
    ),
  );
  return '$header.$payload.sig';
}

class MockAuthRepository extends Mock implements AuthRepository {}
class MockTokenStorage extends Mock implements TokenStorage {}

void main() {
  setUpAll(() {
    registerFallbackValue(
      UserProfile(
        phoneNumber: '+923000000000',
        phoneVerified: true,
        profileCompleted: true,
      ),
    );
  });

  late MockAuthRepository mockRepository;
  late MockTokenStorage mockStorage;
  late AuthController controller;

  setUp(() {
    mockRepository = MockAuthRepository();
    mockStorage = MockTokenStorage();
    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => null);
    controller = AuthController(repository: mockRepository, storage: mockStorage);
  });

  test('Initial state is checkingSession and resolves to unauthenticated if no tokens', () async {
    expect(controller.state.status, AuthState.checkingSession);
    await controller.checkSession();
    expect(controller.state.status, AuthState.unauthenticated);
  });

  test('requestOtp transitions state and calls repository', () async {
    when(() => mockRepository.requestOtp(any())).thenAnswer((_) async => OtpRequestResponse(message: 'OK', expiresIn: 60, resendAfter: 60));
    await controller.requestOtp('03001234567');
    expect(controller.state.status, AuthState.otpRequested);
    expect(controller.state.phoneNumber, '03001234567');
    verify(() => mockRepository.requestOtp('03001234567')).called(1);
  });

  test('verifyOtp new user transitions to profileRequired', () async {
    controller = AuthController(repository: mockRepository, storage: mockStorage);
    // Force state
    controller.requestOtp('03001234567'); // We need phone number in state, though it will mock fail or pass depending on setup
    
    when(() => mockRepository.requestOtp(any())).thenAnswer((_) async => OtpRequestResponse(message: 'OK', expiresIn: 60, resendAfter: 60));
    await controller.requestOtp('03001234567');

    when(() => mockRepository.verifyOtp(any(), any())).thenAnswer((_) async => TokenResponse(
          accessToken: 'acc',
          refreshToken: 'ref',
          tokenType: 'bearer',
          isNewUser: true,
          profileCompleted: false,
          nextStep: 'complete_profile',
        ));
    when(() => mockStorage.saveTokens(accessToken: any(named: 'accessToken'), refreshToken: any(named: 'refreshToken')))
        .thenAnswer((_) async {});

    await controller.verifyOtp('123456');

    expect(controller.state.status, AuthState.profileRequired);
    verify(() => mockStorage.saveTokens(accessToken: 'acc', refreshToken: 'ref')).called(1);
  });

  test('submitProfile transitions to authenticated on success', () async {
    when(() => mockRepository.updateProfile(any())).thenAnswer((_) async => {'profile_completed': true});
    
    await controller.submitProfile({'full_name': 'Test'});
    expect(controller.state.status, AuthState.authenticated);
  });

  test('logout clears state and calls repository', () async {
    when(() => mockRepository.logout()).thenAnswer((_) async {});
    
    await controller.logout();
    
    expect(controller.state.status, AuthState.unauthenticated);
    verify(() => mockRepository.logout()).called(1);
  });

  test('Bug Fix 3: concurrent verifyOtp calls invoke repository only once', () async {
    when(() => mockRepository.requestOtp(any())).thenAnswer(
      (_) async => OtpRequestResponse(message: 'OK', expiresIn: 60, resendAfter: 60),
    );
    await controller.requestOtp('03001234567');

    final completer = Completer<TokenResponse>();
    when(() => mockRepository.verifyOtp('03001234567', '123456'))
        .thenAnswer((_) => completer.future);
    when(() => mockStorage.saveTokens(
          accessToken: any(named: 'accessToken'),
          refreshToken: any(named: 'refreshToken'),
        )).thenAnswer((_) async {});
    when(() => mockRepository.getProfile()).thenAnswer(
      (_) async => UserProfile(
        phoneNumber: '+923001234567',
        phoneVerified: true,
        profileCompleted: true,
      ),
    );
    when(() => mockStorage.saveCachedProfile(any())).thenAnswer((_) async {});

    final f1 = controller.verifyOtp('123456');
    final f2 = controller.verifyOtp('123456');

    completer.complete(
      TokenResponse(
        accessToken: 'acc',
        refreshToken: 'ref',
        tokenType: 'bearer',
        isNewUser: false,
        profileCompleted: true,
        nextStep: 'home',
      ),
    );
    await Future.wait([f1, f2]);

    verify(() => mockRepository.verifyOtp('03001234567', '123456')).called(1);
    expect(controller.state.status, AuthState.authenticated);
  });

  test('Bug Fix 4: preserves 30-day session across offline/timeout cold start', () async {
    final validRefresh = _buildTestJwt(
      sub: 'user-uuid-30d',
      expUtc: DateTime.now().toUtc().add(const Duration(days: 29)),
    );
    final cached = UserProfile(
      phoneNumber: '+923001234567',
      phoneVerified: true,
      profileCompleted: true,
      fullName: 'Sara Khan',
    );

    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => validRefresh);
    when(() => mockStorage.getCachedProfile()).thenAnswer((_) async => cached);
    when(() => mockRepository.getProfile())
        .thenThrow(const SocketException('Offline'));

    await controller.checkSession();

    expect(controller.state.status, AuthState.authenticated);
    expect(controller.state.profile?.fullName, 'Sara Khan');
    verifyNever(() => mockStorage.clearTokens());
  });

  test('Bug Fix 4: logs out only on true 30-day refresh token expiration or cleared tokens', () async {
    final expiredRefresh = _buildTestJwt(
      sub: 'user-uuid-30d',
      expUtc: DateTime.now().toUtc().subtract(const Duration(minutes: 5)),
    );
    when(() => mockStorage.getRefreshToken())
        .thenAnswer((_) async => expiredRefresh);
    when(() => mockStorage.clearTokens()).thenAnswer((_) async {});

    await controller.checkSession();

    expect(controller.state.status, AuthState.unauthenticated);
    verify(() => mockStorage.clearTokens()).called(1);
  });

  test('AuthRepository normalizes phone to E.164 and URL-encodes dev OTP path',
      () async {
    final recordedRequests = <http.Request>[];
    final mockClient = MockClient((request) async {
      recordedRequests.add(request);
      if (request.url.path.endsWith('/auth/request-otp')) {
        return http.Response(jsonEncode({'message': 'OTP sent'}), 200);
      }
      if (request.url.path.contains('/auth/dev/otp/')) {
        return http.Response(jsonEncode({'otp': '654321'}), 200);
      }
      if (request.url.path.endsWith('/auth/verify-otp')) {
        return http.Response(
          jsonEncode({
            'access_token': 'acc-tok',
            'refresh_token': 'ref-tok',
            'token_type': 'bearer',
            'is_new_user': false,
            'profile_completed': true,
            'next_step': 'home',
          }),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final apiClient = ApiClient(
      tokenStorage: mockStorage,
      logger: Logger(level: Level.off),
      client: mockClient,
    );
    final repo = AuthRepository(
      apiClient: apiClient,
      tokenStorage: mockStorage,
    );

    await repo.requestOtp('0300-1234567');
    final devOtp = await repo.getDevOtp('0300 1234567');
    final verifyResp = await repo.verifyOtp('03001234567', '654321');

    expect(devOtp, '654321');
    expect(verifyResp.nextStep, 'home');
    expect(recordedRequests, hasLength(3));

    final reqBody =
        jsonDecode(recordedRequests[0].body) as Map<String, dynamic>;
    expect(reqBody['phone_number'], '+923001234567');

    expect(
      recordedRequests[1].url.toString(),
      endsWith('/api/v1/auth/dev/otp/%2B923001234567'),
    );

    final verifyBody =
        jsonDecode(recordedRequests[2].body) as Map<String, dynamic>;
    expect(verifyBody['phone_number'], '+923001234567');
    expect(verifyBody['otp'], '654321');
  });

  test('verifyOtp surfaces backend JSON detail and HTTP/client errors without masking',
      () async {
    when(() => mockRepository.requestOtp('03001234567')).thenAnswer(
      (_) async => OtpRequestResponse(
        message: 'OTP sent',
        expiresIn: 300,
        resendAfter: 60,
      ),
    );
    await controller.requestOtp('03001234567');

    when(() => mockRepository.verifyOtp('03001234567', '111111')).thenThrow(
      ApiException(400, '{"detail":"OTP locked"}'),
    );
    await controller.verifyOtp('111111');
    expect(controller.state.errorMessage, 'OTP locked');

    when(() => mockRepository.verifyOtp('03001234567', '222222')).thenThrow(
      ApiException(502, 'Bad Gateway'),
    );
    await controller.verifyOtp('222222');
    expect(controller.state.errorMessage, 'Server error (502). Please try again.');

    when(() => mockRepository.verifyOtp('03001234567', '333333')).thenThrow(
      http.ClientException('Connection reset by peer'),
    );
    await controller.verifyOtp('333333');
    expect(
      controller.state.errorMessage,
      'Unable to verify OTP right now. Check your connection and try again.',
    );
  });
}
