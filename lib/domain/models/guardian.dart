import 'routing_models.dart';

enum GuardianLinkStatus {
  pending('pending'),
  accepted('accepted'),
  rejected('rejected'),
  revoked('revoked');

  final String apiValue;
  const GuardianLinkStatus(this.apiValue);

  static GuardianLinkStatus fromApi(String? raw) {
    for (final val in GuardianLinkStatus.values) {
      if (val.apiValue == raw) return val;
    }
    return GuardianLinkStatus.pending;
  }
}

enum WardSharingStatus {
  active('active'),
  sosOverride('sos_override'),
  pausedByUser('paused_by_user'),
  noActiveTrip('no_active_trip');

  final String apiValue;
  const WardSharingStatus(this.apiValue);

  static WardSharingStatus fromApi(String? raw) {
    for (final val in WardSharingStatus.values) {
      if (val.apiValue == raw) return val;
    }
    return WardSharingStatus.noActiveTrip;
  }
}

/// Legacy lightweight card representation retained so existing UI screens keep
/// compiling cleanly until Task 2 UI upgrades land.
class Guardian {
  final String id;
  final String name;
  final String relationship;
  final String phoneNumber;
  final bool isPrimary;
  final bool isVerified;

  const Guardian({
    required this.id,
    required this.name,
    required this.relationship,
    required this.phoneNumber,
    this.isPrimary = false,
    this.isVerified = false,
  });

  Guardian copyWith({
    String? id,
    String? name,
    String? relationship,
    String? phoneNumber,
    bool? isPrimary,
    bool? isVerified,
  }) {
    return Guardian(
      id: id ?? this.id,
      name: name ?? this.name,
      relationship: relationship ?? this.relationship,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      isPrimary: isPrimary ?? this.isPrimary,
      isVerified: isVerified ?? this.isVerified,
    );
  }
}

class GuardianLookupPreview {
  final String targetUserId;
  final String displayName;
  final String rahbarAccountNumber;
  final String maskedPhone;
  final bool hasVerifiedProfile;

  const GuardianLookupPreview({
    required this.targetUserId,
    required this.displayName,
    required this.rahbarAccountNumber,
    required this.maskedPhone,
    required this.hasVerifiedProfile,
  });

  factory GuardianLookupPreview.fromJson(Map<String, dynamic> json) {
    return GuardianLookupPreview(
      targetUserId: (json['target_user_id'] ?? '').toString(),
      displayName: (json['display_name'] ?? 'RAHBAR User').toString(),
      rahbarAccountNumber: (json['rahbar_account_number'] ?? '').toString(),
      maskedPhone: (json['masked_phone'] ?? '***').toString(),
      hasVerifiedProfile: json['has_verified_profile'] == true,
    );
  }
}

class CounterpartProfileSummary {
  final String? fullName;
  final String rahbarAccountNumber;
  final String? phoneNumber;
  final String? city;
  final String? province;
  final String? bloodGroup;

  const CounterpartProfileSummary({
    this.fullName,
    required this.rahbarAccountNumber,
    this.phoneNumber,
    this.city,
    this.province,
    this.bloodGroup,
  });

  factory CounterpartProfileSummary.fromJson(Map<String, dynamic> json) {
    return CounterpartProfileSummary(
      fullName: json['full_name']?.toString(),
      rahbarAccountNumber: (json['rahbar_account_number'] ?? '').toString(),
      phoneNumber: json['phone_number']?.toString(),
      city: json['city']?.toString(),
      province: json['province']?.toString(),
      bloodGroup: json['blood_group']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (fullName != null) 'full_name': fullName,
      'rahbar_account_number': rahbarAccountNumber,
      if (phoneNumber != null) 'phone_number': phoneNumber,
      if (city != null) 'city': city,
      if (province != null) 'province': province,
      if (bloodGroup != null) 'blood_group': bloodGroup,
    };
  }
}

class GuardianLinkItem {
  final String id;
  final String requesterUserId;
  final String guardianUserId;
  final String counterpartUserId;
  final String counterpartName;
  final String counterpartAccountNumber;
  final String maskedPhone;
  final String? smsPhoneNumber;
  final String relationship;
  final String? wardRelationshipLabel;
  final CounterpartProfileSummary? counterpartProfile;
  final GuardianLinkStatus status;
  final bool isPrimary;
  final DateTime createdAt;
  final DateTime? respondedAt;

  const GuardianLinkItem({
    required this.id,
    required this.requesterUserId,
    required this.guardianUserId,
    required this.counterpartUserId,
    required this.counterpartName,
    required this.counterpartAccountNumber,
    required this.maskedPhone,
    this.smsPhoneNumber,
    required this.relationship,
    this.wardRelationshipLabel,
    this.counterpartProfile,
    required this.status,
    required this.isPrimary,
    required this.createdAt,
    this.respondedAt,
  });

  bool get isAccepted => status == GuardianLinkStatus.accepted;
  bool get isPending => status == GuardianLinkStatus.pending;

  /// Label chosen by the guardian for a protected ward (never reuses the
  /// ward's outgoing label such as "Mother" for the guardian).
  String get guardianViewLabel {
    final custom = wardRelationshipLabel?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return 'Protected Member';
  }

  Guardian toLegacyGuardian() {
    return Guardian(
      id: id,
      name: counterpartName,
      relationship: relationship,
      phoneNumber: maskedPhone,
      isPrimary: isPrimary,
      isVerified: isAccepted,
    );
  }

  factory GuardianLinkItem.fromJson(Map<String, dynamic> json) {
    final rawProfile = json['counterpart_profile'];
    return GuardianLinkItem(
      id: (json['id'] ?? '').toString(),
      requesterUserId: (json['requester_user_id'] ?? '').toString(),
      guardianUserId: (json['guardian_user_id'] ?? '').toString(),
      counterpartUserId: (json['counterpart_user_id'] ?? '').toString(),
      counterpartName:
          (json['counterpart_display_name'] ?? 'RAHBAR User').toString(),
      counterpartAccountNumber:
          (json['counterpart_rahbar_account_number'] ?? '').toString(),
      maskedPhone: (json['counterpart_masked_phone'] ?? '***').toString(),
      smsPhoneNumber: json['sms_phone_number']?.toString(),
      relationship: (json['relationship'] ?? '').toString(),
      wardRelationshipLabel: json['ward_relationship_label']?.toString(),
      counterpartProfile: rawProfile is Map<String, dynamic>
          ? CounterpartProfileSummary.fromJson(rawProfile)
          : null,
      status: GuardianLinkStatus.fromApi(json['status']?.toString()),
      isPrimary: json['is_primary'] == true,
      createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
      respondedAt: json['responded_at'] != null
          ? DateTime.parse(json['responded_at'] as String).toUtc()
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'requester_user_id': requesterUserId,
      'guardian_user_id': guardianUserId,
      'counterpart_user_id': counterpartUserId,
      'counterpart_display_name': counterpartName,
      'counterpart_rahbar_account_number': counterpartAccountNumber,
      'counterpart_masked_phone': maskedPhone,
      if (smsPhoneNumber != null) 'sms_phone_number': smsPhoneNumber,
      'relationship': relationship,
      if (wardRelationshipLabel != null)
        'ward_relationship_label': wardRelationshipLabel,
      if (counterpartProfile != null)
        'counterpart_profile': counterpartProfile!.toJson(),
      'status': status.apiValue,
      'is_primary': isPrimary,
      'created_at': createdAt.toUtc().toIso8601String(),
      if (respondedAt != null)
        'responded_at': respondedAt!.toUtc().toIso8601String(),
    };
  }
}

class NonRahbarEmergencyContact {
  final String id;
  final String name;
  final String phoneNumber;
  final String relationship;
  final DateTime createdAt;

  const NonRahbarEmergencyContact({
    required this.id,
    required this.name,
    required this.phoneNumber,
    required this.relationship,
    required this.createdAt,
  });

  factory NonRahbarEmergencyContact.fromJson(Map<String, dynamic> json) {
    return NonRahbarEmergencyContact(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      phoneNumber: (json['phone_number'] ?? '').toString(),
      relationship: (json['relationship'] ?? '').toString(),
      createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'phone_number': phoneNumber,
      'relationship': relationship,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}

class GuardianNetworkOverview {
  final String myAccountNumber;
  final bool liveShareEnabled;
  final List<GuardianLinkItem> myGuardians;
  final List<GuardianLinkItem> incomingRequests;
  final List<GuardianLinkItem> watchedWards;
  final List<NonRahbarEmergencyContact> emergencyContacts;

  const GuardianNetworkOverview({
    required this.myAccountNumber,
    required this.liveShareEnabled,
    this.myGuardians = const [],
    this.incomingRequests = const [],
    this.watchedWards = const [],
    this.emergencyContacts = const [],
  });

  GuardianNetworkOverview copyWith({
    String? myAccountNumber,
    bool? liveShareEnabled,
    List<GuardianLinkItem>? myGuardians,
    List<GuardianLinkItem>? incomingRequests,
    List<GuardianLinkItem>? watchedWards,
    List<NonRahbarEmergencyContact>? emergencyContacts,
  }) {
    return GuardianNetworkOverview(
      myAccountNumber: myAccountNumber ?? this.myAccountNumber,
      liveShareEnabled: liveShareEnabled ?? this.liveShareEnabled,
      myGuardians: myGuardians ?? this.myGuardians,
      incomingRequests: incomingRequests ?? this.incomingRequests,
      watchedWards: watchedWards ?? this.watchedWards,
      emergencyContacts: emergencyContacts ?? this.emergencyContacts,
    );
  }

  factory GuardianNetworkOverview.fromJson(Map<String, dynamic> json) {
    List<GuardianLinkItem> parseLinks(dynamic raw) {
      if (raw is! List) return const <GuardianLinkItem>[];
      return raw
          .whereType<Map<String, dynamic>>()
          .map(GuardianLinkItem.fromJson)
          .toList(growable: false);
    }

    final rawContacts = json['emergency_contacts'];
    final contacts = (rawContacts is List)
        ? rawContacts
            .whereType<Map<String, dynamic>>()
            .map(NonRahbarEmergencyContact.fromJson)
            .toList(growable: false)
        : const <NonRahbarEmergencyContact>[];

    return GuardianNetworkOverview(
      myAccountNumber: (json['rahbar_account_number'] ?? '').toString(),
      liveShareEnabled: json['live_share_enabled'] != false,
      myGuardians: parseLinks(json['my_guardians']),
      incomingRequests: parseLinks(json['incoming_requests']),
      watchedWards: parseLinks(json['watched_wards']),
      emergencyContacts: contacts,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'rahbar_account_number': myAccountNumber,
      'live_share_enabled': liveShareEnabled,
      'my_guardians': myGuardians.map((g) => g.toJson()).toList(growable: false),
      'incoming_requests':
          incomingRequests.map((g) => g.toJson()).toList(growable: false),
      'watched_wards':
          watchedWards.map((g) => g.toJson()).toList(growable: false),
      'emergency_contacts':
          emergencyContacts.map((c) => c.toJson()).toList(growable: false),
    };
  }
}

class WardCurrentLocation {
  final double latitude;
  final double longitude;
  final double? accuracyMeters;
  final double? speedMps;
  final double? headingDeg;
  final DateTime recordedAtUtc;
  final String? placeLabel;

  const WardCurrentLocation({
    required this.latitude,
    required this.longitude,
    this.accuracyMeters,
    this.speedMps,
    this.headingDeg,
    required this.recordedAtUtc,
    this.placeLabel,
  });

  factory WardCurrentLocation.fromJson(Map<String, dynamic> json) {
    return WardCurrentLocation(
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      accuracyMeters: (json['accuracy_meters'] as num?)?.toDouble(),
      speedMps: (json['speed_mps'] as num?)?.toDouble(),
      headingDeg: (json['heading_deg'] as num?)?.toDouble(),
      recordedAtUtc:
          DateTime.parse(json['recorded_at_utc'] as String).toUtc(),
      placeLabel: json['place_label']?.toString(),
    );
  }
}

class WardActiveTrip {
  final String tripId;
  final String status;
  final DateTime startedAtUtc;
  final String? destinationLabel;
  final double? destinationLat;
  final double? destinationLng;
  final int routeVersion;
  final String? routePolyline;
  final double? etaSeconds;
  final double? remainingDistanceMeters;
  final double? totalDistanceMeters;

  const WardActiveTrip({
    required this.tripId,
    required this.status,
    required this.startedAtUtc,
    this.destinationLabel,
    this.destinationLat,
    this.destinationLng,
    this.routeVersion = 0,
    this.routePolyline,
    this.etaSeconds,
    this.remainingDistanceMeters,
    this.totalDistanceMeters,
  });

  List<LatLngPoint> get routeCoordinates {
    final raw = routePolyline;
    if (raw == null || raw.isEmpty) return const <LatLngPoint>[];
    return CalculatedRouteResult.decodeGeometryCoordinates(raw);
  }

  factory WardActiveTrip.fromJson(Map<String, dynamic> json) {
    return WardActiveTrip(
      tripId: (json['trip_id'] ?? '').toString(),
      status: (json['status'] ?? 'active').toString(),
      startedAtUtc:
          DateTime.parse(json['started_at_utc'] as String).toUtc(),
      destinationLabel: json['destination_label']?.toString(),
      destinationLat: (json['destination_lat'] as num?)?.toDouble(),
      destinationLng: (json['destination_lng'] as num?)?.toDouble(),
      routeVersion: (json['route_version'] as num?)?.toInt() ?? 0,
      routePolyline: json['route_polyline']?.toString(),
      etaSeconds: (json['eta_seconds'] as num?)?.toDouble(),
      remainingDistanceMeters:
          (json['remaining_distance_meters'] as num?)?.toDouble(),
      totalDistanceMeters:
          (json['total_distance_meters'] as num?)?.toDouble(),
    );
  }
}

class WardTripEvent {
  final String eventId;
  final String eventType;
  final DateTime occurredAtUtc;
  final String? placeLabel;
  final String labelSource;
  final String? oldValue;
  final String? newValue;

  const WardTripEvent({
    required this.eventId,
    required this.eventType,
    required this.occurredAtUtc,
    this.placeLabel,
    required this.labelSource,
    this.oldValue,
    this.newValue,
  });

  factory WardTripEvent.fromJson(Map<String, dynamic> json) {
    return WardTripEvent(
      eventId: (json['event_id'] ?? '').toString(),
      eventType: (json['event_type'] ?? '').toString(),
      occurredAtUtc:
          DateTime.parse(json['occurred_at_utc'] as String).toUtc(),
      placeLabel: json['place_label']?.toString(),
      labelSource: (json['label_source'] ?? 'unresolved').toString(),
      oldValue: json['old_value']?.toString(),
      newValue: json['new_value']?.toString(),
    );
  }
}

class WardRecordsSummary {
  final int stopCount;
  final int deviationCount;
  final int gpsLossCount;
  final String? lastEventSummary;
  final List<WardTripEvent> events;

  const WardRecordsSummary({
    this.stopCount = 0,
    this.deviationCount = 0,
    this.gpsLossCount = 0,
    this.lastEventSummary,
    this.events = const [],
  });

  factory WardRecordsSummary.fromJson(Map<String, dynamic> json) {
    final rawEvents = json['events'];
    final events = (rawEvents is List)
        ? rawEvents
            .whereType<Map<String, dynamic>>()
            .map(WardTripEvent.fromJson)
            .toList(growable: false)
        : const <WardTripEvent>[];
    return WardRecordsSummary(
      stopCount: (json['stop_count'] as num?)?.toInt() ?? 0,
      deviationCount: (json['deviation_count'] as num?)?.toInt() ?? 0,
      gpsLossCount: (json['gps_loss_count'] as num?)?.toInt() ?? 0,
      lastEventSummary: json['last_event_summary']?.toString(),
      events: events,
    );
  }
}

class WardLiveSummary {
  final String targetUserId;
  final String targetDisplayName;
  final String rahbarAccountNumber;
  final String? wardRelationshipLabel;
  final WardSharingStatus sharingStatus;
  final bool isSosActive;
  final bool liveShareEnabled;
  final DateTime serverTimeUtc;
  final WardCurrentLocation? currentLocation;
  final WardActiveTrip? activeTrip;
  final WardRecordsSummary recordsSummary;

  const WardLiveSummary({
    required this.targetUserId,
    required this.targetDisplayName,
    required this.rahbarAccountNumber,
    this.wardRelationshipLabel,
    required this.sharingStatus,
    required this.isSosActive,
    required this.liveShareEnabled,
    required this.serverTimeUtc,
    this.currentLocation,
    this.activeTrip,
    this.recordsSummary = const WardRecordsSummary(),
  });

  factory WardLiveSummary.fromJson(Map<String, dynamic> json) {
    final rawLocation = json['current_location'];
    final rawTrip = json['active_trip'];
    final rawRecords = json['records_summary'];
    return WardLiveSummary(
      targetUserId: (json['target_user_id'] ?? '').toString(),
      targetDisplayName:
          (json['target_display_name'] ?? 'RAHBAR User').toString(),
      rahbarAccountNumber: (json['rahbar_account_number'] ?? '').toString(),
      wardRelationshipLabel: json['ward_relationship_label']?.toString(),
      sharingStatus:
          WardSharingStatus.fromApi(json['sharing_status']?.toString()),
      isSosActive: json['is_sos_active'] == true,
      liveShareEnabled: json['live_share_enabled'] != false,
      serverTimeUtc:
          DateTime.parse(json['server_time_utc'] as String).toUtc(),
      currentLocation: rawLocation is Map<String, dynamic>
          ? WardCurrentLocation.fromJson(rawLocation)
          : null,
      activeTrip: rawTrip is Map<String, dynamic>
          ? WardActiveTrip.fromJson(rawTrip)
          : null,
      recordsSummary: rawRecords is Map<String, dynamic>
          ? WardRecordsSummary.fromJson(rawRecords)
          : const WardRecordsSummary(),
    );
  }
}
