import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/domain/models/guardian.dart';

void main() {
  test('parses GuardianLookupPreview and GuardianNetworkOverview JSON cleanly', () {
    final preview = GuardianLookupPreview.fromJson(<String, dynamic>{
      'target_user_id': 'u-grd-1',
      'display_name': 'Tariq Mahmood',
      'rahbar_account_number': 'RHB-GRD222',
      'masked_phone': '+92***8888',
      'has_verified_profile': true,
    });
    expect(preview.targetUserId, 'u-grd-1');
    expect(preview.displayName, 'Tariq Mahmood');
    expect(preview.rahbarAccountNumber, 'RHB-GRD222');
    expect(preview.maskedPhone, '+92***8888');
    expect(preview.hasVerifiedProfile, isTrue);

    final overview = GuardianNetworkOverview.fromJson(<String, dynamic>{
      'rahbar_account_number': 'RHB-WARD11',
      'live_share_enabled': true,
      'my_guardians': [
        {
          'id': 'link-1',
          'requester_user_id': 'u-ward-1',
          'guardian_user_id': 'u-grd-1',
          'counterpart_user_id': 'u-grd-1',
          'counterpart_display_name': 'Tariq Mahmood',
          'counterpart_rahbar_account_number': 'RHB-GRD222',
          'counterpart_masked_phone': '+92***8888',
          'relationship': 'Father',
          'status': 'accepted',
          'is_primary': true,
          'created_at': '2026-12-10T01:00:00Z',
          'responded_at': '2026-12-10T01:05:00Z',
        },
      ],
      'incoming_requests': [
        {
          'id': 'link-2',
          'requester_user_id': 'u-sis-1',
          'guardian_user_id': 'u-ward-1',
          'counterpart_user_id': 'u-sis-1',
          'counterpart_display_name': 'Hira Ali',
          'counterpart_rahbar_account_number': 'RHB-HIRA99',
          'counterpart_masked_phone': '+92***3333',
          'relationship': 'Sister',
          'status': 'pending',
          'is_primary': false,
          'created_at': '2026-12-10T01:10:00Z',
        },
      ],
      'watched_wards': const [],
      'emergency_contacts': [
        {
          'id': 'ec-1',
          'owner_user_id': 'u-ward-1',
          'name': 'Uncle Kamran',
          'phone_number': '+923009876543',
          'relationship': 'Uncle',
          'created_at': '2026-12-10T01:15:00Z',
          'updated_at': '2026-12-10T01:15:00Z',
        },
      ],
    });

    expect(overview.myAccountNumber, 'RHB-WARD11');
    expect(overview.liveShareEnabled, isTrue);
    expect(overview.myGuardians.single.isAccepted, isTrue);
    expect(overview.myGuardians.single.isPrimary, isTrue);
    expect(overview.incomingRequests.single.isPending, isTrue);
    expect(overview.emergencyContacts.single.name, 'Uncle Kamran');
  });

  test('parses WardLiveSummary across active, paused_by_user, and sos_override states', () {
    final activeSummary = WardLiveSummary.fromJson(<String, dynamic>{
      'target_user_id': 'u-ward-1',
      'target_display_name': 'Ayesha Khan',
      'rahbar_account_number': 'RHB-WARD11',
      'sharing_status': 'active',
      'is_sos_active': false,
      'live_share_enabled': true,
      'server_time_utc': '2026-12-10T01:30:00Z',
      'current_location': {
        'latitude': 31.5500,
        'longitude': 74.3505,
        'accuracy_meters': 6.5,
        'speed_mps': 8.0,
        'heading_deg': 15.0,
        'recorded_at_utc': '2026-12-10T01:29:55Z',
        'place_label': 'Near Garhi Shahu, Lahore',
      },
      'active_trip': {
        'trip_id': 'trip-1',
        'status': 'active',
        'started_at_utc': '2026-12-10T01:20:00Z',
        'destination_label': 'Sultanpura Station, Lahore',
        'destination_lat': 31.5818,
        'destination_lng': 74.3510,
        'route_version': 2,
        'route_polyline':
            '{"type":"LineString","coordinates":[[74.35,31.52],[74.351,31.5818]]}',
        'eta_seconds': 420.0,
        'remaining_distance_meters': 3500.0,
        'total_distance_meters': 6800.0,
      },
      'records_summary': {
        'stop_count': 1,
        'deviation_count': 1,
        'gps_loss_count': 0,
        'last_event_summary': 'Stopped moving • Near Garhi Shahu, Lahore',
        'events': [
          {
            'event_id': 'evt-1',
            'event_type': 'movement_stopped',
            'occurred_at_utc': '2026-12-10T01:25:00Z',
            'place_label': 'Near Garhi Shahu, Lahore',
            'label_source': 'osm_nominatim',
          },
        ],
      },
    });

    expect(activeSummary.sharingStatus, WardSharingStatus.active);
    expect(activeSummary.currentLocation?.placeLabel, 'Near Garhi Shahu, Lahore');
    expect(activeSummary.activeTrip?.routeCoordinates.length, 2);
    expect(activeSummary.recordsSummary.stopCount, 1);
    expect(activeSummary.recordsSummary.events.single.eventType, 'movement_stopped');

    final pausedSummary = WardLiveSummary.fromJson(<String, dynamic>{
      'target_user_id': 'u-ward-1',
      'target_display_name': 'Ayesha Khan',
      'rahbar_account_number': 'RHB-WARD11',
      'sharing_status': 'paused_by_user',
      'is_sos_active': false,
      'live_share_enabled': false,
      'server_time_utc': '2026-12-10T01:32:00Z',
      'current_location': null,
      'active_trip': null,
      'records_summary': {
        'stop_count': 0,
        'deviation_count': 0,
        'gps_loss_count': 0,
        'events': [],
      },
    });
    expect(pausedSummary.sharingStatus, WardSharingStatus.pausedByUser);
    expect(pausedSummary.currentLocation, isNull);
    expect(pausedSummary.activeTrip, isNull);
    expect(pausedSummary.recordsSummary.events, isEmpty);

    final sosSummary = WardLiveSummary.fromJson(<String, dynamic>{
      'target_user_id': 'u-ward-1',
      'target_display_name': 'Ayesha Khan',
      'rahbar_account_number': 'RHB-WARD11',
      'sharing_status': 'sos_override',
      'is_sos_active': true,
      'live_share_enabled': false,
      'server_time_utc': '2026-12-10T01:35:00Z',
      'current_location': {
        'latitude': 31.5500,
        'longitude': 74.3505,
        'recorded_at_utc': '2026-12-10T01:34:55Z',
        'place_label': 'Near Sultanpura Station, Lahore',
      },
    });
    expect(sosSummary.sharingStatus, WardSharingStatus.sosOverride);
    expect(sosSummary.isSosActive, isTrue);
    expect(sosSummary.liveShareEnabled, isFalse);
    expect(
      sosSummary.currentLocation?.placeLabel,
      'Near Sultanpura Station, Lahore',
    );
  });
}
