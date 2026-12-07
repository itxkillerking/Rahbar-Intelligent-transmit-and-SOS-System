enum OfflineCoverageStatus {
  notDownloaded,
  mapTilesOnly,
  routingOnly,
  mapAndRoutingReady,
}

enum OfflineDownloadStage {
  idle,
  checkingPreconditions,
  downloadingStylePack,
  downloadingMapTiles,
  downloadingRoutingData,
  completed,
  canceled,
  failed,
}

/// Static definition of a selectable Pakistan city or metro corridor and its
/// real geographic bounding box inside Mapbox `TileStore`.
class OfflineRegionSpec {
  final String id;
  final String province;
  final String city;
  final String areaName;
  final String mapRegionId;
  final String routingRegionId;
  final double minLng;
  final double minLat;
  final double maxLng;
  final double maxLat;
  final int minZoom;
  final int maxZoom;
  final double estimatedMapMb;
  final double estimatedRoutingMb;
  final bool hasOfflineSearchLicense;

  const OfflineRegionSpec({
    required this.id,
    required this.province,
    required this.city,
    required this.areaName,
    required this.mapRegionId,
    required this.routingRegionId,
    required this.minLng,
    required this.minLat,
    required this.maxLng,
    required this.maxLat,
    required this.minZoom,
    required this.maxZoom,
    required this.estimatedMapMb,
    required this.estimatedRoutingMb,
    this.hasOfflineSearchLicense = false,
  });

  double get estimatedTotalMb => estimatedMapMb + estimatedRoutingMb;

  int get estimatedTotalBytes => (estimatedTotalMb * 1024 * 1024).round();

  String get displayTitle => '$city — $areaName';

  List<List<double>> get polygonRing => <List<double>>[
    <double>[minLng, minLat],
    <double>[maxLng, minLat],
    <double>[maxLng, maxLat],
    <double>[minLng, maxLat],
    <double>[minLng, minLat],
  ];
}

/// Live on-device state of an offline map & navigation package.
class OfflineMapPackage {
  final OfflineRegionSpec spec;
  final bool hasStylePack;
  final bool hasMapTiles;
  final bool hasRoutingData;
  final int actualMapBytes;
  final int actualRoutingBytes;
  final DateTime? lastUpdatedUtc;

  const OfflineMapPackage({
    required this.spec,
    this.hasStylePack = false,
    this.hasMapTiles = false,
    this.hasRoutingData = false,
    this.actualMapBytes = 0,
    this.actualRoutingBytes = 0,
    this.lastUpdatedUtc,
  });

  OfflineCoverageStatus get coverageStatus {
    if (hasMapTiles && hasRoutingData) {
      return OfflineCoverageStatus.mapAndRoutingReady;
    }
    if (hasMapTiles && !hasRoutingData) {
      return OfflineCoverageStatus.mapTilesOnly;
    }
    if (!hasMapTiles && hasRoutingData) {
      return OfflineCoverageStatus.routingOnly;
    }
    return OfflineCoverageStatus.notDownloaded;
  }

  bool get isInstalled => hasMapTiles || hasRoutingData;

  bool get canRenderOfflineMap => hasMapTiles && hasStylePack;

  bool get canCalculateOfflineRoute => hasRoutingData;

  bool get canSearchOffline => spec.hasOfflineSearchLicense;

  int get totalActualBytes => actualMapBytes + actualRoutingBytes;

  double get totalActualMb => totalActualBytes / (1024 * 1024);

  OfflineMapPackage copyWith({
    bool? hasStylePack,
    bool? hasMapTiles,
    bool? hasRoutingData,
    int? actualMapBytes,
    int? actualRoutingBytes,
    DateTime? lastUpdatedUtc,
  }) {
    return OfflineMapPackage(
      spec: spec,
      hasStylePack: hasStylePack ?? this.hasStylePack,
      hasMapTiles: hasMapTiles ?? this.hasMapTiles,
      hasRoutingData: hasRoutingData ?? this.hasRoutingData,
      actualMapBytes: actualMapBytes ?? this.actualMapBytes,
      actualRoutingBytes: actualRoutingBytes ?? this.actualRoutingBytes,
      lastUpdatedUtc: lastUpdatedUtc ?? this.lastUpdatedUtc,
    );
  }
}

class OfflineDownloadProgress {
  final String packageId;
  final OfflineDownloadStage stage;
  final double styleProgress;
  final double mapTilesProgress;
  final double routingProgress;
  final bool isUpdate;
  final String? errorMessage;

  const OfflineDownloadProgress({
    required this.packageId,
    required this.stage,
    this.styleProgress = 0.0,
    this.mapTilesProgress = 0.0,
    this.routingProgress = 0.0,
    this.isUpdate = false,
    this.errorMessage,
  });

  bool get isActive =>
      stage == OfflineDownloadStage.checkingPreconditions ||
      stage == OfflineDownloadStage.downloadingStylePack ||
      stage == OfflineDownloadStage.downloadingMapTiles ||
      stage == OfflineDownloadStage.downloadingRoutingData;

  double get overallProgress =>
      ((styleProgress * 0.15) +
              (mapTilesProgress * 0.55) +
              (routingProgress * 0.30))
          .clamp(0.0, 1.0);
}

class DeviceStorageInfo {
  static const int defaultHeadroomBytes = 250 * 1024 * 1024; // 250 MB safety

  final int availableBytes;
  final int totalBytes;
  final int requiredHeadroomBytes;

  const DeviceStorageInfo({
    required this.availableBytes,
    required this.totalBytes,
    this.requiredHeadroomBytes = defaultHeadroomBytes,
  });

  double get availableMb => availableBytes / (1024 * 1024);

  double get availableGb => availableBytes / (1024 * 1024 * 1024);

  bool canFitDownload(int estimatedBytes) {
    if (availableBytes <= 0) return false;
    return availableBytes >= (estimatedBytes + requiredHeadroomBytes);
  }
}
