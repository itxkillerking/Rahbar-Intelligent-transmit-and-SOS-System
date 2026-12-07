import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../core/logging/app_logger.dart';
import '../../domain/models/routing_models.dart';
import '../../domain/services/connectivity_service.dart';
import '../../domain/services/destination_search_service.dart';
import 'offline_pakistan_gazetteer.dart';

const String _defaultMapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

class MapboxDestinationSearchService implements DestinationSearchService {
  static const Duration _requestTimeout = Duration(seconds: 5);
  static const String _pakistanBbox = '60.87,23.63,77.84,37.09';
  static const Map<String, String> _osmHeaders = <String, String>{
    'User-Agent': 'RAHBAR-Safety-App/1.0 (Android)',
    'Accept-Language': 'en',
  };

  final http.Client _httpClient;
  final ConnectivityService _connectivityService;
  final OfflinePakistanGazetteer _offlineGazetteer;
  final String _accessToken;
  final Uuid _uuid;

  String? _sessionToken;

  MapboxDestinationSearchService({
    required http.Client httpClient,
    required ConnectivityService connectivityService,
    required OfflinePakistanGazetteer offlineGazetteer,
    String? accessToken,
    Uuid uuid = const Uuid(),
  })  : _httpClient = httpClient,
        _connectivityService = connectivityService,
        _offlineGazetteer = offlineGazetteer,
        _accessToken = accessToken ?? _defaultMapboxAccessToken,
        _uuid = uuid;

  String get currentSessionToken => _sessionToken ??= _uuid.v4();

  @override
  void resetSession() {
    _sessionToken = _uuid.v4();
  }

  @override
  Future<List<DestinationSuggestion>> suggest({
    required String query,
    double? proximityLat,
    double? proximityLng,
    int limit = 6,
  }) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) return const [];

    bool isConnected = false;
    try {
      final conn = await _connectivityService.checkConnectivity();
      isConnected = conn.isNotEmpty && !conn.contains(ConnectivityResult.none);
    } catch (_) {
      isConnected = false;
    }

    if (!isConnected) {
      return _searchOfflineGazetteer(
        query: trimmed,
        proximityLat: proximityLat,
        proximityLng: proximityLng,
        limit: limit,
      );
    }

    final Future<List<DestinationSuggestion>?> mapboxFuture =
        _accessToken.trim().isNotEmpty
            ? _queryMapboxSuggest(
                query: trimmed,
                proximityLat: proximityLat,
                proximityLng: proximityLng,
                limit: limit,
              )
            : Future<List<DestinationSuggestion>?>.value(null);

    final Future<List<DestinationSuggestion>?> photonFuture = _queryPhotonSearch(
      query: trimmed,
      proximityLat: proximityLat,
      proximityLng: proximityLng,
      limit: limit,
    );

    final Future<List<DestinationSuggestion>?> nominatimFuture =
        _queryNominatimSearch(
          query: trimmed,
          proximityLat: proximityLat,
          proximityLng: proximityLng,
          limit: limit < 8 ? 8 : limit,
        );

    final results = await Future.wait<List<DestinationSuggestion>?>(
      <Future<List<DestinationSuggestion>?>>[
        mapboxFuture,
        photonFuture,
        nominatimFuture,
      ],
    );

    final mapboxList = results[0];
    final photonList = results[1];
    final nominatimList = results[2];

    bool anyOnlineSucceeded =
        mapboxList != null || photonList != null || nominatimList != null;

    var merged = _mergeOnlineSuggestions(
      query: trimmed,
      suggestions: <DestinationSuggestion>[
        ...?nominatimList,
        ...?photonList,
        ...?mapboxList,
      ],
      proximityLat: proximityLat,
      proximityLng: proximityLng,
      limit: limit,
    );

    // Smart abbreviation / city fallback (e.g. "UOL", "LUMS") when initial online hits < 2.
    if (merged.length < 2 &&
        (proximityLat != null || trimmed.length <= 6)) {
      String? cityBias;
      if (proximityLat != null && proximityLng != null) {
        final nearLabel = await _offlineGazetteer.lookupNearest(
          latitude: proximityLat,
          longitude: proximityLng,
        );
        cityBias = nearLabel.city?.trim();
      }
      final fallbackQuery = (cityBias != null &&
              cityBias.isNotEmpty &&
              !trimmed.toLowerCase().contains(cityBias.toLowerCase()))
          ? '$trimmed $cityBias'
          : '$trimmed, Pakistan';

      final fallbackNominatim = await _queryNominatimSearch(
        query: fallbackQuery,
        proximityLat: proximityLat,
        proximityLng: proximityLng,
        limit: limit < 8 ? 8 : limit,
      );
      if (fallbackNominatim != null) {
        anyOnlineSucceeded = true;
        merged = _mergeOnlineSuggestions(
          query: trimmed,
          suggestions: <DestinationSuggestion>[
            ...merged,
            ...fallbackNominatim,
          ],
          proximityLat: proximityLat,
          proximityLng: proximityLng,
          limit: limit,
        );
      }
    }

    // Use OfflinePakistanGazetteer strictly offline or when ALL online providers fail.
    if (!anyOnlineSucceeded) {
      return _searchOfflineGazetteer(
        query: trimmed,
        proximityLat: proximityLat,
        proximityLng: proximityLng,
        limit: limit,
      );
    }

    return merged;
  }

  Future<List<DestinationSuggestion>?> _queryMapboxSuggest({
    required String query,
    double? proximityLat,
    double? proximityLng,
    required int limit,
  }) async {
    // Omit restrictive `types` filter so Mapbox returns POIs, universities, streets & blocks.
    final params = <String, String>{
      'q': query,
      'access_token': _accessToken,
      'session_token': currentSessionToken,
      'country': 'PK',
      'language': 'en',
      'limit': limit.toString(),
    };
    if (proximityLat != null && proximityLng != null) {
      params['proximity'] =
          '${proximityLng.toStringAsFixed(6)},${proximityLat.toStringAsFixed(6)}';
    }

    final uri = Uri.https('api.mapbox.com', '/search/searchbox/v1/suggest', params);

    try {
      final response = await _httpClient.get(uri).timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.warning(
          'Mapbox Search suggest failed with HTTP ${response.statusCode}.',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        AppLogger.warning('Mapbox Search suggest returned malformed JSON.');
        return null;
      }
      final rawList = decoded['suggestions'];
      if (rawList is! List) return const [];

      final suggestions = <DestinationSuggestion>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final id = map['mapbox_id']?.toString().trim() ?? '';
        final name = map['name']?.toString().trim() ?? '';
        if (id.isEmpty || name.isEmpty) continue;
        suggestions.add(
          DestinationSuggestion(
            id: id,
            name: name,
            fullAddress: map['full_address']?.toString().trim(),
            placeFormatted: map['place_formatted']?.toString().trim(),
            featureType: map['feature_type']?.toString().trim(),
            isOfflineResult: false,
            providerTag: 'mapbox',
          ),
        );
      }
      return suggestions;
    } catch (e) {
      AppLogger.warning('Mapbox Search suggest error (${e.runtimeType}).');
      return null;
    }
  }

  Future<List<DestinationSuggestion>?> _queryPhotonSearch({
    required String query,
    double? proximityLat,
    double? proximityLng,
    required int limit,
  }) async {
    final params = <String, String>{
      'q': query,
      'limit': limit.toString(),
      'lang': 'en',
      'bbox': _pakistanBbox,
    };
    if (proximityLat != null && proximityLng != null) {
      params['lat'] = proximityLat.toStringAsFixed(6);
      params['lon'] = proximityLng.toStringAsFixed(6);
    }

    final uri = Uri.https('photon.komoot.io', '/api', params);

    try {
      final response = await _httpClient
          .get(uri, headers: _osmHeaders)
          .timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.warning(
          'Photon search failed with HTTP ${response.statusCode}.',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        AppLogger.warning('Photon search returned malformed JSON.');
        return null;
      }
      final rawFeatures = decoded['features'];
      if (rawFeatures is! List) return const [];

      final suggestions = <DestinationSuggestion>[];
      for (final rawFeature in rawFeatures) {
        if (rawFeature is! Map) continue;
        final feature = Map<String, dynamic>.from(rawFeature);
        final geometry = feature['geometry'];
        if (geometry is! Map) continue;
        final pt = LatLngPoint.fromGeoJsonCoordinate(geometry['coordinates']);
        if (pt == null) continue;

        final rawProps = feature['properties'];
        if (rawProps is! Map) continue;
        final props = Map<String, dynamic>.from(rawProps);

        final street = props['street']?.toString().trim();
        final district = props['district']?.toString().trim();
        final locality = props['locality']?.toString().trim();
        final city = props['city']?.toString().trim();
        final county = props['county']?.toString().trim();
        final state = props['state']?.toString().trim();

        final rawName = props['name']?.toString().trim();
        final name = (rawName != null && rawName.isNotEmpty)
            ? rawName
            : (street ?? district ?? locality ?? city ?? '');
        if (name.isEmpty) continue;

        final areaParts = <String>[];
        for (final part in [street, district ?? locality, city ?? county, state]) {
          if (part != null &&
              part.isNotEmpty &&
              part.toLowerCase() != name.toLowerCase() &&
              !areaParts.any((p) => p.toLowerCase() == part.toLowerCase())) {
            areaParts.add(part);
          }
        }
        final formattedArea = areaParts.join(', ');
        final featureType =
            props['osm_value']?.toString().trim() ??
            props['type']?.toString().trim();
        final osmId = props['osm_id']?.toString() ?? name;

        suggestions.add(
          DestinationSuggestion(
            id: 'photon:$osmId:${pt.latitude.toStringAsFixed(4)},${pt.longitude.toStringAsFixed(4)}',
            name: name,
            fullAddress: formattedArea.isNotEmpty ? formattedArea : null,
            placeFormatted: formattedArea.isNotEmpty ? formattedArea : null,
            featureType: featureType,
            directLat: pt.latitude,
            directLng: pt.longitude,
            latitude: pt.latitude,
            longitude: pt.longitude,
            isOfflineResult: false,
            providerTag: 'photon',
          ),
        );
      }
      return suggestions;
    } catch (e) {
      AppLogger.warning('Photon search error (${e.runtimeType}).');
      return null;
    }
  }

  Future<List<DestinationSuggestion>?> _queryNominatimSearch({
    required String query,
    double? proximityLat,
    double? proximityLng,
    required int limit,
  }) async {
    final params = <String, String>{
      'q': query,
      'format': 'jsonv2',
      'addressdetails': '1',
      'countrycodes': 'pk',
      'limit': limit.toString(),
    };
    if (proximityLat != null && proximityLng != null) {
      final minLng = (proximityLng - 0.30).toStringAsFixed(4);
      final maxLng = (proximityLng + 0.30).toStringAsFixed(4);
      final maxLat = (proximityLat + 0.25).toStringAsFixed(4);
      final minLat = (proximityLat - 0.25).toStringAsFixed(4);
      params['viewbox'] = '$minLng,$maxLat,$maxLng,$minLat';
      params['bounded'] = '0';
    }

    final uri = Uri.https('nominatim.openstreetmap.org', '/search', params);

    try {
      final response = await _httpClient
          .get(uri, headers: _osmHeaders)
          .timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.warning(
          'Nominatim search failed with HTTP ${response.statusCode}.',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        AppLogger.warning('Nominatim search returned non-list JSON.');
        return null;
      }

      final suggestions = <DestinationSuggestion>[];
      for (final rawItem in decoded) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        final lat = double.tryParse(item['lat']?.toString() ?? '');
        final lng = double.tryParse(item['lon']?.toString() ?? '');
        if (lat == null || lng == null) continue;

        final displayName = item['display_name']?.toString().trim() ?? '';
        final rawName = item['name']?.toString().trim();
        final firstSegment = displayName
            .split(',')
            .map((e) => e.trim())
            .firstWhere((e) => e.isNotEmpty, orElse: () => '');
        final name = (rawName != null && rawName.isNotEmpty)
            ? rawName
            : firstSegment;
        if (name.isEmpty) continue;

        final rawAddress = item['address'];
        final areaParts = <String>[];
        if (rawAddress is Map) {
          final addr = Map<String, dynamic>.from(rawAddress);
          for (final key in [
            'road',
            'neighbourhood',
            'suburb',
            'city_district',
            'city',
            'town',
            'county',
            'state',
          ]) {
            final part = addr[key]?.toString().trim();
            if (part != null &&
                part.isNotEmpty &&
                part.toLowerCase() != name.toLowerCase() &&
                !areaParts.any((p) => p.toLowerCase() == part.toLowerCase())) {
              areaParts.add(part);
            }
          }
        }
        final formattedArea = areaParts.isNotEmpty
            ? areaParts.join(', ')
            : displayName
                .split(',')
                .map((e) => e.trim())
                .skip(1)
                .take(3)
                .join(', ');

        final featureType =
            item['type']?.toString().trim() ??
            item['category']?.toString().trim();
        final placeId = item['place_id']?.toString() ?? name;

        suggestions.add(
          DestinationSuggestion(
            id: 'nominatim:$placeId:${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}',
            name: name,
            fullAddress: formattedArea.isNotEmpty ? formattedArea : null,
            placeFormatted: formattedArea.isNotEmpty ? formattedArea : null,
            featureType: featureType,
            directLat: lat,
            directLng: lng,
            latitude: lat,
            longitude: lng,
            isOfflineResult: false,
            providerTag: 'nominatim',
          ),
        );
      }
      return suggestions;
    } catch (e) {
      AppLogger.warning('Nominatim search error (${e.runtimeType}).');
      return null;
    }
  }

  List<DestinationSuggestion> _mergeOnlineSuggestions({
    required String query,
    required List<DestinationSuggestion> suggestions,
    double? proximityLat,
    double? proximityLng,
    required int limit,
  }) {
    final normalizedQuery = query.toLowerCase();

    final deduped = <DestinationSuggestion>[];
    final seenKeys = <String>{};
    for (final s in suggestions) {
      final normName = s.name.trim().toLowerCase();
      final subtitleSource =
          (s.fullAddress != null && s.fullAddress!.trim().isNotEmpty)
              ? s.fullAddress!
              : (s.placeFormatted ?? '');
      final areaKey = subtitleSource
          .split(',')
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .take(2)
          .join('|');
      final key = '$normName::$areaKey';
      if (seenKeys.add(key)) {
        deduped.add(s);
      }
    }

    int scoreSuggestion(DestinationSuggestion s) {
      int score = 0;
      final lowerName = s.name.toLowerCase();
      final lowerSub = s.displaySubtitle.toLowerCase();
      if (lowerName == normalizedQuery) {
        score += 130;
      } else if (lowerName.startsWith(normalizedQuery)) {
        score += 85;
      } else if (_matchesAbbreviation(s.name, normalizedQuery)) {
        score += 95;
      } else if (lowerName.contains(normalizedQuery)) {
        score += 60;
      } else if (lowerSub.contains(normalizedQuery)) {
        score += 25;
      }

      final ft = (s.featureType ?? '').toLowerCase();
      if (ft == 'place' || ft == 'city' || ft == 'region' || ft == 'administrative') {
        score -= 20;
      } else if (ft == 'university' ||
          ft == 'college' ||
          ft == 'hospital' ||
          ft == 'restaurant' ||
          ft == 'poi' ||
          ft == 'campus') {
        score += 30;
      } else if (ft.isNotEmpty) {
        score += 18;
      }

      // Direct coordinates resolve instantaneously without /retrieve.
      if (s.hasDirectCoordinates) {
        score += 10;
      }

      if (proximityLat != null &&
          proximityLng != null &&
          s.effectiveLat != null &&
          s.effectiveLng != null) {
        final distKm = _haversineKm(
          proximityLat,
          proximityLng,
          s.effectiveLat!,
          s.effectiveLng!,
        );
        if (distKm < 10) {
          score += 36;
        } else if (distKm < 35) {
          score += 22;
        } else if (distKm < 100) {
          score += 8;
        }
      }
      return score;
    }

    deduped.sort((a, b) => scoreSuggestion(b).compareTo(scoreSuggestion(a)));
    return deduped.take(limit).toList();
  }

  static bool _matchesAbbreviation(String placeName, String queryLower) {
    if (queryLower.length < 2 || queryLower.length > 6) return false;
    final words = placeName
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.length < 2) return false;
    final allInitials = words.map((w) => w[0]).join();
    if (allInitials.contains(queryLower)) return true;
    final contentInitials = words
        .where((w) => w != 'of' && w != 'and' && w != 'the' && w != 'for')
        .map((w) => w[0])
        .join();
    return contentInitials.contains(queryLower);
  }

  static double _haversineKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusKm = 6371.0;
    final dLat = (lat2 - lat1) * (pi / 180.0);
    final dLng = (lng2 - lng1) * (pi / 180.0);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * (pi / 180.0)) *
            cos(lat2 * (pi / 180.0)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    return earthRadiusKm * (2 * atan2(sqrt(a), sqrt(1 - a)));
  }

  Future<List<DestinationSuggestion>> _searchOfflineGazetteer({
    required String query,
    double? proximityLat,
    double? proximityLng,
    required int limit,
  }) async {
    final matches = await _offlineGazetteer.searchByName(
      query,
      nearLat: proximityLat,
      nearLng: proximityLng,
      limit: limit,
    );
    return matches.map((m) {
      final e = m.entry;
      return DestinationSuggestion(
        id: 'offline:${e.name}:${e.latitude.toStringAsFixed(4)},${e.longitude.toStringAsFixed(4)}',
        name: e.name,
        placeFormatted: m.areaLabel,
        featureType: e.featureCode,
        directLat: e.latitude,
        directLng: e.longitude,
        latitude: e.latitude,
        longitude: e.longitude,
        isOfflineResult: true,
        providerTag: 'offline',
      );
    }).toList();
  }

  @override
  Future<SelectedDestination?> retrieve(DestinationSuggestion suggestion) async {
    final directLat = suggestion.effectiveLat;
    final directLng = suggestion.effectiveLng;
    if (directLat != null && directLng != null) {
      resetSession();
      return SelectedDestination(
        name: suggestion.name,
        displayLabel: suggestion.displayLabel,
        latitude: directLat,
        longitude: directLng,
        isOfflineResult: suggestion.isOfflineResult,
      );
    }

    if (_accessToken.trim().isEmpty) return null;

    final token = currentSessionToken;
    final uri = Uri.https(
      'api.mapbox.com',
      '/search/searchbox/v1/retrieve/${Uri.encodeComponent(suggestion.id)}',
      <String, String>{
        'session_token': token,
        'access_token': _accessToken,
      },
    );

    try {
      final response = await _httpClient.get(uri).timeout(_requestTimeout);
      if (response.statusCode != 200) {
        AppLogger.warning(
          'Mapbox Search retrieve failed with HTTP ${response.statusCode}.',
        );
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final features = decoded['features'];
      if (features is! List || features.isEmpty) return null;
      final first = features.first;
      if (first is! Map) return null;
      final featureMap = Map<String, dynamic>.from(first);

      double? lat;
      double? lng;
      final geometry = featureMap['geometry'];
      if (geometry is Map) {
        final pt = LatLngPoint.fromGeoJsonCoordinate(geometry['coordinates']);
        if (pt != null) {
          lat = pt.latitude;
          lng = pt.longitude;
        }
      }

      final props = featureMap['properties'];
      String resolvedName = suggestion.name;
      String? placeFormatted = suggestion.placeFormatted;
      if (props is Map) {
        final rawName =
            (props['name_preferred'] ?? props['name'])?.toString().trim();
        if (rawName != null && rawName.isNotEmpty) {
          resolvedName = rawName;
        }
        final rawFormatted = props['place_formatted']?.toString().trim();
        if (rawFormatted != null && rawFormatted.isNotEmpty) {
          placeFormatted = rawFormatted;
        }
        if ((lat == null || lng == null) && props['coordinates'] is Map) {
          final coords = props['coordinates'] as Map;
          lat ??= (coords['latitude'] as num?)?.toDouble();
          lng ??= (coords['longitude'] as num?)?.toDouble();
        }
      }

      if (lat == null || lng == null) return null;

      resetSession();
      final resolvedLabel = (placeFormatted != null &&
              placeFormatted.isNotEmpty &&
              !placeFormatted
                  .toLowerCase()
                  .startsWith(resolvedName.toLowerCase()))
          ? '$resolvedName, $placeFormatted'
          : resolvedName;

      return SelectedDestination(
        name: resolvedName,
        displayLabel: resolvedLabel,
        latitude: lat,
        longitude: lng,
        isOfflineResult: false,
      );
    } catch (e) {
      AppLogger.warning('Mapbox Search retrieve error (${e.runtimeType}).');
      return null;
    }
  }
}
