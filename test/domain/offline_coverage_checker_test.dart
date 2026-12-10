import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/data/static/pakistan_offline_regions.dart';
import 'package:rahbar/domain/models/offline_map_package.dart';
import 'package:rahbar/domain/models/routing_models.dart';
import 'package:rahbar/domain/services/offline_coverage_checker.dart';

void main() {
  const lahoreSpec = OfflineRegionSpec(
    id: 'pk-punjab-lahore',
    province: 'Punjab',
    city: 'Lahore',
    areaName: 'Lahore Metro',
    mapRegionId: 'lahore-tiles',
    routingRegionId: 'lahore-routing',
    minLng: 74.15,
    minLat: 31.32,
    maxLng: 74.52,
    maxLat: 31.66,
    minZoom: 10,
    maxZoom: 16,
    estimatedMapMb: 45.0,
    estimatedRoutingMb: 28.0,
  );

  const originInsideLahore = LatLngPoint(latitude: 31.5204, longitude: 74.3587);
  const destInsideLahore = LatLngPoint(latitude: 31.4707, longitude: 74.4095);
  const destOutsideLahore = LatLngPoint(latitude: 32.1877, longitude: 74.1945); // Gujranwala
  const originInKarachi = LatLngPoint(latitude: 24.8607, longitude: 67.0011);

  test('returns covered when origin and destination fall inside a downloaded pack with routing data', () {
    const readyLahore = OfflineMapPackage(
      spec: lahoreSpec,
      hasStylePack: true,
      hasMapTiles: true,
      hasRoutingData: true,
    );

    final result = checkOfflineCoverage(
      originInsideLahore,
      destInsideLahore,
      const [readyLahore],
    );

    expect(result.status, OfflineCoverageAssessment.covered);
    expect(result.isCovered, isTrue);
    expect(result.coveringPackage?.spec.id, 'pk-punjab-lahore');
  });

  test('returns packageMissing when no routing pack is downloaded or only map-tiles-only pack exists', () {
    const mapOnlyLahore = OfflineMapPackage(
      spec: lahoreSpec,
      hasStylePack: true,
      hasMapTiles: true,
      hasRoutingData: false,
    );

    final emptyResult = checkOfflineCoverage(
      originInsideLahore,
      destInsideLahore,
      const [],
    );
    expect(emptyResult.status, OfflineCoverageAssessment.packageMissing);
    expect(emptyResult.isCovered, isFalse);

    final mapOnlyResult = checkOfflineCoverage(
      originInsideLahore,
      destInsideLahore,
      const [mapOnlyLahore],
    );
    expect(mapOnlyResult.status, OfflineCoverageAssessment.packageMissing);
    expect(mapOnlyResult.isCovered, isFalse);
  });

  test('returns outsideCoverage when destination falls outside downloaded routing bounds', () {
    const readyLahore = OfflineMapPackage(
      spec: lahoreSpec,
      hasStylePack: true,
      hasMapTiles: true,
      hasRoutingData: true,
    );

    final result = checkOfflineCoverage(
      originInsideLahore,
      destOutsideLahore,
      const [readyLahore],
    );

    expect(result.status, OfflineCoverageAssessment.outsideCoverage);
    expect(result.isCovered, isFalse);
  });

  test('returns packageMissing when user origin itself is outside all downloaded routing packages', () {
    const readyLahore = OfflineMapPackage(
      spec: lahoreSpec,
      hasStylePack: true,
      hasMapTiles: true,
      hasRoutingData: true,
    );

    final result = checkOfflineCoverage(
      originInKarachi,
      null,
      const [readyLahore],
    );

    expect(result.status, OfflineCoverageAssessment.packageMissing);
    expect(result.isCovered, isFalse);
  });

  test('catalogue includes full Greater Lahore District, Kasur District, and Sheikhupura District bounds', () {
    final lahore = PakistanOfflineRegions.findById('lahore_greater_metro');
    final kasur = PakistanOfflineRegions.findById('kasur_district');
    final sheikhupura = PakistanOfflineRegions.findById('sheikhupura_district');

    expect(lahore, isNotNull);
    expect(kasur, isNotNull);
    expect(sheikhupura, isNotNull);

    final readyPackages = [
      OfflineMapPackage(
        spec: lahore!,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: true,
      ),
      OfflineMapPackage(
        spec: kasur!,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: true,
      ),
      OfflineMapPackage(
        spec: sheikhupura!,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: true,
      ),
    ];

    // UOL / Bhobtian Chowk (South Lahore) -> Thokar Niaz Baig
    expect(
      checkOfflineCoverage(
        const LatLngPoint(latitude: 31.3910, longitude: 74.2410),
        const LatLngPoint(latitude: 31.4697, longitude: 74.2728),
        readyPackages,
      ).isCovered,
      isTrue,
    );

    // Kasur City -> Pattoki
    expect(
      checkOfflineCoverage(
        const LatLngPoint(latitude: 31.1179, longitude: 74.4408),
        const LatLngPoint(latitude: 31.0249, longitude: 73.8479),
        readyPackages,
      ).coveringPackage?.spec.id,
      'kasur_district',
    );

    // Sheikhupura City -> Muridke
    expect(
      checkOfflineCoverage(
        const LatLngPoint(latitude: 31.7167, longitude: 73.9850),
        const LatLngPoint(latitude: 31.8020, longitude: 74.2550),
        readyPackages,
      ).coveringPackage?.spec.id,
      'sheikhupura_district',
    );
  });
}
