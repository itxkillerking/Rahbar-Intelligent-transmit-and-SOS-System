import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/guardian_controller.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/domain/models/guardian.dart';
import 'package:rahbar/domain/repositories/guardian_repository.dart';

class _FakeGuardianRepository implements GuardianRepository {
  bool liveShareEnabled = true;
  bool failNextLiveShareUpdate = false;
  bool failNextLookup = false;

  final List<GuardianLinkItem> myGuardians = <GuardianLinkItem>[];
  final List<GuardianLinkItem> incomingRequests = <GuardianLinkItem>[
    GuardianLinkItem(
      id: 'req-1',
      requesterUserId: 'u-ward-1',
      guardianUserId: 'u-me',
      counterpartUserId: 'u-ward-1',
      counterpartName: 'Hira Ali',
      counterpartAccountNumber: 'RHB-WARD22',
      maskedPhone: '+92***3333',
      relationship: 'Sister',
      status: GuardianLinkStatus.pending,
      isPrimary: false,
      createdAt: DateTime.utc(2026, 12, 10, 1, 0, 0),
    ),
  ];
  final List<GuardianLinkItem> watchedWards = <GuardianLinkItem>[];
  final List<NonRahbarEmergencyContact> contacts = <NonRahbarEmergencyContact>[];

  WardLiveSummary nextSummary = WardLiveSummary(
    targetUserId: 'u-ward-1',
    targetDisplayName: 'Hira Ali',
    rahbarAccountNumber: 'RHB-WARD22',
    sharingStatus: WardSharingStatus.active,
    isSosActive: false,
    liveShareEnabled: true,
    serverTimeUtc: DateTime.utc(2026, 12, 10, 1, 10, 0),
    currentLocation: WardCurrentLocation(
      latitude: 31.5818,
      longitude: 74.3510,
      recordedAtUtc: DateTime.utc(2026, 12, 10, 1, 9, 55),
      placeLabel: 'Near Sultanpura Station, Lahore',
    ),
  );

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    return GuardianNetworkOverview(
      myAccountNumber: 'RHB-ME0001',
      liveShareEnabled: liveShareEnabled,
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
    if (failNextLookup) {
      failNextLookup = false;
      throw Exception('User not found');
    }
    return const GuardianLookupPreview(
      targetUserId: 'u-grd-1',
      displayName: 'Tariq Mahmood',
      rahbarAccountNumber: 'RHB-GRD222',
      maskedPhone: '+92***8888',
      hasVerifiedProfile: true,
    );
  }

  @override
  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) async {
    final link = GuardianLinkItem(
      id: 'link-${myGuardians.length + 1}',
      requesterUserId: 'u-me',
      guardianUserId: targetUserId,
      counterpartUserId: targetUserId,
      counterpartName: 'Tariq Mahmood',
      counterpartAccountNumber: 'RHB-GRD222',
      maskedPhone: '+92***8888',
      relationship: relationship,
      status: GuardianLinkStatus.pending,
      isPrimary: isPrimary,
      createdAt: DateTime.utc(2026, 12, 10, 1, 5, 0),
    );
    myGuardians.add(link);
    return link;
  }

  @override
  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) async {
    final idx = incomingRequests.indexWhere((r) => r.id == linkId);
    final req = incomingRequests.removeAt(idx);
    final updated = GuardianLinkItem(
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
      status: action == 'accept'
          ? GuardianLinkStatus.accepted
          : GuardianLinkStatus.rejected,
      isPrimary: req.isPrimary,
      createdAt: req.createdAt,
      respondedAt: DateTime.utc(2026, 12, 10, 1, 6, 0),
    );
    if (action == 'accept') {
      watchedWards.add(updated);
    }
    return updated;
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
    watchedWards.removeWhere((w) => w.id == linkId);
  }

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    final created = NonRahbarEmergencyContact(
      id: 'ec-${contacts.length + 1}',
      name: name,
      phoneNumber: phoneNumber,
      relationship: relationship,
      createdAt: DateTime.utc(2026, 12, 10, 1, 8, 0),
    );
    contacts.add(created);
    return created;
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {
    contacts.removeWhere((c) => c.id == contactId);
  }

  @override
  Future<bool> updateLiveShare(bool enabled) async {
    if (failNextLiveShareUpdate) {
      failNextLiveShareUpdate = false;
      throw Exception('Network unavailable');
    }
    liveShareEnabled = enabled;
    return liveShareEnabled;
  }

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) async {
    return nextSummary;
  }
}

void main() {
  test('GuardianController manages lookup, invite/accept/revoke, contacts, live share rollback, and ward summary', () async {
    final fakeRepo = _FakeGuardianRepository();
    final container = ProviderContainer(
      overrides: [
        guardianRepositoryProvider.overrideWithValue(fakeRepo),
        guardianControllerProvider.overrideWith(
          (ref) => GuardianController(ref, autoLoad: false),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(guardianControllerProvider.notifier);
    await notifier.loadOverview();
    expect(container.read(guardianControllerProvider).myAccountNumber, 'RHB-ME0001');
    expect(container.read(guardianControllerProvider).incomingRequests.length, 1);

    // 1. Lookup preview + send guardian request
    final preview = await notifier.lookupCandidate(
      queryType: 'account_number',
      queryValue: 'RHB-GRD222',
    );
    expect(preview?.displayName, 'Tariq Mahmood');
    expect(
      container.read(guardianControllerProvider).lookupPreview?.maskedPhone,
      '+92***8888',
    );

    final invited = await notifier.sendGuardianRequest(
      targetUserId: preview!.targetUserId,
      relationship: 'Father',
      isPrimary: true,
    );
    expect(invited, isTrue);
    expect(container.read(guardianControllerProvider).lookupPreview, isNull);
    expect(container.read(guardianControllerProvider).myGuardians.length, 1);

    // 2. Accept incoming request -> moves to watchedWards
    expect(
      await notifier.respondToRequest(linkId: 'req-1', action: 'accept'),
      isTrue,
    );
    expect(container.read(guardianControllerProvider).incomingRequests, isEmpty);
    expect(container.read(guardianControllerProvider).watchedWards.length, 1);

    // 3. Load ward live summary
    final summary = await notifier.loadWardLiveSummary('u-ward-1');
    expect(summary?.currentLocation?.placeLabel, 'Near Sultanpura Station, Lahore');
    expect(
      container.read(guardianControllerProvider).selectedWardSummary?.targetDisplayName,
      'Hira Ali',
    );

    // 4. Revoke guardian link
    expect(await notifier.revokeLink('link-1'), isTrue);
    expect(container.read(guardianControllerProvider).myGuardians, isEmpty);

    // 5. Non-RAHBAR emergency contact add & delete
    expect(
      await notifier.addEmergencyContact(
        name: 'Uncle Kamran',
        phoneNumber: '+923009876543',
        relationship: 'Uncle',
      ),
      isTrue,
    );
    final contactId =
        container.read(guardianControllerProvider).emergencyContacts.single.id;
    expect(await notifier.deleteEmergencyContact(contactId), isTrue);
    expect(container.read(guardianControllerProvider).emergencyContacts, isEmpty);

    // 6. Live share toggle succeeds, and rolls back cleanly on error
    expect(await notifier.toggleLiveShare(false), isTrue);
    expect(container.read(guardianControllerProvider).liveShareEnabled, isFalse);

    fakeRepo.failNextLiveShareUpdate = true;
    expect(await notifier.toggleLiveShare(true), isFalse);
    expect(container.read(guardianControllerProvider).liveShareEnabled, isFalse);
    expect(container.read(guardianControllerProvider).error, contains('Network unavailable'));
  });
}
