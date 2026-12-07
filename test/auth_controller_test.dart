import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/auth/auth_controller.dart';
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
}
