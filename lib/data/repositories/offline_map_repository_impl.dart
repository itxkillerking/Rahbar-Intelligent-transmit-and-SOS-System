import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/offline_map_package.dart';
import '../../domain/repositories/offline_map_repository.dart';
import '../../domain/services/connectivity_service.dart';
import '../static/pakistan_offline_regions.dart';

const String _mapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

class OfflineMapRepositoryImpl implements OfflineMapRepository {
  static const String _styleUri = MapboxStyles.STANDARD;
  static const String _prefsKey = 'rahbar_offline_packages_v1';
  static const String _cachedSummaryPrefsKey =
      'rahbar_offline_packages_summary_v1';

  static const MethodChannel _navChannel = MethodChannel(
    'rahbar/offline_navigation',
  );
  static const EventChannel _navProgressChannel = EventChannel(
    'rahbar/offline_navigation/progress',
  );

  final ConnectivityService _connectivityService;

  OfflineManager? _offlineManager;
  TileStore? _tileStore;

  String? _activePackageId;
  bool _cancelRequested = false;
  bool _preserveExistingOnCancel = false;
  OfflineRegionSpec? _activeSpec;

  OfflineMapRepositoryImpl({required ConnectivityService connectivityService})
    : _connectivityService = connectivityService;

  @override
  List<OfflineRegionSpec> getCatalogue() => PakistanOfflineRegions.catalogue;

  @override
  bool hasValidAccessToken() => _mapboxAccessToken.isNotEmpty;

  static String describeDownloadError(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('750') ||
        lower.contains('tile limit') ||
        lower.contains('tile count') ||
        lower.contains('tilecount') ||
        lower.contains('limitexceeded') ||
        lower.contains('limit_exceeded') ||
        lower.contains('tileregionerror') ||
        lower.contains('quota')) {
      return 'Mapbox offline tile limit (750 tiles) reached on this device. Please delete an unused offline map region and try again.';
    }
    return raw;
  }

  Future<({OfflineManager offlineManager, TileStore tileStore})>
  _ensureStores() async {
    final offlineManager = _offlineManager ?? await OfflineManager.create();
    final tileStore = _tileStore ?? await TileStore.createDefault();
    await tileStore.setDiskQuota(null);
    _offlineManager = offlineManager;
    _tileStore = tileStore;
    return (offlineManager: offlineManager, tileStore: tileStore);
  }

  static List<OfflineMapPackage> decodeCachedPackagesFromPrefs(
    SharedPreferences prefs,
  ) {
    final catalogue = PakistanOfflineRegions.catalogue;
    Map<String, dynamic> summaryMap = const <String, dynamic>{};
    final rawSummary = prefs.getString(_cachedSummaryPrefsKey);
    if (rawSummary != null && rawSummary.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSummary);
        if (decoded is Map<String, dynamic>) {
          summaryMap = decoded;
        }
      } catch (_) {}
    }

    Map<String, dynamic> timestamps = const <String, dynamic>{};
    final rawTimestamps = prefs.getString(_prefsKey);
    if (rawTimestamps != null && rawTimestamps.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTimestamps);
        if (decoded is Map<String, dynamic>) {
          timestamps = decoded;
        }
      } catch (_) {}
    }

    final bool anyStylePackCached = summaryMap.values.any(
      (v) => v is Map && v['hasStylePack'] == true,
    );

    return catalogue.map((spec) {
      final entry = summaryMap[spec.id];
      final tsRaw = timestamps[spec.id]?.toString();
      final ts = tsRaw != null ? DateTime.tryParse(tsRaw)?.toUtc() : null;
      if (entry is Map) {
        final hasStylePack = entry['hasStylePack'] == true;
        final hasMapTiles = entry['hasMapTiles'] == true;
        final hasRoutingData = entry['hasRoutingData'] == true;
        final actualMapBytes =
            (entry['actualMapBytes'] as num?)?.toInt() ?? 0;
        final actualRoutingBytes =
            (entry['actualRoutingBytes'] as num?)?.toInt() ?? 0;
        final entryTsRaw = entry['lastUpdatedUtc']?.toString();
        final entryTs = entryTsRaw != null
            ? DateTime.tryParse(entryTsRaw)?.toUtc()
            : ts;
        return OfflineMapPackage(
          spec: spec,
          hasStylePack: hasStylePack,
          hasMapTiles: hasMapTiles,
          hasRoutingData: hasRoutingData,
          actualMapBytes: actualMapBytes,
          actualRoutingBytes: actualRoutingBytes,
          lastUpdatedUtc: (hasMapTiles || hasRoutingData) ? entryTs : null,
        );
      }

      if (ts != null) {
        return OfflineMapPackage(
          spec: spec,
          hasStylePack: anyStylePackCached,
          hasMapTiles: true,
          hasRoutingData: true,
          lastUpdatedUtc: ts,
        );
      }
      return OfflineMapPackage(spec: spec, hasStylePack: anyStylePackCached);
    }).toList();
  }

  Future<void> _saveCachedSummary(List<OfflineMapPackage> packages) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{};
      for (final pkg in packages) {
        if (pkg.hasStylePack || pkg.hasMapTiles || pkg.hasRoutingData) {
          payload[pkg.spec.id] = <String, dynamic>{
            'hasStylePack': pkg.hasStylePack,
            'hasMapTiles': pkg.hasMapTiles,
            'hasRoutingData': pkg.hasRoutingData,
            'actualMapBytes': pkg.actualMapBytes,
            'actualRoutingBytes': pkg.actualRoutingBytes,
            if (pkg.lastUpdatedUtc != null)
              'lastUpdatedUtc': pkg.lastUpdatedUtc!.toIso8601String(),
          };
        }
      }
      await prefs.setString(_cachedSummaryPrefsKey, jsonEncode(payload));
    } catch (_) {}
  }

  Future<Map<String, DateTime>> _readTimestampMetadata() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return <String, DateTime>{};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final result = <String, DateTime>{};
      for (final entry in decoded.entries) {
        final parsed = DateTime.tryParse(entry.value.toString());
        if (parsed != null) {
          result[entry.key] = parsed.toUtc();
        }
      }
      return result;
    } catch (_) {
      return <String, DateTime>{};
    }
  }

  Future<void> _savePackageTimestamp(
    String packageId,
    DateTime? timestampUtc,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await _readTimestampMetadata();
    if (timestampUtc == null) {
      current.remove(packageId);
    } else {
      current[packageId] = timestampUtc.toUtc();
    }
    final encoded = <String, String>{
      for (final entry in current.entries)
        entry.key: entry.value.toIso8601String(),
    };
    await prefs.setString(_prefsKey, jsonEncode(encoded));
  }

  @override
  Future<List<OfflineMapPackage>> loadAllPackageStates() async {
    final timestamps = await _readTimestampMetadata();
    final catalogue = getCatalogue();

    bool hasStylePack = false;
    bool tileStoreReadSucceeded = false;
    bool nativeReadSucceeded = false;
    final tileRegionsById = <String, ({int count, int sizeBytes})>{};

    try {
      final stores = await _ensureStores();
      final stylePacks = await stores.offlineManager.allStylePacks();
      hasStylePack = stylePacks.any((s) => s.styleURI == _styleUri);

      final regions = await stores.tileStore.allTileRegions();
      tileStoreReadSucceeded = true;
      for (final region in regions) {
        final key = region.id.trim().toLowerCase();
        tileRegionsById[key] = (
          count: region.completedResourceCount,
          sizeBytes: region.completedResourceSize,
        );
      }
    } catch (e) {
      debugPrint('TileStore inspection skipped or unavailable: $e');
    }

    // Reconcile against native TileStore listing as backup/verification.
    try {
      final nativeRegions = await _navChannel.invokeListMethod<dynamic>(
        'listRoutingRegions',
      );
      if (nativeRegions != null) {
        nativeReadSucceeded = true;
        for (final item in nativeRegions) {
          if (item is Map) {
            final id = item['regionId'] as String?;
            final count =
                (item['completedResourceCount'] as num?)?.toInt() ?? 0;
            final size =
                (item['completedResourceSize'] as num?)?.toInt() ?? 0;
            if (id != null) {
              final key = id.trim().toLowerCase();
              final existing = tileRegionsById[key];
              if (existing == null ||
                  (existing.count == 0 && existing.sizeBytes == 0)) {
                tileRegionsById[key] = (count: count, sizeBytes: size);
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Native listRoutingRegions check skipped: $e');
    }

    if (!tileStoreReadSucceeded && !nativeReadSucceeded) {
      try {
        final prefs = await SharedPreferences.getInstance();
        return decodeCachedPackagesFromPrefs(prefs);
      } catch (_) {}
    }

    final packages = catalogue.map((spec) {
      final mapInfo = tileRegionsById[spec.mapRegionId.trim().toLowerCase()];
      final routingInfo =
          tileRegionsById[spec.routingRegionId.trim().toLowerCase()];
      final hasMapTiles =
          mapInfo != null && (mapInfo.count > 0 || mapInfo.sizeBytes > 0);
      final hasRoutingData =
          routingInfo != null &&
          (routingInfo.count > 0 || routingInfo.sizeBytes > 0);

      return OfflineMapPackage(
        spec: spec,
        hasStylePack: hasStylePack,
        hasMapTiles: hasMapTiles,
        hasRoutingData: hasRoutingData,
        actualMapBytes: hasMapTiles ? mapInfo.sizeBytes : 0,
        actualRoutingBytes: hasRoutingData ? routingInfo.sizeBytes : 0,
        lastUpdatedUtc: (hasMapTiles || hasRoutingData)
            ? (timestamps[spec.id] ?? DateTime.now().toUtc())
            : null,
      );
    }).toList();
    unawaited(_saveCachedSummary(packages));
    return packages;
  }

  @override
  Future<DeviceStorageInfo> getDeviceStorageInfo() async {
    try {
      final info = await _navChannel.invokeMapMethod<String, dynamic>(
        'getDeviceStorageInfo',
      );
      final available = (info?['availableBytes'] as num?)?.toInt() ?? 0;
      final total = (info?['totalBytes'] as num?)?.toInt() ?? 0;
      return DeviceStorageInfo(availableBytes: available, totalBytes: total);
    } catch (e) {
      debugPrint('Device storage info unavailable: $e');
      return const DeviceStorageInfo(availableBytes: 0, totalBytes: 0);
    }
  }

  @override
  Future<bool> isUnmeteredWifiAvailable() async {
    final results = await _connectivityService.checkConnectivity();
    final hasUnmeteredTransport =
        results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
    if (!hasUnmeteredTransport) {
      return false;
    }

    try {
      final net = await _navChannel.invokeMapMethod<String, dynamic>(
        'isActiveNetworkMetered',
      );
      if (net != null) {
        final isConnected = net['isConnected'] == true;
        final isMetered = net['isMetered'] == true;
        final hasWifiOrEth =
            net['hasWifi'] == true || net['hasEthernet'] == true;
        if (!isConnected || isMetered || !hasWifiOrEth) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Metered check fallback to connectivity_plus: $e');
    }

    return true;
  }

  @override
  Stream<OfflineDownloadProgress> downloadOrUpdatePackage(
    OfflineRegionSpec spec, {
    required bool wifiOnly,
    required bool isUpdate,
  }) {
    final controller = StreamController<OfflineDownloadProgress>();

    unawaited(
      _executeDownload(
        controller: controller,
        spec: spec,
        wifiOnly: wifiOnly,
        isUpdate: isUpdate,
      ),
    );

    return controller.stream;
  }

  Future<void> _executeDownload({
    required StreamController<OfflineDownloadProgress> controller,
    required OfflineRegionSpec spec,
    required bool wifiOnly,
    required bool isUpdate,
  }) async {
    void emit(OfflineDownloadProgress progress) {
      if (!controller.isClosed) {
        controller.add(progress);
      }
    }

    if (_activePackageId != null) {
      emit(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.failed,
          isUpdate: isUpdate,
          errorMessage: 'Another offline package download is already active.',
        ),
      );
      await controller.close();
      return;
    }

    if (!hasValidAccessToken()) {
      emit(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.failed,
          isUpdate: isUpdate,
          errorMessage:
              'Mapbox ACCESS_TOKEN is missing. Launch with --dart-define=ACCESS_TOKEN=pk...',
        ),
      );
      await controller.close();
      return;
    }

    StreamSubscription<dynamic>? routingProgressSub;
    double styleProg = 0.0;
    double mapProg = 0.0;
    double routingProg = 0.0;

    _activePackageId = spec.id;
    _activeSpec = spec;
    _cancelRequested = false;

    try {
      emit(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.checkingPreconditions,
          isUpdate: isUpdate,
        ),
      );

      final stores = await _ensureStores();
      final existingRegions = await stores.tileStore.allTileRegions();
      final hadExistingBeforeRun =
          isUpdate ||
          existingRegions.any(
            (r) =>
                (r.id == spec.mapRegionId || r.id == spec.routingRegionId) &&
                r.completedResourceCount > 0,
          );
      _preserveExistingOnCancel = hadExistingBeforeRun;

      await OfflineSwitch.shared.setMapboxStackConnected(true);
      if (_cancelRequested) {
        await _handleCancelCleanup(spec, stores.tileStore);
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            isUpdate: isUpdate,
          ),
        );
        return;
      }

      // 1. Style Pack (shared globally across regions)
      final existingStyles = await stores.offlineManager.allStylePacks();
      final hasStyle = existingStyles.any((s) => s.styleURI == _styleUri);
      if (hasStyle && !isUpdate) {
        styleProg = 1.0;
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.downloadingStylePack,
            styleProgress: styleProg,
            isUpdate: isUpdate,
          ),
        );
      } else {
        await stores.offlineManager.loadStylePack(
          _styleUri,
          StylePackLoadOptions(
            glyphsRasterizationMode:
                GlyphsRasterizationMode.IDEOGRAPHS_RASTERIZED_LOCALLY,
            metadata: const {'app': 'rahbar_offline'},
            acceptExpired: isUpdate,
          ),
          (progress) {
            if (_cancelRequested || controller.isClosed) return;
            final req = progress.requiredResourceCount > 0
                ? progress.requiredResourceCount
                : 1;
            styleProg = (progress.completedResourceCount / req).clamp(0.0, 1.0);
            emit(
              OfflineDownloadProgress(
                packageId: spec.id,
                stage: OfflineDownloadStage.downloadingStylePack,
                styleProgress: styleProg,
                isUpdate: isUpdate,
              ),
            );
          },
        );
        styleProg = 1.0;
      }

      if (_cancelRequested) {
        await _handleCancelCleanup(spec, stores.tileStore);
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            styleProgress: styleProg,
            isUpdate: isUpdate,
          ),
        );
        return;
      }

      // 2. Visual Map Tiles
      final polygon = Polygon(
        coordinates: <List<Position>>[
          <Position>[
            for (final pt in spec.polygonRing) Position(pt[0], pt[1]),
          ],
        ],
      );

      final restriction = wifiOnly
          ? NetworkRestriction.DISALLOW_EXPENSIVE
          : NetworkRestriction.NONE;

      await stores.tileStore.loadTileRegion(
        spec.mapRegionId,
        TileRegionLoadOptions(
          geometry: polygon.toJson(),
          descriptorsOptions: <TilesetDescriptorOptions>[
            TilesetDescriptorOptions(
              styleURI: _styleUri,
              minZoom: spec.minZoom,
              maxZoom: spec.maxZoom,
            ),
          ],
          metadata: <String, Object>{
            'province': spec.province,
            'city': spec.city,
            'zone': spec.areaName,
          },
          acceptExpired: true,
          networkRestriction: restriction,
        ),
        (progress) {
          if (_cancelRequested || controller.isClosed) return;
          final req = progress.requiredResourceCount > 0
              ? progress.requiredResourceCount
              : 1;
          mapProg = (progress.completedResourceCount / req).clamp(0.0, 1.0);
          emit(
            OfflineDownloadProgress(
              packageId: spec.id,
              stage: OfflineDownloadStage.downloadingMapTiles,
              styleProgress: styleProg,
              mapTilesProgress: mapProg,
              isUpdate: isUpdate,
            ),
          );
        },
      );
      mapProg = 1.0;

      if (_cancelRequested) {
        await _handleCancelCleanup(spec, stores.tileStore);
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            isUpdate: isUpdate,
          ),
        );
        return;
      }

      // 3. Navigation Routing Data via shared native TileStore
      routingProgressSub = _navProgressChannel.receiveBroadcastStream().listen((
        event,
      ) {
        if (_cancelRequested || controller.isClosed || event is! Map) return;
        final eventRegionId = event['regionId'] as String?;
        if (eventRegionId != spec.routingRegionId) return;
        final rawProgress = event['progress'];
        if (rawProgress is num) {
          routingProg = rawProgress.toDouble().clamp(0.0, 1.0);
          emit(
            OfflineDownloadProgress(
              packageId: spec.id,
              stage: OfflineDownloadStage.downloadingRoutingData,
              styleProgress: styleProg,
              mapTilesProgress: mapProg,
              routingProgress: routingProg,
              isUpdate: isUpdate,
            ),
          );
        }
      });

      emit(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.downloadingRoutingData,
          styleProgress: styleProg,
          mapTilesProgress: mapProg,
          routingProgress: routingProg,
          isUpdate: isUpdate,
        ),
      );

      await _navChannel.invokeMapMethod<String, dynamic>(
        'downloadRoutingRegion',
        <String, dynamic>{
          'regionId': spec.routingRegionId,
          'minLng': spec.minLng,
          'minLat': spec.minLat,
          'maxLng': spec.maxLng,
          'maxLat': spec.maxLat,
          'wifiOnly': wifiOnly,
          'province': spec.province,
          'city': spec.city,
          'zone': spec.areaName,
          'accessToken': _mapboxAccessToken,
        },
      );

      if (_cancelRequested) {
        await _handleCancelCleanup(spec, stores.tileStore);
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            routingProgress: routingProg,
            isUpdate: isUpdate,
          ),
        );
        return;
      }

      routingProg = 1.0;
      await _savePackageTimestamp(spec.id, DateTime.now().toUtc());

      emit(
        OfflineDownloadProgress(
          packageId: spec.id,
          stage: OfflineDownloadStage.completed,
          styleProgress: 1.0,
          mapTilesProgress: 1.0,
          routingProgress: 1.0,
          isUpdate: isUpdate,
        ),
      );
    } on PlatformException catch (e) {
      if (_cancelRequested || e.code == 'ROUTING_DOWNLOAD_CANCELED') {
        final stores = await _ensureStores();
        await _handleCancelCleanup(spec, stores.tileStore);
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            routingProgress: routingProg,
            isUpdate: isUpdate,
          ),
        );
      } else {
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.failed,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            routingProgress: routingProg,
            isUpdate: isUpdate,
            errorMessage: describeDownloadError(e.message ?? e.code),
          ),
        );
      }
    } catch (e) {
      if (_cancelRequested) {
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.canceled,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            routingProgress: routingProg,
            isUpdate: isUpdate,
          ),
        );
      } else {
        emit(
          OfflineDownloadProgress(
            packageId: spec.id,
            stage: OfflineDownloadStage.failed,
            styleProgress: styleProg,
            mapTilesProgress: mapProg,
            routingProgress: routingProg,
            isUpdate: isUpdate,
            errorMessage: describeDownloadError(e),
          ),
        );
      }
    } finally {
      await routingProgressSub?.cancel();
      _activePackageId = null;
      _activeSpec = null;
      _preserveExistingOnCancel = false;
      _cancelRequested = false;
      await controller.close();
    }
  }

  Future<void> _handleCancelCleanup(
    OfflineRegionSpec spec,
    TileStore tileStore,
  ) async {
    // Safeguard 3: only clean up partial tiles for a fresh download; never wipe
    // previously saved tiles when canceling an Update.
    if (_preserveExistingOnCancel) {
      return;
    }
    try {
      final regions = await tileStore.allTileRegions();
      if (regions.any((r) => r.id == spec.mapRegionId)) {
        await tileStore.removeRegion(spec.mapRegionId);
      }
    } catch (_) {}
    try {
      await _navChannel.invokeMapMethod<String, dynamic>(
        'deleteRoutingRegion',
        <String, dynamic>{'regionId': spec.routingRegionId},
      );
    } catch (_) {}
  }

  @override
  Future<void> cancelActiveDownload(OfflineRegionSpec spec) async {
    if (_activePackageId == null && _activeSpec == null) {
      return;
    }
    _cancelRequested = true;
    try {
      await _navChannel.invokeMapMethod<String, dynamic>(
        'cancelRoutingDownload',
        <String, dynamic>{'regionId': spec.routingRegionId},
      );
    } catch (e) {
      debugPrint('Cancel routing download signal failed: $e');
    }
  }

  @override
  Future<void> deletePackage(OfflineRegionSpec spec) async {
    final stores = await _ensureStores();

    try {
      await _navChannel.invokeMapMethod<String, dynamic>(
        'deleteRoutingRegion',
        <String, dynamic>{'regionId': spec.routingRegionId},
      );
    } catch (e) {
      debugPrint('Delete routing region failed: $e');
    }

    final regions = await stores.tileStore.allTileRegions();
    if (regions.any((r) => r.id == spec.mapRegionId)) {
      await stores.tileStore.removeRegion(spec.mapRegionId);
    }

    // Evict unreferenced ambient cache tiles without touching other pinned regions.
    await stores.tileStore.setDiskQuota(0);
    await stores.tileStore.setDiskQuota(null);

    await _savePackageTimestamp(spec.id, null);
  }
}
