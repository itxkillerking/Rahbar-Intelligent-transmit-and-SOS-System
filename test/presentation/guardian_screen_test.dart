import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/guardian_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/data/services/guardian_local_cache.dart';
import 'package:rahbar/domain/models/guardian.dart';
import 'package:rahbar/domain/repositories/guardian_repository.dart';
import 'package:rahbar/presentation/guardians/guardian_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _WidgetFakeGuardianRepository implements GuardianRepository {
  String? lastRespondLinkId;
  String? lastRespondAction;
  String? lastLookupQueryType;
  String? lastLookupQueryValue;

  final List<GuardianLinkItem> myGuardians = <GuardianLinkItem>[
    GuardianLinkItem(
      id: 'g-1',
      requesterUserId: 'u-me',
      guardianUserId: 'u-dad',
      counterpartUserId: 'u-dad',
      counterpartName: 'Tariq Mahmood',
      counterpartAccountNumber: 'RHB-DAD111',
      maskedPhone: '+92***8888',
      relationship: 'Father',
      status: GuardianLinkStatus.accepted,
      isPrimary: true,
      createdAt: DateTime.utc(2026, 12, 10, 1, 0, 0),
    ),
  ];

  final List<GuardianLinkItem> incomingRequests = <GuardianLinkItem>[
    GuardianLinkItem(
      id: 'req-1',
      requesterUserId: 'u-hira',
      guardianUserId: 'u-me',
      counterpartUserId: 'u-hira',
      counterpartName: 'Hira Ali',
      counterpartAccountNumber: 'RHB-HIRA22',
      maskedPhone: '+92***3333',
      relationship: 'Sister',
      status: GuardianLinkStatus.pending,
      isPrimary: false,
      createdAt: DateTime.utc(2026, 12, 10, 1, 5, 0),
    ),
  ];

  final List<GuardianLinkItem> watchedWards = <GuardianLinkItem>[
    GuardianLinkItem(
      id: 'w-1',
      requesterUserId: 'u-sana',
      guardianUserId: 'u-me',
      counterpartUserId: 'u-sana',
      counterpartName: 'Sana Khan',
      counterpartAccountNumber: 'RHB-SANA55',
      maskedPhone: '+92***5555',
      relationship: 'Daughter',
      status: GuardianLinkStatus.accepted,
      isPrimary: false,
      createdAt: DateTime.utc(2026, 12, 10, 1, 8, 0),
    ),
  ];

  final List<NonRahbarEmergencyContact> contacts = <NonRahbarEmergencyContact>[
    NonRahbarEmergencyContact(
      id: 'ec-1',
      name: 'Uncle Kamran',
      phoneNumber: '+923009876543',
      relationship: 'Uncle',
      createdAt: DateTime.utc(2026, 12, 10, 1, 10, 0),
    ),
  ];

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    return GuardianNetworkOverview(
      myAccountNumber: 'RHB-ME0007',
      liveShareEnabled: true,
      myGuardians: List<GuardianLinkItem>.unmodifiable(myGuardians),
      incomingRequests: List<GuardianLinkItem>.unmodifiable(incomingRequests),
      watchedWards: List<GuardianLinkItem>.unmodifiable(watchedWards),
      emergencyContacts: List<NonRahbarEmergencyContact>.unmodifiable(contacts),
    );
  }

  @override
  Future<GuardianLookupPreview> lookupUser({
    required String queryType,
    required String queryValue,
  }) async {
    lastLookupQueryType = queryType;
    lastLookupQueryValue = queryValue;
    return const GuardianLookupPreview(
      targetUserId: 'u-mom',
      displayName: 'Nadia Tariq',
      rahbarAccountNumber: 'RHB-MOM999',
      maskedPhone: '+92***4411',
      hasVerifiedProfile: true,
    );
  }

  @override
  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) async {
    final created = GuardianLinkItem(
      id: 'g-2',
      requesterUserId: 'u-me',
      guardianUserId: targetUserId,
      counterpartUserId: targetUserId,
      counterpartName: 'Nadia Tariq',
      counterpartAccountNumber: 'RHB-MOM999',
      maskedPhone: '+92***4411',
      relationship: relationship,
      status: GuardianLinkStatus.pending,
      isPrimary: isPrimary,
      createdAt: DateTime.utc(2026, 12, 10, 2, 0, 0),
    );
    myGuardians.add(created);
    return created;
  }

  @override
  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) async {
    lastRespondLinkId = linkId;
    lastRespondAction = action;
    final idx = incomingRequests.indexWhere((r) => r.id == linkId);
    final req = incomingRequests.removeAt(idx);
    final accepted = GuardianLinkItem(
      id: req.id,
      requesterUserId: req.requesterUserId,
      guardianUserId: req.guardianUserId,
      counterpartUserId: req.counterpartUserId,
      counterpartName: req.counterpartName,
      counterpartAccountNumber: req.counterpartAccountNumber,
      maskedPhone: req.maskedPhone,
      relationship: req.relationship,
      wardRelationshipLabel: wardRelationshipLabel ?? req.wardRelationshipLabel,
      counterpartProfile: req.counterpartProfile,
      status: GuardianLinkStatus.accepted,
      isPrimary: req.isPrimary,
      createdAt: req.createdAt,
      respondedAt: DateTime.utc(2026, 12, 10, 2, 5, 0),
    );
    watchedWards.add(accepted);
    return accepted;
  }

  @override
  Future<GuardianLinkItem> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  }) async {
    final idx = watchedWards.indexWhere((w) => w.id == linkId);
    final w = watchedWards[idx];
    final updated = GuardianLinkItem(
      id: w.id,
      requesterUserId: w.requesterUserId,
      guardianUserId: w.guardianUserId,
      counterpartUserId: w.counterpartUserId,
      counterpartName: w.counterpartName,
      counterpartAccountNumber: w.counterpartAccountNumber,
      maskedPhone: w.maskedPhone,
      relationship: w.relationship,
      wardRelationshipLabel: wardRelationshipLabel,
      counterpartProfile: w.counterpartProfile,
      status: w.status,
      isPrimary: w.isPrimary,
      createdAt: w.createdAt,
      respondedAt: w.respondedAt,
    );
    watchedWards[idx] = updated;
    return updated;
  }

  @override
  Future<void> revokeLink(String linkId) async {
    myGuardians.removeWhere((g) => g.id == linkId);
  }

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    final c = NonRahbarEmergencyContact(
      id: 'ec-2',
      name: name,
      phoneNumber: phoneNumber,
      relationship: relationship,
      createdAt: DateTime.utc(2026, 12, 10, 2, 6, 0),
    );
    contacts.add(c);
    return c;
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {
    contacts.removeWhere((c) => c.id == contactId);
  }

  @override
  Future<bool> updateLiveShare(bool enabled) async => enabled;

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) async {
    return WardLiveSummary(
      targetUserId: wardId,
      targetDisplayName: 'Sana Khan',
      rahbarAccountNumber: 'RHB-SANA55',
      sharingStatus: WardSharingStatus.noActiveTrip,
      isSosActive: false,
      liveShareEnabled: true,
      serverTimeUtc: DateTime.utc(2026, 12, 10, 2, 10, 0),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'GuardianScreen renders network, supports Accept & 2-step lookup preview, and switches to People I Protect',
    (WidgetTester tester) async {
      final fakeRepo = _WidgetFakeGuardianRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            guardianRepositoryProvider.overrideWithValue(fakeRepo),
          ],
          child: const MaterialApp(
            home: GuardianScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Account ID, guardians, incoming request, and non-RAHBAR contacts render
      expect(find.text('RHB-ME0007'), findsOneWidget);
      expect(find.text('Tariq Mahmood'), findsOneWidget);
      expect(find.text('Hira Ali'), findsOneWidget);
      expect(find.text('Uncle Kamran'), findsOneWidget);

      // 2. Accept incoming request opens "Save as" sheet -> confirm & dismiss OK dialog
      await tester.ensureVisible(find.text('Accept'));
      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm & Accept'));
      await tester.pumpAndSettle();
      expect(fakeRepo.lastRespondLinkId, 'req-1');
      expect(fakeRepo.lastRespondAction, 'accept');
      expect(find.text('Request accepted!'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      // 3. 2-step Add RAHBAR Guardian lookup preview precedes Send Request
      await tester.ensureVisible(find.text('Add Guardian'));
      await tester.tap(find.text('Add Guardian'));
      await tester.pumpAndSettle();

      expect(find.text('Send Request'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'RHB-MOM999');
      await tester.tap(find.text('Search & Verify'));
      await tester.pumpAndSettle();

      expect(fakeRepo.lastLookupQueryType, 'account_number');
      expect(fakeRepo.lastLookupQueryValue, 'RHB-MOM999');
      expect(find.text('Nadia Tariq'), findsOneWidget);
      expect(find.text('RHB-MOM999 • +92***4411'), findsOneWidget);
      expect(find.text('Send Request'), findsOneWidget);

      // Close modal via barrier/back
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 4. Switch to People I Protect tab -> shows watched wards & View Live Map
      await tester.ensureVisible(find.text('People I Protect'));
      await tester.tap(find.text('People I Protect'));
      await tester.pumpAndSettle();

      expect(find.text('Sana Khan'), findsOneWidget);
      expect(find.text('View Live Map'), findsWidgets);
    },
  );

  testWidgets(
    'Offline GuardianScreen shows clean offline notice, cached Account ID, and supports offline Non-RAHBAR add & local- delete without DELETE API call',
    (WidgetTester tester) async {
      final offlineRepo = _OfflineFailingGuardianRepository();
      final cache = InMemoryGuardianLocalCache(activeScope: 'user_a');
      await cache.save(
        const GuardianCachedSnapshot(
          overview: GuardianNetworkOverview(
            myAccountNumber: 'RHB-CACHED1',
            liveShareEnabled: true,
          ),
        ),
        scope: 'user_a',
      );
      await cache.save(
        const GuardianCachedSnapshot(
          overview: GuardianNetworkOverview(
            myAccountNumber: 'RHB-OTHER2',
            liveShareEnabled: true,
          ),
        ),
        scope: 'user_b',
      );

      final container = ProviderContainer(
        overrides: [
          guardianRepositoryProvider.overrideWithValue(offlineRepo),
          guardianLocalCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: GuardianScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Shows scoped cached Account ID for user_a (never user_b's ID) and clean offline notice
      expect(find.text('RHB-CACHED1'), findsOneWidget);
      expect(find.text('RHB-OTHER2'), findsNothing);
      expect(
        find.text('Offline — showing cached safety network & SMS contacts.'),
        findsOneWidget,
      );

      // Add a Non-RAHBAR contact offline
      final controller = container.read(guardianControllerProvider.notifier);
      final added = await controller.addEmergencyContact(
        name: 'Offline Aunt',
        phoneNumber: '03001234567',
        relationship: 'Aunt',
      );
      expect(added, isTrue);
      await tester.pump();

      final contactsAfterAdd =
          container.read(guardianControllerProvider).emergencyContacts;
      expect(contactsAfterAdd, hasLength(1));
      expect(contactsAfterAdd.first.id, startsWith('local-'));
      expect(find.text('Offline Aunt'), findsOneWidget);

      // Delete unsynced local- contact -> removes locally without calling backend DELETE
      final deleted = await controller.deleteEmergencyContact(
        contactsAfterAdd.first.id,
      );
      expect(deleted, isTrue);
      await tester.pump();

      expect(offlineRepo.deleteCalls, 0);
      expect(
        container.read(guardianControllerProvider).emergencyContacts,
        isEmpty,
      );
    },
  );
}

class _OfflineFailingGuardianRepository extends _WidgetFakeGuardianRepository {
  int deleteCalls = 0;

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    throw const SocketException('Failed host lookup');
  }

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    throw const SocketException('Failed host lookup');
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {
    deleteCalls += 1;
    throw const SocketException('Failed host lookup');
  }
}
