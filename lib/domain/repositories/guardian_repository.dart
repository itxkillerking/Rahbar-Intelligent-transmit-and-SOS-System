import '../models/guardian.dart';

abstract class GuardianRepository {
  Future<GuardianNetworkOverview> fetchOverview();

  Future<GuardianLookupPreview> lookupUser({
    required String queryType,
    required String queryValue,
  });

  Future<GuardianLinkItem> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  });

  Future<GuardianLinkItem> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  });

  Future<GuardianLinkItem> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  });

  Future<void> revokeLink(String linkId);

  Future<NonRahbarEmergencyContact> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  });

  Future<void> deleteEmergencyContact(String contactId);

  Future<bool> updateLiveShare(bool enabled);

  Future<WardLiveSummary> fetchWardLiveSummary(String wardId);
}
