import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/offline_map_package.dart';
import '../domain/repositories/offline_map_repository.dart';
import 'providers.dart';

class OfflineMapState {
  final List<OfflineMapPackage> packages;
  final String selectedProvince;
  final String selectedRegionId;
  final bool wifiOnly;
  final DeviceStorageInfo? storageInfo;
  final OfflineDownloadProgress? activeDownload;
  final bool isLoading;
  final String? errorMessage;
  final String? infoMessage;

  const OfflineMapState({
    required this.packages,
    required this.selectedProvince,
    required this.selectedRegionId,
    this.wifiOnly = true,
    this.storageInfo,
    this.activeDownload,
    this.isLoading = false,
    this.errorMessage,
    this.infoMessage,
  });

  bool get isDownloading => activeDownload?.isActive ?? false;

  List<String> get provinces {
    final seen = <String>{};
    return <String>[
      for (final pkg in packages)
        if (seen.add(pkg.spec.province)) pkg.spec.province,
    ];
  }

  List<OfflineMapPackage> get packagesInSelectedProvince {
    return packages
        .where((pkg) => pkg.spec.province == selectedProvince)
        .toList();
  }

  OfflineMapPackage get selectedPackage {
    for (final pkg in packages) {
      if (pkg.spec.id == selectedRegionId) return pkg;
    }
    return packages.first;
  }

  List<OfflineMapPackage> get savedPackages {
    return packages.where((pkg) => pkg.isInstalled).toList();
  }

  OfflineMapState copyWith({
    List<OfflineMapPackage>? packages,
    String? selectedProvince,
    String? selectedRegionId,
    bool? wifiOnly,
    DeviceStorageInfo? storageInfo,
    OfflineDownloadProgress? activeDownload,
    bool clearActiveDownload = false,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    String? infoMessage,
    bool clearInfo = false,
  }) {
    return OfflineMapState(
      packages: packages ?? this.packages,
      selectedProvince: selectedProvince ?? this.selectedProvince,
      selectedRegionId: selectedRegionId ?? this.selectedRegionId,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      storageInfo: storageInfo ?? this.storageInfo,
      activeDownload: clearActiveDownload
          ? null
          : (activeDownload ?? this.activeDownload),
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      infoMessage: clearInfo ? null : (infoMessage ?? this.infoMessage),
    );
  }
}

class OfflineMapController extends StateNotifier<OfflineMapState> {
  final OfflineMapRepository _repository;
  StreamSubscription<OfflineDownloadProgress>? _downloadSubscription;
  bool _initialized = false;
  final bool _hasHydratedInitialState;

  OfflineMapController(this._repository, {OfflineMapState? initialState})
      : _hasHydratedInitialState = initialState != null,
        super(initialState ?? _initialState(_repository));

  static OfflineMapState _initialState(OfflineMapRepository repository) {
    final specs = repository.getCatalogue();
    final initialPackages = specs
        .map((spec) => OfflineMapPackage(spec: spec))
        .toList();
    final first = specs.first;
    return OfflineMapState(
      packages: initialPackages,
      selectedProvince: first.province,
      selectedRegionId: first.id,
    );
  }

  @override
  void dispose() {
    _downloadSubscription?.cancel();
    super.dispose();
  }

  Future<void> ensureInitialized() async {
    if (_initialized) return;
    _initialized = true;
    await refresh(silent: _hasHydratedInitialState);
  }

  Future<void> refresh({bool silent = false}) async {
    if (!silent) {
      state = state.copyWith(isLoading: true, clearError: true);
    }
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        _repository.loadAllPackageStates(),
        _repository.getDeviceStorageInfo(),
      ]);
      final updatedPackages = results[0] as List<OfflineMapPackage>;
      final storage = results[1] as DeviceStorageInfo;
      state = state.copyWith(
        packages: updatedPackages,
        storageInfo: storage,
        isLoading: false,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: silent ? null : 'Failed to inspect offline packages: $e',
      );
    }
  }

  void selectProvince(String province) {
    final inProvince = state.packages
        .where((pkg) => pkg.spec.province == province)
        .toList();
    if (inProvince.isEmpty) return;

    final keepCurrent = inProvince.any(
      (pkg) => pkg.spec.id == state.selectedRegionId,
    );
    state = state.copyWith(
      selectedProvince: province,
      selectedRegionId: keepCurrent
          ? state.selectedRegionId
          : inProvince.first.spec.id,
      clearError: true,
      clearInfo: true,
    );
  }

  void selectRegion(String regionId) {
    final match = state.packages.where((pkg) => pkg.spec.id == regionId);
    if (match.isEmpty) return;
    final pkg = match.first;
    state = state.copyWith(
      selectedProvince: pkg.spec.province,
      selectedRegionId: pkg.spec.id,
      clearError: true,
      clearInfo: true,
    );
  }

  void setWifiOnly(bool wifiOnly) {
    state = state.copyWith(wifiOnly: wifiOnly, clearError: true);
  }

  Future<void> downloadSelectedPackage() {
    final selected = state.selectedPackage;
    return _startPackageDownload(selected.spec, isUpdate: selected.isInstalled);
  }

  Future<void> updatePackage(OfflineRegionSpec spec) {
    return _startPackageDownload(spec, isUpdate: true);
  }

  Future<void> retryLastOrSelectedDownload() {
    final activeId = state.activeDownload?.packageId;
    if (activeId != null) {
      for (final pkg in state.packages) {
        if (pkg.spec.id == activeId) {
          return _startPackageDownload(pkg.spec, isUpdate: pkg.isInstalled);
        }
      }
    }
    return downloadSelectedPackage();
  }

  Future<void> _startPackageDownload(
    OfflineRegionSpec spec, {
    required bool isUpdate,
  }) async {
    if (state.isDownloading) {
      state = state.copyWith(
        errorMessage:
            'A download is already in progress. Cancel or wait before starting another.',
      );
      return;
    }

    if (!_repository.hasValidAccessToken()) {
      state = state.copyWith(
        errorMessage:
            'Mapbox ACCESS_TOKEN missing. Launch app with --dart-define=ACCESS_TOKEN=pk...',
        clearInfo: true,
      );
      return;
    }

    state = state.copyWith(
      selectedProvince: spec.province,
      selectedRegionId: spec.id,
      clearError: true,
      clearInfo: true,
      activeDownload: OfflineDownloadProgress(
        packageId: spec.id,
        stage: OfflineDownloadStage.checkingPreconditions,
        isUpdate: isUpdate,
      ),
    );

    if (state.wifiOnly) {
      final hasWifi = await _repository.isUnmeteredWifiAvailable();
      if (!hasWifi) {
        state = state.copyWith(
          clearActiveDownload: true,
          errorMessage:
              'Wi-Fi only is enabled. Connect to Wi-Fi or turn off Wi-Fi only to download.',
        );
        return;
      }
    }

    final storage = await _repository.getDeviceStorageInfo();
    state = state.copyWith(storageInfo: storage);
    if (storage.availableBytes > 0 &&
        !storage.canFitDownload(spec.estimatedTotalBytes)) {
      final neededMb =
          ((spec.estimatedTotalBytes + storage.requiredHeadroomBytes) /
                  (1024 * 1024))
              .round();
      state = state.copyWith(
        clearActiveDownload: true,
        errorMessage:
            'Insufficient storage. At least $neededMb MB free space is recommended (including 250 MB safety headroom), but only ${storage.availableMb.toStringAsFixed(0)} MB is available.',
      );
      return;
    }

    await _downloadSubscription?.cancel();
    _downloadSubscription = _repository
        .downloadOrUpdatePackage(
          spec,
          wifiOnly: state.wifiOnly,
          isUpdate: isUpdate,
        )
        .listen(
          (progress) async {
            state = state.copyWith(activeDownload: progress);
            if (progress.stage == OfflineDownloadStage.completed) {
              final optimistic = state.packages
                  .map(
                    (pkg) => pkg.spec.id == spec.id
                        ? pkg.copyWith(
                            hasStylePack: true,
                            hasMapTiles: true,
                            hasRoutingData: true,
                            lastUpdatedUtc: DateTime.now().toUtc(),
                          )
                        : pkg,
                  )
                  .toList(growable: false);
              state = state.copyWith(packages: optimistic);
              await refresh();
              state = state.copyWith(
                infoMessage:
                    '${spec.displayTitle} saved on phone (Map + Offline Routing).',
              );
            } else if (progress.stage == OfflineDownloadStage.canceled) {
              await refresh();
              state = state.copyWith(
                infoMessage: isUpdate
                    ? 'Update canceled. Previously saved package for ${spec.city} remains intact.'
                    : 'Download canceled.',
              );
            } else if (progress.stage == OfflineDownloadStage.failed) {
              state = state.copyWith(
                errorMessage: _formatDownloadFailure(
                  progress.errorMessage ?? 'Offline package download failed.',
                ),
              );
            }
          },
          onError: (Object err) {
            final friendly = _formatDownloadFailure(err.toString());
            state = state.copyWith(
              activeDownload: OfflineDownloadProgress(
                packageId: spec.id,
                stage: OfflineDownloadStage.failed,
                isUpdate: isUpdate,
                errorMessage: friendly,
              ),
              errorMessage: friendly,
            );
          },
        );
  }

  String _formatDownloadFailure(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('750') ||
        lower.contains('tile limit') ||
        lower.contains('tile count') ||
        lower.contains('tilecount') ||
        lower.contains('limitexceeded') ||
        lower.contains('limit_exceeded') ||
        lower.contains('tileregionerror') ||
        lower.contains('quota')) {
      return 'Offline tile pack limit (750 tiles) reached on this device. Please delete an unused offline map region and try again.';
    }
    return raw;
  }

  Future<void> cancelDownload() async {
    final active = state.activeDownload;
    if (active == null || !active.isActive) return;

    OfflineRegionSpec? spec;
    for (final pkg in state.packages) {
      if (pkg.spec.id == active.packageId) {
        spec = pkg.spec;
        break;
      }
    }
    if (spec == null) return;

    await _repository.cancelActiveDownload(spec);
  }

  Future<void> deletePackage(OfflineRegionSpec spec) async {
    if (state.isDownloading) {
      state = state.copyWith(
        errorMessage: 'Wait for or cancel active download before deleting.',
      );
      return;
    }

    state = state.copyWith(isLoading: true, clearError: true, clearInfo: true);
    try {
      await _repository.deletePackage(spec);
      await refresh();
      state = state.copyWith(
        clearActiveDownload: true,
        infoMessage: 'Deleted offline package for ${spec.displayTitle}.',
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Failed to delete offline package: $e',
      );
    }
  }
}

// Keep non-autoDispose so navigating back to TrackingScreen preserves active downloads.
final offlineMapControllerProvider =
    StateNotifierProvider<OfflineMapController, OfflineMapState>((ref) {
      return OfflineMapController(ref.read(offlineMapRepositoryProvider));
    });
