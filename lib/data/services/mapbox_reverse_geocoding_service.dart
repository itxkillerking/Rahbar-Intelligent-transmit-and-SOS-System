import 'dart:collection';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

import '../../core/logging/app_logger.dart';
import '../../domain/models/place_label.dart';
import '../../domain/services/connectivity_service.dart';
import '../../domain/services/reverse_geocoding_service.dart';
import 'offline_pakistan_gazetteer.dart';

const String _defaultMapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');
const bool _defaultPermanentGeocoding = bool.fromEnvironment(
  'MAPBOX_PERMANENT_GEOCODING',
  defaultValue: false,
);

/// Mapbox Geocoding API v6 reverse lookup with offline GeoNames Pakistan fallback.
/// Never logs access tokens, query URIs, or precise GPS coordinates.
class MapboxReverseGeocodingService implements ReverseGeocodingService {
  static const int _maxCacheEntries = 200;
  static const Duration _requestTimeout = Duration(seconds: 6);

  final http.Client _httpClient;
  final ConnectivityService _connectivityService;
  final OfflinePakistanGazetteer _offlineGazetteer;
  final String _accessToken;
  final bool _permanentStorageEnabled;
  final DateTime Function() _clock;

  final LinkedHashMap<String, ResolvedPlaceLabel> _onlineCache =
      LinkedHashMap<String, ResolvedPlaceLabel>();
  final Map<String, Future<ResolvedPlaceLabel>> _inFlight =
      <String, Future<ResolvedPlaceLabel>>{};

  MapboxReverseGeocodingService({
    required http.Client httpClient,
    required ConnectivityService connectivityService,
    OfflinePakistanGazetteer? offlineGazetteer,
    String accessToken = _defaultMapboxAccessToken,
    bool permanentStorageEnabled = _defaultPermanentGeocoding,
    DateTime Function()? clock,
  })  : _httpClient = httpClient,
        _connectivityService = connectivityService,
        _offlineGazetteer = offlineGazetteer ?? OfflinePakistanGazetteer(),
        _accessToken = accessToken,
        _permanentStorageEnabled = permanentStorageEnabled,
        _clock = clock ?? (() => DateTime.now().toUtc());

  @override
  bool get isPermanentStorageEnabled => _permanentStorageEnabled;

  @override
  ResolvedPlaceLabel? getCachedLabel({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
  }) {
    final key = _cacheKey(
      latitude: latitude,
      longitude: longitude,
      preferUrdu: preferUrdu,
    );
    final hit = _onlineCache.remove(key);
    if (hit != null) {
      _onlineCache[key] = hit;
    }
    return hit;
  }

  @override
  void clearCache() {
    _onlineCache.clear();
  }

  @override
  Future<ResolvedPlaceLabel> reverseGeocode({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
  }) async {
    final key = _cacheKey(
      latitude: latitude,
      longitude: longitude,
      preferUrdu: preferUrdu,
    );

    final cachedOnline = getCachedLabel(
      latitude: latitude,
      longitude: longitude,
      preferUrdu: preferUrdu,
    );
    if (cachedOnline != null) {
      return cachedOnline;
    }

    final existingFuture = _inFlight[key];
    if (existingFuture != null) {
      return existingFuture;
    }

    final future = _performLookup(
      key: key,
      latitude: latitude,
      longitude: longitude,
      preferUrdu: preferUrdu,
    );
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<ResolvedPlaceLabel> _performLookup({
    required String key,
    required double latitude,
    required double longitude,
    required bool preferUrdu,
  }) async {
    final bool hasToken = _accessToken.trim().isNotEmpty;
    bool isConnected = false;

    if (hasToken) {
      try {
        final results = await _connectivityService.checkConnectivity();
        isConnected =
            results.isNotEmpty && !results.contains(ConnectivityResult.none);
      } catch (_) {
        isConnected = false;
      }
    }

    if (hasToken && isConnected) {
      final onlineResult = await _queryMapboxV6(
        latitude: latitude,
        longitude: longitude,
        preferUrdu: preferUrdu,
      );
      if (onlineResult.isResolved) {
        _putOnlineCache(key, onlineResult);
        return onlineResult;
      }
    }

    // Automatic offline or Mapbox-fallback lookup using real GeoNames Pakistan data.
    return _offlineGazetteer.lookupNearest(
      latitude: latitude,
      longitude: longitude,
    );
  }

  Future<ResolvedPlaceLabel> _queryMapboxV6({
    required double latitude,
    required double longitude,
    required bool preferUrdu,
  }) async {
    final uri = Uri.https(
      'api.mapbox.com',
      '/search/geocode/v6/reverse',
      <String, String>{
        'longitude': longitude.toStringAsFixed(6),
        'latitude': latitude.toStringAsFixed(6),
        'access_token': _accessToken,
        'language': preferUrdu ? 'ur,en' : 'en',
        'permanent': _permanentStorageEnabled ? 'true' : 'false',
      },
    );

    try {
      final response = await _httpClient.get(uri).timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.info(
          'Mapbox reverse geocoding returned status ${response.statusCode}; falling back to offline gazetteer.',
        );
        return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
      }

      return _parseGeoJsonResponse(decoded);
    } catch (_) {
      AppLogger.info(
        'Mapbox reverse geocoding unreachable or timed out; checking offline gazetteer.',
      );
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }
  }

  ResolvedPlaceLabel _parseGeoJsonResponse(Map<String, dynamic> geojson) {
    final features = geojson['features'];
    if (features is! List || features.isEmpty) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final first = features.first;
    if (first is! Map<String, dynamic>) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final props = first['properties'];
    if (props is! Map<String, dynamic>) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final context = props['context'] is Map<String, dynamic>
        ? props['context'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final neighborhood = _extractContextName(context, 'neighborhood');
    final locality = _extractContextName(context, 'locality');
    final city = _extractContextName(context, 'place');
    final region = _extractContextName(context, 'region');
    final country = _extractContextName(context, 'country');
    final featureType = props['feature_type']?.toString();

    final primaryName = (props['name_preferred'] ?? props['name'])
        ?.toString()
        .trim();

    final chosenPlace = (primaryName != null && primaryName.isNotEmpty)
        ? primaryName
        : (neighborhood ?? locality ?? city ?? region);

    if (chosenPlace == null || chosenPlace.isEmpty) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final qualifier = _pickQualifier(
      chosenPlace: chosenPlace,
      neighborhood: neighborhood,
      locality: locality,
      city: city,
      region: region,
    );

    final formatted = (qualifier != null && qualifier.isNotEmpty)
        ? 'Near $chosenPlace, $qualifier'
        : 'Near $chosenPlace';

    return ResolvedPlaceLabel(
      displayLabel: formatted,
      neighborhood: neighborhood ?? locality,
      city: city,
      region: region,
      country: country,
      featureType: featureType,
      source: _permanentStorageEnabled
          ? PlaceLabelSource.permanentMapbox
          : PlaceLabelSource.temporaryDisplay,
      resolvedAtUtc: _clock().toUtc(),
    );
  }

  static String? _extractContextName(
    Map<String, dynamic> context,
    String key,
  ) {
    final entry = context[key];
    if (entry is Map<String, dynamic>) {
      final raw = (entry['name'] ?? entry['name_preferred'])?.toString().trim();
      if (raw != null && raw.isNotEmpty) return raw;
    }
    return null;
  }

  static String? _pickQualifier({
    required String chosenPlace,
    String? neighborhood,
    String? locality,
    String? city,
    String? region,
  }) {
    final lowerChosen = chosenPlace.toLowerCase();
    for (final candidate in [city, locality, neighborhood, region]) {
      if (candidate != null &&
          candidate.isNotEmpty &&
          candidate.toLowerCase() != lowerChosen) {
        return candidate;
      }
    }
    return null;
  }

  void _putOnlineCache(String key, ResolvedPlaceLabel label) {
    if (_onlineCache.length >= _maxCacheEntries && _onlineCache.isNotEmpty) {
      _onlineCache.remove(_onlineCache.keys.first);
    }
    _onlineCache[key] = label;
  }

  String _cacheKey({
    required double latitude,
    required double longitude,
    required bool preferUrdu,
  }) {
    // ~11 m spatial grid (4 decimal places)
    final latKey = latitude.toStringAsFixed(4);
    final lngKey = longitude.toStringAsFixed(4);
    final langKey = preferUrdu ? 'ur' : 'en';
    final permKey = _permanentStorageEnabled ? 'perm' : 'temp';
    return '$latKey,$lngKey:$langKey:$permKey';
  }
}
