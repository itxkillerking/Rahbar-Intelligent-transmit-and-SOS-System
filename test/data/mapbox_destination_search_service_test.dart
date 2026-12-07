import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rahbar/data/services/mapbox_destination_search_service.dart';
import 'package:rahbar/data/services/offline_pakistan_gazetteer.dart';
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

  test('online Nominatim + Photon + Mapbox merge verifies headers, 2-char queries (UOL/LUMS), and direct coordinates', () async {
    final capturedRequests = <http.Request>[];
    final mockClient = MockClient((req) async {
      capturedRequests.add(req);
      if (req.url.host == 'nominatim.openstreetmap.org') {
        final q = req.url.queryParameters['q'] ?? '';
        if (q.toLowerCase().contains('uol')) {
          return http.Response(
            jsonEncode([
              {
                'place_id': 701,
                'lat': '31.3906',
                'lon': '74.2414',
                'name': 'University of Lahore',
                'display_name':
                    'University of Lahore, Defence Road, Lahore, Punjab, Pakistan',
                'type': 'university',
                'address': {
                  'road': 'Defence Road',
                  'city': 'Lahore',
                  'state': 'Punjab',
                },
              },
            ]),
            200,
          );
        }
        return http.Response(jsonEncode([]), 200);
      }

      if (req.url.host == 'photon.komoot.io') {
        return http.Response(
          jsonEncode({
            'type': 'FeatureCollection',
            'features': [
              {
                'type': 'Feature',
                'geometry': {
                  'type': 'Point',
                  'coordinates': [74.4095, 31.4707],
                },
                'properties': {
                  'osm_id': 98765,
                  'name': 'LUMS',
                  'street': 'Opposite Sector U, DHA',
                  'city': 'Lahore',
                  'state': 'Punjab',
                  'osm_value': 'university',
                },
              },
            ],
          }),
          200,
        );
      }

      if (req.url.host == 'api.mapbox.com' && req.url.path.contains('/suggest')) {
        return http.Response(
          jsonEncode({
            'suggestions': [
              {
                'mapbox_id': 'poi.alkhan.shalimar',
                'name': 'Al Khan Restaurant',
                'full_address': 'Shalimar Link Road, Lahore',
                'place_formatted': 'Lahore, Punjab, Pakistan',
                'feature_type': 'poi',
              },
              {
                'mapbox_id': 'place.lahore',
                'name': 'Lahore',
                'place_formatted': 'Punjab, Pakistan',
                'feature_type': 'place',
              },
            ],
          }),
          200,
        );
      }

      return http.Response(
        jsonEncode({
          'type': 'FeatureCollection',
          'features': [
            {
              'geometry': {
                'type': 'Point',
                'coordinates': [74.3821, 31.5844],
              },
              'properties': {
                'name_preferred': 'Al Khan Restaurant',
                'place_formatted': 'Shalimar Link Road, Lahore',
              },
            },
          ],
        }),
        200,
      );
    });

    final service = MapboxDestinationSearchService(
      httpClient: mockClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
    );

    final initialSession = service.currentSessionToken;
    // Short 2+ char query "UOL" triggers initial + city-aware Nominatim fallback
    final uolSuggestions = await service.suggest(
      query: 'UO',
      proximityLat: 31.4700,
      proximityLng: 74.3500,
    );
    expect(uolSuggestions, isNotEmpty);

    capturedRequests.clear();
    final uolFull = await service.suggest(
      query: 'UOL',
      proximityLat: 31.3910,
      proximityLng: 74.2420,
    );

    // Mapbox /suggest omits restrictive `types` filter and keeps country=PK + language=en
    final mapboxSuggest = capturedRequests.firstWhere(
      (r) => r.url.host == 'api.mapbox.com' && r.url.path.contains('/suggest'),
    );
    expect(mapboxSuggest.url.queryParameters.containsKey('types'), isFalse);
    expect(mapboxSuggest.url.queryParameters['country'], 'PK');
    expect(mapboxSuggest.url.queryParameters['language'], 'en');
    expect(mapboxSuggest.url.queryParameters['session_token'], initialSession);

    // Both Nominatim & Photon carry required OSM User-Agent + Accept-Language headers
    final nominatimReq = capturedRequests.firstWhere(
      (r) => r.url.host == 'nominatim.openstreetmap.org',
    );
    expect(nominatimReq.headers['User-Agent'], 'RAHBAR-Safety-App/1.0 (Android)');
    expect(nominatimReq.headers['Accept-Language'], 'en');
    expect(nominatimReq.url.queryParameters['countrycodes'], 'pk');
    expect(nominatimReq.url.queryParameters['format'], 'jsonv2');
    expect(nominatimReq.url.queryParameters.containsKey('viewbox'), isTrue);

    final photonReq = capturedRequests.firstWhere(
      (r) => r.url.host == 'photon.komoot.io',
    );
    expect(photonReq.headers['User-Agent'], 'RAHBAR-Safety-App/1.0 (Android)');
    expect(photonReq.headers['Accept-Language'], 'en');

    // Merged suggestions rank University of Lahore (Nominatim UOL acronym) at top with direct coords
    final uolItem = uolFull.firstWhere((s) => s.name == 'University of Lahore');
    expect(uolItem.providerTag, 'nominatim');
    expect(uolItem.directLat, closeTo(31.3906, 0.0001));
    expect(uolItem.directLng, closeTo(74.2414, 0.0001));

    // Selecting Nominatim / Photon direct suggestion requires 0 extra /retrieve HTTP calls
    final requestCountBeforeSelect = capturedRequests.length;
    final uolDest = await service.retrieve(uolItem);
    expect(uolDest, isNotNull);
    expect(uolDest!.latitude, closeTo(31.3906, 0.0001));
    expect(uolDest.longitude, closeTo(74.2414, 0.0001));
    expect(capturedRequests.length, requestCountBeforeSelect);

    // Photon LUMS direct selection also avoids /retrieve
    final lumsItem = uolFull.firstWhere((s) => s.name == 'LUMS');
    expect(lumsItem.providerTag, 'photon');
    final lumsDest = await service.retrieve(lumsItem);
    expect(lumsDest, isNotNull);
    expect(lumsDest!.latitude, closeTo(31.4707, 0.0001));
    expect(capturedRequests.length, requestCountBeforeSelect);

    // Mapbox suggestion without direct coords hits /retrieve and rotates session_token
    final mapboxItem = uolFull.firstWhere(
      (s) => s.providerTag == 'mapbox' && s.name == 'Al Khan Restaurant',
    );
    final preRetrieveToken = service.currentSessionToken;
    final mapboxDest = await service.retrieve(mapboxItem);
    expect(mapboxDest, isNotNull);
    expect(mapboxDest!.latitude, closeTo(31.5844, 0.0001));
    expect(service.currentSessionToken, isNot(preRetrieveToken));
  });

  test('offline search or all online endpoints failing uses OfflinePakistanGazetteer', () async {
    var httpCalls = 0;
    final failingClient = MockClient((_) async {
      httpCalls++;
      return http.Response('forbidden', 403);
    });

    // Offline -> zero HTTP calls
    connectivity.results = [ConnectivityResult.none];
    final service = MapboxDestinationSearchService(
      httpClient: failingClient,
      connectivityService: connectivity,
      offlineGazetteer: realGazetteer,
      accessToken: 'pk.test_token',
    );

    final offlineHits = await service.suggest(
      query: 'Gulberg',
      proximityLat: 31.5204,
      proximityLng: 74.3587,
    );
    expect(httpCalls, 0);
    expect(offlineHits, isNotEmpty);
    expect(offlineHits.first.isOfflineResult, isTrue);

    // Online where all endpoints return HTTP 403 -> falls back cleanly to gazetteer
    connectivity.results = [ConnectivityResult.wifi];
    final fallbackHits = await service.suggest(query: 'Gulberg');
    expect(httpCalls, greaterThanOrEqualTo(3));
    expect(fallbackHits, isNotEmpty);
    expect(fallbackHits.first.isOfflineResult, isTrue);
  });
}
