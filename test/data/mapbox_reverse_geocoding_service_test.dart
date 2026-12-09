import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rahbar/data/services/mapbox_reverse_geocoding_service.dart';
import 'package:rahbar/data/services/offline_pakistan_gazetteer.dart';
import 'package:rahbar/domain/models/place_label.dart';
import 'package:rahbar/domain/services/connectivity_service.dart';

class _FakeConnectivity implements ConnectivityService {
  List<ConnectivityResult> results = [ConnectivityResult.wifi];

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => results;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

void main() {
  late _FakeConnectivity connectivity;
  late OfflinePakistanGazetteer realGazetteer;

  setUp(() {
    connectivity = _FakeConnectivity();
    realGazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () => File('assets/data/pakistan_places_offline.json')
          .readAsString(),
    );
  });

  test('loads real GeoNames Pakistan asset and resolves Lahore / Islamabad / Karachi offline', () async {
    final service = MapboxReverseGeocodingService(
      httpClient: MockClient((_) async => http.Response('unexpected', 500)),
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    connectivity.results = [ConnectivityResult.none];

    // Near Lahore Gulberg / Liberty Market coordinates
    final lahoreLabel = await service.reverseGeocode(
      latitude: 31.5105,
      longitude: 74.3440,
    );
    expect(lahoreLabel.isResolved, isTrue);
    expect(lahoreLabel.source, PlaceLabelSource.approvedDataset);
    expect(lahoreLabel.canPersistToDatabase, isTrue);
    expect(lahoreLabel.displayLabel, startsWith('Near '));

    // Near Islamabad F-10 / Blue Area
    final isbLabel = await service.reverseGeocode(
      latitude: 33.7080,
      longitude: 73.0380,
    );
    expect(isbLabel.isResolved, isTrue);
    expect(isbLabel.source, PlaceLabelSource.approvedDataset);

    // Coordinates far outside 15km GeoNames coverage (middle of Indian Ocean)
    final seaLabel = await service.reverseGeocode(
      latitude: 10.0000,
      longitude: 65.0000,
    );
    expect(seaLabel.isResolved, isFalse);
    expect(seaLabel.source, PlaceLabelSource.unresolved);
    expect(seaLabel.canPersistToDatabase, isFalse);
  });

  test('offline gazetteer prioritizes nearby PPLX urban neighborhood within 3km', () async {
    final customJson = jsonEncode({
      'admin1': {'04': 'Punjab'},
      'places': [
        ['Lahore', 31.5500, 74.3400, '04', 'PPLA', 11126285],
        ['Model Town', 31.4830, 74.3250, '04', 'PPLX', 0],
      ],
    });
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => customJson,
    );

    // 250m from Model Town (PPLX), ~7.5km from Lahore (PPLA)
    final match = await gazetteer.lookupNearest(
      latitude: 31.4850,
      longitude: 74.3250,
    );
    expect(match.displayLabel, 'Near Model Town, Lahore');
    expect(match.source, PlaceLabelSource.approvedDataset);
  });

  test('online Mapbox v6 respects permanent=false temporary display vs permanent=true storage', () async {
    var requestedUris = <Uri>[];
    final mockClient = MockClient((req) async {
      requestedUris.add(req.url);
      return http.Response(
        jsonEncode({
          'type': 'FeatureCollection',
          'features': [
            {
              'properties': {
                'name_preferred': 'Gulberg III',
                'feature_type': 'neighborhood',
                'context': {
                  'neighborhood': {'name': 'Gulberg III'},
                  'place': {'name': 'Lahore'},
                  'region': {'name': 'Punjab'},
                  'country': {'name': 'Pakistan'},
                },
              },
            },
          ],
        }),
        200,
      );
    });

    final tempService = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final tempRes = await tempService.reverseGeocode(
      latitude: 31.5105,
      longitude: 74.3440,
      preferUrdu: true,
    );
    expect(tempRes.displayLabel, 'Near Gulberg III, Lahore');
    expect(tempRes.source, PlaceLabelSource.temporaryDisplay);
    expect(tempRes.canPersistToDatabase, isFalse);
    final initialMapboxUris = requestedUris
        .where((u) => u.host == 'api.mapbox.com')
        .toList();
    expect(initialMapboxUris.single.queryParameters['permanent'], 'false');
    expect(initialMapboxUris.single.queryParameters['language'], 'ur,en');

    // Identical 11m cache grid & concurrent call dedup make 0 extra HTTP requests
    final requestCountBeforeCacheHit = requestedUris.length;
    final cachedRes = await tempService.reverseGeocode(
      latitude: 31.51051,
      longitude: 74.34401,
      preferUrdu: true,
    );
    expect(cachedRes.displayLabel, 'Near Gulberg III, Lahore');
    expect(requestedUris.length, requestCountBeforeCacheHit);

    final permService = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: true,
    );
    final permRes = await permService.reverseGeocode(
      latitude: 31.5105,
      longitude: 74.3440,
    );
    expect(permRes.source, PlaceLabelSource.permanentMapbox);
    expect(permRes.canPersistToDatabase, isTrue);
    final permMapboxUris = requestedUris
        .where((u) => u.host == 'api.mapbox.com')
        .toList();
    expect(permMapboxUris.last.queryParameters['permanent'], 'true');
  });

  test('falls back to offline GeoNames dataset if online Mapbox API fails or errors', () async {
    final mockClient = MockClient((_) async {
      return http.Response('rate limited', 429);
    });

    final service = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final label = await service.reverseGeocode(
      latitude: 31.5204,
      longitude: 74.3587,
    );
    expect(label.isResolved, isTrue);
    expect(label.source, PlaceLabelSource.approvedDataset);
    expect(label.canPersistToDatabase, isTrue);
  });

  test('online Mapbox v6 requests fine types and formats street/neighborhood before city', () async {
    Uri? capturedUri;
    final mockClient = MockClient((req) async {
      if (req.url.host == 'api.mapbox.com') {
        capturedUri = req.url;
      }
      return http.Response(
        jsonEncode({
          'type': 'FeatureCollection',
          'features': [
            {
              'properties': {
                'name_preferred': 'Lahore',
                'feature_type': 'place',
                'context': {
                  'place': {'name': 'Lahore'},
                  'region': {'name': 'Punjab'},
                },
              },
            },
            {
              'properties': {
                'name_preferred': 'Allama Iqbal Road',
                'feature_type': 'street',
                'context': {
                  'street': {'name': 'Allama Iqbal Road'},
                  'neighborhood': {'name': 'Garhi Shahu'},
                  'place': {'name': 'Lahore'},
                  'region': {'name': 'Punjab'},
                  'country': {'name': 'Pakistan'},
                },
              },
            },
          ],
        }),
        200,
      );
    });

    final service = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final label = await service.reverseGeocode(
      latitude: 31.5642,
      longitude: 74.3612,
    );
    expect(
      capturedUri?.queryParameters['types'],
      'address,street,neighborhood,locality,place',
    );
    expect(label.displayLabel, 'Near Allama Iqbal Road, Garhi Shahu, Lahore');
    expect(label.neighborhood, 'Garhi Shahu');
    expect(label.city, 'Lahore');
  });

  test('offline gazetteer prioritizes PPLX within 2.5km over closer city center', () async {
    final customJson = jsonEncode({
      'admin1': {'04': 'Punjab'},
      'places': [
        ['Lahore', 31.5580, 74.3507, '04', 'PPLA', 11126285],
        // ~1.8 km away PPLX
        ['Model Town', 31.5350, 74.3410, '04', 'PPLX', 0],
      ],
    });
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => customJson,
    );

    // 1.1km from Lahore PPLA center vs ~1.8km from Model Town PPLX -> prefers neighborhood
    final nearPplx = await gazetteer.lookupNearest(
      latitude: 31.5510,
      longitude: 74.3430,
    );
    expect(nearPplx.displayLabel, 'Near Model Town, Lahore');

    final pplOnlyJson = jsonEncode({
      'admin1': {'04': 'Punjab'},
      'places': [
        ['Lahore', 31.5580, 74.3507, '04', 'PPLA', 11126285],
        // Local PPL town within 3km when closest point is PPLA
        ['Garhi Shahu', 31.5640, 74.3650, '04', 'PPL', 0],
      ],
    });
    final pplGazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => pplOnlyJson,
    );
    // Closer to PPLA center (700m) than Garhi Shahu PPL (1.4km) -> still picks Garhi Shahu
    final nearLocalPpl = await pplGazetteer.lookupNearest(
      latitude: 31.5600,
      longitude: 74.3550,
    );
    expect(nearLocalPpl.displayLabel, 'Near Garhi Shahu, Lahore');
  });

  test('offlineDatasetOnly bypasses Mapbox HTTP even while online', () async {
    var httpCalls = 0;
    final mockClient = MockClient((_) async {
      httpCalls++;
      return http.Response('{}', 200);
    });

    final service = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final offlineOnlyLabel = await service.reverseGeocode(
      latitude: 31.5105,
      longitude: 74.3440,
      offlineDatasetOnly: true,
    );
    expect(httpCalls, 0);
    expect(offlineOnlyLabel.isResolved, isTrue);
    expect(offlineOnlyLabel.source, PlaceLabelSource.approvedDataset);
    expect(offlineOnlyLabel.canPersistToDatabase, isTrue);
  });

  test('online Nominatim reverse geocoding persists osm_nominatim with User-Agent & zoom=16', () async {
    final requestedHosts = <String>[];
    http.Request? nominatimReq;
    final mockClient = MockClient((req) async {
      requestedHosts.add(req.url.host);
      if (req.url.host == 'nominatim.openstreetmap.org') {
        nominatimReq = req;
        return http.Response(
          jsonEncode({
            'display_name': 'Sultanpura Station, GT Road, Lahore, Punjab, Pakistan',
            'name': 'Sultanpura Station',
            'address': {
              'railway': 'Sultanpura Station',
              'suburb': 'Sultanpura',
              'city': 'Lahore',
              'state': 'Punjab',
              'country': 'Pakistan',
            },
          }),
          200,
        );
      }
      return http.Response('should not call mapbox', 500);
    });

    final service = MapboxReverseGeocodingService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final label = await service.reverseGeocode(
      latitude: 31.5818,
      longitude: 74.3510,
    );

    expect(requestedHosts, ['nominatim.openstreetmap.org']);
    expect(nominatimReq?.url.queryParameters['zoom'], '16');
    expect(nominatimReq?.url.queryParameters['format'], 'jsonv2');
    expect(nominatimReq?.headers['User-Agent'], contains('RAHBAR-Safety-App'));
    expect(label.source, PlaceLabelSource.osmNominatim);
    expect(label.canPersistToDatabase, isTrue);
    expect(label.displayLabel, 'Near Sultanpura Station, Lahore');
    expect(label.city, 'Lahore');
  });

  test('offline curated Lahore hubs resolve Bhobtian Chowk accurately before raw GeoNames', () async {
    final service = MapboxReverseGeocodingService(
      httpClient: MockClient((_) async => http.Response('offline', 503)),
      connectivityService: connectivity..results = [ConnectivityResult.none],
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
      permanentStorageEnabled: false,
    );

    final label = await service.reverseGeocode(
      latitude: 31.3916,
      longitude: 74.2423,
    );
    expect(label.isResolved, isTrue);
    expect(label.source, PlaceLabelSource.approvedDataset);
    expect(label.displayLabel, 'Near Bhobtian Chowk, Lahore');
  });

  test('offline raw GeoNames enforces 2.5km cap for Near [place] and uses City, Province within 25km', () async {
    final syntheticJson = jsonEncode({
      'admin1': {'04': 'Punjab'},
      'places': [
        ['Lahore', 31.5580, 74.3507, '04', 'PPLA', 11126285],
        // ~6.1 km away from query point (outside 2.5km max for Near [place])
        ['Welsima', 31.3500, 74.2000, '04', 'PPL', 0],
      ],
    });
    final gazetteer = OfflinePakistanGazetteer(
      loadAssetJson: () async => syntheticJson,
      enableCuratedHubs: false,
    );

    final label = await gazetteer.lookupNearest(
      latitude: 31.3915,
      longitude: 74.2422,
    );
    expect(label.isResolved, isTrue);
    expect(label.displayLabel, 'Lahore, Punjab');
    expect(label.displayLabel, isNot(contains('Near ')));
    expect(label.displayLabel, isNot(contains('Welsima')));
  });
}
