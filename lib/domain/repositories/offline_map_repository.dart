import '../models/offline_map_package.dart';

abstract class OfflineMapRepository {
  List<OfflineRegionSpec> getCatalogue();

  bool hasValidAccessToken();

  Future<List<OfflineMapPackage>> loadAllPackageStates();

  Future<DeviceStorageInfo> getDeviceStorageInfo();

  Future<bool> isUnmeteredWifiAvailable();

  Stream<OfflineDownloadProgress> downloadOrUpdatePackage(
    OfflineRegionSpec spec, {
    required bool wifiOnly,
    required bool isUpdate,
  });

  Future<void> cancelActiveDownload(OfflineRegionSpec spec);

  Future<void> deletePackage(OfflineRegionSpec spec);
}
