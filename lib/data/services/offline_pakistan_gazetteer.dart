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

/// Offline nearest-neighbor lookup backed by GeoNames Pakistan (PK.zip, CC BY 4.0).
class OfflinePakistanGazetteer {
  static const String assetPath = 'assets/data/pakistan_places_offline.json';
  static const double maxLookupRadiusMeters = 15000.0;
  static const double urbanSectionPriorityRadiusMeters = 5000.0;
  static const double localPlacePriorityRadiusMeters = 5000.0;
  static const double parentCityMaxRadiusMeters = 40000.0;
  static const double _bucketDegrees = 0.2;

  final Future<String> Function() _loadAssetJson;
  final DateTime Function() _clock;

  bool _loaded = false;
  Future<void>? _loadingFuture;
  Map<String, String> _admin1Names = const {};
  final Map<int, List<OfflineGazetteerEntry>> _latBuckets = {};
  final List<OfflineGazetteerEntry> _majorCities = [];

  OfflinePakistanGazetteer({
    Future<String> Function()? loadAssetJson,
    DateTime Function()? clock,
  })  : _loadAssetJson = loadAssetJson ?? (() => rootBundle.loadString(assetPath)),
        _clock = clock ?? (() => DateTime.now().toUtc());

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
    if (_latBuckets.isEmpty) {
      return const ResolvedPlaceLabel.unresolved();
    }

    final centerBucket = _latBucket(latitude);
    OfflineGazetteerEntry? nearestAny;
    double nearestAnyMeters = double.infinity;

    OfflineGazetteerEntry? nearestUrban;
    double nearestUrbanMeters = double.infinity;

    OfflineGazetteerEntry? nearestLocalPpl;
    double nearestLocalPplMeters = double.infinity;

    for (int b = centerBucket - 1; b <= centerBucket + 1; b++) {
      final candidates = _latBuckets[b];
      if (candidates == null) continue;
      for (final candidate in candidates) {
        // Fast bounding-box reject before trigonometry (~0.15 deg).
        if ((candidate.latitude - latitude).abs() > 0.16 ||
            (candidate.longitude - longitude).abs() > 0.22) {
          continue;
        }
        final meters = _haversineMeters(
          latitude,
          longitude,
          candidate.latitude,
          candidate.longitude,
        );
        if (meters > maxLookupRadiusMeters) continue;

        if (meters < nearestAnyMeters) {
          nearestAnyMeters = meters;
          nearestAny = candidate;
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

    // Prefer nearby PPLX urban neighborhood (<=5km), then local PPL (<=5km) over
    // broad PPLC/PPLA/PPLA2 city-center markers so offline lookups stay specific.
    final OfflineGazetteerEntry? chosen = nearestUrban ??
        ((nearestAny != null && nearestAny.isCitySeat && nearestLocalPpl != null)
            ? nearestLocalPpl
            : nearestAny);
    if (chosen == null) {
      return const ResolvedPlaceLabel.unresolved();
    }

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
