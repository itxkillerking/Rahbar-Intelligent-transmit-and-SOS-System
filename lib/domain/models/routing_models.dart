import 'dart:convert';

enum TravelMode {
  autoArrow('auto_arrow'),
  train('train'),
  bus('bus'),
  bike('bike'),
  car('car');

  final String key;
  const TravelMode(this.key);

  static TravelMode fromKey(String? raw) {
    for (final mode in TravelMode.values) {
      if (mode.key == raw) return mode;
    }
    return TravelMode.autoArrow;
  }
}

class LatLngPoint {
  final double latitude;
  final double longitude;

  const LatLngPoint({
    required this.latitude,
    required this.longitude,
  });

  List<double> toGeoJsonCoordinate() => <double>[longitude, latitude];

  static LatLngPoint? fromGeoJsonCoordinate(dynamic raw) {
    if (raw is! List || raw.length < 2) return null;
    final lng = (raw[0] as num?)?.toDouble();
    final lat = (raw[1] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return LatLngPoint(latitude: lat, longitude: lng);
  }
}

class DestinationSuggestion {
  final String id;
  final String name;
  final String? fullAddress;
  final String? placeFormatted;
  final String? featureType;
  final double? directLat;
  final double? directLng;
  final double? latitude;
  final double? longitude;
  final bool isOfflineResult;
  final String providerTag;

  const DestinationSuggestion({
    required this.id,
    required this.name,
    this.fullAddress,
    this.placeFormatted,
    this.featureType,
    this.directLat,
    this.directLng,
    this.latitude,
    this.longitude,
    this.isOfflineResult = false,
    this.providerTag = 'mapbox',
  });

  double? get effectiveLat => directLat ?? latitude;
  double? get effectiveLng => directLng ?? longitude;
  bool get hasDirectCoordinates => effectiveLat != null && effectiveLng != null;

  String get displaySubtitle {
    final addr = fullAddress?.trim();
    if (addr != null && addr.isNotEmpty) return addr;
    final formatted = placeFormatted?.trim();
    if (formatted != null && formatted.isNotEmpty) return formatted;
    return isOfflineResult ? 'Offline Pakistan gazetteer' : '';
  }

  String get displayLabel {
    final formatted = placeFormatted?.trim();
    if (formatted != null &&
        formatted.isNotEmpty &&
        !formatted.toLowerCase().startsWith(name.toLowerCase())) {
      return '$name, $formatted';
    }
    return name;
  }
}

class SelectedDestination {
  final String name;
  final String displayLabel;
  final double latitude;
  final double longitude;
  final bool isOfflineResult;

  const SelectedDestination({
    required this.name,
    required this.displayLabel,
    required this.latitude,
    required this.longitude,
    this.isOfflineResult = false,
  });
}

class CalculatedRouteResult {
  final List<LatLngPoint> coordinates;
  final String geometryJson;
  final double distanceMeters;
  final double durationSeconds;
  final String routerOrigin;

  const CalculatedRouteResult({
    required this.coordinates,
    required this.geometryJson,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.routerOrigin,
  });

  static String encodeLineStringGeometry(List<LatLngPoint> points) {
    return jsonEncode(<String, dynamic>{
      'type': 'LineString',
      'coordinates': points.map((p) => p.toGeoJsonCoordinate()).toList(),
    });
  }

  static List<LatLngPoint> decodeGeometryCoordinates(String geometryJson) {
    try {
      final decoded = jsonDecode(geometryJson);
      if (decoded is Map<String, dynamic>) {
        final rawCoords = decoded['coordinates'];
        if (rawCoords is List) {
          final parsed = <LatLngPoint>[];
          for (final item in rawCoords) {
            final pt = LatLngPoint.fromGeoJsonCoordinate(item);
            if (pt != null) parsed.add(pt);
          }
          return parsed;
        }
      }
    } catch (_) {}
    return const <LatLngPoint>[];
  }
}
