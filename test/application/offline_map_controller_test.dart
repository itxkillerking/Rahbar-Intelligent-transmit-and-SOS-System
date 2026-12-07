import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rahbar/application/offline_map_controller.dart';
import 'package:rahbar/data/static/pakistan_offline_regions.dart';
import 'package:rahbar/domain/models/offline_map_package.dart';
import 'package:rahbar/domain/repositories/offline_map_repository.dart';

class FakeOfflineMapRepository implements OfflineMapRepository {
  bool validToken = true;
  bool unmeteredWifiAvailable = true;
  DeviceStorageInfo storageInfo = const DeviceStorageInfo(
    availableBytes: 2 * 1024 * 1024 * 1024, // 2 GB
    totalBytes: 64 * 1024 * 1024 * 1024,
  );

  final Map<String, OfflineMapPackage> _installedStates = {};
  int cancelCalls = 0;
  int deleteCalls = 0;
  int downloadCalls = 0;
  StreamController<OfflineDownloadProgress>? pendingDownloadController;

  void seedPackage(OfflineMapPackage package) {
    _installedStates[package.spec.id] = package;
  }

  @override
  List<OfflineRegionSpec> getCatalogue() => PakistanOfflineRegions.catalogue;

  @override
  bool hasValidAccessToken() => validToken;

  @override
  Future<DeviceStorageInfo> getDeviceStorageInfo() async => storageInfo;

  @override
  Future<bool> isUnmeteredWifiAvailable() async => unmeteredWifiAvailable;

  @override
  Future<List<OfflineMapPackage>> loadAllPackageStates() async {
    return getCatalogue().map((spec) {
      return _installedStates[spec.id] ?? OfflineMapPackage(spec: spec);
    }).toList();
  }

  @override
  Stream<OfflineDownloadProgress> downloadOrUpdatePackage(
    OfflineRegionSpec spec, {
    required bool wifiOnly,
    required bool isUpdate,
  }) {
    downloadCalls++;
    final controller = StreamController<OfflineDownloadProgress>();
    pendingDownloadController = controller;
    return controller.stream;
  }

  Future<void> completePendingDownload(
    OfflineRegionSpec spec, {
    required bool isUpdate,
  }) async {
    final controller = pendingDownloadController!;
    controller.add(
      OfflineDownloadProgress(
        packageId: spec.id,
        stage: OfflineDownloadStage.downloadingStylePack,
        styleProgress: 1.0,
        isUpdate: isUpdate,
      ),
    );
    controller.add(
      OfflineDownloadProgress(
        packageId: spec.id,
        stage: OfflineDownloadStage.downloadingMapTiles,
        styleProgress: 1.0,
        mapTilesProgress: 1.0,
        isUpdate: isUpdate,
      ),
    );
    controller.add(
      OfflineDownloadProgress(
        packageId: spec.id,
        stage: OfflineDownloadStage.downloadingRoutingData,
        styleProgress: 1.0,
        mapTilesProgress: 1.0,
        routingProgress: 1.0,
        isUpdate: isUpdate,
      ),
    );

    _installedStates[spec.id] = OfflineMapPackage(
      spec: spec,
      hasStylePack: true,
      hasMapTiles: true,
      hasRoutingData: true,
      actualMapBytes: 61 * 1024 * 1024,
      actualRoutingBytes: 17 * 1024 * 1024,
      lastUpdatedUtc: DateTime.now().toUtc(),
    );

    controller.add(
      OfflineDownloadProgress(
        packageId: spec.id,
        stage: OfflineDownloadStage.completed,
        styleProgress: 1.0,
        mapTilesProgress: 1.0,
        routingProgress: 1.0,
        isUpdate: isUpdate,
      ),
    );
    await controller.close();
  }

  @override
  Future<void> cancelActiveDownload(OfflineRegionSpec spec) async {
    cancelCalls++;
    final controller = pendingDownloadController;
    if (controller != null && !controller.isClosed) {
      controller.add(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.canceled,
          isUpdate: _installedStates.containsKey(spec.id),
        ),
      );
      await controller.close();
    }
  }

  @override
  Future<void> deletePackage(OfflineRegionSpec spec) async {
    deleteCalls++;
    _installedStates.remove(spec.id);
  }
}

void main() {
  late FakeOfflineMapRepository fakeRepo;
  late OfflineMapController controller;

  setUp(() {
    fakeRepo = FakeOfflineMapRepository();
    controller = OfflineMapController(fakeRepo);
  });

  tearDown(() {
    controller.dispose();
  });

  test('loads Pakistan province -> area catalogue and separates search rights', () async {
    await controller.ensureInitialized();

    expect(controller.state.provinces, contains('Punjab'));
    expect(controller.state.provinces, contains('Sindh'));
    expect(controller.state.selectedProvince, 'Punjab');
    expect(controller.state.selectedPackage.canSearchOffline, isFalse);
    expect(
      controller.state.selectedPackage.coverageStatus,
      OfflineCoverageStatus.notDownloaded,
    );

    controller.selectProvince('Sindh');
    expect(controller.state.selectedProvince, 'Sindh');
    expect(controller.state.selectedPackage.spec.city, 'Karachi');
  });

  test('distinguishes map-tiles-only package from map+routing package', () async {
    final lahoreSpec = fakeRepo.getCatalogue().first;
    fakeRepo.seedPackage(
      OfflineMapPackage(
        spec: lahoreSpec,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: false,
        actualMapBytes: 61 * 1024 * 1024,
      ),
    );

    await controller.ensureInitialized();
    final saved = controller.state.savedPackages.single;
    expect(saved.coverageStatus, OfflineCoverageStatus.mapTilesOnly);
    expect(saved.canRenderOfflineMap, isTrue);
    expect(saved.canCalculateOfflineRoute, isFalse);
    expect(saved.canSearchOffline, isFalse);
  });

  test('blocks download when ACCESS_TOKEN is missing', () async {
    fakeRepo.validToken = false;
    await controller.ensureInitialized();

    await controller.downloadSelectedPackage();

    expect(fakeRepo.downloadCalls, 0);
    expect(controller.state.errorMessage, contains('ACCESS_TOKEN'));
    expect(controller.state.isDownloading, isFalse);
  });

  test('blocks download when wifiOnly is true on cellular/offline', () async {
    fakeRepo.unmeteredWifiAvailable = false;
    await controller.ensureInitialized();

    await controller.downloadSelectedPackage();
    expect(fakeRepo.downloadCalls, 0);
    expect(controller.state.errorMessage, contains('Wi-Fi only'));

    controller.setWifiOnly(false);
    final downloadFuture = controller.downloadSelectedPackage();
    await Future<void>.delayed(Duration.zero);
    expect(fakeRepo.downloadCalls, 1);

    await fakeRepo.completePendingDownload(
      controller.state.selectedPackage.spec,
      isUpdate: false,
    );
    await downloadFuture;
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(
      controller.state.selectedPackage.coverageStatus,
      OfflineCoverageStatus.mapAndRoutingReady,
    );
  });

  test('blocks download when available storage is below package + 250MB headroom', () async {
    fakeRepo.storageInfo = const DeviceStorageInfo(
      availableBytes: 200 * 1024 * 1024, // 200 MB
      totalBytes: 16 * 1024 * 1024 * 1024,
    );
    await controller.ensureInitialized();

    await controller.downloadSelectedPackage();

    expect(fakeRepo.downloadCalls, 0);
    expect(controller.state.errorMessage, contains('Insufficient storage'));
  });

  test('prevents concurrent downloads and preserves existing package on update cancel', () async {
    final lahoreSpec = fakeRepo.getCatalogue().first;
    fakeRepo.seedPackage(
      OfflineMapPackage(
        spec: lahoreSpec,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: true,
        actualMapBytes: 61 * 1024 * 1024,
        actualRoutingBytes: 17 * 1024 * 1024,
      ),
    );
    await controller.ensureInitialized();

    await controller.updatePackage(lahoreSpec);
    expect(controller.state.isDownloading, isTrue);
    expect(fakeRepo.downloadCalls, 1);

    // Attempt second concurrent download while first is active
    controller.selectProvince('Sindh');
    await controller.downloadSelectedPackage();
    expect(fakeRepo.downloadCalls, 1);
    expect(controller.state.errorMessage, contains('already in progress'));

    // Cancel update and ensure previously installed Lahore package stays intact
    await controller.cancelDownload();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(fakeRepo.cancelCalls, 1);
    expect(controller.state.isDownloading, isFalse);
    expect(controller.state.savedPackages.length, 1);
    expect(
      controller.state.savedPackages.first.coverageStatus,
      OfflineCoverageStatus.mapAndRoutingReady,
    );
  });

  test('deletes saved package cleanly', () async {
    final lahoreSpec = fakeRepo.getCatalogue().first;
    fakeRepo.seedPackage(
      OfflineMapPackage(
        spec: lahoreSpec,
        hasStylePack: true,
        hasMapTiles: true,
        hasRoutingData: true,
      ),
    );
    await controller.ensureInitialized();
    expect(controller.state.savedPackages.length, 1);

    await controller.deletePackage(lahoreSpec);
    expect(fakeRepo.deleteCalls, 1);
    expect(controller.state.savedPackages, isEmpty);
  });
}
