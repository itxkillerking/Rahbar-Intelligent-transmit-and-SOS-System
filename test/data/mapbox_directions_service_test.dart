import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rahbar/data/services/mapbox_directions_service.dart';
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
  test('requests alternatives=true and picks minimum-distance route (breaking ties by duration)', () async {
    Uri? capturedUri;
    final mockClient = MockClient((req) async {
      capturedUri = req.url;
      return http.Response(
        jsonEncode({
          'code': 'Ok',
          'routes': [
            // First route is faster motorway bypass loop (longer distance: 12.5 km)
            {
              'distance': 12500.0,
              'duration': 700.0,
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  [74.3500, 31.5200],
                  [74.3800, 31.5400],
                  [74.4000, 31.5500],
                ],
              },
            },
            // Second alternative is shorter road route (8.2 km)
            {
              'distance': 8200.0,
              'duration': 850.0,
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  [74.3500, 31.5200],
                  [74.3750, 31.5350],
                  [74.4000, 31.5500],
                ],
              },
            },
            // Third tied distance (8.2 km) but slower duration (950s)
            {
              'distance': 8200.0,
              'duration': 950.0,
              'geometry': {
                'type': 'LineString',
                'coordinates': [
                  [74.3500, 31.5200],
                  [74.3650, 31.5300],
                  [74.4000, 31.5500],
                ],
              },
            },
          ],
        }),
        200,
      );
    });

    final service = MapboxDirectionsService(
      httpClient: mockClient,
      connectivityService: _FakeConnectivity(),
      accessToken: 'pk.test_token',
    );

    final route = await service.calculateRoute(
      originLat: 31.5200,
      originLng: 74.3500,
      destLat: 31.5500,
      destLng: 74.4000,
    );

    expect(capturedUri?.queryParameters['alternatives'], 'true');
    expect(capturedUri?.queryParameters['geometries'], 'geojson');
    expect(capturedUri?.queryParameters['overview'], 'full');
    expect(route, isNotNull);
    expect(route!.distanceMeters, 8200.0);
    expect(route.durationSeconds, 850.0);
    expect(route.coordinates.length, 3);
    expect(route.coordinates[1].latitude, closeTo(31.5350, 0.0001));
    expect(route.routerOrigin, 'mapbox_directions_v5');
  });
}
