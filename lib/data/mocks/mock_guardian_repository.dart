import '../../domain/models/guardian.dart';
import '../../domain/repositories/guardian_repository.dart';

/// Offline prototype fallback repository implementing the expanded contract.
class MockGuardianRepository implements GuardianRepository {
  bool _liveShareEnabled = true;
  final List<GuardianLinkItem> _myGuardians = <GuardianLinkItem>[
    GuardianLinkItem(
      id: 'g_1',
      requesterUserId: 'local_user',
      guardianUserId: 'u_sarah',
      counterpartUserId: 'u_sarah',
      counterpartName: 'Sarah Ahmed',
      counterpartAccountNumber: 'RHB-SARAH1',
      maskedPhone: '+92***4567',
      relationship: 'Sister',
      status: GuardianLinkStatus.accepted,
      isPrimary: true,
      createdAt: DateTime.utc(2026, 12, 8, 9, 0, 0),
    ),
  ];
  final List<NonRahbarEmergencyContact> _contacts = <NonRahbarEmergencyContact>[];

  @override
  Future<GuardianNetworkOverview> fetchOverview() async {
    return GuardianNetworkOverview(
      myAccountNumber: 'RHB-MOCK01',
      liveShareEnabled: _liveShareEnabled,
      myGuardians: List<GuardianLinkItem>.unmodifiable(_myGuardians),
      emergencyContacts: List<NonRahbarEmergencyContact>.unmodifiable(_contacts),
    );
  }

  @override
  Future<GuardianLookupPreview> lookupUser({
    required String queryType,
    required String queryValue,
  }) async {
    return const GuardianLookupPreview(
      targetUserId: 'u_demo',
      displayName: 'Demo Guardian',
      rahbarAccountNumber: 'RHB-DEMO22',
      maskedPhone: '+92***1122',
      hasVerifiedProfile: true,
    );
  }

  @override
  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) async {
    final item = GuardianLinkItem(
      id: 'g_${DateTime.now().millisecondsSinceEpoch}',
      requesterUserId: 'local_user',
      guardianUserId: targetUserId,
      counterpartUserId: targetUserId,
      counterpartName: 'Invited Guardian',
      counterpartAccountNumber: 'RHB-DEMO22',
      maskedPhone: '+92***1122',
      relationship: relationship,
      status: GuardianLinkStatus.pending,
      isPrimary: isPrimary,
      createdAt: DateTime.now().toUtc(),
    );
    _myGuardians.add(item);
    return item;
  }

  @override
  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) async {
    return GuardianLinkItem(
      id: linkId,
      requesterUserId: 'u_ward',
      guardianUserId: 'local_user',
      counterpartUserId: 'u_ward',
      counterpartName: 'Ward User',
      counterpartAccountNumber: 'RHB-WARD01',
      maskedPhone: '+92***9988',
      relationship: 'Sister',
      wardRelationshipLabel: wardRelationshipLabel,
      status: action == 'accept'
          ? GuardianLinkStatus.accepted
          : GuardianLinkStatus.rejected,
      isPrimary: false,
      createdAt: DateTime.now().toUtc(),
      respondedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<GuardianLinkItem> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  }) async {
    return GuardianLinkItem(
      id: linkId,
      requesterUserId: 'u_ward',
      guardianUserId: 'local_user',
      counterpartUserId: 'u_ward',
      counterpartName: 'Ward User',
      counterpartAccountNumber: 'RHB-WARD01',
      maskedPhone: '+92***9988',
      relationship: 'Sister',
      wardRelationshipLabel: wardRelationshipLabel,
      status: GuardianLinkStatus.accepted,
      isPrimary: false,
      createdAt: DateTime.now().toUtc(),
      respondedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<void> revokeLink(String linkId) async {
    _myGuardians.removeWhere((g) => g.id == linkId);
  }

  @override
  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    final contact = NonRahbarEmergencyContact(
      id: 'ec_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      phoneNumber: phoneNumber,
      relationship: relationship,
      createdAt: DateTime.now().toUtc(),
    );
    _contacts.add(contact);
    return contact;
  }

  @override
  Future<void> deleteEmergencyContact(String contactId) async {
    _contacts.removeWhere((c) => c.id == contactId);
  }

  @override
  Future<bool> updateLiveShare(bool enabled) async {
    _liveShareEnabled = enabled;
    return _liveShareEnabled;
  }

  @override
  Future<WardLiveSummary> fetchWardLiveSummary(String wardId) async {
    return WardLiveSummary(
      targetUserId: wardId,
      targetDisplayName: 'Ward User',
      rahbarAccountNumber: 'RHB-WARD01',
      sharingStatus: WardSharingStatus.noActiveTrip,
      isSosActive: false,
      liveShareEnabled: _liveShareEnabled,
      serverTimeUtc: DateTime.now().toUtc(),
    );
  }
}
