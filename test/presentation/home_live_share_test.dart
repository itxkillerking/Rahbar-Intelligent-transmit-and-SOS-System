import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/application/auth/auth_controller.dart';
import 'package:rahbar/application/emergency_controller.dart';
import 'package:rahbar/application/navigation_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/data/repositories/auth_repository.dart';
import 'package:rahbar/data/storage/token_storage.dart';
import 'package:rahbar/domain/models/emergency.dart';
import 'package:rahbar/domain/models/emergency_mode.dart';
import 'package:rahbar/domain/models/emergency_status.dart';
import 'package:rahbar/domain/models/guardian.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/repositories/guardian_repository.dart';
import 'package:rahbar/domain/repositories/tracking_persistence_repository.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/presentation/home/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockAuthRepository extends Mock implements AuthRepository {}

class _MockTokenStorage extends Mock implements TokenStorage {}

class _MockPersistenceRepo extends Mock implements TrackingPersistenceRepository {}

class _StubLocationService implements LocationService {
  @override
  Future<LocationReadinessStatus> checkReadiness() async =>
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedFine,
        isLocationEnabled: true,
        hasNotificationPermission: true,
      );

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() => checkReadiness();

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() =>
      checkReadiness();

  @override
  Future<bool> openAppPermissionSettings() async => true;

  @override
  Future<bool> openDeviceLocationSettings() async => true;

  @override
  Future<LocationFix?> getSingleFix() async => null;

  @override
  Future<String?> getCurrentLocation() async => null;

  @override
  Future<bool> startTrackingService() async => true;

  @override
  Future<bool> pauseTrackingService() async => true;

  @override
  Future<bool> resumeTrackingService() async => true;

  @override
  Future<bool> stopTrackingService() async => true;

  @override
  Stream<LocationFix> get locationStream => const Stream.empty();

  @override
  Stream<LocationReadinessStatus> get readinessStream => const Stream.empty();
}

class _StubConnectivity implements ConnectivityService {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _HomeFakeGuardianRepo implements GuardianRepository {
  bool liveShareEnabled = true;
  int updateCalls = 0;

  @override
  Future<GuardianNetworkOverview> fetchOverview() async =>
      GuardianNetworkOverview(
        myAccountNumber: 'RHB-HOME01',
        liveShareEnabled: liveShareEnabled,
      );

  @override
  Future<GuardianLookupPreview> lookupUser({
    required String queryType,
    required String queryValue,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<GuardianLinkItem> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<void> revokeLink(String linkId) async {}

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {}

  @override
  Future<bool> updateLiveShare(bool enabled) async {
    updateCalls++;
    liveShareEnabled = enabled;
    return liveShareEnabled;
  }

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) {
    throw UnimplementedError();
  }
}

class _StubEmergencyController extends EmergencyController {
  _StubEmergencyController(super.ref, {EmergencyState? initial}) {
    if (initial != null) {
      state = initial;
    }
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  List<Override> baseOverrides(_HomeFakeGuardianRepo fakeGuardianRepo,
      {EmergencyState? emergencyInitial}) {
    final mockPersistence = _MockPersistenceRepo();
    when(() => mockPersistence.getOpenTrip()).thenAnswer((_) async => null);
    when(
      () => mockPersistence.reconcileInterruptedTrips(
        isLocationServiceRunning: any(named: 'isLocationServiceRunning'),
      ),
    ).thenAnswer((_) async => []);
    when(() => mockPersistence.resetStaleUploadingOutbox())
        .thenAnswer((_) async => 0);
    when(() => mockPersistence.loadTripHistory(limit: any(named: 'limit')))
        .thenAnswer((_) async => []);
    when(() => mockPersistence.countPendingOutbox()).thenAnswer((_) async => 0);

    return [
      guardianRepositoryProvider.overrideWithValue(fakeGuardianRepo),
      locationServiceProvider.overrideWithValue(_StubLocationService()),
      connectivityServiceProvider.overrideWithValue(_StubConnectivity()),
      trackingPersistenceRepositoryProvider.overrideWithValue(mockPersistence),
      authControllerProvider.overrideWith(
        (ref) => AuthController(
          repository: _MockAuthRepository(),
          storage: _MockTokenStorage(),
          initialState: AuthStateData(status: AuthState.authenticated),
        ),
      ),
      emergencyControllerProvider.overrideWith(
        (ref) => _StubEmergencyController(ref, initial: emergencyInitial),
      ),
    ];
  }

  testWidgets('Home Live Tracking Share switch toggles GuardianController and navigates to Tracking tab', (WidgetTester tester) async {
    final fakeGuardianRepo = _HomeFakeGuardianRepo();
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: baseOverrides(fakeGuardianRepo),
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return const MaterialApp(home: HomeScreen());
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Live Tracking Share'), findsOneWidget);
    expect(find.text('Accepted guardians can view your live trip'), findsOneWidget);

    await tester.ensureVisible(find.byType(Switch));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(fakeGuardianRepo.updateCalls, 1);
    expect(fakeGuardianRepo.liveShareEnabled, isFalse);
    expect(
      find.text('Routine sharing paused (SOS always overrides)'),
      findsOneWidget,
    );

    // Tapping Live Tracking ActionCard sets shell tab index to 1 (Tracking)
    await tester.ensureVisible(find.text('Live Tracking'));
    await tester.tap(find.text('Live Tracking'));
    await tester.pump();
    expect(container.read(appShellIndexProvider), 1);
  });

  testWidgets('Home Live Tracking Share card highlights SOS Active override when emergency is active', (WidgetTester tester) async {
    final fakeGuardianRepo = _HomeFakeGuardianRepo()..liveShareEnabled = false;
    final activeSos = Emergency(
      emergencyId: 'sos-1',
      userId: 'u-1',
      mode: EmergencyMode.silentDanger,
      status: EmergencyStatus.sent,
      createdAt: DateTime.utc(2026, 12, 10, 2, 20, 0),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: baseOverrides(
          fakeGuardianRepo,
          emergencyInitial: EmergencyState(activeEmergency: activeSos),
        ),
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.text('SOS Active — Live Sharing Overridden ON'),
      findsOneWidget,
    );
  });
}
