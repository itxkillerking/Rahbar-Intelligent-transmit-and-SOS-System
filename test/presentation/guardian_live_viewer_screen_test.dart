import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/data/services/offline_sms_gateway.dart';
import 'package:rahbar/data/services/offline_sms_recipient_cache.dart';
import 'package:rahbar/domain/models/guardian.dart';
import 'package:rahbar/domain/repositories/guardian_repository.dart';
import 'package:rahbar/presentation/guardians/guardian_live_viewer_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ViewerFakeGuardianRepository implements GuardianRepository {
  WardLiveSummary summaryToReturn;
  Object? summaryError;

  _ViewerFakeGuardianRepository(this.summaryToReturn, {this.summaryError});

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    if (summaryError != null) {
      throw summaryError!;
    }
    return const GuardianNetworkOverview(
      myAccountNumber: 'RHB-ME0001',
      liveShareEnabled: true,
    );
  }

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
  Future<bool> updateLiveShare(bool enabled) async => enabled;

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) async {
    if (summaryError != null) {
      throw summaryError!;
    }
    return summaryToReturn;
  }
}

class _ViewerFakeSmsGateway implements OfflineSmsGateway {
  final List<RawIncomingRahbarSms> buffered = <RawIncomingRahbarSms>[];
  final StreamController<RawIncomingRahbarSms> _incomingController =
      StreamController<RawIncomingRahbarSms>.broadcast();

  void emitIncoming(RawIncomingRahbarSms sms) {
    _incomingController.add(sms);
  }

  @override
  Future<bool> hasSmsPermissions() async => true;

  @override
  Future<bool> requestSmsPermissions() async => true;

  @override
  Future<SmsBatchSendResult> sendSmsBatch({
    required List<String> recipients,
    required String message,
  }) async =>
      SmsBatchSendResult(sentCount: recipients.length);

  @override
  Future<int> getCurrentSignalLevel() async => 3;

  @override
  Future<List<RawIncomingRahbarSms>> drainBufferedIncomingSms() async {
    final copy = List<RawIncomingRahbarSms>.from(buffered);
    buffered.clear();
    return copy;
  }

  @override
  Stream<RawIncomingRahbarSms> get incomingRahbarSmsStream =>
      _incomingController.stream;

  @override
  Stream<int> get cellularSignalLevelStream => const Stream<int>.empty();

  Future<void> dispose() async {
    await _incomingController.close();
  }
}

Future<void> _pumpViewer(
  WidgetTester tester,
  WardLiveSummary summary,
) async {
  final fakeRepo = _ViewerFakeGuardianRepository(summary);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        guardianRepositoryProvider.overrideWithValue(fakeRepo),
      ],
      child: MaterialApp(
        home: GuardianLiveViewerScreen(
          wardUserId: summary.targetUserId,
          wardName: summary.targetDisplayName,
          relationship: 'Sister',
          mapBuilder: (context, live) => Container(
            key: const ValueKey('stub_map_area'),
            alignment: Alignment.center,
            child: Text('MAP:${live?.sharingStatus.apiValue ?? "loading"}'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('active state renders area name, destination, counts, and chronological timeline', (WidgetTester tester) async {
    final summary = WardLiveSummary(
      targetUserId: 'ward-1',
      targetDisplayName: 'Hira Ali',
      rahbarAccountNumber: 'RHB-HIRA22',
      sharingStatus: WardSharingStatus.active,
      isSosActive: false,
      liveShareEnabled: true,
      serverTimeUtc: DateTime.utc(2026, 12, 10, 2, 0, 0),
      currentLocation: WardCurrentLocation(
        latitude: 31.5500,
        longitude: 74.3505,
        recordedAtUtc: DateTime.utc(2026, 12, 10, 1, 59, 0),
        placeLabel: 'Near Garhi Shahu, Lahore',
      ),
      activeTrip: WardActiveTrip(
        tripId: 'trip-1',
        status: 'active',
        startedAtUtc: DateTime.utc(2026, 12, 10, 1, 45, 0),
        destinationLabel: 'Sultanpura Station, Lahore',
        destinationLat: 31.5818,
        destinationLng: 74.3510,
        etaSeconds: 420.0,
        remainingDistanceMeters: 3200.0,
      ),
      recordsSummary: WardRecordsSummary(
        stopCount: 1,
        deviationCount: 2,
        gpsLossCount: 1,
        events: [
          WardTripEvent(
            eventId: 'e-1',
            eventType: 'trip_started',
            occurredAtUtc: DateTime.utc(2026, 12, 10, 1, 45, 0),
            placeLabel: 'Near Liberty Market, Lahore',
            labelSource: 'osm_nominatim',
          ),
          WardTripEvent(
            eventId: 'e-2',
            eventType: 'movement_stopped',
            occurredAtUtc: DateTime.utc(2026, 12, 10, 1, 52, 0),
            placeLabel: 'Near Garhi Shahu, Lahore',
            labelSource: 'osm_nominatim',
          ),
        ],
      ),
    );

    await _pumpViewer(tester, summary);

    expect(find.textContaining('Live Tracking Active'), findsOneWidget);
    expect(find.text('Near Garhi Shahu, Lahore'), findsOneWidget);
    expect(find.text('Sultanpura Station, Lahore'), findsOneWidget);
    expect(find.text('Stops'), findsOneWidget);
    expect(find.text('Deviations'), findsOneWidget);
    expect(find.text('GPS Losses'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.textContaining('Trip started • Near Liberty Market, Lahore'), findsOneWidget);
    expect(find.textContaining('Stopped moving • Near Garhi Shahu, Lahore'), findsOneWidget);
  });

  testWidgets('sos_override state shows prominent SOS Emergency Override banner along with location and records', (WidgetTester tester) async {
    final summary = WardLiveSummary(
      targetUserId: 'ward-1',
      targetDisplayName: 'Hira Ali',
      rahbarAccountNumber: 'RHB-HIRA22',
      sharingStatus: WardSharingStatus.sosOverride,
      isSosActive: true,
      liveShareEnabled: false,
      serverTimeUtc: DateTime.utc(2026, 12, 10, 2, 5, 0),
      currentLocation: WardCurrentLocation(
        latitude: 31.5818,
        longitude: 74.3510,
        recordedAtUtc: DateTime.utc(2026, 12, 10, 2, 4, 50),
        placeLabel: 'Near Sultanpura Station, Lahore',
      ),
      activeTrip: WardActiveTrip(
        tripId: 'trip-1',
        status: 'active',
        startedAtUtc: DateTime.utc(2026, 12, 10, 1, 45, 0),
      ),
      recordsSummary: WardRecordsSummary(
        events: [
          WardTripEvent(
            eventId: 'e-sos',
            eventType: 'sos_activated',
            occurredAtUtc: DateTime.utc(2026, 12, 10, 2, 4, 45),
            placeLabel: 'Near Sultanpura Station, Lahore',
            labelSource: 'osm_nominatim',
          ),
        ],
      ),
    );

    await _pumpViewer(tester, summary);

    expect(find.text('SOS ACTIVE — Emergency Override'), findsOneWidget);
    expect(find.text('Near Sultanpura Station, Lahore'), findsOneWidget);
    expect(find.textContaining('SOS Activated • Near Sultanpura Station, Lahore'), findsOneWidget);
  });

  testWidgets('paused_by_user state shows privacy notice and renders ZERO coordinates or trip events', (WidgetTester tester) async {
    final summary = WardLiveSummary(
      targetUserId: 'ward-1',
      targetDisplayName: 'Hira Ali',
      rahbarAccountNumber: 'RHB-HIRA22',
      sharingStatus: WardSharingStatus.pausedByUser,
      isSosActive: false,
      liveShareEnabled: false,
      serverTimeUtc: DateTime.utc(2026, 12, 10, 2, 10, 0),
      currentLocation: null,
      activeTrip: null,
      recordsSummary: const WardRecordsSummary(),
    );

    await _pumpViewer(tester, summary);

    expect(find.text('Location Sharing Paused'), findsOneWidget);
    expect(
      find.text(
        'Location sharing is paused by this user. Live view resumes automatically if turned ON or if SOS is triggered.',
      ),
      findsOneWidget,
    );
    expect(find.text('Trip Records Summary'), findsNothing);
    expect(find.text('Stops'), findsNothing);
  });

  testWidgets('no_active_trip state shows clean idle message', (WidgetTester tester) async {
    final summary = WardLiveSummary(
      targetUserId: 'ward-1',
      targetDisplayName: 'Hira Ali',
      rahbarAccountNumber: 'RHB-HIRA22',
      sharingStatus: WardSharingStatus.noActiveTrip,
      isSosActive: false,
      liveShareEnabled: true,
      serverTimeUtc: DateTime.utc(2026, 12, 10, 2, 12, 0),
    );

    await _pumpViewer(tester, summary);

    expect(find.text('Not Currently on a Trip'), findsOneWidget);
    expect(
      find.text(
        'No active trip right now. Live tracking will appear here once they start travelling.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
      'offline SMS mode displays banner, area, destination, DROP badge, day stops, and updates on new SMS',
      (WidgetTester tester) async {
    final smsGateway = _ViewerFakeSmsGateway()
      ..buffered.addAll([
        RawIncomingRahbarSms(
          senderPhone: '+923001112233',
          body: 'RHB|HIST|09:10 Ali Town;11:30 Samanabad|S:LOW',
          receivedAtUtc: DateTime.utc(2026, 12, 10, 9, 30),
        ),
        RawIncomingRahbarSms(
          senderPhone: '03001112233',
          body:
              'RHB|SOS|31.46970,74.27280|Near Bhobtian Chowk|D:LUMS|S:DROP|14:32',
          receivedAtUtc: DateTime.utc(2026, 12, 10, 9, 32),
        ),
      ]);
    final cache = InMemoryOfflineSmsRecipientCache(
      const OfflineSmsRecipientsSnapshot(
        watchedWardPhones: {'ward-1': '+923001112233'},
      ),
    );
    final fakeRepo = _ViewerFakeGuardianRepository(
      WardLiveSummary(
        targetUserId: 'ward-1',
        targetDisplayName: 'Hira Ali',
        rahbarAccountNumber: 'RHB-HIRA22',
        sharingStatus: WardSharingStatus.noActiveTrip,
        isSosActive: false,
        liveShareEnabled: true,
        serverTimeUtc: DateTime.utc(2026, 12, 10, 9, 30),
      ),
      summaryError: Exception('Offline'),
    );

    WardLiveSummary? latestMapSummary;
    addTearDown(smsGateway.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          guardianRepositoryProvider.overrideWithValue(fakeRepo),
          offlineSmsGatewayProvider.overrideWithValue(smsGateway),
          offlineSmsRecipientCacheProvider.overrideWithValue(cache),
        ],
        child: MaterialApp(
          home: GuardianLiveViewerScreen(
            wardUserId: 'ward-1',
            wardName: 'Hira Ali',
            relationship: 'Sister',
            mapBuilder: (context, live) {
              latestMapSummary = live;
              return Container(
                key: const ValueKey('stub_map_area'),
                alignment: Alignment.center,
                child: Text(
                  'LOC:${live?.currentLocation?.placeLabel ?? "none"}|PTS:${live?.activeTrip?.routeCoordinates.length ?? 0}',
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Offline SMS Mode — Location updating every 2–3 min'),
      findsOneWidget,
    );
    expect(find.textContaining('(14:32)'), findsOneWidget);
    expect(
      find.text('Signal Dropping — Last Known Location (DROP)'),
      findsOneWidget,
    );
    expect(find.text('Near Bhobtian Chowk'), findsOneWidget);
    expect(find.text('LUMS'), findsOneWidget);
    expect(find.text('Day Stops (via SMS)'), findsOneWidget);
    expect(find.text('09:10 Ali Town'), findsOneWidget);
    expect(find.text('11:30 Samanabad'), findsOneWidget);
    expect(latestMapSummary?.currentLocation?.latitude, closeTo(31.4697, 0.0001));

    // Stream a second RHB|SOS update -> marker, trail polyline count, area & time update live.
    smsGateway.emitIncoming(
      RawIncomingRahbarSms(
        senderPhone: '+923001112233',
        body:
            'RHB|SOS|31.46970,74.27280;31.47800,74.31000|Near Thokar Niaz Baig|D:LUMS|S:LOW|14:35',
        receivedAtUtc: DateTime.utc(2026, 12, 10, 9, 35),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.textContaining('(14:35)'), findsOneWidget);
    expect(find.text('Weak Cellular Signal (LOW)'), findsAtLeastNWidgets(1));
    expect(find.text('Near Thokar Niaz Baig'), findsOneWidget);
    expect(latestMapSummary?.currentLocation?.latitude, closeTo(31.4780, 0.0001));
    expect(latestMapSummary?.activeTrip?.routeCoordinates.length, 2);
  });
}
