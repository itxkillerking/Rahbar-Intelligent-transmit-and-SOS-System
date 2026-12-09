import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import '../../domain/models/place_label.dart';

class OfflineGazetteerEntry {
  final String name;
  final double latitude;
  final double longitude;
  final String admin1Code;
  final String featureCode;
  final int population;

  const OfflineGazetteerEntry({
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.admin1Code,
    required this.featureCode,
    required this.population,
  });

  bool get isUrbanSection => featureCode == 'PPLX';

  bool get isCitySeat =>
      featureCode == 'PPLC' ||
      featureCode == 'PPLA' ||
      featureCode == 'PPLA2';
}

/// Curated priority entry for high-density urban hubs, chowks, and transit stations.
class _CuratedHub {
  final String name;
  final String city;
  final String region;
  final double latitude;
  final double longitude;

  const _CuratedHub({
    required this.name,
    required this.city,
    required this.region,
    required this.latitude,
    required this.longitude,
  });
}

/// Offline nearest-neighbor lookup backed by GeoNames Pakistan (PK.zip, CC BY 4.0)
/// plus curated Lahore neighborhood/station priority anchors within 2 km.
class OfflinePakistanGazetteer {
  static const String assetPath = 'assets/data/pakistan_places_offline.json';
  static const double maxLookupRadiusMeters = 25000.0;
  static const double nearPlaceMaxRadiusMeters = 2500.0;
  static const double curatedHubPriorityRadiusMeters = 2000.0;
  static const double urbanSectionPriorityRadiusMeters = 2500.0;
  static const double localPlacePriorityRadiusMeters = 2500.0;
  static const double parentCityMaxRadiusMeters = 40000.0;
  static const double _bucketDegrees = 0.2;

  static const List<_CuratedHub> _curatedLahoreHubs = <_CuratedHub>[
    _CuratedHub(name: 'Bhobtian Chowk', city: 'Lahore', region: 'Punjab', latitude: 31.3915, longitude: 74.2422),
    _CuratedHub(name: 'University of Lahore (UOL)', city: 'Lahore', region: 'Punjab', latitude: 31.3906, longitude: 74.2414),
    _CuratedHub(name: 'Raiwind Road', city: 'Lahore', region: 'Punjab', latitude: 31.4180, longitude: 74.2300),
    _CuratedHub(name: 'Valencia Town', city: 'Lahore', region: 'Punjab', latitude: 31.4044, longitude: 74.2548),
    _CuratedHub(name: 'Lake City', city: 'Lahore', region: 'Punjab', latitude: 31.3578, longitude: 74.2412),
    _CuratedHub(name: 'Bahria Town', city: 'Lahore', region: 'Punjab', latitude: 31.3679, longitude: 74.1818),
    _CuratedHub(name: 'Thokar Niaz Baig', city: 'Lahore', region: 'Punjab', latitude: 31.4882, longitude: 74.2389),
    _CuratedHub(name: 'Ali Town Station', city: 'Lahore', region: 'Punjab', latitude: 31.4795, longitude: 74.2355),
    _CuratedHub(name: 'Canal View', city: 'Lahore', region: 'Punjab', latitude: 31.5003, longitude: 74.2636),
    _CuratedHub(name: 'Wahdat Road', city: 'Lahore', region: 'Punjab', latitude: 31.5086, longitude: 74.2830),
    _CuratedHub(name: 'Awan Town', city: 'Lahore', region: 'Punjab', latitude: 31.5150, longitude: 74.2890),
    _CuratedHub(name: 'Sabzazar', city: 'Lahore', region: 'Punjab', latitude: 31.5190, longitude: 74.2945),
    _CuratedHub(name: 'Samanabad', city: 'Lahore', region: 'Punjab', latitude: 31.5356, longitude: 74.3036),
    _CuratedHub(name: 'Gulshan-e-Ravi', city: 'Lahore', region: 'Punjab', latitude: 31.5453, longitude: 74.2995),
    _CuratedHub(name: 'Chauburji', city: 'Lahore', region: 'Punjab', latitude: 31.5528, longitude: 74.3106),
    _CuratedHub(name: 'MAO College', city: 'Lahore', region: 'Punjab', latitude: 31.5588, longitude: 74.3136),
    _CuratedHub(name: 'Anarkali', city: 'Lahore', region: 'Punjab', latitude: 31.5682, longitude: 74.3107),
    _CuratedHub(name: 'Lakshmi Chowk', city: 'Lahore', region: 'Punjab', latitude: 31.5689, longitude: 74.3210),
    _CuratedHub(name: 'Lahore Railway Station', city: 'Lahore', region: 'Punjab', latitude: 31.5762, longitude: 74.3358),
    _CuratedHub(name: 'Sultanpura Station', city: 'Lahore', region: 'Punjab', latitude: 31.5818, longitude: 74.3510),
    _CuratedHub(name: 'UET Lahore', city: 'Lahore', region: 'Punjab', latitude: 31.5795, longitude: 74.3568),
    _CuratedHub(name: 'Shalamar', city: 'Lahore', region: 'Punjab', latitude: 31.5844, longitude: 74.3821),
    _CuratedHub(name: 'Begampura', city: 'Lahore', region: 'Punjab', latitude: 31.5825, longitude: 74.3662),
    _CuratedHub(name: 'Ghoray Shah', city: 'Lahore', region: 'Punjab', latitude: 31.5810, longitude: 74.3435),
    _CuratedHub(name: 'Mughalpura', city: 'Lahore', region: 'Punjab', latitude: 31.5642, longitude: 74.3612),
    _CuratedHub(name: 'Garhi Shahu', city: 'Lahore', region: 'Punjab', latitude: 31.5635, longitude: 74.3388),
    _CuratedHub(name: 'Gulberg', city: 'Lahore', region: 'Punjab', latitude: 31.5155, longitude: 74.3485),
    _CuratedHub(name: 'Liberty Market', city: 'Lahore', region: 'Punjab', latitude: 31.5112, longitude: 74.3426),
    _CuratedHub(name: 'Kalma Chowk', city: 'Lahore', region: 'Punjab', latitude: 31.5036, longitude: 74.3315),
    _CuratedHub(name: 'Model Town', city: 'Lahore', region: 'Punjab', latitude: 31.4836, longitude: 74.3247),
    _CuratedHub(name: 'Johar Town', city: 'Lahore', region: 'Punjab', latitude: 31.4697, longitude: 74.2728),
    _CuratedHub(name: 'Allama Iqbal Town', city: 'Lahore', region: 'Punjab', latitude: 31.5115, longitude: 74.2865),
    _CuratedHub(name: 'Wapda Town', city: 'Lahore', region: 'Punjab', latitude: 31.4342, longitude: 74.2655),
    _CuratedHub(name: 'DHA Phase 1', city: 'Lahore', region: 'Punjab', latitude: 31.4785, longitude: 74.3825),
    _CuratedHub(name: 'DHA Phase 3', city: 'Lahore', region: 'Punjab', latitude: 31.4718, longitude: 74.3748),
    _CuratedHub(name: 'DHA Phase 5', city: 'Lahore', region: 'Punjab', latitude: 31.4660, longitude: 74.4060),
    _CuratedHub(name: 'LUMS (DHA Phase 5)', city: 'Lahore', region: 'Punjab', latitude: 31.4707, longitude: 74.4095),
    _CuratedHub(name: 'DHA Phase 6', city: 'Lahore', region: 'Punjab', latitude: 31.4692, longitude: 74.4420),
    _CuratedHub(name: 'DHA Phase 8', city: 'Lahore', region: 'Punjab', latitude: 31.4930, longitude: 74.4420),
    _CuratedHub(name: 'Cavalry Ground', city: 'Lahore', region: 'Punjab', latitude: 31.5015, longitude: 74.3672),
    _CuratedHub(name: 'Lahore Cantt', city: 'Lahore', region: 'Punjab', latitude: 31.5350, longitude: 74.3850),
    _CuratedHub(name: 'Ichhra', city: 'Lahore', region: 'Punjab', latitude: 31.5317, longitude: 74.3186),
    _CuratedHub(name: 'Shadman', city: 'Lahore', region: 'Punjab', latitude: 31.5393, longitude: 74.3292),
    _CuratedHub(name: 'Shahdara', city: 'Lahore', region: 'Punjab', latitude: 31.6228, longitude: 74.2830),
    _CuratedHub(name: 'Gajjumata', city: 'Lahore', region: 'Punjab', latitude: 31.3788, longitude: 74.3596),
  ];

  final Future<String> Function() _loadAssetJson;
  final DateTime Function() _clock;
  final bool? _enableCuratedHubsOverride;

  bool _loaded = false;
  Future<void>? _loadingFuture;
  Map<String, String> _admin1Names = const {};
  final Map<int, List<OfflineGazetteerEntry>> _latBuckets = {};
  final List<OfflineGazetteerEntry> _majorCities = [];

  OfflinePakistanGazetteer({
    Future<String> Function()? loadAssetJson,
    DateTime Function()? clock,
    bool? enableCuratedHubs,
  })  : _loadAssetJson = loadAssetJson ?? (() => rootBundle.loadString(assetPath)),
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _enableCuratedHubsOverride = enableCuratedHubs;

  bool get _useCuratedHubs =>
      _enableCuratedHubsOverride ?? (_majorCities.length > 5);

  bool get isLoaded => _loaded;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loadingFuture ??= _loadInternal();
    try {
      await _loadingFuture;
    } finally {
      if (!_loaded) {
        _loadingFuture = null;
      }
    }
  }

  Future<void> _loadInternal() async {
    try {
      final raw = await _loadAssetJson();
      if (raw.trim().isEmpty) {
        _loaded = true;
        return;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _loaded = true;
        return;
      }

      final rawAdmin1 = decoded['admin1'];
      if (rawAdmin1 is Map) {
        _admin1Names = {
          for (final entry in rawAdmin1.entries)
            entry.key.toString(): entry.value.toString(),
        };
      }

      final rawPlaces = decoded['places'];
      if (rawPlaces is List) {
        for (final row in rawPlaces) {
          if (row is! List || row.length < 5) continue;
          final name = row[0]?.toString().trim() ?? '';
          final lat = (row[1] as num?)?.toDouble();
          final lng = (row[2] as num?)?.toDouble();
          if (name.isEmpty || lat == null || lng == null) continue;

          final admin1Code = row[3]?.toString() ?? '';
          final featureCode = row[4]?.toString() ?? 'PPL';
          final pop = row.length >= 6 ? ((row[5] as num?)?.toInt() ?? 0) : 0;

          final entry = OfflineGazetteerEntry(
            name: name,
            latitude: lat,
            longitude: lng,
            admin1Code: admin1Code,
            featureCode: featureCode,
            population: pop,
          );

          final bucket = _latBucket(lat);
          _latBuckets.putIfAbsent(bucket, () => []).add(entry);

          if (entry.isCitySeat && pop >= 20000) {
            _majorCities.add(entry);
          }
        }
      }
      _loaded = true;
    } catch (_) {
      // Missing asset in isolated widget/unit test scopes leaves dataset empty safely.
      _loaded = true;
    }
  }

  Future<ResolvedPlaceLabel> lookupNearest({
    required double latitude,
    required double longitude,
  }) async {
    await ensureLoaded();

    // 1. Check curated Lahore chowks/neighborhoods/stations within 2.0 km first.
    if (_useCuratedHubs) {
      _CuratedHub? bestHub;
      double bestHubMeters = double.infinity;
      for (final hub in _curatedLahoreHubs) {
        if ((hub.latitude - latitude).abs() > 0.03 ||
            (hub.longitude - longitude).abs() > 0.03) {
          continue;
        }
        final meters = _haversineMeters(
          latitude,
          longitude,
          hub.latitude,
          hub.longitude,
        );
        if (meters <= curatedHubPriorityRadiusMeters && meters < bestHubMeters) {
          bestHubMeters = meters;
          bestHub = hub;
        }
      }
      if (bestHub != null) {
        return ResolvedPlaceLabel(
          displayLabel: 'Near ${bestHub.name}, ${bestHub.city}',
          neighborhood: bestHub.name,
          city: bestHub.city,
          region: bestHub.region,
          country: 'Pakistan',
          featureType: 'PPLX',
          source: PlaceLabelSource.approvedDataset,
          resolvedAtUtc: _clock().toUtc(),
        );
      }
    }

    if (_latBuckets.isEmpty) {
      return const ResolvedPlaceLabel.unresolved();
    }

    // 2. Check raw GeoNames entries within strict 2.5 km max radius for "Near [place]".
    final centerBucket = _latBucket(latitude);
    OfflineGazetteerEntry? nearestNearAny;
    double nearestNearAnyMeters = double.infinity;

    OfflineGazetteerEntry? nearestUrban;
    double nearestUrbanMeters = double.infinity;

    OfflineGazetteerEntry? nearestLocalPpl;
    double nearestLocalPplMeters = double.infinity;

    for (int b = centerBucket - 1; b <= centerBucket + 1; b++) {
      final candidates = _latBuckets[b];
      if (candidates == null) continue;
      for (final candidate in candidates) {
        if ((candidate.latitude - latitude).abs() > 0.04 ||
            (candidate.longitude - longitude).abs() > 0.05) {
          continue;
        }
        final meters = _haversineMeters(
          latitude,
          longitude,
          candidate.latitude,
          candidate.longitude,
        );
        if (meters > nearPlaceMaxRadiusMeters) continue;

        if (meters < nearestNearAnyMeters) {
          nearestNearAnyMeters = meters;
          nearestNearAny = candidate;
        }
        if (candidate.isUrbanSection &&
            meters <= urbanSectionPriorityRadiusMeters &&
            meters < nearestUrbanMeters) {
          nearestUrbanMeters = meters;
          nearestUrban = candidate;
        }
        if (!candidate.isUrbanSection &&
            !candidate.isCitySeat &&
            meters <= localPlacePriorityRadiusMeters &&
            meters < nearestLocalPplMeters) {
          nearestLocalPplMeters = meters;
          nearestLocalPpl = candidate;
        }
      }
    }

    final OfflineGazetteerEntry? chosen = nearestUrban ??
        ((nearestNearAny != null &&
                nearestNearAny.isCitySeat &&
                nearestLocalPpl != null)
            ? nearestLocalPpl
            : nearestNearAny);

    if (chosen != null) {
      final regionName = _admin1Names[chosen.admin1Code];
      String? parentCity;
      if (chosen.isUrbanSection || chosen.featureCode == 'PPL') {
        parentCity = _findNearestParentCity(
          latitude: chosen.latitude,
          longitude: chosen.longitude,
          excludeName: chosen.name,
        );
      }

      final qualifier = parentCity ??
          (chosen.name.toLowerCase() == regionName?.toLowerCase()
              ? null
              : regionName);

      final displayLabel = (qualifier != null && qualifier.isNotEmpty)
          ? 'Near ${chosen.name}, $qualifier'
          : 'Near ${chosen.name}';

      return ResolvedPlaceLabel(
        displayLabel: displayLabel,
        neighborhood: chosen.isUrbanSection ? chosen.name : null,
        city: parentCity ?? (chosen.isCitySeat ? chosen.name : null),
        region: regionName,
        country: 'Pakistan',
        featureType: chosen.featureCode,
        source: PlaceLabelSource.approvedDataset,
        resolvedAtUtc: _clock().toUtc(),
      );
    }

    // 3. No place within 2.5 km: fall back honestly to "[City], [Province]" within 25 km (NO "Near").
    OfflineGazetteerEntry? fallbackCity;
    double fallbackCityMeters = double.infinity;
    for (final city in _majorCities) {
      if ((city.latitude - latitude).abs() > 0.30 ||
          (city.longitude - longitude).abs() > 0.35) {
        continue;
      }
      final meters = _haversineMeters(
        latitude,
        longitude,
        city.latitude,
        city.longitude,
      );
      if (meters <= maxLookupRadiusMeters && meters < fallbackCityMeters) {
        fallbackCityMeters = meters;
        fallbackCity = city;
      }
    }

    if (fallbackCity != null) {
      final regionName = _admin1Names[fallbackCity.admin1Code];
      final label = (regionName != null &&
              regionName.isNotEmpty &&
              regionName.toLowerCase() != fallbackCity.name.toLowerCase())
          ? '${fallbackCity.name}, $regionName'
          : fallbackCity.name;
      return ResolvedPlaceLabel(
        displayLabel: label,
        city: fallbackCity.name,
        region: regionName,
        country: 'Pakistan',
        featureType: fallbackCity.featureCode,
        source: PlaceLabelSource.approvedDataset,
        resolvedAtUtc: _clock().toUtc(),
      );
    }

    return const ResolvedPlaceLabel.unresolved();
  }

  /// Offline area search across GeoNames Pakistan entries (zero network calls).
  Future<List<({OfflineGazetteerEntry entry, String areaLabel})>> searchByName(
    String query, {
    double? nearLat,
    double? nearLng,
    int limit = 6,
  }) async {
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty || limit <= 0) return const [];

    await ensureLoaded();
    if (_latBuckets.isEmpty) return const [];

    final scored = <({
      OfflineGazetteerEntry entry,
      int matchRank,
      double? distMeters,
    })>[];

    for (final bucket in _latBuckets.values) {
      for (final entry in bucket) {
        final lowerName = entry.name.toLowerCase();
        final int rank;
        if (lowerName == trimmed) {
          rank = 0;
        } else if (lowerName.startsWith(trimmed)) {
          rank = 1;
        } else if (lowerName.contains(trimmed)) {
          rank = 2;
        } else {
          continue;
        }
        final dist = (nearLat != null && nearLng != null)
            ? _haversineMeters(nearLat, nearLng, entry.latitude, entry.longitude)
            : null;
        scored.add((entry: entry, matchRank: rank, distMeters: dist));
      }
    }

    scored.sort((a, b) {
      final rankCmp = a.matchRank.compareTo(b.matchRank);
      if (rankCmp != 0) return rankCmp;
      if (a.distMeters != null && b.distMeters != null) {
        return a.distMeters!.compareTo(b.distMeters!);
      }
      return b.entry.population.compareTo(a.entry.population);
    });

    final results = <({OfflineGazetteerEntry entry, String areaLabel})>[];
    final seen = <String>{};
    for (final item in scored) {
      final e = item.entry;
      final regionName = _admin1Names[e.admin1Code];
      String? parentCity;
      if (e.isUrbanSection || e.featureCode == 'PPL') {
        parentCity = _findNearestParentCity(
          latitude: e.latitude,
          longitude: e.longitude,
          excludeName: e.name,
        );
      }
      final qualifier = parentCity ??
          (e.name.toLowerCase() == regionName?.toLowerCase()
              ? null
              : regionName);
      final label = (qualifier != null && qualifier.isNotEmpty)
          ? '${e.name}, $qualifier'
          : e.name;
      final dedupKey = label.toLowerCase();
      if (!seen.add(dedupKey)) continue;
      results.add((entry: e, areaLabel: label));
      if (results.length >= limit) break;
    }
    return results;
  }

  String? _findNearestParentCity({
    required double latitude,
    required double longitude,
    required String excludeName,
  }) {
    OfflineGazetteerEntry? best;
    double bestMeters = double.infinity;

    for (final city in _majorCities) {
      if (city.name.toLowerCase() == excludeName.toLowerCase()) continue;
      if ((city.latitude - latitude).abs() > 0.4 ||
          (city.longitude - longitude).abs() > 0.5) {
        continue;
      }
      final meters = _haversineMeters(
        latitude,
        longitude,
        city.latitude,
        city.longitude,
      );
      if (meters <= parentCityMaxRadiusMeters && meters < bestMeters) {
        bestMeters = meters;
        best = city;
      }
    }
    return best?.name;
  }

  static int _latBucket(double lat) => (lat / _bucketDegrees).floor();

  static double _haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusMeters = 6371000.0;
    final dLat = (lat2 - lat1) * (pi / 180.0);
    final dLng = (lng2 - lng1) * (pi / 180.0);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * (pi / 180.0)) *
            cos(lat2 * (pi / 180.0)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    return earthRadiusMeters * (2 * atan2(sqrt(a), sqrt(1 - a)));
  }
}
