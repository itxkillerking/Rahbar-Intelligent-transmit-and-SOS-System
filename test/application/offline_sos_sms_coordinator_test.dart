import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rahbar/application/emergency_controller.dart';
import 'package:rahbar/application/offline_sos_sms_coordinator.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/telemetry_controller.dart';
import 'package:rahbar/data/services/offline_sms_gateway.dart';
import 'package:rahbar/data/services/offline_sms_recipient_cache.dart';
import 'package:rahbar/domain/models/emergency.dart';
import 'package:rahbar/domain/models/emergency_mode.dart';
import 'package:rahbar/domain/models/emergency_status.dart';
import 'package:rahbar/domain/models/location_fix.dart';
import 'package:rahbar/domain/models/offline_sms_packet.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/models/routing_models.dart';
import 'package:rahbar/domain/models/tracking_persistence_models.dart';
import 'package:rahbar/domain/repositories/tracking_persistence_repository.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';
import 'package:rahbar/domain/services/location_service.dart';
import 'package:rahbar/domain/services/offline_sms_codec.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockPersistenceRepo extends Mock
    implements TrackingPersistenceRepository {}

class _StubLocationService implements LocationService {
  @override
  Future<LocationReadinessStatus> checkReadiness() async =>
      const LocationReadinessStatus(
        permissionState: LocationPermissionState.grantedFine,
        isLocationEnabled: true,
        hasNotificationPermission: true,
      );

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() =>
      checkReadiness();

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
      const <ConnectivityResult>[ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _TestEmergencyController extends EmergencyController {
  _TestEmergencyController(super.ref);

  void setEmergencyState(EmergencyState next) {
    state = next;
  }
}

class _TestTelemetryController extends TelemetryController {
  _TestTelemetryController(super.ref);

  void setTelemetryState(TelemetryState next) {
    state = next;
  }
}

class _SentSmsRecord {
  final List<String> recipients;
  final String message;

  const _SentSmsRecord({
    required this.recipients,
    required this.message,
  });
}

class _FakeOfflineSmsGateway implements OfflineSmsGateway {
  bool permissionsGranted = true;
  int currentSignalLevel = 3;
  final List<_SentSmsRecord> sentBatches = <_SentSmsRecord>[];
  final StreamController<int> _signalController =
      StreamController<int>.broadcast();
  final StreamController<RawIncomingRahbarSms> _incomingController =
      StreamController<RawIncomingRahbarSms>.broadcast();

  void emitSignalLevel(int level) {
    currentSignalLevel = level;
    _signalController.add(level);
  }

  @override
  Future<bool> hasSmsPermissions() async => permissionsGranted;

  @override
  Future<bool> requestSmsPermissions() async => permissionsGranted;

  @override
  Future<SmsBatchSendResult> sendSmsBatch({
    required List<String> recipients,
    required String message,
  }) async {
    sentBatches.add(_SentSmsRecord(
      recipients: List<String>.unmodifiable(recipients),
      message: message,
    ));
    return SmsBatchSendResult(sentCount: recipients.length);
  }

  @override
  Future<int> getCurrentSignalLevel() async => currentSignalLevel;

  @override
  Future<List<RawIncomingRahbarSms>> drainBufferedIncomingSms() async =>
      const <RawIncomingRahbarSms>[];

  @override
  Stream<RawIncomingRahbarSms> get incomingRahbarSmsStream =>
      _incomingController.stream;

  @override
  Stream<int> get cellularSignalLevelStream => _signalController.stream;

  Future<void> dispose() async {
    await _signalController.close();
    await _incomingController.close();
  }
}

class _FakePeriodicTimer implements Timer {
  final void Function() _onTick;
  bool _active = true;
  int _tickCount = 0;

  _FakePeriodicTimer(this._onTick);

  @override
  bool get isActive => _active;

  @override
  int get tick => _tickCount;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) return;
    _tickCount++;
    _onTick();
  }
}

Future<void> _pumpAsync([int ms = 30]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  ProviderContainer createContainer({
    required _FakeOfflineSmsGateway gateway,
    required InMemoryOfflineSmsRecipientCache cache,
    required DateTime Function() clock,
    Duration updateInterval = const Duration(seconds: 150),
    Timer Function(Duration interval, void Function() onTick)?
        periodicTimerBuilder,
  }) {
    final mockPersistence = _MockPersistenceRepo();
    when(() => mockPersistence.resetStaleUploadingOutbox())
        .thenAnswer((_) async => 0);
    when(() => mockPersistence.getOpenTrip()).thenAnswer((_) async => null);
    when(
      () => mockPersistence.reconcileInterruptedTrips(
        isLocationServiceRunning: any(named: 'isLocationServiceRunning'),
      ),
    ).thenAnswer((_) async => const <TripRecord>[]);
    when(() => mockPersistence.loadTripHistory(limit: any(named: 'limit')))
        .thenAnswer((_) async => const <TripHistorySummary>[]);
    when(() => mockPersistence.countPendingOutbox()).thenAnswer((_) async => 0);

    return ProviderContainer(
      overrides: [
        locationServiceProvider.overrideWithValue(_StubLocationService()),
        connectivityServiceProvider.overrideWithValue(_StubConnectivity()),
        trackingPersistenceRepositoryProvider
            .overrideWithValue(mockPersistence),
        offlineSmsGatewayProvider.overrideWithValue(gateway),
        offlineSmsRecipientCacheProvider.overrideWithValue(cache),
        emergencyControllerProvider
            .overrideWith((ref) => _TestEmergencyController(ref)),
        telemetryControllerProvider
            .overrideWith((ref) => _TestTelemetryController(ref)),
        offlineSosSmsCoordinatorProvider.overrideWith(
          (ref) => OfflineSosSmsCoordinator(
            ref,
            updateInterval: updateInterval,
            clock: clock,
            periodicTimerBuilder: periodicTimerBuilder,
          ),
        ),
      ],
    );
  }

  test('does not send SMS when SOS is active while online', () async {
    final fixedUtc = DateTime.utc(2026, 12, 10, 8, 30);
    final gateway = _FakeOfflineSmsGateway();
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        guardianPhones: ['+923001234567'],
      ),
    );
    final container = createContainer(
      gateway: gateway,
      cache: cache,
      clock: () => fixedUtc,
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final coordinatorNotifier =
        container.read(offlineSosSmsCoordinatorProvider.notifier);
    final emergencyCtrl = container.read(emergencyControllerProvider.notifier)
        as _TestEmergencyController;
    final telemetryCtrl = container.read(telemetryControllerProvider.notifier)
        as _TestTelemetryController;
    await _pumpAsync();

    telemetryCtrl.setTelemetryState(
      TelemetryState(
        networkStatus: NetworkStatus.online,
        lastAccurateFix: LocationFix(
          latitude: 31.4697,
          longitude: 74.2728,
          accuracyMeters: 10,
          timestamp: fixedUtc,
        ),
      ),
    );
    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-online-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.emergencyActivated,
          createdAt: fixedUtc,
        ),
      ),
    );
    await _pumpAsync();

    expect(coordinatorNotifier.state.isActive, isFalse);
    expect(gateway.sentBatches, isEmpty);
  });

  test(
      'offline SOS sends initial HIST + SOS burst and periodic batched trail to all deduplicated recipients',
      () async {
    var nowUtc = DateTime.utc(2026, 12, 10, 8, 30);
    final gateway = _FakeOfflineSmsGateway()..currentSignalLevel = 3;
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        guardianPhones: ['0300-1234567', '+923001234567'],
        emergencyContactPhones: ['03211112222'],
        commandCenterSmsNumber: '03450009999',
      ),
    );
    _FakePeriodicTimer? latestTimer;
    final container = createContainer(
      gateway: gateway,
      cache: cache,
      clock: () => nowUtc,
      updateInterval: const Duration(seconds: 150),
      periodicTimerBuilder: (interval, onTick) {
        final timer = _FakePeriodicTimer(onTick);
        latestTimer = timer;
        return timer;
      },
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final coordinatorNotifier =
        container.read(offlineSosSmsCoordinatorProvider.notifier);
    final emergencyCtrl = container.read(emergencyControllerProvider.notifier)
        as _TestEmergencyController;
    final telemetryCtrl = container.read(telemetryControllerProvider.notifier)
        as _TestTelemetryController;
    await _pumpAsync();

    final trip = TripRecord(
      tripId: 'trip-1',
      ownerUserId: 'u1',
      status: TripStatus.active,
      startedAtUtc: nowUtc.subtract(const Duration(hours: 1)),
      createdAtUtc: nowUtc.subtract(const Duration(hours: 1)),
      updatedAtUtc: nowUtc,
    );
    final historySummary = TripHistorySummary(
      trip: trip,
      pointCount: 10,
      eventCount: 2,
      pendingOutboxCount: 0,
      events: [
        TripEventRecord(
          eventId: 'evt-1',
          tripId: 'trip-1',
          ownerUserId: 'u1',
          eventType: TripEventType.tripStarted,
          occurredAtUtc: nowUtc.subtract(const Duration(minutes: 40)),
          placeLabel: 'Thokar Niaz Baig',
        ),
        TripEventRecord(
          eventId: 'evt-2',
          tripId: 'trip-1',
          ownerUserId: 'u1',
          eventType: TripEventType.movementStopped,
          occurredAtUtc: nowUtc.subtract(const Duration(minutes: 15)),
          placeLabel: 'Ali Town',
        ),
      ],
    );

    telemetryCtrl.setTelemetryState(
      TelemetryState(
        networkStatus: NetworkStatus.offline,
        lastAccurateFix: LocationFix(
          latitude: 31.4697,
          longitude: 74.2728,
          accuracyMeters: 8,
          timestamp: nowUtc,
        ),
        currentPlaceLabel: const ResolvedPlaceLabel(
          displayLabel: 'Near Thokar Niaz Baig, Lahore',
          source: PlaceLabelSource.approvedDataset,
        ),
        selectedDestination: const SelectedDestination(
          name: 'LUMS',
          displayLabel: 'LUMS, DHA Lahore',
          latitude: 31.4705,
          longitude: 74.4095,
        ),
        tripHistory: [historySummary],
      ),
    );

    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-offline-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.offlinePending,
          createdAt: nowUtc,
        ),
      ),
    );
    await _pumpAsync(35);

    expect(coordinatorNotifier.state.isActive, isTrue);
    expect(coordinatorNotifier.state.recipientCount, 3);
    expect(gateway.sentBatches.length, 2);
    expect(latestTimer?.isActive, isTrue);

    // All batches sent to normalized deduplicated recipients.
    expect(
      gateway.sentBatches.first.recipients,
      equals(<String>['+923001234567', '+923211112222', '+923450009999']),
    );

    // 1st SMS = RHB|HIST|...
    final histDecoded = OfflineSmsCodec.tryDecode(gateway.sentBatches[0].message);
    expect(histDecoded, isA<OfflineSosHistoryPacket>());
    final hist = histDecoded! as OfflineSosHistoryPacket;
    expect(hist.stopEntries.any((e) => e.contains('Thokar Niaz Baig')), isTrue);
    expect(hist.stopEntries.any((e) => e.contains('Ali Town')), isTrue);
    expect(gateway.sentBatches[0].message.length, lessThanOrEqualTo(160));

    // 2nd SMS = immediate RHB|SOS|...
    final locDecoded = OfflineSmsCodec.tryDecode(gateway.sentBatches[1].message);
    expect(locDecoded, isA<OfflineSosLocationPacket>());
    final loc = locDecoded! as OfflineSosLocationPacket;
    expect(loc.trailPoints.length, 1);
    expect(loc.trailPoints.first.latitude, closeTo(31.4697, 0.0001));
    expect(loc.areaName, 'Near Thokar Niaz Baig, Lahore');
    expect(loc.destinationLabel, 'LUMS, DHA Lahore');
    expect(loc.signalStatus, CellularSignalStatus.ok);

    // Emit a new GPS fix and trigger the single deterministic periodic update.
    final countBeforePeriodic = gateway.sentBatches.length;
    nowUtc = nowUtc.add(const Duration(minutes: 3));
    telemetryCtrl.setTelemetryState(
      telemetryCtrl.state.copyWith(
        lastAccurateFix: LocationFix(
          latitude: 31.4712,
          longitude: 74.2755,
          accuracyMeters: 9,
          timestamp: nowUtc,
        ),
      ),
    );
    latestTimer!.fire();
    await _pumpAsync(30);

    expect(gateway.sentBatches.length, countBeforePeriodic + 1);
    final periodicDecoded = OfflineSmsCodec.tryDecode(
      gateway.sentBatches.last.message,
    );
    expect(periodicDecoded, isA<OfflineSosLocationPacket>());
    final periodicLoc = periodicDecoded! as OfflineSosLocationPacket;
    expect(periodicLoc.trailPoints.length, 2);
    expect(periodicLoc.trailPoints.first.latitude, closeTo(31.4697, 0.0001));
    expect(periodicLoc.trailPoints.last.latitude, closeTo(31.4712, 0.0001));
  });

  test('fading cellular signal sends S:DROP priority alert once within cooldown',
      () async {
    var nowUtc = DateTime.utc(2026, 12, 10, 9, 0);
    final gateway = _FakeOfflineSmsGateway()..currentSignalLevel = 3;
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        guardianPhones: ['+923001234567'],
      ),
    );
    final container = createContainer(
      gateway: gateway,
      cache: cache,
      clock: () => nowUtc,
      updateInterval: const Duration(seconds: 300),
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final coordinatorNotifier =
        container.read(offlineSosSmsCoordinatorProvider.notifier);
    final emergencyCtrl = container.read(emergencyControllerProvider.notifier)
        as _TestEmergencyController;
    final telemetryCtrl = container.read(telemetryControllerProvider.notifier)
        as _TestTelemetryController;
    await _pumpAsync();

    telemetryCtrl.setTelemetryState(
      TelemetryState(
        networkStatus: NetworkStatus.offline,
        lastAccurateFix: LocationFix(
          latitude: 31.5204,
          longitude: 74.3587,
          accuracyMeters: 10,
          timestamp: nowUtc,
        ),
        currentPlaceLabel: const ResolvedPlaceLabel(
          displayLabel: 'Near Liberty Market, Lahore',
          source: PlaceLabelSource.approvedDataset,
        ),
      ),
    );
    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-signal-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.emergencyActivated,
          createdAt: nowUtc,
        ),
      ),
    );
    await _pumpAsync(35);

    final initialCount = gateway.sentBatches.length;
    expect(initialCount, 1);

    // Steep drop 3 -> 1 should trigger priority S:DROP broadcast immediately.
    nowUtc = nowUtc.add(const Duration(seconds: 20));
    gateway.emitSignalLevel(1);
    await _pumpAsync(35);

    expect(gateway.sentBatches.length, initialCount + 1);
    final alertPacket = OfflineSmsCodec.tryDecode(gateway.sentBatches.last.message)
        as OfflineSosLocationPacket;
    expect(alertPacket.signalStatus, CellularSignalStatus.dropping);
    expect(
      coordinatorNotifier.state.lastSignalStatus,
      CellularSignalStatus.dropping,
    );

    // Another low reading inside 5-minute cooldown must NOT spam another SMS.
    nowUtc = nowUtc.add(const Duration(seconds: 30));
    gateway.emitSignalLevel(0);
    await _pumpAsync(35);

    expect(gateway.sentBatches.length, initialCount + 1);
  });

  test('stops broadcasts immediately when network returns online or SOS resolves',
      () async {
    final fixedUtc = DateTime.utc(2026, 12, 10, 10, 0);
    final gateway = _FakeOfflineSmsGateway();
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        guardianPhones: ['+923001234567'],
      ),
    );
    _FakePeriodicTimer? latestTimer;
    final container = createContainer(
      gateway: gateway,
      cache: cache,
      clock: () => fixedUtc,
      updateInterval: const Duration(seconds: 150),
      periodicTimerBuilder: (interval, onTick) {
        final timer = _FakePeriodicTimer(onTick);
        latestTimer = timer;
        return timer;
      },
    );
    addTearDown(() async {
      container.dispose();
      await gateway.dispose();
    });

    final coordinatorNotifier =
        container.read(offlineSosSmsCoordinatorProvider.notifier);
    final emergencyCtrl = container.read(emergencyControllerProvider.notifier)
        as _TestEmergencyController;
    final telemetryCtrl = container.read(telemetryControllerProvider.notifier)
        as _TestTelemetryController;
    await _pumpAsync();

    telemetryCtrl.setTelemetryState(
      TelemetryState(
        networkStatus: NetworkStatus.offline,
        lastAccurateFix: LocationFix(
          latitude: 31.5204,
          longitude: 74.3587,
          accuracyMeters: 10,
          timestamp: fixedUtc,
        ),
      ),
    );
    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-stop-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.emergencyActivated,
          createdAt: fixedUtc,
        ),
      ),
    );
    await _pumpAsync(30);
    expect(coordinatorNotifier.state.isActive, isTrue);
    final firstTimer = latestTimer!;
    expect(firstTimer.isActive, isTrue);

    // Transition back online -> must stop immediately.
    telemetryCtrl.setTelemetryState(
      telemetryCtrl.state.copyWith(networkStatus: NetworkStatus.online),
    );
    await _pumpAsync(20);
    expect(coordinatorNotifier.state.isActive, isFalse);
    expect(firstTimer.isActive, isFalse);
    final countAfterOnline = gateway.sentBatches.length;
    firstTimer.fire();
    await _pumpAsync(20);
    expect(gateway.sentBatches.length, countAfterOnline);

    // Go offline again, then resolve SOS -> must stop immediately.
    telemetryCtrl.setTelemetryState(
      telemetryCtrl.state.copyWith(networkStatus: NetworkStatus.offline),
    );
    await _pumpAsync(30);
    expect(coordinatorNotifier.state.isActive, isTrue);
    final secondTimer = latestTimer!;
    expect(secondTimer.isActive, isTrue);

    emergencyCtrl.setEmergencyState(
      EmergencyState(
        activeEmergency: Emergency(
          emergencyId: 'sos-stop-1',
          userId: 'u1',
          mode: EmergencyMode.silentDanger,
          status: EmergencyStatus.resolved,
          createdAt: fixedUtc,
        ),
      ),
    );
    await _pumpAsync(20);
    expect(coordinatorNotifier.state.isActive, isFalse);
    expect(secondTimer.isActive, isFalse);
    final countAfterResolved = gateway.sentBatches.length;
    secondTimer.fire();
    await _pumpAsync(20);
    expect(gateway.sentBatches.length, countAfterResolved);
  });
}
