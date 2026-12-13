import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/application/auth/auth_controller.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/storage/token_storage.dart';
import 'package:rahbar/domain/models/auth/auth_models.dart';
import 'package:rahbar/presentation/auth/components/otp_code_input.dart';
import 'package:rahbar/presentation/auth/otp_screen.dart';

class _MockOtpAuthRepo extends Mock implements AuthRepository {}
class _MockOtpTokenStorage extends Mock implements TokenStorage {}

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

  testWidgets('OtpCodeInput focus and interaction test', (WidgetTester tester) async {
    final controller = TextEditingController();
    String changedValue = '';
    
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: OtpCodeInput(
              controller: controller,
              onChanged: (val) {
                changedValue = val;
              },
            ),
          ),
        ),
      ),
    );

    // Initial state
    expect(find.byType(TextField), findsOneWidget);
    
    // Find all box GestureDetectors (there should be 6)
    // Some widgets might inject GestureDetectors, but our AnimatedContainers are wrapped in one.
    final boxFinders = find.byType(AnimatedContainer);
    expect(boxFinders, findsNWidgets(6));
    
    // Tap the first box
    await tester.tap(boxFinders.first);
    await tester.pumpAndSettle();
    
    // Verify it has focus
    final TextField textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.focusNode?.hasFocus, true);
    
    // Enter text
    await tester.enterText(find.byType(TextField), '1234');
    await tester.pumpAndSettle();
    
    expect(controller.text, '1234');
    expect(changedValue, '1234');
    
    // Unfocus
    textField.focusNode?.unfocus();
    await tester.pumpAndSettle();
    expect(textField.focusNode?.hasFocus, false);
    
    // Tap 3rd box (index 2)
    await tester.tap(boxFinders.at(2));
    await tester.pumpAndSettle();
    
    // Verify focus returned and selection moved
    expect(textField.focusNode?.hasFocus, true);
    expect(controller.selection.baseOffset, 2);
    
    // Tap a box outside the current length (e.g. index 5)
    await tester.tap(boxFinders.at(5));
    await tester.pumpAndSettle();
    
    // It should constrain cursor to max length (4)
    expect(controller.selection.baseOffset, 4);
  });

  testWidgets('Bug Fix 3: Get dev OTP auto-fills boxes and calls verifyOtp exactly once', (tester) async {
    final mockRepo = _MockOtpAuthRepo();
    final mockStorage = _MockOtpTokenStorage();

    when(() => mockStorage.getRefreshToken()).thenAnswer((_) async => null);
    when(() => mockRepo.requestOtp('03001234567')).thenAnswer(
      (_) async => OtpRequestResponse(message: 'OK', expiresIn: 300, resendAfter: 60),
    );
    when(() => mockRepo.getDevOtp('03001234567'))
        .thenAnswer((_) async => '654321');
    when(() => mockRepo.verifyOtp('03001234567', '654321')).thenAnswer(
      (_) async => TokenResponse(
        accessToken: 'acc',
        refreshToken: 'ref',
        tokenType: 'bearer',
        isNewUser: false,
        profileCompleted: true,
        nextStep: 'home',
      ),
    );
    when(() => mockStorage.saveTokens(
          accessToken: any(named: 'accessToken'),
          refreshToken: any(named: 'refreshToken'),
        )).thenAnswer((_) async {});
    when(() => mockRepo.getProfile()).thenAnswer(
      (_) async => UserProfile(
        phoneNumber: '+923001234567',
        phoneVerified: true,
        profileCompleted: true,
      ),
    );
    when(() => mockStorage.saveCachedProfile(any())).thenAnswer((_) async {});

    final authController = AuthController(
      repository: mockRepo,
      storage: mockStorage,
    );
    await authController.requestOtp('03001234567');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(mockRepo),
          tokenStorageProvider.overrideWithValue(mockStorage),
          authControllerProvider.overrideWith((_) => authController),
        ],
        child: const MaterialApp(home: Scaffold(body: OtpScreen())),
      ),
    );
    await tester.pump();

    final devOtpBtn = find.text('Get dev OTP (Debug Only)');
    await tester.ensureVisible(devOtpBtn);
    await tester.pumpAndSettle();
    await tester.tap(devOtpBtn);
    await tester.pumpAndSettle();

    verify(() => mockRepo.getDevOtp('03001234567')).called(1);
    verify(() => mockRepo.verifyOtp('03001234567', '654321')).called(1);
    expect(authController.state.errorMessage, isNull);
    expect(authController.state.status, AuthState.authenticated);
  });

  testWidgets(
      'Get dev OTP auto-fills boxes once and transitions new user to profileRequired',
      (WidgetTester tester) async {
    final mockRepo = _MockOtpAuthRepo();
    final mockStorage = _MockOtpTokenStorage();

    when(() => mockRepo.requestOtp('03241234040')).thenAnswer(
      (_) async => OtpRequestResponse(
        message: 'OTP sent',
        expiresIn: 300,
        resendAfter: 60,
      ),
    );
    when(() => mockRepo.getDevOtp('03241234040')).thenAnswer(
      (_) async => '123456',
    );
    when(() => mockRepo.verifyOtp('03241234040', '123456')).thenAnswer(
      (_) async => TokenResponse(
        accessToken: 'new-acc-token',
        refreshToken: 'new-ref-token',
        tokenType: 'bearer',
        isNewUser: true,
        profileCompleted: false,
        nextStep: 'complete_profile',
      ),
    );
    when(() => mockStorage.saveTokens(
          accessToken: any(named: 'accessToken'),
          refreshToken: any(named: 'refreshToken'),
        )).thenAnswer((_) async {});

    final authController = AuthController(
      repository: mockRepo,
      storage: mockStorage,
    );
    await authController.requestOtp('03241234040');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(mockRepo),
          tokenStorageProvider.overrideWithValue(mockStorage),
          authControllerProvider.overrideWith((_) => authController),
        ],
        child: const MaterialApp(home: Scaffold(body: OtpScreen())),
      ),
    );
    await tester.pump();

    final devOtpBtn = find.text('Get dev OTP (Debug Only)');
    await tester.ensureVisible(devOtpBtn);
    await tester.pumpAndSettle();
    await tester.tap(devOtpBtn);
    await tester.pumpAndSettle();

    verify(() => mockRepo.getDevOtp('03241234040')).called(1);
    verify(() => mockRepo.verifyOtp('03241234040', '123456')).called(1);
    expect(authController.state.errorMessage, isNull);
    expect(authController.state.status, AuthState.profileRequired);
  });
}
