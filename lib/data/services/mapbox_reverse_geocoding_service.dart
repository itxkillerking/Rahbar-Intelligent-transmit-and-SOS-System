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
  static const Duration _nominatimTimeout = Duration(seconds: 4);
  static const String _userAgent = 'RAHBAR-Safety-App/1.0 (Android)';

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
    bool offlineDatasetOnly = false,
  }) async {
    if (offlineDatasetOnly) {
      return _offlineGazetteer.lookupNearest(
        latitude: latitude,
        longitude: longitude,
      );
    }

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

    try {
      final results = await _connectivityService.checkConnectivity();
      isConnected =
          results.isNotEmpty && !results.contains(ConnectivityResult.none);
    } catch (_) {
      isConnected = false;
    }

    if (isConnected) {
      // 1. Online primary: OpenStreetMap Nominatim (persistable real area/station/chowk names).
      final nominatimResult = await _queryOsmNominatim(
        latitude: latitude,
        longitude: longitude,
        preferUrdu: preferUrdu,
      );
      if (nominatimResult.isResolved) {
        _putOnlineCache(key, nominatimResult);
        return nominatimResult;
      }

      // 2. Fallback: Mapbox v6 (RAM-only temporaryDisplay when permanent=false).
      if (hasToken) {
        final mapboxResult = await _queryMapboxV6(
          latitude: latitude,
          longitude: longitude,
          preferUrdu: preferUrdu,
        );
        if (mapboxResult.isResolved) {
          _putOnlineCache(key, mapboxResult);
          return mapboxResult;
        }
      }
    }

    // 3. Offline or dual-failure fallback: curated Lahore hubs + 2.5km GeoNames.
    return _offlineGazetteer.lookupNearest(
      latitude: latitude,
      longitude: longitude,
    );
  }

  Future<ResolvedPlaceLabel> _queryOsmNominatim({
    required double latitude,
    required double longitude,
    required bool preferUrdu,
  }) async {
    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/reverse',
      <String, String>{
        'lat': latitude.toStringAsFixed(6),
        'lon': longitude.toStringAsFixed(6),
        'format': 'jsonv2',
        'addressdetails': '1',
        'zoom': '16',
      },
    );

    try {
      final response = await _httpClient
          .get(
            uri,
            headers: <String, String>{
              'User-Agent': _userAgent,
              'Accept-Language': preferUrdu ? 'ur,en' : 'en',
            },
          )
          .timeout(_nominatimTimeout);

      if (response.statusCode != 200) {
        AppLogger.warning(
          'Nominatim reverse geocoding returned HTTP ${response.statusCode}.',
        );
        return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
      }
      if (!decoded.containsKey('address') &&
          !decoded.containsKey('display_name')) {
        return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
      }

      return _parseNominatimResponse(decoded);
    } catch (_) {
      AppLogger.info(
        'Nominatim reverse geocoding unreachable or timed out; checking fallback.',
      );
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }
  }

  ResolvedPlaceLabel _parseNominatimResponse(Map<String, dynamic> data) {
    final rawAddr = data['address'];
    final addr = rawAddr is Map
        ? Map<String, dynamic>.from(rawAddr)
        : const <String, dynamic>{};

    String? pickFirst(List<String> keys) {
      for (final k in keys) {
        final v = addr[k]?.toString().trim();
        if (v != null && v.isNotEmpty) return v;
      }
      return null;
    }

    final rawName = data['name']?.toString().trim();
    final poi = pickFirst(['amenity', 'railway', 'shop', 'tourism', 'building']);
    final road = pickFirst(['road', 'pedestrian', 'footway']);
    final neighbourhood = pickFirst([
      'neighbourhood',
      'suburb',
      'quarter',
      'residential',
      'city_district',
    ]);
    final city = pickFirst(['city', 'town', 'village', 'county', 'state_district']);
    final region = pickFirst(['state']);
    final country = pickFirst(['country']);

    final primary = poi ??
        ((rawName != null && rawName.isNotEmpty) ? rawName : null) ??
        road ??
        neighbourhood ??
        city;
    if (primary == null || primary.isEmpty) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final areaOrCity = (neighbourhood != null &&
            neighbourhood.toLowerCase() != primary.toLowerCase() &&
            city != null &&
            city.toLowerCase() != neighbourhood.toLowerCase() &&
            poi == null &&
            road != null &&
            primary.toLowerCase() == road.toLowerCase())
        ? '$neighbourhood, $city'
        : ((city != null && city.toLowerCase() != primary.toLowerCase())
            ? city
            : (neighbourhood != null &&
                    neighbourhood.toLowerCase() != primary.toLowerCase()
                ? neighbourhood
                : region));

    final bool looksLikeStationOrAmenity =
        poi != null ||
        primary.toLowerCase().contains('station') ||
        primary.toLowerCase().contains('university') ||
        primary.toLowerCase().contains('hospital');

    final String formatted;
    if (areaOrCity != null && areaOrCity.isNotEmpty) {
      formatted = looksLikeStationOrAmenity || !primary.toLowerCase().contains('chowk')
          ? 'Near $primary, $areaOrCity'
          : '$primary, $areaOrCity';
    } else {
      formatted = 'Near $primary';
    }

    return ResolvedPlaceLabel(
      displayLabel: formatted,
      neighborhood: neighbourhood ?? poi ?? primary,
      city: city,
      region: region,
      country: country,
      featureType: data['type']?.toString() ?? data['category']?.toString(),
      source: PlaceLabelSource.osmNominatim,
      resolvedAtUtc: _clock().toUtc(),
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
        'types': 'address,street,neighborhood,locality,place',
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

  static int _featureSpecificityRank(String? featureType) {
    return switch (featureType) {
      'address' => 5,
      'street' => 4,
      'neighborhood' => 3,
      'locality' => 2,
      'place' => 1,
      _ => 0,
    };
  }

  ResolvedPlaceLabel _parseGeoJsonResponse(Map<String, dynamic> geojson) {
    final features = geojson['features'];
    if (features is! List || features.isEmpty) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    Map<String, dynamic>? bestFeature;
    int bestRank = -1;
    for (final rawFeature in features) {
      if (rawFeature is! Map<String, dynamic>) continue;
      final rawProps = rawFeature['properties'];
      if (rawProps is! Map<String, dynamic>) continue;
      final rank = _featureSpecificityRank(
        rawProps['feature_type']?.toString().trim(),
      );
      if (bestFeature == null || rank > bestRank) {
        bestFeature = rawFeature;
        bestRank = rank;
      }
    }

    if (bestFeature == null) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final props = bestFeature['properties'] as Map<String, dynamic>;
    final context = props['context'] is Map<String, dynamic>
        ? props['context'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final addressName = _extractContextName(context, 'address');
    final street = _extractContextName(context, 'street');
    final neighborhood = _extractContextName(context, 'neighborhood');
    final locality = _extractContextName(context, 'locality');
    final city = _extractContextName(context, 'place');
    final region = _extractContextName(context, 'region');
    final country = _extractContextName(context, 'country');
    final featureType = props['feature_type']?.toString().trim();

    final primaryRaw = (props['name_preferred'] ?? props['name'])
        ?.toString()
        .trim();

    final bool primaryIsBareHouseNumber =
        primaryRaw != null && RegExp(r'^[0-9]+[A-Za-z-]?$').hasMatch(primaryRaw);

    String? chosenPlace;
    if (featureType == 'address' &&
        primaryIsBareHouseNumber &&
        street != null &&
        street.isNotEmpty) {
      chosenPlace = street;
    } else if (primaryRaw != null && primaryRaw.isNotEmpty) {
      chosenPlace = primaryRaw;
    } else {
      chosenPlace = street ?? addressName ?? neighborhood ?? locality ?? city ?? region;
    }

    // If Mapbox returned a broad city/place feature even though finer context exists,
    // promote the finest street/neighborhood/locality name.
    if (chosenPlace != null &&
        (featureType == 'place' ||
            (city != null && chosenPlace.toLowerCase() == city.toLowerCase()))) {
      final finerContext = street ?? neighborhood ?? locality;
      if (finerContext != null && finerContext.isNotEmpty) {
        chosenPlace = finerContext;
      }
    }

    if (chosenPlace == null || chosenPlace.isEmpty) {
      return ResolvedPlaceLabel.unresolved(resolvedAtUtc: _clock().toUtc());
    }

    final qualifier = _pickQualifier(
      chosenPlace: chosenPlace,
      featureType: featureType,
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
    String? featureType,
    String? neighborhood,
    String? locality,
    String? city,
    String? region,
  }) {
    final lowerChosen = chosenPlace.toLowerCase();
    final isStreetOrAddress = featureType == 'address' || featureType == 'street';
    final areaHint = (neighborhood != null &&
            neighborhood.isNotEmpty &&
            neighborhood.toLowerCase() != lowerChosen)
        ? neighborhood
        : ((locality != null &&
                locality.isNotEmpty &&
                locality.toLowerCase() != lowerChosen)
            ? locality
            : null);

    if (isStreetOrAddress &&
        areaHint != null &&
        city != null &&
        city.isNotEmpty &&
        city.toLowerCase() != lowerChosen &&
        city.toLowerCase() != areaHint.toLowerCase()) {
      return '$areaHint, $city';
    }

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
