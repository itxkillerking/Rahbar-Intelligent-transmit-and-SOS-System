import '../models/offline_map_package.dart';
import '../models/routing_models.dart';

enum OfflineCoverageAssessment {
  covered,
  packageMissing,
  outsideCoverage,
}

class OfflineCoverageResult {
  final OfflineCoverageAssessment status;
  final OfflineMapPackage? coveringPackage;

  const OfflineCoverageResult({
    required this.status,
    this.coveringPackage,
  });

  bool get isCovered => status == OfflineCoverageAssessment.covered;
}

bool _containsCoordinate(OfflineRegionSpec spec, LatLngPoint point) {
  return point.latitude >= spec.minLat &&
      point.latitude <= spec.maxLat &&
      point.longitude >= spec.minLng &&
      point.longitude <= spec.maxLng;
}

/// Evaluates whether offline turn-by-turn routing packages on-device cover both
/// [originLatLng] and [destinationLatLng].
///
/// Packages with map tiles only (`hasRoutingData == false`) are never treated
/// as ready for offline navigation.
OfflineCoverageResult checkOfflineCoverage(
  LatLngPoint? originLatLng,
  LatLngPoint? destinationLatLng,
  List<OfflineMapPackage> installedRegions,
) {
  final routingReadyPackages = installedRegions
      .where((pkg) => pkg.hasRoutingData)
      .toList(growable: false);

  if (routingReadyPackages.isEmpty) {
    return const OfflineCoverageResult(
      status: OfflineCoverageAssessment.packageMissing,
    );
  }

  if (originLatLng == null && destinationLatLng == null) {
    return OfflineCoverageResult(
      status: OfflineCoverageAssessment.covered,
      coveringPackage: routingReadyPackages.first,
    );
  }

  if (originLatLng == null && destinationLatLng != null) {
    for (final pkg in routingReadyPackages) {
      if (_containsCoordinate(pkg.spec, destinationLatLng)) {
        return OfflineCoverageResult(
          status: OfflineCoverageAssessment.covered,
          coveringPackage: pkg,
        );
      }
    }
    return const OfflineCoverageResult(
      status: OfflineCoverageAssessment.outsideCoverage,
    );
  }

  final originCovering = routingReadyPackages
      .where((pkg) => _containsCoordinate(pkg.spec, originLatLng!))
      .toList(growable: false);

  if (originCovering.isEmpty) {
    return const OfflineCoverageResult(
      status: OfflineCoverageAssessment.packageMissing,
    );
  }

  if (destinationLatLng == null) {
    return OfflineCoverageResult(
      status: OfflineCoverageAssessment.covered,
      coveringPackage: originCovering.first,
    );
  }

  for (final pkg in originCovering) {
    if (_containsCoordinate(pkg.spec, destinationLatLng)) {
      return OfflineCoverageResult(
        status: OfflineCoverageAssessment.covered,
        coveringPackage: pkg,
      );
    }
  }

  return const OfflineCoverageResult(
    status: OfflineCoverageAssessment.outsideCoverage,
  );
}
