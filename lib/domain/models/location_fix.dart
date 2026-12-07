const double kPakistanFallbackLatitude = 30.3753;
const double kPakistanFallbackLongitude = 69.3451;
const double kPakistanFallbackZoom = 4.8;
const double kLiveGpsZoom = 16.0;
const double kWeakAccuracyThresholdMeters = 35.0;

enum LocationPermissionState {
  grantedFine,
  grantedApproximate,
  denied,
  permanentlyDenied,
}

enum TrackingSessionStatus {
  idle,
  active,
  paused,
  permissionRequired,
  approximateOnly,
  locationDisabled,
  error,
}

class LocationReadinessStatus {
  final LocationPermissionState permissionState;
  final bool isLocationEnabled;
  final bool hasNotificationPermission;
  final bool isServiceRunning;
  final bool isPaused;
  final String? errorCode;

  const LocationReadinessStatus({
    this.permissionState = LocationPermissionState.denied,
    this.isLocationEnabled = false,
    this.hasNotificationPermission = false,
    this.isServiceRunning = false,
    this.isPaused = false,
    this.errorCode,
  });

  bool get hasAnyPermission =>
      permissionState == LocationPermissionState.grantedFine ||
      permissionState == LocationPermissionState.grantedApproximate;

  bool get isApproximateOnly =>
      permissionState == LocationPermissionState.grantedApproximate;

  bool get isReadyForTracking => hasAnyPermission && isLocationEnabled;

  LocationReadinessStatus copyWith({
    LocationPermissionState? permissionState,
    bool? isLocationEnabled,
    bool? hasNotificationPermission,
    bool? isServiceRunning,
    bool? isPaused,
    String? errorCode,
    bool clearErrorCode = false,
  }) {
    return LocationReadinessStatus(
      permissionState: permissionState ?? this.permissionState,
      isLocationEnabled: isLocationEnabled ?? this.isLocationEnabled,
      hasNotificationPermission:
          hasNotificationPermission ?? this.hasNotificationPermission,
      isServiceRunning: isServiceRunning ?? this.isServiceRunning,
      isPaused: isPaused ?? this.isPaused,
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
    );
  }
}

class LocationFix {
  final double latitude;
  final double longitude;
  final double? accuracyMeters;
  final double? altitudeMeters;
  final double? speedMetersPerSec;
  final double? headingDegrees;
  final DateTime timestamp;
  final String provider;
  final bool isMock;

  const LocationFix({
    required this.latitude,
    required this.longitude,
    this.accuracyMeters,
    this.altitudeMeters,
    this.speedMetersPerSec,
    this.headingDegrees,
    required this.timestamp,
    this.provider = 'unknown',
    this.isMock = false,
  });

  bool get isWeakSignal =>
      accuracyMeters != null && accuracyMeters! > kWeakAccuracyThresholdMeters;

  double? get speedKmh =>
      speedMetersPerSec == null ? null : speedMetersPerSec! * 3.6;

  LocationFix copyWith({
    double? speedMetersPerSec,
  }) {
    return LocationFix(
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      altitudeMeters: altitudeMeters,
      speedMetersPerSec: speedMetersPerSec ?? this.speedMetersPerSec,
      headingDegrees: headingDegrees,
      timestamp: timestamp,
      provider: provider,
      isMock: isMock,
    );
  }

  String get formattedCoordinates {
    final latDir = latitude >= 0 ? 'N' : 'S';
    final lngDir = longitude >= 0 ? 'E' : 'W';
    return '${latitude.abs().toStringAsFixed(4)}° $latDir, ${longitude.abs().toStringAsFixed(4)}° $lngDir';
  }

  factory LocationFix.fromMap(Map<dynamic, dynamic> map) {
    final rawLat = (map['latitude'] as num?)?.toDouble() ?? 0.0;
    final rawLng = (map['longitude'] as num?)?.toDouble() ?? 0.0;
    final timestampMs = (map['timestampMs'] as num?)?.toInt();

    return LocationFix(
      latitude: rawLat,
      longitude: rawLng,
      accuracyMeters: (map['accuracyMeters'] as num?)?.toDouble(),
      altitudeMeters: (map['altitudeMeters'] as num?)?.toDouble(),
      speedMetersPerSec: (map['speedMetersPerSec'] as num?)?.toDouble(),
      headingDegrees: (map['headingDegrees'] as num?)?.toDouble(),
      timestamp: timestampMs != null
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs)
          : DateTime.now(),
      provider: (map['provider'] as String?) ?? 'unknown',
      isMock: (map['isMock'] as bool?) ?? false,
    );
  }
}
