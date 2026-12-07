import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../core/logging/app_logger.dart';
import '../../domain/models/routing_models.dart';
import '../../domain/services/connectivity_service.dart';
import '../../domain/services/route_calculation_service.dart';

const String _defaultMapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

typedef OfflineNativeRouteInvoker = Future<String?> Function({
  required double originLat,
  required double originLng,
  required double destLat,
  required double destLng,
  required String accessToken,
});

class MapboxDirectionsService implements RouteCalculationService {
  static const Duration _requestTimeout = Duration(seconds: 10);
  static const MethodChannel _navChannel =
      MethodChannel('rahbar/offline_navigation');

  final http.Client _httpClient;
  final ConnectivityService _connectivityService;
  final String _accessToken;
  final OfflineNativeRouteInvoker _offlineInvoker;

  MapboxDirectionsService({
    required http.Client httpClient,
    required ConnectivityService connectivityService,
    String? accessToken,
    OfflineNativeRouteInvoker? offlineInvoker,
  })  : _httpClient = httpClient,
        _connectivityService = connectivityService,
        _accessToken = accessToken ?? _defaultMapboxAccessToken,
        _offlineInvoker = offlineInvoker ?? _invokeNativeOfflineRoute;

  static Future<String?> _invokeNativeOfflineRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
    required String accessToken,
  }) async {
    return _navChannel.invokeMethod<String>(
      'calculateRoute',
      <String, dynamic>{
        'originLat': originLat,
        'originLng': originLng,
        'destLat': destLat,
        'destLng': destLng,
        'accessToken': accessToken,
      },
    );
  }

  @override
  Future<CalculatedRouteResult?> calculateRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
    String? offlinePackageId,
  }) async {
    bool isConnected = false;
    if (_accessToken.trim().isNotEmpty) {
      try {
        final conn = await _connectivityService.checkConnectivity();
        isConnected =
            conn.isNotEmpty && !conn.contains(ConnectivityResult.none);
      } catch (_) {
        isConnected = false;
      }
    }

    if (isConnected && _accessToken.trim().isNotEmpty) {
      final onlineRoute = await _fetchOnlineDirections(
        originLat: originLat,
        originLng: originLng,
        destLat: destLat,
        destLng: destLng,
      );
      if (onlineRoute != null) return onlineRoute;
    }

    if (offlinePackageId != null &&
        offlinePackageId.isNotEmpty &&
        _accessToken.trim().isNotEmpty) {
      return _fetchNativeOfflineRoute(
        originLat: originLat,
        originLng: originLng,
        destLat: destLat,
        destLng: destLng,
      );
    }

    return null;
  }

  Future<CalculatedRouteResult?> _fetchOnlineDirections({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
  }) async {
    final coordPair =
        '${originLng.toStringAsFixed(6)},${originLat.toStringAsFixed(6)};'
        '${destLng.toStringAsFixed(6)},${destLat.toStringAsFixed(6)}';
    final uri = Uri.https(
      'api.mapbox.com',
      '/directions/v5/mapbox/driving/$coordPair',
      <String, String>{
        'alternatives': 'true',
        'geometries': 'geojson',
        'overview': 'full',
        'access_token': _accessToken,
      },
    );

    try {
      final response = await _httpClient.get(uri).timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.warning(
          'Mapbox Directions v5 returned HTTP ${response.statusCode}.',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final routes = decoded['routes'];
      if (routes is! List || routes.isEmpty) return null;

      CalculatedRouteResult? bestRoute;
      for (final rawRoute in routes) {
        if (rawRoute is! Map) continue;
        final routeMap = Map<String, dynamic>.from(rawRoute);
        final geometry = routeMap['geometry'];
        if (geometry is! Map) continue;
        final rawCoords = geometry['coordinates'];
        if (rawCoords is! List) continue;

        final points = <LatLngPoint>[];
        for (final raw in rawCoords) {
          final pt = LatLngPoint.fromGeoJsonCoordinate(raw);
          if (pt != null) points.add(pt);
        }
        if (points.length < 2) continue;

        final distanceMeters = (routeMap['distance'] as num?)?.toDouble() ?? 0.0;
        final durationSeconds = (routeMap['duration'] as num?)?.toDouble() ?? 0.0;

        if (bestRoute == null ||
            distanceMeters < bestRoute.distanceMeters ||
            (distanceMeters == bestRoute.distanceMeters &&
                durationSeconds < bestRoute.durationSeconds)) {
          bestRoute = CalculatedRouteResult(
            coordinates: points,
            geometryJson: CalculatedRouteResult.encodeLineStringGeometry(points),
            distanceMeters: distanceMeters,
            durationSeconds: durationSeconds,
            routerOrigin: 'mapbox_directions_v5',
          );
        }
      }

      return bestRoute;
    } catch (e) {
      AppLogger.warning('Mapbox Directions v5 error (${e.runtimeType}).');
      return null;
    }
  }

  Future<CalculatedRouteResult?> _fetchNativeOfflineRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
  }) async {
    try {
      final rawJson = await _offlineInvoker(
        originLat: originLat,
        originLng: originLng,
        destLat: destLat,
        destLng: destLng,
        accessToken: _accessToken,
      );
      if (rawJson == null || rawJson.trim().isEmpty) return null;

      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final geometry = decoded['geometry'];
      if (geometry is! Map) return null;
      final geometryJson = jsonEncode(geometry);
      final points = CalculatedRouteResult.decodeGeometryCoordinates(geometryJson);
      if (points.length < 2) return null;

      final distanceMeters =
          (decoded['distanceMeters'] as num?)?.toDouble() ?? 0.0;
      final durationSeconds =
          (decoded['durationSeconds'] as num?)?.toDouble() ?? 0.0;
      final rawOrigin = decoded['routerOrigin']?.toString().trim();

      return CalculatedRouteResult(
        coordinates: points,
        geometryJson: geometryJson,
        distanceMeters: distanceMeters,
        durationSeconds: durationSeconds,
        routerOrigin: (rawOrigin != null && rawOrigin.isNotEmpty)
            ? rawOrigin
            : 'mapbox_offline_navigation',
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
